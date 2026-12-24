using System.Text.Json;
using System.Security.Cryptography;
using System.Buffers.Binary;
namespace MixtapeNcmConverter;

internal sealed record ConversionResult(string SourcePath,string Status,string? OutputPath,string Message,
    string? CoverPath,int SampleRate,int BitsPerSample,int Channels)
{
    internal long ExportBytes {get;init;}
}

internal static partial class ConvertEngine
{
    static readonly string[] Extensions=[".wav",".aif",".aiff",".mp3",".flac",".m4a",".ogg",".opus",".aac",".wma"];
    public static bool Supports(string path)=>Extensions.Contains(Path.GetExtension(path),StringComparer.OrdinalIgnoreCase);
    static readonly string[] TextTags=["title","artist","album","album_artist","track","disc","date","genre","comment","composer","copyright","bpm","initialkey","grouping","lyrics","publisher","isrc"];
    static (string Ext,string Encoder,string Codec,int Bits) Select(OutputPreset type)=>type switch
    {
        OutputPreset.Aiff24=>(".aiff","pcm_s24be","pcm_s24be",24),
        OutputPreset.Aiff16=>(".aiff","pcm_s16be","pcm_s16be",16),
        OutputPreset.Wav16=>(".wav","pcm_s16le","pcm_s16le",16),
        OutputPreset.Wav24=>(".wav","pcm_s24le","pcm_s24le",24),
        OutputPreset.Flac=>(".flac","flac","flac",0),
        OutputPreset.Mp3=>(".mp3","libmp3lame","mp3",0),
        OutputPreset.M4a=>(".m4a","aac","aac",0),
        _=>throw new InvalidDataException("请选择支持的输出格式。")
    };
    static string Local(string path)
    {
        if(string.IsNullOrWhiteSpace(path)||!Path.IsPathFullyQualified(path)||path.StartsWith('\\')||(OperatingSystem.IsWindows()&&path.StartsWith('/'))||
           path.AsSpan(2).Contains(':'))throw new InvalidDataException("请选择本地磁盘的完整路径。");
        var p=Path.GetFullPath(path);if(!MediaBoundary.Allows(p))throw new InvalidDataException("请选择独立普通音频目录。");
        if(new DriveInfo(Path.GetPathRoot(p)!).DriveType==DriveType.Network)
            throw new InvalidDataException("仅支持本地文件，请选择本地磁盘。");
        // fix4: MediaBoundary.Allows resolved every link and checked both spellings; an alias
        // into a protected path is refused there, while an alias to ordinary audio (/tmp on
        // macOS, symlinked music folders) is now accepted instead of being a false positive.
        if(Supports(p)&&File.Exists(p)&&LooksLikeNonAudio(p))
            throw new InvalidDataException("检测到数据库或文本文件，请选择普通音频。");
        return p;
    }
    // Content check for a database (SQLite) or plain-text/CSV export disguised behind an
    // audio extension. Audio containers carry binary headers; only a bounded header read is
    // performed, and a match is refused before ffprobe/ffmpeg ever opens the file.
    static bool LooksLikeNonAudio(string file)
    {
        try
        {
            using var f=File.OpenRead(file);
            Span<byte> head=stackalloc byte[64];
            int n=f.Read(head);
            if(n>=16&&head[..16].SequenceEqual("SQLite format 3\0"u8))return true;
            if(n<16)return false;
            for(int i=0;i<n;i++)
            {
                byte b=head[i];
                if(b==9||b==10||b==12||b==13||(b>=0x20&&b!=0x7f))continue;
                return false;
            }
            return true;
        }
        catch(IOException){return false;}
        catch(UnauthorizedAccessException){return true;}
    }
    public static Task<ConversionResult> ConvertAsync(string source,string outputDirectory,OutputPreset preset,int? sampleRate,CancellationToken token)=>
        ConvertItemAsync(source,outputDirectory,preset,sampleRate,null,null,token);
    public static async Task<ConversionResult> ConvertItemAsync(string source,string outputDirectory,OutputPreset preset,int? sampleRate,string? deviceId,string? outputName,CancellationToken token,bool preferAiff=false,IProgress<double>? progress=null)
    {
        ConversionResult Stop(string message,string status="失败")=>new(source,status,null,message,null,0,0,0);
        try {return await Task.Run(()=>Core(source,outputDirectory,preset,sampleRate,deviceId,outputName,token,preferAiff,progress),token).ConfigureAwait(false);}
        catch(OperationCanceledException){return Stop("已停止，未完成的文件可以重新转换。","取消");}
        catch(InvalidDataException e){return Stop(e.Message);}
        catch(UnauthorizedAccessException){return Stop("无法读取源文件或写入目标，请检查权限后重试。");}
        catch(FileNotFoundException){return Stop("找不到文件，请确认原文件还在原位置。");}
        catch(PathTooLongException){return Stop("路径过长，请换用较短的输出目录。");}
        catch(IOException e) when(e.Message=="目标盘空间不足。"){return Stop(e.Message);}
        catch(IOException){return Stop("文件读写失败，请检查是否被占用、目标是否为文件夹及磁盘空间。");}
        catch(Exception){return Stop("无法完成转换，请检查音频格式和本地组件。");}
    }
    static async Task<ConversionResult> Core(string source,string dest,OutputPreset preset,int? requested,string? deviceId,string? outputName,CancellationToken ct,bool preferAiff,IProgress<double>? progress)
    {
        ct.ThrowIfCancellationRequested();
        if(!Supports(source))throw new InvalidDataException("只支持普通音频。受保护文件请先取得授权的普通音频版本。");
        source=Local(source); dest=Local(dest);
        string stem=BaseName(source,outputName);
        using var input=new FileStream(source,FileMode.Open,FileAccess.Read,FileShare.Read);
        bool copy=false;
        string? deviceNote=null;
        if(deviceId!=null){
            var original=await Media.Read(source,ct);
            var plan=Decide(source,original,deviceId,ct,preferAiff);
            if(plan.Action=="manual")throw new InvalidDataException(plan.Note);
            requested=plan.Rate;
            preset=plan.Preset??OutputPreset.Original;
            copy=plan.Action=="keep";
            if(copy&&original.Codec is ("pcm_s16le" or "pcm_s24le") && original.Rate<=96000 && (original.ArtIndex>=0 || Find(source,"hDJ4")!=null || Find(source,"hDT4")!=null)){
                copy=false;preset=original.Bits==24?OutputPreset.Wav24:OutputPreset.Wav16;
            }
            deviceNote=plan.Note;
        }
        var cfg=copy?(Ext:Path.GetExtension(source).ToLowerInvariant(),Encoder:"",Codec:"",Bits:0):Select(preset);
        if(requested is not (null or 44100 or 48000 or 88200 or 96000))throw new InvalidDataException("请选 44.1、48、88.2 或 96 kHz。");
        DeliveryCompatibility.EnsureExplicitRate(preset,requested);
        
        Directory.CreateDirectory(dest);
        var folder=Path.Combine(dest,".huaidj-"+Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(folder);
        var temp=Path.Combine(folder,"audio"+cfg.Ext);
        string art=Path.Combine(folder,"source"),proof=Path.Combine(folder,"check");
        string tags=Path.Combine(folder,"remaining.json");
        var notes=new List<string>();if(deviceNote!=null)notes.Add(deviceNote);
        try
        {
            var safeSource=await PcmChunks.Prepare(input,source,folder,ct);
            if(safeSource!=source)notes.Add("已兼容原文件的字节对齐");
            var info=await Media.Read(safeSource,ct);
            progress?.Report(.15);
            if(info.Channels is <1 or >2)throw new InvalidDataException("仅支持单声道或立体声，未自动混合声道。");
            long decodedWma=0;
            if(info.Codec=="wmav2"){
                WmaDuration.Validate(safeSource,ct);
                decodedWma=await WmaDuration.Frames(safeSource,ct);
            }
            int rate=requested??DeliveryCompatibility.ClampRate(preset,info.Rate);
            if(deviceId==null){
                if(requested is int wanted&&wanted>info.Rate)
                    throw new InvalidDataException("目标采样率高于原曲，请保留原采样率。");
                if(requested==null&&rate!=info.Rate)
                    throw new InvalidDataException("此格式需改变采样率，请手选 44.1 或 48 kHz。");
                if(preset is OutputPreset.Aiff24 or OutputPreset.Wav24 && info.Bits is >0 and <24)
                    throw new InvalidDataException("原曲不足 24 位，请选择 16 位或自动模式。");
            }
            bool highCopy=copy && deviceId is ("DenonEngineDj" or "NumarkEngineDj") && rate is (176400 or 192000);
            if(highCopy && cfg.Ext==".wav" && (Find(source,"hDJ4")!=null||Find(source,"hDT4")!=null))
                throw new InvalidDataException("此高采样率 WAV 带有绑定附件，本工具无法原样转交，请手动选择格式。");
            if(!highCopy && !(copy && info.Codec=="mp3" && rate is (16000 or 22050 or 24000 or 32000)) && rate is not (44100 or 48000 or 88200 or 96000))
                throw new InvalidDataException("原采样率不适用，请改选 44.1 或 48 kHz。");
            art+=info.ArtExt;proof+=info.ArtExt;
            bool wav=cfg.Ext==".wav",hasImage=info.ArtIndex>=0;
            RecoverTags(safeSource,info,notes);var extras=Existing(safeSource);var inherited=RecoverBound(safeSource,info,extras,notes);
            AudioMeta.ApplyDefaults(source,info.Tags);
            bool bound=false;
            if(!hasImage && RecoverCover(safeSource,folder,notes) is string matched){
                art=matched;proof+=Path.GetExtension(art);hasImage=true;bound=true;
            }
            if(hasImage&&!bound)await Extract(safeSource,info.ArtIndex,art,ct);
            progress?.Report(.25);
            if(copy){
                using var dst=new FileStream(temp,FileMode.CreateNew,FileAccess.Write);
                using var srcCopy=File.OpenRead(safeSource);await srcCopy.CopyToAsync(dst,ct);
            }else{
            var args=new List<string>();
            args.AddRange([..Media.SafeInput,"-err_detect","explode","-i",safeSource,"-map","0:a:0","-map_metadata","-1","-map_chapters","-1",
                "-c:a",cfg.Encoder,"-threads","1","-ar",rate.ToString()]);
            if(decodedWma>0)args.AddRange(["-af","asetpts=N/SR/TB"]);
            if(bound&&!wav)args.InsertRange(Array.IndexOf(args.ToArray(),"-map"),["-protocol_whitelist","file","-i",art]);
            if(hasImage&&!wav)args.AddRange(["-map",bound?"1:v:0":$"0:{info.ArtIndex}","-c:v","copy","-disposition:v:0","attached_pic","-metadata:s:v:0","comment=Cover (front)"]);
            if(cfg.Ext==".aiff")args.AddRange(["-write_id3v2","1","-id3v2_version","3"]);
            if(cfg.Ext==".mp3")args.AddRange(["-b:a","320k","-id3v2_version","3"]);
            if(cfg.Ext==".m4a")args.AddRange(["-b:a","256k"]);
            if(cfg.Ext==".flac")args.AddRange(["-sample_fmt",info.Bits is >0 and <=16?"s16":"s32"]);
            if(cfg.Ext==".aiff")AiffCredits.Add(safeSource,info,extras);
            int budget=22000;
            foreach(var key in TextTags)
            {
                if(!wav&&info.Tags.TryGetValue(key,out var value)&&value.Length<=budget&&!value.Contains('\0'))
                {
                    args.AddRange(["-metadata",key+"="+value]);
                    budget-=value.Length;
                }
            }
            args.Add(temp);
            await Media.Run(false,args,"转换未完成。请检查源文件能否完整播放或换一种输出格式。",ct);
            if(wav){await Wave.Canonical(temp,ct);PcmChunks.AddWavText(temp,info.Tags);}
            if(cfg.Ext is ".wav" or ".aiff" or ".mp3")PreserveFrames(temp,extras,ct);
            if(wav&&hasImage)Bind(temp,art);
            }
            if(copy&&!FileHash(temp).SequenceEqual(FileHash(safeSource)))throw new InvalidDataException("原编码副本不一致。");
            var actual=await Media.Read(temp,ct);
            progress?.Report(.70);
            var alacCopy=copy && info.Codec=="alac";
            var probe=alacCopy?OutputProbe.ReadAlac(temp):OutputProbe.TryRead(temp)??throw new InvalidDataException("无法核对输出格式。");
            if(alacCopy){
                if(deviceId is not ("Cdj2000Nxs2" or "Cdj3000") || probe.BitsPerSample is not (16 or 24) ||
                    probe.BitsPerSample!=actual.Bits || probe.Channels!=actual.Channels ||
                    probe.SampleRate is not (44100 or 48000 or 88200 or 96000))
                    throw new InvalidDataException("ALAC 副本与目标规格不一致。");
            }else if(highCopy){
                if(probe.Container is not ("WAV" or "AIFF") || probe.BitsPerSample is not (16 or 24) ||
                    probe.BitsPerSample!=info.Bits || probe.Channels!=info.Channels || probe.SampleRate!=info.Rate ||
                    probe.Container=="WAV"&&!AudioProbe.Read(temp).ClassicPcmWav)
                    throw new InvalidDataException("高采样率副本未通过 PCM 规格校验。");
            }else DeliveryCompatibility.EnsureOutput(preset,probe);
            if(actual.Codec!=(copy?info.Codec:cfg.Codec)||actual.Channels!=info.Channels||actual.Rate!=rate||probe.SampleRate!=rate||
               actual.Seconds<=0||cfg.Bits>0&&actual.Bits!=cfg.Bits)
                throw new InvalidDataException("输出音频规格不符，已停止导出。");
            if(decodedWma>0)await WmaDuration.CheckOutput(decodedWma,info.Rate,temp,actual,ct);
            else if(info.Seconds>0 && Math.Abs(actual.Seconds-info.Seconds)>Math.Max(.18,info.Seconds*.001))
                throw new InvalidDataException("转换前后时长不一致，已保留原件，请检查源文件。");
            if((info.Codec.StartsWith("pcm_")||info.Codec=="flac")&&(actual.Codec.StartsWith("pcm_")||actual.Codec=="flac")&&
               info.Samples>0&&actual.Samples>0&&Math.Abs(actual.Samples-info.Samples*(double)rate/info.Rate)>1.1)
                throw new InvalidDataException("输出采样帧数不一致，已阻止导出。");
            if(cfg.Ext is ".aiff" or ".aif")
                foreach(var key in new[]{"title","artist","album"})
                    if(info.Tags.TryGetValue(key,out var expectedTag)&&!string.IsNullOrWhiteSpace(expectedTag)&&
                       !string.Equals(actual.Tags.GetValueOrDefault(key),expectedTag,StringComparison.Ordinal))
                        throw new InvalidDataException($"AIFF 标签未写入（{key}），已停止导出。");
            await Media.Run(false,[..Media.SafeInput,"-err_detect","explode","-i",temp,"-map","0:a:0","-f","null","-"],"成品无法完整解码，未导出。",ct);
            if(hasImage&&!wav)
            {
                if(actual.ArtIndex<0)throw new InvalidDataException("封面未成功嵌入，已停止导出。");
                await Extract(temp,actual.ArtIndex,proof,ct);
                if(!FileHash(art).SequenceEqual(FileHash(proof)))throw new InvalidDataException("封面校验失败，未导出。");
                notes.Add("原封面已嵌入");
            }
            if(hasImage&&wav)notes.Add("原封面另存为同名图片");
            progress?.Report(.90);
            var missing=info.Tags.Where(x=>!actual.Tags.TryGetValue(x.Key,out var v)||v!=x.Value)
                .ToDictionary(x=>x.Key,x=>x.Value);
            var separate=cfg.Ext is ".flac" or ".m4a"?extras:new List<Extra>();
            bool aiffOutput=cfg.Ext is ".aiff" or ".aif";
            if(aiffOutput)AiffCredits.Trace(source,safeSource,temp,hasImage?art:null,tags,missing,notes);
            else if(copy&&inherited!=null){File.WriteAllBytes(tags,inherited);notes.Add("已导出绑定标签文件");}
            else if(missing.Count!=0||separate.Count!=0)
            {
                if(!copy&&cfg.Ext is (".flac" or ".m4a"))WriteBound(temp,tags,missing,separate);
                else {if(wav)BindTags(temp,missing);
                File.WriteAllBytes(tags,JsonSerializer.SerializeToUtf8Bytes(new{schema="huaidj.audio.tags.v1",audioSha256=Convert.ToHexString(FileHash(temp)),tags=missing,extraFrames=separate},
                    new JsonSerializerOptions{WriteIndented=true}));}
                notes.Add($"{missing.Count+separate.Count} 项标签另存 .tags.json");
            }
            if(requested is null&&rate!=info.Rate)notes.Add($"采样率已调整为 {rate} Hz");
            long exportedLength=new FileInfo(temp).Length;
            var output=Publish(dest,stem,temp,hasImage&&(wav||aiffOutput)?art:null,File.Exists(tags)?tags:null,ct);
            if(output.Renamed)notes.Add("同名文件已避让");
            var spec=$"{rate/1000d:0.##} kHz"+(actual.Bits>0?$" · {actual.Bits} 位":"");
            return new(source,"成功",output.Path,string.Join(" · ",new[]{spec}.Concat(notes)),output.Art,rate,actual.Bits,actual.Channels){ExportBytes=exportedLength};
        }
        finally
        {
            foreach(var p in new[]{temp,temp+".new",art,proof,tags,Path.Combine(folder,"source.png"),Path.Combine(folder,"source.jpg"),Path.Combine(folder,"canonical.wav"),Path.Combine(folder,"input.aiff"),Path.Combine(folder,"input.wav")})
                try{File.Delete(p);}catch(IOException){}catch(UnauthorizedAccessException){}
            try{Directory.Delete(folder,false);}catch(IOException){}catch(UnauthorizedAccessException){}
        }
    }

    static byte[] FileHash(string name){using var f=File.OpenRead(name);return SHA256.HashData(f);}
    static Task Extract(string path,int stream,string destination,CancellationToken ct)=>
        Media.Run(false,[..Media.SafeInput,"-i",path,"-map",$"0:{stream}","-frames:v","1","-c:v","copy","-f","image2","-update","1",destination],
            "原封面读取失败，未导出。",ct);

    static (string Path,string? Art,bool Renamed) Publish(string dir,string name,string temp,string? art,string? tags,CancellationToken ct)
    {
        for(int i=1;i<=10000;i++)
        {
            ct.ThrowIfCancellationRequested();
            var basename=Path.Combine(dir,name+(i==1?"":$" ({i})"));
            var audio=basename+Path.GetExtension(temp);
            var cover=art==null?null:basename+".cover"+Path.GetExtension(art);
            var metadata=audio+".tags.json";
            if(File.Exists(audio)||Directory.Exists(audio)||File.Exists(metadata)||Directory.Exists(metadata)||
               File.Exists(basename+".cover.jpg")||File.Exists(basename+".cover.png")||File.Exists(basename+".cover.jpeg")||
               (cover!=null&&Directory.Exists(cover)))continue;
            var moved=new List<(string New,string Original)>();
            try
            {
                if(art!=null){File.Move(art,cover!,false);moved.Add((cover!,art));}
                if(tags!=null){File.Move(tags,metadata,false);moved.Add((metadata,tags));}
                File.Move(temp,audio,false);
                return (audio,cover,i>1);
            }
            catch(IOException e)
            {
                foreach(var p in moved)File.Move(p.New,p.Original,false);
                if((e.HResult&0xffff) is not (80 or 183))throw;
            }
        }
        throw new IOException("目标目录重名过多");
    }
}

internal static class Wave
{
    // Repack only the FFmpeg-created PCM file. Never rewrite the input.
    internal static async Task Canonical(string path,CancellationToken token)
    {
        string other=Path.Combine(Path.GetDirectoryName(path)!,"canonical.wav");
        using(var src=File.OpenRead(path))
        using(var reader=new BinaryReader(src))
        {
            if(reader.ReadUInt32()!=0x46464952||reader.ReadUInt32()+8L!=src.Length||reader.ReadUInt32()!=0x45564157)
                throw new InvalidDataException("WAV 文件超出 RIFF 范围或长度无效。");
            if(reader.ReadUInt32()!=0x20746d66)throw new InvalidDataException("WAV 格式块无效。");
            int size=reader.ReadInt32();
            if(size==16)return;
            if(size!=40)throw new InvalidDataException("WAV 格式头不受支持。");
            var fmt=reader.ReadBytes(40);
            if(BinaryPrimitives.ReadUInt16LittleEndian(fmt)!=0xfffe||BinaryPrimitives.ReadUInt16LittleEndian(fmt.AsSpan(2))>2||
               new Guid(fmt.AsSpan(24))!=new Guid("00000001-0000-0010-8000-00aa00389b71"))
                throw new InvalidDataException("WAV 不是单声道或立体声 PCM。");
            fmt[0]=1;fmt[1]=0;
            using var dst=new FileStream(other,FileMode.CreateNew,FileAccess.Write,FileShare.None);
            using var writer=new BinaryWriter(dst);
            writer.Write("RIFF"u8);writer.Write(checked((uint)(src.Length-32)));
            writer.Write("WAVEfmt "u8);writer.Write(16);writer.Write(fmt,0,16);
            await src.CopyToAsync(dst,token);
        }
        File.Move(other,path,true);
    }
}

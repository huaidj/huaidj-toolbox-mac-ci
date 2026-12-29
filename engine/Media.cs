using System.Diagnostics;
using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
namespace MixtapeNcmConverter;

internal record Media(string Codec,int Rate,int Bits,int Channels,double Seconds,Dictionary<string,string> Tags,
    int ArtIndex,string? ArtExt,long Samples)
{
    internal const string Formats="wav,aiff,flac,mp3,mov,mp4,m4a,3gp,3g2,mj2,ogg,aac,asf";
    internal bool SingleAudio{get;init;}
    internal string AudioTag{get;init;}="";
    internal string Profile{get;init;}="";
    internal string Encoder{get;init;}="";
    internal int BitRate{get;init;}
    internal static readonly string[] SafeInput=["-protocol_whitelist","file","-format_whitelist",Formats];
    // Only the two binaries packaged next to this app are eligible. Never search PATH or an old release.
    internal static void Isolate(ProcessStartInfo psi)
    {
        psi.Environment.Remove("FFREPORT");
        if(!OperatingSystem.IsWindows())
            foreach(var name in psi.Environment.Keys.Where(k=>k.StartsWith("DYLD_",StringComparison.Ordinal)||k.StartsWith("LD_",StringComparison.Ordinal)).ToArray())
                psi.Environment.Remove(name);
    }
    private static void VerifyLibrary()
    {
        if(string.IsNullOrEmpty(RuntimePins.Library))return;
        var path=Path.GetFullPath(Path.Combine(AppContext.BaseDirectory,"..","Frameworks",RuntimePins.LibraryName));
        if(!File.Exists(path)||File.GetAttributes(path).HasFlag(FileAttributes.ReparsePoint)||
           File.GetAttributes(Path.GetDirectoryName(path)!).HasFlag(FileAttributes.ReparsePoint))
            throw new InvalidDataException("媒体库缺失或路径无效。");
        using var file=File.OpenRead(path);
        if(Convert.ToHexString(SHA256.HashData(file))!=RuntimePins.Library)
            throw new InvalidDataException("媒体库校验失败。");
    }
    private static string Locate(string file,string hash)
    {
        string dir=Path.Combine(AppContext.BaseDirectory,"tools");
        if(!OperatingSystem.IsWindows()){
            VerifyLibrary();
            file=Path.GetFileNameWithoutExtension(file);
            hash=file=="ffmpeg"?RuntimePins.Ffmpeg:RuntimePins.Ffprobe;
        }
        string path=Path.Combine(dir,file);
        if(Directory.Exists(dir)&&File.Exists(path)&&
           !File.GetAttributes(dir).HasFlag(FileAttributes.ReparsePoint)&&!File.GetAttributes(path).HasFlag(FileAttributes.ReparsePoint))
        {
            using var f=File.OpenRead(path);
            if(Convert.ToHexString(SHA256.HashData(f))==hash)return path;
        }
        throw new InvalidDataException($"找不到匹配的 {file}，请完整解压转换器和 tools 文件夹。");
    }
    static readonly Lazy<string> Ffmpeg=new(()=>Locate("ffmpeg.exe","3256173F3F8BFFD7DF12227C68ADF68025EDB1832273A9530688A7BB1ED8EDEC"));
    internal static string PreviewTool => Ffmpeg.Value;
    static readonly Lazy<string> Ffprobe=new(()=>Locate("ffprobe.exe","51E0780CD881F83749B029ED716CBB841C2EAC6289F418050F2F2961B158896B"));
    internal static async Task<string> Run(bool probe,IEnumerable<string> args,string failure,CancellationToken token,bool strictErrors=false)
    {
        token.ThrowIfCancellationRequested();
        var psi=new ProcessStartInfo(probe?Ffprobe.Value:Ffmpeg.Value)
        {UseShellExecute=false,CreateNoWindow=true,RedirectStandardOutput=true,RedirectStandardError=true,
         StandardOutputEncoding=Encoding.UTF8,StandardErrorEncoding=Encoding.UTF8};
        Isolate(psi);
        psi.Environment["OMP_NUM_THREADS"]="1";
        foreach(var a in new[]{"-hide_banner","-v","error"})psi.ArgumentList.Add(a);
        if(!probe) foreach(var a in new[]{"-nostdin","-nostats","-n","-xerror","-filter_threads","1","-threads","1"})psi.ArgumentList.Add(a);
        foreach(var a in args)psi.ArgumentList.Add(a);
        token.ThrowIfCancellationRequested();
        using var p=Process.Start(psi)??throw new InvalidDataException("无法启动本地音频工具。");
        using var reg=token.Register(()=>{try{if(!p.HasExited)p.Kill();}catch(InvalidOperationException){}catch(System.ComponentModel.Win32Exception){}});
        var output=p.StandardOutput.ReadToEndAsync();
        var err=p.StandardError.ReadToEndAsync();
        await p.WaitForExitAsync().ConfigureAwait(false);
        string text=await output.ConfigureAwait(false),error=await err.ConfigureAwait(false);
        token.ThrowIfCancellationRequested();
        if(p.ExitCode!=0 || strictErrors && !string.IsNullOrWhiteSpace(error))
        {
            if(error.Contains("No space left",StringComparison.OrdinalIgnoreCase))throw new IOException("目标盘空间不足。");
            if(error.Contains("Permission denied",StringComparison.OrdinalIgnoreCase))throw new UnauthorizedAccessException();
            throw new InvalidDataException(failure);
        }
        return text;
    }

    static string Val(JsonElement el,string name)=>el.TryGetProperty(name,out var v)?v.ToString():"";
    static int Int(JsonElement el,string name)=>int.TryParse(Val(el,name),out var i)?i:0;
    static double Number(JsonElement el,string name)=>double.TryParse(Val(el,name),CultureInfo.InvariantCulture,out var n)?n:0;
    internal static async Task<Media> Read(string path,CancellationToken token)
    {
        string data=await Run(true,[..SafeInput,"-show_entries","stream=index,codec_name,codec_type,codec_tag_string,profile,bit_rate,sample_rate,channels,bits_per_raw_sample,bits_per_sample,duration,duration_ts,time_base:stream_disposition=attached_pic:stream_tags:format=duration:format_tags","-of","json",path],
            "读不到音频，请检查格式和文件是否完整。",token);
        using var doc=JsonDocument.Parse(data);
        var obj=doc.RootElement;
        var streams=obj.GetProperty("streams").EnumerateArray().ToList();
        var audio=streams.FirstOrDefault(s=>Val(s,"codec_type")=="audio");
        if(audio.ValueKind==JsonValueKind.Undefined)throw new InvalidDataException("没有找到可转换的音轨。");
        int audioCount=streams.Count(s=>Val(s,"codec_type")=="audio");
        if(audioCount>1)throw new InvalidDataException($"检测到 {audioCount} 条音轨，当前仅支持单音轨文件，未读取或导出，避免静默丢失音轨。");
        var fmt=obj.GetProperty("format");
        var tags=new Dictionary<string,string>(StringComparer.OrdinalIgnoreCase);
        foreach(var s in new[]{fmt,audio})
        {
            if(!s.TryGetProperty("tags",out var node))continue;
            foreach(var pair in node.EnumerateObject())
            {
                var key=pair.Name.ToLowerInvariant() switch{
                    "year"=>"date","albumartist"=>"album_artist","tracknumber"=>"track","discnumber"=>"disc",
                    "tbpm"=>"bpm","tkey"=>"initialkey",var x=>x};
                if(key is "encoder" or "major_brand" or "compatible_brands" or "minor_version" or "language" or
                   "vendor_id" or "handler_name" or "encoded_by" or "duration")continue;
                var value=pair.Value.ToString();
                // FFmpeg 9 exposes the ASF muxer's unspecified timestamp as the Unix epoch.
                if(s.Equals(fmt) && Val(audio,"codec_name")=="wmav2" && key=="creation_time"
                   && value=="1970-01-01T00:00:00.000000Z")continue;
                if(!string.IsNullOrWhiteSpace(value)){ if(s.Equals(fmt)) tags[key]=value; else tags.TryAdd(key,value); }
            }
        }
        int index=-1;
        string? art=null;
        foreach(var s in streams.Where(x=>Val(x,"codec_type")=="video"))
        {
            if(!s.TryGetProperty("disposition",out var d)||Int(d,"attached_pic")!=1)
                throw new InvalidDataException("检测到视频轨，请选择普通音频文件。");
            if(index>=0)throw new InvalidDataException("文件含多张内嵌图，已跳过以免遗漏图片。");
            index=Int(s,"index");
            art=Val(s,"codec_name") switch {"mjpeg"=>".jpg","png"=>".png",_=>throw new InvalidDataException("原图不是 JPEG 或 PNG，已跳过以免丢图。")};
        }
        var rate=Int(audio,"sample_rate");
        var duration=Number(audio,"duration");
        if(duration<=0)duration=Number(fmt,"duration");
        long samples=Val(audio,"time_base")==$"1/{rate}" ? (long)Number(audio,"duration_ts"):0;
        return new(Val(audio,"codec_name"),rate,Math.Max(Int(audio,"bits_per_raw_sample"),Int(audio,"bits_per_sample")),
            Int(audio,"channels"),duration,tags,index,art,samples){
            SingleAudio=streams.Count(s=>Val(s,"codec_type")=="audio")==1,
            Profile=Val(audio,"profile"),AudioTag=Val(audio,"codec_tag_string"),BitRate=Int(audio,"bit_rate"),
            Encoder=fmt.TryGetProperty("tags",out var labels)?Val(labels,"encoder"):""
        };
    }
}

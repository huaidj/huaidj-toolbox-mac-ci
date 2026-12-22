using System.Text.Json;
using System.Text.RegularExpressions;
namespace MixtapeNcmConverter;
internal static partial class ConvertEngine
{
    static string BaseName(string source,string? supplied)
    {
        string value=supplied??Path.GetFileNameWithoutExtension(source);
        if(string.IsNullOrWhiteSpace(value)||value!=value.Trim()||value.EndsWith('.')||
           value.IndexOfAny(Path.GetInvalidFileNameChars())>=0||
           Regex.IsMatch(value,@"^(CON|PRN|AUX|NUL|CONIN\$|CONOUT\$|COM[1-9¹²³]|LPT[1-9¹²³]) *(?:\.|$)",RegexOptions.IgnoreCase|RegexOptions.CultureInvariant))
            throw new InvalidDataException("输出名称只能填文件名，不可包含路径、保留名称、结尾空格或点。");
        return value;
    }
    // Only the inspection loop supplies this object. Execution and previews probe afresh.
    private sealed class InspectionHeaders(string path)
    {
        internal readonly Lazy<AudioFacts> Pcm = new(() => AudioProbe.Read(path));
        internal readonly Lazy<OutputFacts> Alac = new(() => OutputProbe.ReadAlac(path));
    }
    static DevicePlan Decide(string source, Media m,string id,CancellationToken ct,bool preferAiff=false,InspectionHeaders? headers=null)
    {
        string ext=Path.GetExtension(source).ToUpperInvariant();
        string fmt=(ext,m.Codec) switch{
            (".AIF" or ".AIFF","pcm_s16be" or "pcm_s24be")=>"AIFF",(".MP3","mp3")=>"MP3",(".M4A","alac")=>"ALAC",(".FLAC","flac")=>"FLAC",
            (".WAV","pcm_s16le" or "pcm_s24le")=>"WAV", _=>"OTHER"};
        bool classic=false;
        if(fmt is "WAV" or "AIFF"){
            var f=headers?.Pcm.Value ?? AudioProbe.Read(source);
            if(f.Channels!=m.Channels||f.BitsPerSample!=m.Bits||f.SampleRate!=m.Rate)
                throw new InvalidDataException("文件头与实际探测不一致，请检查源文件。");
            classic=f.ClassicPcmWav;
        }
        if(m.Rate>96000 && fmt=="WAV" && m.ArtIndex>=0)
            return new("manual",null,null,"本工具不自动改写含嵌图的高采样率 WAV，请手动选择格式。");
        var plan=DevicePlanner.Resolve(id,fmt,new AudioFacts(m.Rate,m.Bits,m.Channels,classic));
        if(plan.Action=="keep" && fmt=="MP3" && m.Rate<=32000 && id is ("Cdj2000" or "Cdj2000Nxs2"))
            VerifyMp3Frames(source,m,id,ct);
        if(plan.Action=="keep" && fmt=="ALAC"){
            var config=headers?.Alac.Value ?? OutputProbe.ReadAlac(source);
            if(config.Channels!=m.Channels || config.SampleRate!=m.Rate || config.BitsPerSample!=m.Bits)
                throw new InvalidDataException("ALAC 配置与音轨不一致，请手动核对。");
        }
        if(preferAiff && m.SingleAudio && m.Codec=="aac" && m.Channels is 1 or 2 && m.Rate is 44100 or 48000
            && (ext==".M4A"&&m.AudioTag=="mp4a"||ext==".AAC") && m.Profile=="LC"){
            // RX2 manual p.5 limits the M4A example to iTunes. Do not infer compatibility from the extension.
            if(id=="XdjRx2"&&ext==".M4A"&&m.Encoder.StartsWith("iTunes ",StringComparison.OrdinalIgnoreCase)&&m.BitRate is >=16000 and <=320000){
                var verified=OutputProbe.TryRead(source);
                if(verified?.Container=="M4A"&&verified.SampleRate==m.Rate&&verified.BitsPerSample==16&&verified.Channels==m.Channels)
                    return new("keep",null,null,"保留 AAC 编码 · 原文件副本");
            }
            var pcm=DevicePlanner.Resolve(id,"AIFF",new AudioFacts(m.Rate,16,m.Channels,false));
            if(pcm.Action=="keep")
                return new("convert",OutputPreset.Aiff16,m.Rate,$"AIFF · {m.Rate} Hz · 16 位 · 从 AAC 解码，不提升原音质");
        }
        if(preferAiff){
            bool compatible=m.Bits is 16 or 24&&m.Channels is 1 or 2&&m.Rate is 44100 or 48000 or 88200 or 96000;
            if(compatible&&fmt is "WAV" or "FLAC" or "ALAC"){
                var aiff=DevicePlanner.Resolve(id,"AIFF",new AudioFacts(m.Rate,m.Bits,m.Channels,false));
                if(aiff.Action=="keep")
                    return new("convert",m.Bits==16?OutputPreset.Aiff16:OutputPreset.Aiff24,m.Rate,$"AIFF · {m.Rate} Hz · {m.Bits} 位 · {m.Channels} 声道");
            }
            if(plan.Action=="convert"&&plan.Rate!=m.Rate)
                return new("manual",null,null,$"设备需要 {plan.Rate} Hz，请在手动格式确认降采样。");
        }
        return plan.Action=="keep"?plan with{Note=$"保留 {fmt} 编码 · {m.Rate} Hz · 导出新副本"}:plan;
    }
    // Conservative only for the newly enabled rates. Do not decide VBR eligibility from an average.
    static void VerifyMp3Frames(string path,Media media,string id,CancellationToken ct)
    {
        using var f=File.OpenRead(path);
        const string error="MP3 帧结构、码率或声道不符合当前设备档，请手动检查。";
        Span<byte> prefix=stackalloc byte[10];
        if(f.Length<10)throw new InvalidDataException(error);
        f.ReadExactly(prefix);
        long pos=0;
        if(prefix[..3].SequenceEqual("ID3"u8)){
            if(prefix[6..].ContainsAnyInRange((byte)128,byte.MaxValue))throw new InvalidDataException(error);
            pos=10L+(prefix[6]<<21)+(prefix[7]<<14)+(prefix[8]<<7)+prefix[9]+
                (prefix[3]==4 && (prefix[5]&16)!=0?10:0);
        }
        ReadOnlySpan<int> b1=[0,32,40,48,56,64,80,96,112,128,160,192,224,256,320];
        ReadOnlySpan<int> b2=[0,8,16,24,32,40,48,56,64,80,96,112,128,144,160];
        ReadOnlySpan<int> baseHz=[44100,48000,32000];
        int count=0;
        Span<byte> h=stackalloc byte[4];
        while(pos+4<=f.Length){
            ct.ThrowIfCancellationRequested();
            f.Position=pos; f.ReadExactly(h);
            if(f.Length-pos==128 && h[..3].SequenceEqual("TAG"u8)){pos+=128;break;}
            int version=(h[1]>>3)&3,index=h[2]>>4,rateIndex=(h[2]>>2)&3;
            if(h[0]!=255||(h[1]&0xe6)!=0xe2||version is not (2 or 3)||index is 0 or 15 || rateIndex==3)
                throw new InvalidDataException(error);
            int hz=baseHz[rateIndex]/(version==2?2:1);
            int kbps=version==2?b2[index]:b1[index];
            if(hz!=media.Rate || ((h[3]>>6)==3?1:2)!=media.Channels ||
               version==2 && id=="Cdj2000" && kbps<16)
                throw new InvalidDataException(error);
            pos+=(version==2?72000:144000)*kbps/hz+((h[2]>>1)&1);
            count++;
        }
        if(pos!=f.Length || count<2)throw new InvalidDataException(error);
    }

    public static async Task<string> PreviewAsync(string source,string deviceId,CancellationToken token,bool preferAiff=false)
    {
        try{
            if(!Supports(source))return "仅支持普通音频";
            var path=Local(source);
            using var hold=File.OpenRead(path);
            var info=await Media.Read(path,token).ConfigureAwait(false);
            var warn=LegacyPreview(path);return (warn.Length>0?warn+" ":"")+Decide(path,info,deviceId,token,preferAiff).Note;
        }catch(OperationCanceledException){return "预览已停止";}
        catch(InvalidDataException ex){return ex.Message;}
        catch{return "暂时无法预览，请核对文件。";}
    }
    public static string WriteReport(string outputDirectory,IReadOnlyList<ConversionResult> results)
    {
        var folder=Local(outputDirectory);
        Directory.CreateDirectory(folder);
        string id=$"坏DJ-转换记录-{DateTime.Now:yyyyMMdd-HHmmss}-{Guid.NewGuid():N}";
        string path=Path.Combine(folder,id+".json");
        string tmp=Path.Combine(folder,id+".tmp");
        var data=new{schema="huaidj.converter.report.4",utc=DateTime.UtcNow,
            attempted=results.Count,success=results.Count(x=>x.Status=="成功"&&x.OutputPath!=null),
            failed=results.Count(x=>x.Status=="失败"),cancelled=results.Count(x=>x.Status=="取消"),items=results};
        using(var stream=new FileStream(tmp,FileMode.CreateNew,FileAccess.Write,FileShare.None)){
            JsonSerializer.Serialize(stream,data,new JsonSerializerOptions{WriteIndented=true,Encoder=System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping});
            stream.Flush(true);
        }
        File.Move(tmp,path,false);return path;
    }
}

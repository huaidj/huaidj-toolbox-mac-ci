using System;
using System.IO;
using System.Linq;
using System.Text.Json;
namespace MixtapeNcmConverter;

internal sealed record DevicePlan(string Action, OutputPreset? Preset, int? Rate, string Note);
internal static class DevicePlanner
{
    private static readonly JsonElement Table=Load();
    private static JsonElement Load()
    {
        using var stream=typeof(DevicePlanner).Assembly.GetManifestResourceStream("HuaiDJ.Devices")
            ?? throw new InvalidDataException("未包含设备表。");
        using var doc=JsonDocument.Parse(stream);
        if(doc.RootElement.GetProperty("schema").GetString()!="huaidj.device-planner.v1")
            throw new InvalidDataException("设备表版本不匹配。");
        return doc.RootElement.Clone();
    }
    internal static string DefaultId=>Table.GetProperty("defaultId").GetString()!;
    internal static (string Id,string Label)[] Options=>Table.GetProperty("devices").EnumerateArray()
        .Select(e=>(e.GetProperty("id").GetString()!,e.GetProperty("label").GetString()!)).ToArray();
    private static DevicePlan Hold(string why)=>new("manual",null,null,why+"，请手动选择格式。");
    private static DevicePlan Keep()=>new("keep",null,null,"原格式符合当前规则，无需转码。原文件未移动。");
    internal static DevicePlan Resolve(string deviceId,string format,AudioFacts facts)
    {
        var row=Table.GetProperty("devices").EnumerateArray().FirstOrDefault(e=>e.GetProperty("id").GetString()==deviceId);
        if(row.ValueKind!=JsonValueKind.Object)return Hold("未识别设备");
        if(facts.Channels is not (1 or 2))return Hold("请先核对声道数");
        int rate=facts.SampleRate;
        var kind=(format??"").Trim().TrimStart('.').ToUpperInvariant();
        if(kind=="MP3"){
            bool allowed=row.TryGetProperty("mp3RatesHz",out var spec)
                ?spec.EnumerateArray().Any(x=>x.GetInt32()==rate):rate is 44100 or 48000;
            return allowed?Keep():Hold("当前设备档未核实此 MP3 采样率");
        }
        if(kind=="ALAC"){
            bool valid=facts.BitsPerSample is 16 or 24 && row.TryGetProperty("alacRatesHz",out var ratesAlac)
                && ratesAlac.EnumerateArray().Any(x=>x.GetInt32()==rate);
            return valid?Keep():Hold("该设备档未核实此 ALAC 规格");
        }
        if(kind=="AIF")kind="AIFF";
        if(kind is not ("FLAC" or "WAV" or "AIFF"))return Hold("该源编码未核实");
        if(facts.BitsPerSample is not (16 or 24))return Hold("未确认 16 或 24 位规格");
        bool aiff=kind=="AIFF";
        bool engine=deviceId is "DenonEngineDj" or "NumarkEngineDj";
        if(engine && rate>96000){
            if(rate is (176400 or 192000) && (aiff || kind=="WAV" && facts.ClassicPcmWav))return Keep();
            return Hold("本工具只允许在此采样率原样导出 16/24 位经典 PCM WAV 或 AIFF");
        }
        bool computer=!aiff && row.GetProperty("wav").GetString()=="keep";
        var rates=row.GetProperty(aiff?"aiffRatesHz":"legacyRatesHz").EnumerateArray().Select(x=>x.GetInt32()).ToArray();
        if(aiff&&rates.Length==0)return Hold("此设备的 AIFF 支持尚未核实");
        var target=computer?rate:rates.Where(n=>n<=rate).OrderByDescending(n=>rate%n==0).ThenByDescending(n=>n).FirstOrDefault();
        if(target<=0)return Hold("无法在不升采样的条件下处理");
        if(!Table.GetProperty("rules").GetProperty("finalPcmRatesHz").EnumerateArray().Any(x=>x.GetInt32()==target))
            return Hold($"当前输出校验不接受 {target} Hz");
        if(aiff)return target==rate?Keep():new("convert",facts.BitsPerSample==24?OutputPreset.Aiff24:OutputPreset.Aiff16,target,
            $"保留 {facts.BitsPerSample} 位 AIFF，降采样至 {target} Hz。");
        if(computer || target==rate && (kind=="WAV"?facts.ClassicPcmWav:row.GetProperty("flac").GetString()=="keep_if_rate_matches"))return Keep();
        return new("convert",facts.BitsPerSample==24?OutputPreset.Wav24:OutputPreset.Wav16,target,
            $"转为经典 PCM WAV，{facts.BitsPerSample} 位，{target} Hz。");
    }
}

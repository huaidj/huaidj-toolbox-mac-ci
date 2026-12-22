using System.Buffers.Binary;
using System.Text.Json;
using System.Security.Cryptography;
namespace MixtapeNcmConverter;

internal static partial class ConvertEngine
{
    const string BoundVersion="huaidj.audio.tags.v2";
    static readonly byte[] Mp4Key=Convert.FromHexString("4880CA7DA65B45358BA256AE7D7FA492");
    static byte[] Payload(Dictionary<string,string> tags,List<Extra> extraFrames)=>
        SHA256.HashData(JsonSerializer.SerializeToUtf8Bytes(new{schema=BoundVersion,tags,extraFrames}));
    static byte[]? Mark(string path,byte[]? set=null)
    {
        using var file=File.Open(path,FileMode.Open,set==null?FileAccess.Read:FileAccess.ReadWrite,FileShare.Read);
        if(path.EndsWith(".m4a",StringComparison.OrdinalIgnoreCase)){
            if(set!=null){
                file.Position=file.Length;file.Write([0,0,0,56]);file.Write("uuid"u8);file.Write(Mp4Key);file.Write(set);return set;
            }
            if(file.Length<56)return null;
            file.Position=file.Length-56;
            return Word(Bytes(file,4),true)==56&&Bytes(file,4).AsSpan().SequenceEqual("uuid"u8)&&Bytes(file,16).SequenceEqual(Mp4Key)?Bytes(file,32):null;
        }
        if(!path.EndsWith(".flac",StringComparison.OrdinalIgnoreCase)||file.Length<4||!Bytes(file,4).AsSpan().SequenceEqual("fLaC"u8))return null;
        for(int i=0;i<1024 && file.Position+4<=file.Length;i++){
            long start=file.Position;
            int flag=file.ReadByte(),len=file.ReadByte()<<16|file.ReadByte()<<8|file.ReadByte();
            if(file.Position+len>file.Length)throw new InvalidDataException("FLAC 元数据长度无效。");
            if((flag&127)==2&&len==36&&Bytes(file,4).AsSpan().SequenceEqual("HDJ4"u8))return Bytes(file,32);
            if((flag&127)==1&&len>=40&&set!=null){
                file.Write("HDJ4"u8);file.Write(set);
                int rest=len-40;
                file.Write([(byte)flag,(byte)(rest>>16),(byte)(rest>>8),(byte)rest]);
                file.Position=start;file.Write([2,0,0,36]);return set;
            }
            if((flag&128)!=0)break;
            file.Position=start+4+len;
        }
        return null;
    }
    static byte[]? RecoverBound(string source,Media media,List<Extra> extra,List<string> notes)
    {
        if(Path.GetExtension(source).ToLowerInvariant() is not (".flac" or ".m4a"))return null;
        byte[]? marker=Mark(source);
        string side=source+".tags.json";
        if(marker==null){
            if(File.Exists(side))throw new InvalidDataException("存在未绑定的旧标签文件。请使用带原始资料的源文件，未自动读取旁文件。");
            return null;
        }
        side=Local(side);
        if(!File.Exists(side))throw new InvalidDataException("缺少对应的 .tags.json，请将原文件一起移回。");
        using var f=File.OpenRead(side);
        if(f.Length>16777216)throw new InvalidDataException("标签文件过大，未读取。");
        byte[] data=Bytes(f,(int)f.Length);
        try{
            using var doc=JsonDocument.Parse(data);
            var root=doc.RootElement;
            if(root.GetProperty("schema").GetString()!=BoundVersion||root.GetProperty("audioSha256").GetString()!=Convert.ToHexString(FileHash(source)))
                throw new InvalidDataException("标签文件版本或音频归属不符。");
            var tags=root.GetProperty("tags").Deserialize<Dictionary<string,string>>();
            var frames=root.GetProperty("extraFrames").Deserialize<List<Extra>>();
            if(tags==null||frames==null||frames.Count>4096||frames.Any(x=>x==null||x.Body==null||x.Body.Length==0||!ExtraKeys.Contains(x.Id))||
                tags.Any(x=>string.IsNullOrWhiteSpace(x.Key)||x.Value==null)||!Payload(tags,frames).SequenceEqual(marker))
                throw new InvalidDataException("标签或评分记录已改变，未导出。");
            foreach(var pair in tags)media.Tags.TryAdd(pair.Key,pair.Value);
            extra.AddRange(frames);
            notes.Add("已核对标签和评分记录");
            return data;
        }catch(Exception ex) when(ex is JsonException or KeyNotFoundException or InvalidOperationException){
            throw new InvalidDataException("标签记录不完整，未导出。");
        }
    }
    static void WriteBound(string path,string side,Dictionary<string,string> missing,List<Extra> frames)
    {
        byte[] pin=Payload(missing,frames);
        if(Mark(path,pin)==null||Mark(path)?.SequenceEqual(pin)!=true)throw new InvalidDataException("无法绑定扩展标签，未导出。");
        var raw=JsonSerializer.SerializeToUtf8Bytes(new{schema=BoundVersion,audioSha256=Convert.ToHexString(FileHash(path)),tags=missing,extraFrames=frames},new JsonSerializerOptions{WriteIndented=true});
        if(raw.Length>16777216||frames.Count>4096)throw new InvalidDataException("扩展标签超出安全范围，未导出。");
        File.WriteAllBytes(side,raw);
    }
}

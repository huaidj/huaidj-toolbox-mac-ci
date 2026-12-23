using System.Text;
using System.Buffers.Binary;
using System.Text.Json;
namespace MixtapeNcmConverter;
internal static partial class ConvertEngine
{
    internal record Extra(string Id,byte[] Body);
    record Block(long Start,long End,byte[] Raw);
    static readonly string[] ExtraKeys=["COMM","TENC","TXXX","POPM","PCNT","TKEY","TBPM"];
    static uint Word(byte[] b,bool big)=>big?BinaryPrimitives.ReadUInt32BigEndian(b):BinaryPrimitives.ReadUInt32LittleEndian(b);
    static int Sync(byte[] b,int pos){
        int n=0;for(int k=0;k<4;k++){if(b[pos+k]>127)throw new InvalidDataException("ID3 长度无效。");n=(n<<7)|b[pos+k];}return n;
    }
    static byte[] Bytes(Stream s,int n){byte[] b=new byte[n];s.ReadExactly(b);return b;}
    static Block? Find(string path,string key)
    {
        using var f=File.OpenRead(path);
        if(f.Length<12)return null;
        byte[] head=Bytes(f,12);
        if(head.AsSpan(0,3).SequenceEqual("ID3"u8)&&key=="ID3 "){
            int len=10+Sync(head,6);
            if(len>33554432||len>f.Length)throw new InvalidDataException("ID3 长度超出限制。");
            f.Position=0;return new(0,len,Bytes(f,len));
        }
        bool big=head.AsSpan(0,4).SequenceEqual("FORM"u8);
        if(!big&&!head.AsSpan(0,4).SequenceEqual("RIFF"u8))return null;
        while(f.Position+8<=f.Length){
            long start=f.Position;
            var name=Encoding.ASCII.GetString(Bytes(f,4));
            var len=Word(Bytes(f,4),big);long end=f.Position+len;
            if(end>f.Length)throw new InvalidDataException("音频块长度无效。");
            if(name.Equals(key,StringComparison.OrdinalIgnoreCase)){
                if(len>33554432)throw new InvalidDataException("标签太大，已保留原件。");
                return new(start,end+len%2,Bytes(f,(int)len));
            }
            f.Position=end+len%2;
        }
        return null;
    }
    static List<Extra> Frames(Block? block)
    {
        List<Extra> result=[];
        if(block==null)return result;
        byte[] b=block.Raw;
        if(b.Length<10||!b.AsSpan(0,3).SequenceEqual("ID3"u8)||b[3] is not (3 or 4)||b[5]!=0)
            throw new InvalidDataException("当前 ID3 版本或扩展标记不支持安全复制，请检查原文件。");
        int end=10+Sync(b,6);
        if(end>b.Length)throw new InvalidDataException("ID3 数据不完整。");
        for(int i=10;i+10<=end&&b[i]!=0;){
            string id=Encoding.ASCII.GetString(b,i,4);
            int n=b[3]==4?Sync(b,i+4):checked((int)Word(b[(i+4)..(i+8)],true));
            if(n>end-i-10)throw new InvalidDataException("标签帧长度异常。");
            if(ExtraKeys.Contains(id)&&b[i+9]!=0)throw new InvalidDataException("存在无法安全复制的扩展标签。");
            var body=b[(i+10)..(i+10+n)];
            if(b[3]==4&&id is "TKEY" or "TBPM" or "TENC" or "COMM" or "TXXX" && n>0 && body[0] is 2 or 3){
                int prefix=id=="COMM"?4:1;
                var enc=body[0]==3?Encoding.UTF8:Encoding.BigEndianUnicode;
                var parts=enc.GetString(body,prefix,n-prefix).TrimEnd('\0').Split('\0');
                using var m=new MemoryStream();m.WriteByte(1);m.Write(body,1,prefix-1);
                foreach(string part in parts){m.Write([255,254]);m.Write(Encoding.Unicode.GetBytes(part));m.Write([0,0]);}
                body=m.ToArray();
            }
            result.Add(new(id,body));i+=10+n;
        }
        return result;
    }
    static List<Extra> Existing(string path)=>Frames(Find(path,"ID3 ")).Where(x=>ExtraKeys.Contains(x.Id)).ToList();
    static void PreserveFrames(string path,List<Extra> input,CancellationToken token)
    {
        if(input.Count==0)return;
        bool wav=path.EndsWith(".wav"),mp3=path.EndsWith(".mp3");
        var old=Find(path,"ID3 ");
        var frames=Frames(old).Where(f=>!input.Any(x=>x.Id==f.Id)).Concat(input);
        using var content=new MemoryStream();
        foreach(var frame in frames){
            content.Write(Encoding.ASCII.GetBytes(frame.Id));
            byte[] size=new byte[4];BinaryPrimitives.WriteInt32BigEndian(size,frame.Body.Length);
            content.Write(size);content.Write([0,0]);content.Write(frame.Body);
        }
        using var tag=new MemoryStream();tag.Write("ID3"u8);tag.Write([3,0,0]);
        for(int i=21;i>=0;i-=7)tag.WriteByte((byte)((content.Length>>i)&127));
        content.WriteTo(tag);
        if(mp3){
            using var inputFile=File.OpenRead(path);
            using var dst=new FileStream(path+".new",FileMode.CreateNew,FileAccess.Write);
            tag.WriteTo(dst);inputFile.Position=old?.End??0;
            inputFile.CopyToAsync(dst,token).GetAwaiter().GetResult();
        }else{
            using var f=File.Open(path,FileMode.Open,FileAccess.ReadWrite);
            if(old!=null&&old.End!=f.Length)throw new InvalidDataException("成品标签位置异常，已停止导出。");
            f.Position=old?.Start??f.Length;
            f.Write(Encoding.ASCII.GetBytes(wav?"id3 ":"ID3 "));
            void Length(long value){
                var b=new byte[4];
                if(wav)BinaryPrimitives.WriteUInt32LittleEndian(b,checked((uint)value));
                else BinaryPrimitives.WriteUInt32BigEndian(b,checked((uint)value));
                f.Write(b);
            }
            Length(tag.Length);tag.WriteTo(f);if(tag.Length%2!=0)f.WriteByte(0);
            f.SetLength(f.Position);f.Position=4;Length(f.Length-8);
        }
        if(mp3)File.Move(path+".new",path,true);
        var actual=Frames(Find(path,"ID3 "));
        if(input.Any(f=>!actual.Any(g=>g.Id==f.Id&&g.Body.AsSpan().SequenceEqual(f.Body))))
            throw new InvalidDataException("扩展标签回读失败。");
    }
    static void Bind(string wav,string image){
        using var f=File.Open(wav,FileMode.Open,FileAccess.ReadWrite);
        using var w=new BinaryWriter(f);f.Position=f.Length;
        w.Write("hDJ4"u8);w.Write(34);w.Write((byte)1);w.Write((byte)(image.EndsWith(".png")?1:2));w.Write(FileHash(image));
        f.Position=4;w.Write(checked((uint)(f.Length-8)));
    }
    static string? RecoverCover(string path,string folder,List<string> notes)
    {
        if(!path.EndsWith(".wav",StringComparison.OrdinalIgnoreCase))return null;
        var raw=Find(path,"hDJ4")?.Raw;
        if(raw==null)return null;
        if(raw.Length!=34||raw[0]!=1||raw[1] is not(1 or 2))throw new InvalidDataException("原图绑定记录不完整。");
        var ext=raw[1]==1?".png":".jpg";
        var candidate=Local(Path.ChangeExtension(path,"cover"+ext));
        if(!File.Exists(candidate))throw new InvalidDataException("缺少此 WAV 对应的原图，请还原同名附图后重试。");
        using var f=File.OpenRead(candidate);
        if(f.Length>33554432||!System.Security.Cryptography.SHA256.HashData(f).AsSpan().SequenceEqual(raw.AsSpan(2)))
            throw new InvalidDataException("此 WAV 的附图与记录不符，请还原原图。");
        f.Position=0;
        var copy=Path.Combine(folder,"source"+ext);
        using(var o=new FileStream(copy,FileMode.CreateNew,FileAccess.Write))f.CopyTo(o);
        notes.Add("已核对本工具的原图记录");return copy;
    }

    static void BindTags(string path,Dictionary<string,string> missing)
    {
        var pin=System.Security.Cryptography.SHA256.HashData(JsonSerializer.SerializeToUtf8Bytes(missing));
        using var f=File.Open(path,FileMode.Open,FileAccess.ReadWrite);
        using var w=new BinaryWriter(f);f.Position=f.Length;
        w.Write("hDT4"u8);w.Write(32);w.Write(pin);
        f.Position=4;w.Write(checked((uint)(f.Length-8)));
    }
    static void RecoverTags(string source,Media info,List<string> notes)
    {
        if(!source.EndsWith(".wav",StringComparison.OrdinalIgnoreCase))return;
        var marker=Find(source,"hDT4");
        if(marker==null)return;
        string path=Local(source+".tags.json");
        if(!File.Exists(path)||new FileInfo(path).Length>16777216)
            throw new InvalidDataException("此 WAV 缺少匹配的标签文件，或标签文件过大。");
        try{
            using var stream=File.OpenRead(path);
            using var doc=JsonDocument.Parse(stream);
            var root=doc.RootElement;
            var extra=root.GetProperty("tags").Deserialize<Dictionary<string,string>>()!;
            if(root.GetProperty("schema").GetString()!="huaidj.audio.tags.v1" ||
               root.GetProperty("audioSha256").GetString()!=Convert.ToHexString(FileHash(source))||
               !System.Security.Cryptography.SHA256.HashData(JsonSerializer.SerializeToUtf8Bytes(extra)).AsSpan().SequenceEqual(marker.Raw))
                throw new InvalidDataException("标签文件与此 WAV 不匹配，请恢复原文件。");
            foreach(var pair in extra)info.Tags.TryAdd(pair.Key,pair.Value);
            notes.Add("已核对本工具的标签记录");
        }catch(Exception e) when(e is JsonException or KeyNotFoundException or InvalidOperationException){
            throw new InvalidDataException("随附的标签记录不完整，请恢复原文件。");
        }
    }
}

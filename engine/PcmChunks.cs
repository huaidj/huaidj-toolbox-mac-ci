using System.Buffers.Binary;
using System.Text;
namespace MixtapeNcmConverter;

// Inspect chunk boundaries without reading PCM into RAM. Repair only verified padding in a new file.
internal static class PcmChunks
{
    static uint BE(ReadOnlySpan<byte> b)=>BinaryPrimitives.ReadUInt32BigEndian(b);
    static uint LE(ReadOnlySpan<byte> b)=>BinaryPrimitives.ReadUInt32LittleEndian(b);
    static byte[] At(FileStream f,long pos,int size)
    {
        if(pos<0||pos>f.Length-size)throw new InvalidDataException("音频块不完整，请重新导出源文件。");
        byte[] b=new byte[size];f.Position=pos;f.ReadExactly(b);return b;
    }
    static void Need(bool ok,string why)
    {
        if(!ok)throw new InvalidDataException(why);
    }
    internal static async Task<string> Prepare(FileStream source,string path,string dir,CancellationToken token)
    {
        if(Path.GetExtension(path).ToLowerInvariant() is not (".wav" or ".aif" or ".aiff"))return path;
        var header=At(source,0,12);
        bool aiff=header.AsSpan(0,4).SequenceEqual("FORM"u8);
        if(!aiff&&!header.AsSpan(0,4).SequenceEqual("RIFF"u8))return path;
        uint U(byte[] block,int start)=>aiff?BE(block.AsSpan(start)):LE(block.AsSpan(start));
        long declared=U(header,4)+8L;
        Need(declared==source.Length,"文件声明的长度与实际不符，可能已截断，请重新导出。");
        long pos=12,correctAt=-1,insertAt=-1,expected=-1;
        int block=0;bool audioFound=false;
        while(pos+8<=source.Length)
        {
            token.ThrowIfCancellationRequested();
            var h=At(source,pos,8);
            string key=Encoding.ASCII.GetString(h,0,4);
            long len=U(h,4),start=pos+8,end=start+len;
            Need(end<=source.Length,"数据块超出文件长度，请检查原文件是否完整。");
            if(aiff&&key=="COMM")
            {
                Need(len>=18,"AIFF 缺少音频规格。");
                var c=At(source,start,18);
                var bits=BinaryPrimitives.ReadUInt16BigEndian(c.AsSpan(6));
                var channels=BinaryPrimitives.ReadUInt16BigEndian(c);
                if(header.AsSpan(8).SequenceEqual("AIFF"u8)&&bits is 16 or 24 or 32 && channels is 1 or 2)
                    expected=(long)BE(c.AsSpan(2))*channels*(bits/8);
            }
            if(!aiff&&key=="fmt "&&len>=16)
            {
                var fmt=At(source,start,16);
                if(BinaryPrimitives.ReadUInt16LittleEndian(fmt) is 1 or 3 or 65534)
                    block=BinaryPrimitives.ReadUInt16LittleEndian(fmt.AsSpan(12));
            }
            if(aiff&&key=="SSND"||!aiff&&key=="data")
            {
                Need(!audioFound&&len>0,"音频内容缺失或存在多个音频块，请先核对文件。");
                audioFound=true;
                if(aiff&&expected>=0)
                {
                    Need(len>=8,"AIFF 声音块不完整。");
                    var off=BE(At(source,start,4));
                    var wanted=8+off+expected;
                    if(len!=wanted)
                    {
                        Need(len==wanted+1 && wanted%2==1 && off==0 && At(source,end-1,1)[0]==0,
                            "AIFF 声音块和采样帧数不一致，请重新导出。");
                        correctAt=pos+4;
                    }
                }
                if(!aiff&&block>0)
                    Need(len%block==0,"WAV 最后一帧不完整，请重新导出。");
            }
            pos=end+(len%2);
            // Some PCM writers omit the zero byte before a trailing ID3 chunk.
            if(len%2==1 && end+18<=source.Length && (key=="data"||key=="SSND"))
            {
                var next=At(source,end,18);
                if(Encoding.ASCII.GetString(next,0,4).Equals("id3 ",StringComparison.OrdinalIgnoreCase)
                   &&next.AsSpan(8,3).SequenceEqual("ID3"u8) && end+8+U(next,4)<=source.Length)
                {insertAt=end;pos=end;}
            }
        }
        Need(audioFound,"未找到可读的 PCM 音频数据。");
        Need(pos==source.Length||pos==source.Length+1,"文件尾的块边界不正确，请检查原件。");
        if(correctAt<0&&insertAt<0)return path;
        string fixedPath=Path.Combine(dir,aiff?"input.aiff":"input.wav");
        using var dst=new FileStream(fixedPath,FileMode.CreateNew,FileAccess.ReadWrite,FileShare.None);
        source.Position=0;
        if(insertAt>=0)
        {
            byte[] data=new byte[131072];long left=insertAt;
            while(left>0)
            {
                int n=await source.ReadAsync(data.AsMemory(0,(int)Math.Min(left,data.Length)),token);
                if(n==0)throw new EndOfStreamException();
                await dst.WriteAsync(data.AsMemory(0,n),token);left-=n;
            }
            dst.WriteByte(0);
        }
        await source.CopyToAsync(dst,token);
        if(insertAt>=0)
        {
            var size=new byte[4];
            if(aiff)BinaryPrimitives.WriteUInt32BigEndian(size,checked((uint)(dst.Length-8)));
            else BinaryPrimitives.WriteUInt32LittleEndian(size,checked((uint)(dst.Length-8)));
            dst.Position=4;dst.Write(size);
        }
        if(correctAt>=0)
        {
            var size=new byte[4];
            BinaryPrimitives.WriteUInt32BigEndian(size,checked((uint)(BE(At(source,correctAt,4))-1)));
            dst.Position=correctAt;dst.Write(size);
        }
        return fixedPath;
    }

    // UTF-16 text-only ID3v2.3 for WAV. Do not place APIC or other binary data in a WAV file.
    internal static void AddWavText(string path,Dictionary<string,string> tags)
    {
        var map=new Dictionary<string,string>(StringComparer.OrdinalIgnoreCase){
            ["title"]="TIT2",["artist"]="TPE1",["album"]="TALB",["album_artist"]="TPE2",["track"]="TRCK",
            ["disc"]="TPOS",["genre"]="TCON",["date"]="TYER",["composer"]="TCOM",["copyright"]="TCOP",
            ["initialkey"]="TKEY",["bpm"]="TBPM",["grouping"]="TIT1",["publisher"]="TPUB",["isrc"]="TSRC",
            ["comment"]="COMM",["lyrics"]="USLT"};
        using var frames=new MemoryStream();
        foreach(var (k,id) in map)
        {
            if(!tags.TryGetValue(k,out var val)||string.IsNullOrWhiteSpace(val)||val.Length>65535)continue;
            using var body=new MemoryStream();body.WriteByte(1);
            if(id is "COMM" or "USLT"){body.Write("eng"u8);body.Write([255,254,0,0]);}
            body.Write([255,254]);body.Write(Encoding.Unicode.GetBytes(val));body.Write([0,0]);
            var length=new byte[4];BinaryPrimitives.WriteUInt32BigEndian(length,(uint)body.Length);
            frames.Write(Encoding.ASCII.GetBytes(id));frames.Write(length);frames.Write([0,0]);body.WriteTo(frames);
        }
        if(frames.Length==0)return;
        var n=(int)frames.Length;
        using var dst=new FileStream(path,FileMode.Open,FileAccess.ReadWrite,FileShare.None);
        using var w=new BinaryWriter(dst);
        dst.Position=dst.Length;
        w.Write("id3 "u8);w.Write(n+10);w.Write("ID3"u8);w.Write(new byte[]{3,0,0});
        for(int i=21;i>=0;i-=7)w.Write((byte)((n>>i)&127));
        frames.WriteTo(dst);
        if(n%2==1)w.Write((byte)0);
        dst.Position=4;w.Write(checked((uint)(dst.Length-8)));
    }
}

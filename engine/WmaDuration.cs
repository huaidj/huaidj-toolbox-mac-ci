using System.Globalization;
namespace MixtapeNcmConverter;

// For finite ASF files, header edits can leave File Properties.FileSize stale.
// Walk the actual objects and validate the packet region, not the tag-dependent file-size field.
internal static class WmaDuration
{
    static readonly Guid Header=new("75B22630-668E-11CF-A6D9-00AA0062CE6C");
    static readonly Guid Properties=new("8CABDCA1-A947-11CF-8EE4-00C00C205365");
    static readonly Guid Data=new("75B22636-668E-11CF-A6D9-00AA0062CE6C");
    static void Require(bool ok)
    {
        if(!ok)throw new InvalidDataException("WMA 数据包或文件结构不完整，可能已截断。请检查原文件。");
    }
    static (Guid Type,long End) ObjectAt(BinaryReader reader,long start,long limit)
    {
        Require(start>=0 && limit-start>=24);
        reader.BaseStream.Position=start;
        var id=new Guid(reader.ReadBytes(16));
        long size=reader.ReadInt64();
        Require(size>=24 && size<=limit-start);
        return (id,start+size);
    }
    internal static void Validate(string path,CancellationToken ct)
    {
        using var f=File.OpenRead(path);
        using var r=new BinaryReader(f);
        var head=ObjectAt(r,0,f.Length);
        Require(head.Type==Header && head.End>=30);
        uint objects=r.ReadUInt32();
        Require(objects>0 && objects<65536);
        long pos=30,packets=0;Guid fileId=default;uint packetSize=0;
        for(int i=0;i<objects;i++)
        {
            ct.ThrowIfCancellationRequested();
            var item=ObjectAt(r,pos,head.End);
            if(item.Type==Properties){
                Require(item.End-pos>=104 && packets==0);
                fileId=new Guid(r.ReadBytes(16));
                f.Position=pos+56;packets=r.ReadInt64();
                f.Position=pos+88;uint flags=r.ReadUInt32();
                uint min=r.ReadUInt32();packetSize=r.ReadUInt32();
                if((flags&1)!=0||min!=packetSize)
                    throw new InvalidDataException("此 WMA 使用广播或可变包结构，暂不能可靠核验。");
                Require(packets>0 && packetSize>0);
            }
            pos=item.End;
        }
        Require(pos==head.End && packets>0);
        bool seen=false;
        while(pos<f.Length){
            ct.ThrowIfCancellationRequested();
            var obj=ObjectAt(r,pos,f.Length);
            if(obj.Type==Data){
                Require(!seen && obj.End-pos>=50);
                Require(new Guid(r.ReadBytes(16))==fileId && r.ReadInt64()==packets);
                long payload=obj.End-pos-50;
                Require(payload%packetSize==0 && payload/packetSize==packets);
                seen=true;
            }
            pos=obj.End;
        }
        Require(seen);
    }

    // Sum nb_samples from the first decoded audio stream. Never count the attached picture.
    internal static async Task<long> Frames(string path,CancellationToken ct)
    {
        const string error="无法完整解码 WMA 转换链中的音频，未导出。";
        var lines=await Media.Run(true,[..Media.SafeInput,"-threads","1","-err_detect","explode",
            "-select_streams","a:0","-show_entries","frame=nb_samples","-of","default=noprint_wrappers=1:nokey=1",path],error,ct,true);
        long total=0;
        using var reader=new StringReader(lines);
        while(reader.ReadLine() is { } line){
            ct.ThrowIfCancellationRequested();
            if(string.IsNullOrWhiteSpace(line))continue;
            if(!int.TryParse(line,NumberStyles.None,CultureInfo.InvariantCulture,out int count)||count<=0)
                throw new InvalidDataException(error);
            total=checked(total+count);
        }
        if(total==0)throw new InvalidDataException(error);
        return total;
    }
    internal static async Task CheckOutput(long samples,int sourceRate,string path,Media output,CancellationToken ct)
    {
        double expected=(double)samples*output.Rate/sourceRate;
        long decoded=await Frames(path,ct);
        // AAC decoding may include up to one final 1024-sample access unit of padding.
        double padding=output.Codec=="aac"?1024:0;
        if(decoded<expected-1.1 || decoded>expected+padding+1.1)
            throw new InvalidDataException("WMA 解码后的实际采样帧数与成品不符，未导出。");
    }
}

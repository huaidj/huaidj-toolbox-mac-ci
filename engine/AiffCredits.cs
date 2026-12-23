#nullable enable
using System.Text;
using System.Text.Json;
namespace MixtapeNcmConverter;
internal static partial class ConvertEngine
{
    static class AiffCredits
    {
        static readonly string[] Direct = ["TIT2","TALB","TPE1","TPE2","TPE3","TPE4","TCOM","TEXT","TPUB","TCOP","TSRC","TYER","TDAT","TIME","TORY","TRCK","TPOS","TCON","TIT1"];
        internal static string[] SplitText(byte[] b)
        {
            if(b.Length<2)throw new InvalidDataException("文字标签不完整。");
            Encoding enc=b[0] switch{
                0=>Encoding.Latin1,3=>new UTF8Encoding(false,true),
                1 when b.Length>=3&&b[1]==254&&b[2]==255=>new UnicodeEncoding(true,false,true),
                1=>new UnicodeEncoding(false,false,true),2=>new UnicodeEncoding(true,false,true),
                _=>throw new InvalidDataException("标签文字编码不支持。")};
            return enc.GetString(b,1,b.Length-1).TrimEnd('\0').Split('\0').Select(x=>x.TrimStart('\uFEFF')).ToArray();
        }
        static Extra Text(string id,params string[] parts)
        {
            using var ms=new MemoryStream();
            ms.WriteByte(1);
            foreach(var s in parts){ms.Write([255,254]);ms.Write(Encoding.Unicode.GetBytes(s));ms.Write([0,0]);}
            return new(id,ms.ToArray());
        }
        internal static void Add(string source,Media info,List<Extra> extras)
        {
            var roles=new List<string>();
            var input=Frames(Find(source,"ID3 "));
            // ffprobe can collapse TDRL into date. Only an actual TDRC may supply
            // that encoder key when typed dates exist. Native v2.3 frames go via Direct.
            var recording=input.FirstOrDefault(f=>f.Id=="TDRC");
            if(recording!=null)info.Tags["date"]=SplitText(recording.Body)[0];
            else if(input.Any(f=>f.Id is "TDRL" or "TDOR" or "TORY" or "TYER" or "TDAT" or "TIME"))
                info.Tags.Remove("date");
            foreach(var f in input){
                if(f.Id is "IPLS" or "TIPL" or "TMCL"){
                    var pairs=SplitText(f.Body);
                    if(pairs.Length%2!=0)throw new InvalidDataException("角色与姓名不成对，已保留原件。");
                    roles.AddRange(pairs);
                }else if(Direct.Contains(f.Id)){
                    extras.Add(Text(f.Id,string.Join("/",SplitText(f.Body))));
                }
            }
            foreach(var (key,role) in new[]{("producer","producer"),("engineer","engineer"),("mixer","mix"),("arranger","arranger")}){
                if(info.Tags.TryGetValue(key,out var name)&&!roles.Chunk(2).Any(x=>x[0].Equals(role,StringComparison.OrdinalIgnoreCase)&&x[1]==name))
                    roles.AddRange([role,name]);
            }
            if(roles.Count!=0)extras.Add(Text("IPLS",roles.ToArray()));
            void Map(string key,string id){
                if(!extras.Any(x=>x.Id==id)&&info.Tags.TryGetValue(key,out var s))extras.Add(Text(id,s));
            }
            Map("album","TALB");Map("artist","TPE1");Map("album_artist","TPE2");
            Map("composer","TCOM");Map("publisher","TPUB");Map("label","TPUB");Map("isrc","TSRC");Map("copyright","TCOP");
            foreach(var key in new[]{"release_date","releasedate","catalog_number","catalognumber","barcode","originaldate"}){
                if(info.Tags.TryGetValue(key,out var s)&&!extras.Any(x=>x.Id=="TXXX"&&SplitText(x.Body)[0].Equals(key,StringComparison.OrdinalIgnoreCase)))extras.Add(Text("TXXX",key,s));
            }
            foreach(var f in input.Where(x=>x.Id is "TDRC" or "TDRL" or "TDOR")){
                string key=f.Id switch{"TDRL"=>"release_date","TDOR"=>"originaldate",_=>"recording_date"};
                if(!extras.Any(x=>x.Id=="TXXX"&&SplitText(x.Body)[0].Equals(key,StringComparison.OrdinalIgnoreCase)))
                    extras.Add(Text("TXXX",key,SplitText(f.Body)[0]));
            }
        }
        internal static void Trace(string original,string prepared,string output,string? art,string path,Dictionary<string,string> missing,List<string> notes)
        {
            var sourceFrames=Frames(Find(prepared,"ID3 "));
            var written=Frames(Find(output,"ID3 "));
            var residual=sourceFrames.Where(x=>(x.Id.StartsWith("T")||x.Id.StartsWith("W")||x.Id=="IPLS")&&
                !written.Any(y=>y.Id==x.Id&&x.Body.AsSpan().SequenceEqual(y.Body))).ToArray();
            if(residual.Length==0&&missing.Count==0&&art==null)return;
            var record=new{schema="huaidj.aiff.provenance.v1",sourceSha256=Convert.ToHexString(FileHash(original)),
                audioSha256=Convert.ToHexString(FileHash(output)),coverSha256=art==null?null:Convert.ToHexString(FileHash(art)),
                tags=missing,sourceFrames=residual};
            File.WriteAllBytes(path,JsonSerializer.SerializeToUtf8Bytes(record,new JsonSerializerOptions{WriteIndented=true}));
            notes.Add(art==null?"原标签记录另存 .tags.json":"另存原图和标签记录");
        }
    }
}

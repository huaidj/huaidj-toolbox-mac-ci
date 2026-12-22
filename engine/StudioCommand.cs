using ConverterZero.Bridge;
using System.Text;
using System.Text.Json;
using System.Security.Cryptography;
namespace MixtapeNcmConverter;
static class StudioCommand {
    internal static async Task<int> Run(string[] args) {
        if(args.Length<2)return 2;
        var path=args[1];
        int Reply(object reply,int rc=0){Console.WriteLine(JsonSerializer.Serialize(reply));return rc;}
        try{
            if(args[0]=="--attachments"&&args.Length==2)
                return Reply(new{warning=ConvertEngine.LegacyPreview(path),willImportUnbound=false});
            if(args[0] is "--track" or "--art" && args.Length==2){
                var audio=new AudioBridge();
                bool art=args[0]=="--art";
                using var cancel=new CancellationTokenSource();
                _=Task.Run(async ()=>{try{if(await Console.In.ReadLineAsync()=="stop")cancel.Cancel();}catch(IOException){}});
                var t=await audio.InspectAsync(path,cancel.Token,true);
                if(art){
                    float[] peaks;
                    try{peaks=await audio.WaveformAsync(t,cancel.Token);}catch(InvalidDataException){peaks=[];}
                    return Reply(new{t.Cover,peaks});
                }
                return Reply(new{t.Title,t.Artist,t.Album,t.Label,t.Producer,t.ReleaseDate,t.Format,t.SampleRate,t.Bits,t.Channels,t.Warning,
                    thumbnail=t.Cover is {Length:<=2097152}?t.Cover:null,seconds=t.Duration.TotalSeconds,plans=t.Plans.ToDictionary(k=>k.Key,v=>new{action=v.Value.Action,note=v.Value.Note})});
            }
            if(args[0] is "--migration-preview" or "--migration-commit" && args.Length==3){
                bool commit=args[0]=="--migration-commit";
                string? ticket=commit?await Console.In.ReadLineAsync():null;
                var service=ConvertEngine.LegacyService(path,args[2]);
                var reply=await service(new{action="preview",key=path});
                if(reply.TryGetProperty("error",out _))return Reply(reply,2);
                var preview=reply.GetProperty("preview");
                var expected=Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(preview.GetRawText())));
                if(!commit)return Reply(new{preview,image=reply.GetProperty("image"),target=reply.GetProperty("target"),pictureName=reply.GetProperty("pictureName"),ticket=expected});
                if(ticket!="confirm "+expected)return Reply(new{error="预览已过期或资料已改变。请重新核对。"},2);
                var result=await service(new{action="commit",key=path,preview,consent=true});
                return Reply(result,result.TryGetProperty("error",out _)?2:0);
            }
        }catch(OperationCanceledException){return 3;}
         catch(InvalidDataException ex){return Reply(new{error=ex.Message},2);}
         catch(Exception){return Reply(new{error="无法处理，请核对本地文件和目录权限。"},2);}
        return 2;
    }
}

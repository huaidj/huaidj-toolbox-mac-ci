using System.Text;
using System.Text.Json;
namespace MixtapeNcmConverter;

internal static class Program
{
    [STAThread]
    static int Main(string[] args)
    {
        Console.OutputEncoding=new UTF8Encoding(false);
        if(args.Length>=1 && args[0] is "--track" or "--art")
            return StudioCommand.Run(args).GetAwaiter().GetResult();
        bool queued=args.Length>2 && args[0]=="--queued";
        string? supplied=queued && args[1].Length>0?args[1]:null;
        if(queued)args=args.Skip(2).ToArray();
        if(args.Length==3&&args[0]=="--preview"){
            Console.WriteLine(awaitPreview(args[1],args[2]));return 0;
        }
        static string awaitPreview(string path,string device)=>ConvertEngine.PreviewAsync(path,device,CancellationToken.None,true).GetAwaiter().GetResult();
        if(args.Length>0 && args[0].StartsWith("--",StringComparison.Ordinal))
        {
            Console.OutputEncoding=new UTF8Encoding(false);
            int Invalid(string text){Console.WriteLine(JsonSerializer.Serialize(new{Status="失败",Message=text}));return 2;}
            OutputPreset mode=OutputPreset.Aiff24;int? rate=null;string? id=null;
            if(args[0]=="--device" && args.Length==4){
                id=DevicePlanner.Options.FirstOrDefault(d=>string.Equals(d.Id,args[3],StringComparison.OrdinalIgnoreCase)).Id;
                if(id==null)return Invalid("设备标识无效。");
            }else if(args[0]=="--convert" && args.Length==5){
                string[] names=["Aiff24","Aiff16","Wav16","Wav24","Mp3","M4a","Flac"];
                if(!names.Contains(args[3],StringComparer.OrdinalIgnoreCase))return Invalid("请选择七种手动格式之一。");
                mode=Enum.Parse<OutputPreset>(args[3],true);
                if(args[4]!="keep"){
                    if(!int.TryParse(args[4],out int n))return Invalid("采样率无效。");
                    rate=n;
                }
            }else return Invalid("参数应为 --device 输入 输出目录 设备ID 或 --convert 输入 输出目录 格式 采样率。");
            using var cancel=new CancellationTokenSource();
            Console.CancelKeyPress+=(_,e)=>{e.Cancel=true;cancel.Cancel();};
            if(queued)_=Task.Run(async()=>{try{await Console.In.ReadLineAsync();cancel.Cancel();}catch(ObjectDisposedException){}});
            string input=args[1];bool decoded=false;
            try{
                if(NcmAudio.IsNcm(input)){input=NcmAudio.Decode(input,cancel.Token);decoded=true;}
                var r=ConvertEngine.ConvertItemAsync(input,args[2],mode,rate,id,supplied,cancel.Token,preferAiff:queued).GetAwaiter().GetResult();
                Console.WriteLine(queued?JsonSerializer.Serialize(new{r.Status,r.OutputPath,r.CoverPath,r.Message,r.SampleRate,r.Channels,r.BitsPerSample,r.ExportBytes}):JsonSerializer.Serialize(r));return r.Status switch{"成功"=>0,"取消"=>3,_=>2};
            }finally{if(decoded)NcmAudio.Cleanup(input);}
        }
        return 2;
    }
}

#nullable enable
global using System;
global using System.Collections.Generic;
global using System.IO;
global using System.Linq;
global using System.Threading;
global using System.Threading.Tasks;
using System.Buffers.Binary;
using System.Diagnostics;
using System.Security.Cryptography;
using MixtapeNcmConverter;

namespace ConverterZero.Bridge
{
    public sealed record Device(string Id,string Name)
    {
        public override string ToString() => Name;
    }

    public sealed record Track(string Path, string Title, string Artist, string Album, string Label,
        string Producer, string ReleaseDate, string Format, TimeSpan Duration, int SampleRate, int Bits,
        int Channels, byte[]? Cover, string Warning)
    {
        internal Dictionary<string,DevicePlan> Plans { get; init; } = [];
        internal long Length { get; init; }
        internal DateTime WriteUtc { get; init; }
        internal bool NeedsDecode { get; init; }
    }

    public sealed record Conversion(string Path,string CoverPath,string TagsPath,string Message,
        int SampleRate,int Bits,int Channels,long Bytes);

    public sealed class AudioBridge
    {
        private static readonly SemaphoreSlim ScanSlots = new(2,2);
        private static readonly Dictionary<string,OutputPreset> Modes = new(StringComparer.OrdinalIgnoreCase) {
            ["Auto"]=OutputPreset.Original, ["AIFF 16"]=OutputPreset.Aiff16, ["AIFF 24"]=OutputPreset.Aiff24,
            ["WAV 16"]=OutputPreset.Wav16, ["WAV 24"]=OutputPreset.Wav24, ["FLAC"]=OutputPreset.Flac,
            ["MP3"]=OutputPreset.Mp3, ["M4A"]=OutputPreset.M4a
        };
        public IReadOnlyList<Device> Devices { get; } = Array.AsReadOnly<Device>([
            new("","选择机器"), ..DevicePlanner.Options.Select(x=>new Device(x.Id,x.Label))]);
        public IReadOnlyList<string> Formats { get; } = Array.AsReadOnly(Modes.Keys.ToArray());
        public IReadOnlyList<string> Extensions => ConvertEngine.AudioExtensions;

        public string Recommend(Track track, Device device) =>
            track.Plans.GetValueOrDefault(device.Id)?.Note ?? "选择机器后推荐格式";

        public bool CanAuto(Track track, Device device) =>
            track.Plans.GetValueOrDefault(device.Id)?.Action is "keep" or "convert";

        public Task<Track> InspectAsync(string path, CancellationToken ct=default,bool withCover=true) =>
            Background(async () => {
                await ScanSlots.WaitAsync(ct).ConfigureAwait(false);
                string original=path;
                try {
                    if(NcmAudio.IsNcm(original)){
                        var h=NcmAudio.ReadHeader(original,withCover);
                        var fallback=AudioMeta.FromFile(original,new Dictionary<string,string>(StringComparer.OrdinalIgnoreCase));
                        string ntitle=string.IsNullOrWhiteSpace(h.Title)?fallback.Title:h.Title;
                        string nartist=string.IsNullOrWhiteSpace(h.Artist)?fallback.Artist:h.Artist;
                        string nfmt=string.IsNullOrWhiteSpace(h.Payload)?"NCM":"NCM→"+h.Payload;
                        var fi=new FileInfo(original);
                        return new Track(original,ntitle,nartist,h.Album,"","","",nfmt,TimeSpan.Zero,0,0,0,h.Cover,"") {
                            Plans=[],Length=fi.Length,WriteUtc=fi.LastWriteTimeUtc,NeedsDecode=true
                        };
                    }
                    path=ConvertEngine.SourcePath(path);
                    using var locked=File.OpenRead(path);
                    var m=await Media.Read(path,ct).ConfigureAwait(false);
                    if(m.Channels is <1 or >2 || m.Rate<=0)
                        throw new InvalidDataException("请使用单声道或立体声的普通音频。");
                    if(m.Codec is "" or "unknown" or "none")
                        throw new InvalidDataException("未识别普通音轨。受保护文件不支持。");
                    var (producer,release)=ConvertEngine.Credits(path,m);
                    string Tag(params string[] keys) => keys.Select(k=>m.Tags.GetValueOrDefault(k)?.Trim())
                        .FirstOrDefault(v=>!string.IsNullOrEmpty(v)) ?? "";
                    var meta=AudioMeta.FromFile(path,m.Tags);
                    string title=meta.Title;
                    string format=m.Codec=="alac" ? "ALAC" : Path.GetExtension(path)[1..].ToUpperInvariant();
                    if(format=="AIF")format="AIFF";
                    var plans=new Dictionary<string,DevicePlan>();
                    var suggest=ConvertEngine.Suggestions(path,m,ct);
                    foreach(var d in Devices.Skip(1)) {
                        ct.ThrowIfCancellationRequested();
                        plans.Add(d.Id,suggest(d.Id));
                    }
                    var cover=!withCover?null:m.ArtIndex>=0
                        ? await Picture(path,m.ArtIndex,ct).ConfigureAwait(false) : ConvertEngine.VerifiedPicture(path);
                    ct.ThrowIfCancellationRequested();
                    return new Track(path,title,meta.Artist,Tag("album"),Tag("label","publisher","organization","tpub"),
                        producer,release,format,TimeSpan.FromSeconds(Math.Max(0,m.Seconds)),m.Rate,m.Bits,m.Channels,
                        cover,"") {
                            Plans=plans,Length=locked.Length,WriteUtc=File.GetLastWriteTimeUtc(path)
                        };
                } finally { ScanSlots.Release(); }
            },ct);

        public Task<Conversion> ConvertAsync(Track track,string outputDirectory,string format,Device device,
            IProgress<double>? progress=null,CancellationToken ct=default,int? sampleRate=null,string? outputName=null) =>
            Background(async () => {
                if(!Modes.TryGetValue(format,out var preset))throw new InvalidDataException("请选择输出格式。");
                bool automatic=preset==OutputPreset.Original;
                if(automatic && !DevicePlanner.Options.Any(d=>d.Id==device.Id))
                    throw new InvalidDataException("请先选择演出机器，或手动指定格式。");
                if(automatic && sampleRate!=null)throw new InvalidDataException("自动模式请保留原采样率。");
                if(sampleRate>track.SampleRate)throw new InvalidDataException("目标采样率高于原曲，请保留原采样率。");
                if(track.Bits is >0 and <24 && preset is OutputPreset.Aiff24 or OutputPreset.Wav24)
                    throw new InvalidDataException("原曲不足 24 位，请选择 16 位或自动模式。");
                if(!automatic && sampleRate==null && DeliveryCompatibility.ClampRate(preset,track.SampleRate)!=track.SampleRate)
                    throw new InvalidDataException("此格式需降低采样率，请手选 44.1 或 48 kHz。");
                using var hold=OpenCurrent(track);
                progress?.Report(0);
                var r=await ConvertEngine.ConvertItemAsync(track.Path,outputDirectory,preset,sampleRate,
                    automatic?device.Id:null,outputName,ct,preferAiff:automatic,progress:progress).ConfigureAwait(false);
                if(r.Status=="取消")throw new OperationCanceledException(ct);
                if(r.Status!="成功" || r.OutputPath==null)throw new InvalidDataException(r.Message);
                // Publish is the commit point. A later cancellation must not hide this file.
                string side=r.OutputPath+".tags.json";
                progress?.Report(1);
                return new Conversion(r.OutputPath,r.CoverPath??"",File.Exists(side)?side:"",r.Message,
                    r.SampleRate,r.BitsPerSample,r.Channels,r.ExportBytes);
            },ct);

        private static FileStream OpenCurrent(Track t) {
            var f=File.OpenRead(ConvertEngine.SourcePath(t.Path));
            try {
                if(f.Length!=t.Length || File.GetLastWriteTimeUtc(t.Path)!=t.WriteUtc)
                    throw new InvalidDataException("原曲已改变，请重新添加。");
                return f;
            } catch { f.Dispose(); throw; }
        }

        private static Task<T> Background<T>(Func<Task<T>> action,CancellationToken ct) =>
            Task.Run(async () => {
                try { return await action().ConfigureAwait(false); }
                catch(OperationCanceledException){throw;}
                catch(InvalidDataException){throw;}
                catch(FileNotFoundException){throw new InvalidDataException("文件已移动或删除，请重新添加。");}
                catch(UnauthorizedAccessException){throw new InvalidDataException("无法访问音频或输出目录，请检查权限。");}
                catch(IOException){throw new InvalidDataException("读写失败，请检查文件位置、占用及可用空间。");}
                catch(Exception){throw new InvalidDataException("音频读取失败，请检查文件和本地音频组件。");}
            },ct);

        public Task<float[]> WaveformAsync(Track track,CancellationToken ct=default) =>
            Background(async () => {
                using var hold=OpenCurrent(track);
                const int bins=640;
                // Keep channels separate. Opposite polarity must not cancel the displayed envelope.
                var peaks=new float[bins];
                double samples=track.Duration.TotalSeconds*track.SampleRate*track.Channels;
                if(samples<=0)throw new InvalidDataException("时长未知，无法预览波形。");
                long cursor=0;
                var block=new byte[65536];
                await Pipe(track.Path,["-map","0:a:0","-c:a","pcm_s16le","-f","s16le"],async stream=>{
                    int n;
                    while((n=await stream.ReadAtLeastAsync(block,block.Length,false,ct).ConfigureAwait(false))>0) {
                        if(n%2!=0)throw new InvalidDataException("波形数据不完整。");
                        for(int i=0;i<n;i+=2) {
                            int bin=(int)Math.Min(bins-1,cursor++*bins/samples);
                            float value=Math.Abs((int)BinaryPrimitives.ReadInt16LittleEndian(block.AsSpan(i,2)))/32768f;
                            peaks[bin]=Math.Max(peaks[bin],value);
                        }
                    }
                },ct).ConfigureAwait(false);
                if(cursor==0)throw new InvalidDataException("未读到音频样本。");
                return peaks;
            },ct);

        private static async Task<byte[]> Picture(string path,int index,CancellationToken ct) {
            using var data=new MemoryStream();
            await Pipe(path,["-map",$"0:{index}","-frames:v","1","-c:v","copy","-f","image2pipe"],async stream=>{
                var buf=new byte[65536];
                int n;
                while((n=await stream.ReadAsync(buf,ct).ConfigureAwait(false))>0) {
                    if(data.Length+n>33554432)throw new InvalidDataException("封面超过 32 MiB，已停止读取。");
                    data.Write(buf,0,n);
                }
            },ct).ConfigureAwait(false);
            if(data.Length==0)throw new InvalidDataException("内嵌封面无法读取。");
            return data.ToArray();
        }

        private static async Task Pipe(string path,string[] args,Func<Stream,Task> read,CancellationToken ct) {
            ct.ThrowIfCancellationRequested();
            var psi=new ProcessStartInfo(Media.PreviewTool) {
                CreateNoWindow=true,UseShellExecute=false,RedirectStandardOutput=true,RedirectStandardError=true
            };
            psi.Environment.Remove("FFREPORT");
            psi.Environment["OMP_NUM_THREADS"]="1";
            string[] options=["-nostdin","-hide_banner","-v","error","-xerror","-threads","1","-filter_threads","1",
                ..Media.SafeInput,"-i",path,..args,"pipe:1"];
            foreach(var arg in options)psi.ArgumentList.Add(arg);
            using var p=Process.Start(psi)??throw new InvalidDataException("无法启动音频预览。");
            void Stop() {
                try { if(!p.HasExited)p.Kill(); }
                catch(InvalidOperationException){} catch(System.ComponentModel.Win32Exception){}
            }
            using var cancel=ct.Register(Stop);
            var err=p.StandardError.BaseStream.CopyToAsync(Stream.Null);
            try { await read(p.StandardOutput.BaseStream).ConfigureAwait(false); }
            catch { Stop(); throw; }
            finally {
                await p.WaitForExitAsync().ConfigureAwait(false);
                await err.ConfigureAwait(false);
            }
            ct.ThrowIfCancellationRequested();
            if(p.ExitCode!=0)throw new InvalidDataException("无法生成预览，请检查音频是否完整。");
        }
    }
}

// The copied R4 backend stays private. Reuse its path checks, binding checks, and planner.
namespace MixtapeNcmConverter
{
    internal static partial class ConvertEngine
    {
        internal static IReadOnlyList<string> AudioExtensions => Array.AsReadOnly(Extensions);
        internal static string SourcePath(string path) => Supports(path)?Local(path):
            throw new InvalidDataException("仅支持普通音频，不处理受保护文件。");
        // This delegate is local to InspectAsync, while its read handle is held.
        internal static Func<string,DevicePlan> Suggestions(string path,Media media,CancellationToken ct) {
            var headers=new InspectionHeaders(path);
            return machine => {
                try { return Decide(path,media,machine,ct,true,headers); }
                catch(InvalidDataException ex){return new("manual",null,null,ex.Message);}
            };
        }

        internal static (string Producer,string ReleaseDate) Credits(string path,Media m) {
            RecoverTags(path,m,[]);
            RecoverBound(path,m,[],[]);
            var people=new List<string>();
            string release=m.Tags.GetValueOrDefault("release_date")??m.Tags.GetValueOrDefault("releasedate")??"";
            foreach(var f in Frames(Find(path,"ID3 "))) {
                if(f.Id is "IPLS" or "TIPL" or "TMCL") {
                    var parts=AiffCredits.SplitText(f.Body);
                    for(int i=0;i+1<parts.Length;i+=2)
                        if(parts[i].Trim().ToLowerInvariant() is "producer" or "制作人" or "製作人")
                            people.Add(parts[i+1]);
                } else if(f.Id=="TDRL")release=AiffCredits.SplitText(f.Body)[0];
            }
            if(m.Tags.TryGetValue("producer",out var value))people.Add(value);
            return (string.Join(" / ",people.Where(s=>!string.IsNullOrWhiteSpace(s)).Distinct()),release);
        }

        internal static byte[]? VerifiedPicture(string path) {
            if(!path.EndsWith(".wav",StringComparison.OrdinalIgnoreCase))return null;
            var marker=Find(path,"hDJ4")?.Raw;
            if(marker==null)return null;
            if(marker.Length!=34 || marker[0]!=1 || marker[1] is not (1 or 2))
                throw new InvalidDataException("封面绑定记录不完整。");
            using var f=File.OpenRead(Local(Path.ChangeExtension(path,marker[1]==1?"cover.png":"cover.jpg")));
            if(f.Length>33554432)throw new InvalidDataException("封面超过 32 MiB。");
            byte[] picture=Bytes(f,(int)f.Length);
            if(!SHA256.HashData(picture).AsSpan().SequenceEqual(marker.AsSpan(2)))
                throw new InvalidDataException("封面与原曲的绑定记录不同，请恢复原图。");
            return picture;
        }
    }
}

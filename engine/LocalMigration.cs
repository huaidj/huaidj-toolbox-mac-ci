#nullable enable
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
namespace MixtapeNcmConverter;

internal static partial class ConvertEngine
{
    // One session per selected WAV. No application-global state, no request-supplied paths.
    internal static Func<object,Task<JsonElement>> LegacyService(string source,string outputRoot,CancellationToken ct=default)
    {
        var state=new LocalMigration(Local(source),Local(outputRoot),ct);
        return state.Request;
    }

    sealed class LocalMigration(string source,string outputRoot,CancellationToken ct)
    {
        string? ticket;
        int active;
        static void Require(bool ok,string why){if(!ok)throw new InvalidDataException(why);}
        static JsonElement Error(string message)=>JsonSerializer.SerializeToElement(new{error=message});
        static string Hash(byte[] b)=>Convert.ToHexString(SHA256.HashData(b));
        static byte[] Limited(string path,int max){
            using var f=File.OpenRead(Local(path));
            Require(f.Length>0&&f.Length<=max,"附件大小超限。");
            return Bytes(f,(int)f.Length);
        }
        static ulong Count(ReadOnlySpan<byte> bytes){
            Require(bytes.Length is >=4 and <=8,"播放次数格式不支持。");
            ulong n=0;foreach(var b in bytes)n=(n<<8)|b;return n;
        }
        static object[] Ratings(List<Extra> frames){
            return frames.Where(x=>x.Id=="POPM").Select(x=>{
                int i=Array.IndexOf(x.Body,(byte)0);
                Require(i>0&&i+6<=x.Body.Length,"评分记录不完整。");
                return (object)new object[]{Encoding.Latin1.GetString(x.Body,0,i),x.Body[i+1],Count(x.Body.AsSpan(i+2))};
            }).ToArray();
        }
        static ulong[] Counts(List<Extra> frames)=>frames.Where(x=>x.Id=="PCNT").Select(x=>Count(x.Body)).ToArray();
        static void CheckFrames(string path,List<Extra> expected){
            var actual=Existing(path);
            foreach(var x in expected){
                int i=actual.FindIndex(y=>x.Id==y.Id&&x.Body.AsSpan().SequenceEqual(y.Body));
                Require(i>=0,"备注或计数回读不一致。");
                actual.RemoveAt(i);
            }
        }
        public async Task<JsonElement> Request(object request){
            if(Interlocked.Exchange(ref active,1)!=0)return Error("正在核对，请稍候。");
            try{return await Task.Run(()=>Run(JsonSerializer.SerializeToElement(request)),ct).ConfigureAwait(false);}
            catch(InvalidDataException ex){return Error(ex.Message);}
            catch(OperationCanceledException){return Error("已取消迁移。");}
            catch(Exception){return Error("无法核对附件，未发布新文件。");}
            finally{Interlocked.Exchange(ref active,0);}
        }
        async Task<JsonElement> Run(JsonElement request){
            var last=ticket;ticket=null;
            bool commit=request.GetProperty("action").GetString()=="commit";
            if(commit)Require(request.GetProperty("consent").GetBoolean()&&last!=null&&request.GetProperty("preview").GetRawText()==last,"请先重新核对并确认。");
            else Require(request.GetProperty("action").GetString()=="preview","未知操作。");
            Require(Path.GetExtension(source).Equals(".wav",StringComparison.OrdinalIgnoreCase)&&Directory.Exists(outputRoot),"请选 WAV 和已有的本地输出目录。");
            string stem=BaseName(source,null);
            string dest=Local(Path.Combine(outputRoot,stem+" - 迁移"));
            Require(!Directory.Exists(dest)&&!File.Exists(dest),"已有输出，请保留原结果。");
            using var hold=File.OpenRead(source);
            Require(Find(source,"hDJ4")==null&&Find(source,"hDT4")==null,"已有绑定，请使用普通转换。");
            var photos=new[]{"cover.jpg","cover.jpeg","cover.png"}.Select(ext=>Local(Path.ChangeExtension(source,ext))).Where(File.Exists).ToArray();
            Require(photos.Length==1,"需要且只能有一张同名旧照片。");
            var picture=photos[0];var side=Local(source+".tags.json");
            using var h1=File.OpenRead(picture);using var h2=File.OpenRead(side);
            var image=Limited(picture,4194304);var raw=Limited(side,1048576);
            var audioHash=Convert.ToHexString(FileHash(source));
            var pin=new{audio=audioHash,side=Hash(raw),image=Hash(image),filename=Path.GetFileName(picture),dest};
            if(commit)Require(request.GetProperty("preview").GetProperty("pin").GetRawText()==JsonSerializer.Serialize(pin),"预览后文件已变化。");
            using var doc=JsonDocument.Parse(raw);var j=doc.RootElement;
            Require(j.GetProperty("schema").GetString()=="huaidj.audio.tags.v1"&&audioHash.Equals(j.GetProperty("audioSha256").GetString(),StringComparison.OrdinalIgnoreCase),"旧标签不属于此 WAV。");
            var fields=j.EnumerateObject().Select(x=>x.Name).ToArray();
            Require(fields.Distinct().Count()==fields.Length&&fields.All(x=>x is "schema" or "audioSha256" or "tags" or "extraFrames"),"旧标签有重复或未知字段。");
            var info=await Media.Read(source,ct);
            Require(info.ArtIndex<0 && info.Codec is ("pcm_s16le" or "pcm_s24le"),"仅支持没有内嵌照片的 16/24 位 PCM WAV。");
            var prior=Existing(source);
            var incoming=j.TryGetProperty("extraFrames",out var node)?node.Deserialize<List<Extra>>()! :new List<Extra>();
            Require(incoming!=null&&incoming.Count<=64&&incoming.All(x=>x!=null&&x.Body!=null&&x.Id is ("POPM" or "PCNT")),"存在暂不支持的扩展帧。");
            var all=prior.Concat(incoming!).ToList();
            var owners=Ratings(all).Cast<object[]>().Select(x=>(string)x[0]).ToList();
            Require(owners.Distinct(StringComparer.OrdinalIgnoreCase).Count()==owners.Count&&Counts(all).Length<=1,"评分或播放计数冲突。");
            var notes=new Dictionary<string,string>(StringComparer.OrdinalIgnoreCase);
            foreach(var item in j.GetProperty("tags").EnumerateObject()){
                var v=item.Value.GetString()??"";
                Require(!string.IsNullOrWhiteSpace(item.Name)&&item.Name.Length<=100&&v.Length is >0 and <=4096&&!item.Name.Contains('\0')&&!v.Contains('\0')&&notes.TryAdd(item.Name,v)&&!info.Tags.ContainsKey(item.Name),"备注无效或与已有资料冲突。");
                var bytes=new byte[]{1,255,254}.Concat(Encoding.Unicode.GetBytes(item.Name)).Concat(new byte[]{0,0,255,254}).Concat(Encoding.Unicode.GetBytes(v)).Concat(new byte[]{0,0}).ToArray();
                all.Add(new Extra("TXXX",bytes));
            }
            if(!commit){
                var preview=new{pin,hashes=new Dictionary<string,string>{{"sample.cover.jpg",pin.image}},notes,
                    existing=new{text=new{TIT2=info.Tags.GetValueOrDefault("title","未填标题"),TPE1=info.Tags.GetValueOrDefault("artist","未填艺人")},ratings=Ratings(prior),count=Counts(prior)},
                    importRatings=Ratings(incoming!),importCount=Counts(incoming!)};
                var response=JsonSerializer.SerializeToElement(new{preview,image,filename=Path.GetFileName(source),pictureName=pin.filename,target=dest});
                ticket=response.GetProperty("preview").GetRawText();return response;
            }
            var tmp=Path.Combine(outputRoot,".migration-"+Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(tmp);
            try{
                var work=Path.Combine(tmp,"input.wav");
                var png=picture.EndsWith(".png",StringComparison.OrdinalIgnoreCase);
                var cover=Path.ChangeExtension(work,png?"cover.png":"cover.jpg");
                await using(var dst=new FileStream(work,FileMode.CreateNew,FileAccess.Write))await hold.CopyToAsync(dst,ct);
                await File.WriteAllBytesAsync(cover,image,ct);
                PreserveFrames(work,all,ct);Bind(work,cover);
                string ready=Path.Combine(tmp,"result");
                async Task<string> Export(string file,string folder,OutputPreset preset){
                    var r=await ConvertItemAsync(file,Path.Combine(ready,folder),preset,null,null,stem,ct);
                    if(r.Status!="成功"||r.OutputPath==null)throw new InvalidDataException(r.Message);
                    CheckFrames(r.OutputPath,all);
                    return r.OutputPath;
                }
                string wav=await Export(work,"WAV",info.Bits==24?OutputPreset.Wav24:OutputPreset.Wav16);
                await Export(wav,"AIFF",info.Bits==24?OutputPreset.Aiff24:OutputPreset.Aiff16);
                ct.ThrowIfCancellationRequested();
                Directory.Move(ready,dest);
                return JsonSerializer.SerializeToElement(new{state="已迁移",target=dest});
            }finally{try{Directory.Delete(tmp,true);}catch(IOException){}catch(UnauthorizedAccessException){}}
        }
    }
}

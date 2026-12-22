"""Acquire pinned media tools on ephemeral macOS workers. No local media or credentials."""
import subprocess as sp,os,sys,hashlib,gzip,shutil,platform
from pathlib import Path
root=Path(__file__).parent;os.chdir(root)
pins={'arm64':['8923876afa8db5585022d7860ec7e589af192f441c56793971276d450ed3bbfa','d986a8ec7b030899fe66a8a288ed809a3543338705a3ce178cfb85869c5d80be'],
'x64':['929b375c1182d956c51f7ac25e0b2b0411fb01f6f407aa15c9758efeb4242106','d4da574d6e2e197bd259b47d69cf262df9e312af24ad960444f6d806d3d4c186']}
def digest(f):
 with f.open('rb')as s:return hashlib.file_digest(s,'sha256').hexdigest()
arch={'arm64':'arm64','x86_64':'x64'}[platform.machine()]
out=root/'stage';out.mkdir(exist_ok=True);media=root/'media';media.mkdir(exist_ok=True)
assert sys.platform=='darwin'
for name,pin in zip(('ffmpeg','ffprobe'),pins[arch]):
 exe=media/name
 if not exe.exists():
  url='https://github.com/eugeneware/ffmpeg-static/releases/download/b6.1.1/'+name+'-darwin-'+arch+'.gz'
  archive=root/(name+'.gz')
  sp.run(['curl','-fsSL','--retry','2','--max-time','100',url,'-o',archive],check=True)
  assert digest(archive)==pin
  with gzip.open(archive,'rb')as src,exe.open('xb') as dst:shutil.copyfileobj(src,dst)
  exe.chmod(0o755)
  if sp.run(['codesign','--verify',exe]).returncode:sp.run(['codesign','--force','--sign','-',exe],check=True)
 print(sp.check_output([exe,'-version'],text=True).splitlines()[0])
keys=[digest(media/name).upper() for name in ('ffmpeg','ffprobe')]
(root/'engine/RuntimePins.cs').write_text('internal static class RuntimePins { public const string Ffmpeg="%s", Ffprobe="%s"; }\n'%tuple(keys))
sp.run(['dotnet','publish','engine/HuaiDJ.csproj','-c','Release','-r','osx-'+arch,'--self-contained','true','-p:PublishSingleFile=true','-p:IncludeNativeLibrariesForSelfExtract=true','-p:NuGetAudit=false','-m:2','-o',out],check=True)
shutil.copytree(media,out/'tools',dirs_exist_ok=True)
for software in ['HuaiDJ','tools/ffmpeg','tools/ffprobe']:
 print(software,digest(out/software))

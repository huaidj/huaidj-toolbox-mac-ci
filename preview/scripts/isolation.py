from pathlib import Path
import tempfile,shutil,subprocess as sp,sys,json,os
src=Path(sys.argv[1]).resolve()
sample=Path(sys.argv[2]).resolve()
pin=json.loads((src/'Resources/media-integrity.json').read_text())
records=[]
with tempfile.TemporaryDirectory(prefix='隔离 空格 ') as path:
 root=Path(path)
 c=root/'Moved.app/Contents'
 shutil.copytree(src,c)
 tools=c/'Helpers/tools'
 lib=next((n for n in pin['sha256'] if n.startswith('Frameworks/')),None)
 if lib:(root/Path(lib).name).write_text('not a library')
 def run(case,exe):
  env=os.environ.copy()
  env.update({k:str(root) for k in ['LD_LIBRARY_PATH','DYLD_LIBRARY_PATH','DYLD_FALLBACK_LIBRARY_PATH']})
  cmd=[tools/'huaidj-check','--inspect-gui',sample] if exe=='quality' else [c/'Helpers/HuaiDJ','--art' if exe=='art' else '--track',sample]
  with sp.Popen(cmd,cwd=root,env=env,stdin=sp.PIPE,stdout=sp.PIPE,stderr=sp.PIPE) as p:
   p.wait(timeout=30)
   obj=json.loads(p.stdout.read())
   records.append([case,exe,p.returncode,str(obj)[:130]])
   if case=='moved':
    assert p.returncode==0 and ('未见异常' in obj if exe=='quality' else 'error' not in obj),records[-1]
   else:
    assert p.returncode!=0 and any(word in str(obj) for word in ['校验失败','路径无效','找不到匹配','媒体库缺失']),records[-1]
 for exe in ['track','quality']:run('moved',exe)
 for name in pin['sha256']:
  target=c/name; backup=root/'hold'
  target.rename(backup)
  for mode in ['missing','changed','symlink']:
   if mode=='changed':
    data=bytearray(backup.read_bytes());data[65536]^=1
    target.write_bytes(data);target.chmod(0o755)
   if mode=='symlink':target.symlink_to(backup)
   run(mode+' '+name,'quality')
   if not name.endswith('ffmpeg'):run(mode+' '+name,'track')
   if mode!='missing':target.unlink()
  backup.rename(target)
print(json.dumps(records,ensure_ascii=False,indent=2))

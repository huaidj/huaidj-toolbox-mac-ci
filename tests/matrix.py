from pathlib import Path
import subprocess as sp,hashlib,json,sys,os,wave,numpy as np,csv
root=Path.cwd().resolve();(root/'report').mkdir(exist_ok=True)
pack=Path(sys.argv[1]).resolve().parent;exe=Path(sys.argv[1]).resolve();ff=pack/'tools/ffmpeg';probe=pack/'tools/ffprobe'
def sha(p):
 with p.open('rb') as f:return hashlib.file_digest(f,'sha256').hexdigest()
def run(*args,ok=True):
 return sp.run(list(map(str,args)),check=ok,creationflags=getattr(sp,'CREATE_NO_WINDOW',0),capture_output=True,timeout=35)
def meta(p):return json.loads(run(probe,'-v','error','-select_streams','a:0','-show_entries','stream=codec_name,sample_rate,bits_per_sample,bits_per_raw_sample,channels,duration','-of','json',p).stdout)['streams'][0]
src=root/'src';out=root/'out';out.mkdir()
def wav(n,r=44100,b=16,c=2):
 p=src/(n+'.wav');a=(np.sin(np.arange(r)[:,None]*(np.arange(c)+1)*2*np.pi*211/r)*.4*2147483647).astype('<i4')
 with wave.open(str(p),'wb') as w:
  w.setparams((c,b//8,r,0,'NONE','not compressed'));w.writeframes(a.view('u1').reshape(-1,4)[:,4-b//8:].tobytes())
 return p
def enc(name,codec,f):
 p=src/name;run(ff,'-v','error','-nostdin','-i',f,'-threads','1','-c:a',codec,'-metadata','title=演出','-metadata','artist=DJ',p);return p
ref=wav('中文 低档 (DJ) #1')
files=[ref]+[enc('演出.'+e,c,ref)for e,c in zip('aiff aif mp3 m4a flac ogg opus aac wma'.split(),'pcm_s16be pcm_s16be libmp3lame aac flac libvorbis libopus aac wmav2'.split())]
extra=[wav(str(r),r,24) for r in [32000,48000,88200,96000,176400,192000]]+[wav('mono',48000,16,1),wav('surround',48000,16,6),wav('wide',44100,32)]
extra+= [enc('high.flac','flac',extra[3]),enc('high.aiff','pcm_s24be',extra[5]),enc('low.mp3','libmp3lame',extra[0])]
bad=[src/'broken.wav',src/'junk.wav',src/'fake.txt',src/'missing.wav',extra[7]]
bad[0].write_bytes(ref.read_bytes()[:1200]);bad[1].write_bytes(b'junk'*100);bad[2].write_bytes(ref.read_bytes())
pins={p.name:sha(p)for p in src.iterdir()};Path('report/pins.json').write_text(json.dumps(pins))
modes=dict(zip('Aiff16 Aiff24 Wav16 Wav24 Flac Mp3 M4a'.split(),'pcm_s16be pcm_s24be pcm_s16le pcm_s24le flac mp3 aac'.split()))
ids='Cdj2000 XdjRx2 Cdj2000Nxs2 Cdj3000 DenonEngineDj NumarkEngineDj ComputerDjSoftware'.split()
log=open('report/matrix.csv','x',encoding='utf-8-sig',newline='');csvw=csv.writer(log)
csvw.writerow('id group source flags expected exit check codec rate bits channels identical note'.split());i=0
def case(g,f,flags,ok,r=None,b=None,codec=None,cp=False):
 global i
 i+=1;opt=flags.split();d=out/('same' if g=='duplicate' else str(i));msg='';rc=-1;issues=[];m={};equal=False
 try:
  p=run(exe,opt[0],f,d,*opt[1:],ok=False);rc=p.returncode
  j=json.loads(p.stdout);msg=j['Message']
  if rc!=(0 if ok else 2):issues.append('exit')
  if rc==0:
   path=Path(j['OutputPath']);assert path.parent==d and path.is_file()
   m=meta(path);equal=sha(path)==pins[f.name]
   if r and int(m['sample_rate'])!=r:issues.append('rate')
   if b and int(m.get('bits_per_raw_sample')or m.get('bits_per_sample',0))!=b:issues.append('bits')
   if codec and m['codec_name']!=codec:issues.append('codec')
   if int(m['channels'])!=(1 if f.stem=='mono' else 2):issues.append('channels')
   if not .85<float(m.get('duration')or 0)<1.2:issues.append('duration')
   if cp and not equal:issues.append('copy')
   if f==ref and r==44100 and codec and codec not in ('mp3','aac'):
    raw=run(ff,'-v','error','-i',path,'-map','0:a:0','-f','s16le','-').stdout
    if raw!=ref.read_bytes()[44:]:issues.append('pcm')
  elif d.exists() and list(d.iterdir()):issues.append('residue')
 except Exception as e:issues.append(type(e).__name__)
 csvw.writerow([i,g,f.name,flags,int(ok),rc,'+'.join(issues)or 'PASS',m.get('codec_name'),m.get('sample_rate'),m.get('bits_per_raw_sample')or m.get('bits_per_sample'),m.get('channels'),int(equal),msg.replace(str(root),'[scratch]')[:140]])
 log.flush()
 if i%50==0:print(i,flush=True)
for f in files:
 for mode,codec in modes.items():
  for rate in ['keep','44100','48000','88200','96000']:
   target=(48000 if f.suffix=='.opus' else 44100)if rate=='keep' else int(rate)
   case('manual',f,f'--convert {mode} {rate}',not(codec in ('mp3','aac')and target>48000),target,int(mode[-2:])if mode.endswith(('16','24'))else None,codec)
for f in files+extra:
 m=meta(f);r=int(m['sample_rate']);b=int(m.get('bits_per_raw_sample')or m.get('bits_per_sample')or 0)
 for name in ids:
  computer=name==ids[-1];engine=name in ids[4:6];classic=name in ids[:2];aiff=f.suffix in ('.aiff','.aif')
  ok=f.suffix in ('.wav','.aif','.aiff','.mp3','.flac') and f.stem not in ('wide','surround') and not(computer and (aiff or r>96000))
  if r==32000:ok=f.suffix=='.mp3' and name in ('XdjRx2','Cdj2000','Cdj2000Nxs2')
  t=r
  if t>96000 and not engine:t=88200 if t==176400 else 96000
  if t>48000 and classic:t=44100 if t==88200 else 48000
  case('device',f,'--device '+name,ok,t,b or None,cp=t==r and not(classic and f.suffix=='.flac'))
for f in bad:
 for mode in modes:case('bad',f,'--convert '+mode+' keep',False)
for cmd in ['--device unknown','--convert other keep','--convert Flac 32000','--convert Flac -1','--convert Flac NaN','--other x']:case('invalid',ref,cmd,False)
for _ in range(2):case('duplicate',ref,'--convert Wav16 keep',True,44100,16)
assert len(list((out/'same').glob('*.wav')))==2 and pins=={p.name:sha(p)for p in src.iterdir()}
print('DONE',i,'source hashes and numbered outputs OK')
assert i==547 and all(x['check']=='PASS' for x in csv.DictReader(open('report/matrix.csv',encoding='utf-8-sig')))

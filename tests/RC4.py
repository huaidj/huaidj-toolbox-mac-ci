"""Offline CLI integration tests. All inputs are generated locally."""
from pathlib import Path
import os,sys,json,hashlib,subprocess,tempfile,struct,shutil
import mutagen
from mutagen.id3 import TXXX,POPM,TENC,TKEY,TBPM,COMM
import soundfile as sf,numpy as np
S=Path.cwd().resolve()
env=dict(os.environ)
exe=Path(sys.argv[1]).resolve()
tmp=Path(tempfile.mkdtemp(dir=S,prefix='proof-'))
print(tmp,flush=True)
def call(*args,rc=0):
 p=subprocess.run(args,env=env,cwd=tmp,capture_output=True,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0),timeout=40)
 if p.returncode!=rc:raise ValueError((p.returncode,p.stdout.decode(),p.stderr.decode()))
 return p.stdout
def sha(f):return hashlib.sha256(f.read_bytes()).hexdigest()
log=[]
def produce(f,preset,mode='--convert',reject=False):
 folder=tmp/str(len(log));before=sha(f)
 r=json.loads(call(exe,mode,f,folder,preset,*(['keep'] if mode=='--convert' else []),rc=2 if reject else 0))
 assert before==sha(f)
 log.append(dict(input=f.name,preset=preset,status=r['Status'],note=r['Message']))
 if reject:
  assert r['Status']=='失败' and (not folder.exists() or not list(folder.iterdir()))
  return
 out=Path(r['OutputPath']);assert out.is_file() and r['Status']=='成功'
 return out
from PIL import Image
from mutagen.id3 import TIT2,TPE1,TALB,APIC
import io
s=tmp/'样本.wav'
sf.write(s,np.stack([.31*np.sin(np.arange(44100)*.052),.33*np.cos(np.arange(44100)*.074)],axis=1),44100,subtype='PCM_16')
buf=io.BytesIO();Image.new('RGB',(24,24),(45,85,33)).save(buf,'JPEG')
m=mutagen.File(s);m.add_tags()
for tag in (TIT2(encoding=1,text='合成标题'),TALB(encoding=1,text='样本'),TPE1(encoding=1,text='合成作者'),APIC(encoding=1,mime='image/jpeg',type=3,desc='Fixture',data=buf.getvalue())):m.tags.add(tag)
for t in [TXXX(encoding=1,desc='DJNOTE',text='保留备注'),TBPM(encoding=1,text='123'),TKEY(encoding=1,text='Cm'),TENC(encoding=1,text='离线录音组'),POPM(email='demo.invalid',rating=210,count=8),POPM(email='second.invalid',rating=37,count=65537),COMM(encoding=1,lang='eng',desc='A',text='甲'),COMM(encoding=1,lang='eng',desc='B',text='乙')]:m.tags.add(t)
m.save(v2_version=3)
m=mutagen.File(s)
jpg=m.tags.getall('APIC')[0].data
def verify(p):
 a=mutagen.File(p)
 for k in ['TIT2','TALB','TPE1','TENC','TBPM','TKEY','COMM:A:eng','COMM:B:eng','TXXX:DJNOTE']: assert str(a[k])==str(m[k]),k
 pop=a['POPM:demo.invalid'];assert pop.rating==210 and pop.count==8
 assert a['POPM:second.invalid'].rating==37 and a['POPM:second.invalid'].count==65537
 if p.suffix=='.wav':assert not a.tags.getall('APIC') and p.with_suffix('.cover.jpg').read_bytes()==jpg
 else:assert a.tags.getall('APIC')[0].data==jpg
 if p.suffix!='.mp3':assert np.array_equal(sf.read(p,dtype='int32')[0],sf.read(s,dtype='int32')[0])
wav=produce(s,'Wav24')
for p in (wav,produce(s,'Aiff24'),produce(wav,'Aiff16'),produce(s,'Mp3')):verify(p)
verify(produce(wav,'XdjRx2','--device'))
for fmt in ['Flac','M4a']:
 p=produce(s,fmt);side=json.loads(Path(str(p)+'.tags.json').read_bytes());assert any(x['Id']=='POPM' for x in side['extraFrames'])
 assert side['audioSha256'].lower()==sha(p)
 again=produce(p,'Aiff24');back=mutagen.File(again)
 assert [(back[k].rating,back[k].count) for k in ['POPM:demo.invalid','POPM:second.invalid']]==[(210,8),(37,65537)]
 assert all(str(back[k])==str(m[k]) for k in ['COMM:A:eng','COMM:B:eng','TXXX:DJNOTE','TENC','TBPM','TKEY','TIT2','TPE1','TALB'])
 assert back.tags.getall('APIC')[0].data==jpg
 saved=Path(str(p)+'.tags.json');old=saved.read_bytes()
 for fault in ['schema','audioSha256','extraFrames']:
  obj=json.loads(old);obj[fault]=[] if fault=='extraFrames' else 'incorrect';saved.write_text(json.dumps(obj))
  produce(p,'Aiff24',reject=True)
 saved.write_bytes(old)
 detached=tmp/('missing'+p.suffix);shutil.copyfile(p,detached);produce(detached,'Aiff24',reject=True)
bad=tmp/'错图.wav';shutil.copyfile(wav,bad)
produce(bad,'Aiff24',reject=True)
bad.with_suffix('.cover.jpg').write_bytes(b'bad')
produce(bad,'Aiff24',reject=True)
plain=tmp/'无图.wav'
sf.write(plain,np.zeros((4410,2)),44100,subtype='PCM_16')
plain.with_suffix('.cover.jpg').write_bytes(jpg)
assert not mutagen.File(produce(plain,'Aiff24')).tags.getall('APIC')
produce(s,'8',reject=True)
produce(s,'unknown','--device',True)
ff=exe.parent/'tools/ffmpeg'
def generate(name,rate,codec):
 f=tmp/name
 call(ff,'-v','error','-n','-nostdin','-threads','1','-f','lavfi','-i',f'sine=sample_rate={rate}:duration=0.51','-c:a',codec,'-metadata','title=保留标题',f)
 return f
flac=generate('96.flac',96000,'flac')
for device in ['Cdj2000','XdjRx2','Cdj2000Nxs2','Cdj3000','DenonEngineDj','NumarkEngineDj','ComputerDjSoftware']:
 out=produce(flac,device,'--device')
 if device in ['Cdj2000Nxs2','Cdj3000','ComputerDjSoftware','DenonEngineDj','NumarkEngineDj']:assert sha(out)==sha(flac)
 else:
  assert out.suffix=='.wav' and sf.info(out).samplerate==(48000 if device in ['Cdj2000','XdjRx2'] else 96000)
  assert str(mutagen.File(out)['TIT2'])=='保留标题'
mp3=generate('44.mp3',44100,'libmp3lame');assert sha(mp3)==sha(produce(mp3,'XdjRx2','--device'))
produce(generate('192.flac',192000,'flac'),'DenonEngineDj','--device',True)
for ext,depth,rate in [('aif',16,44100),('aiff',24,96000),('aif',16,88200),('aiff',24,48000)]:
 src=generate(str(rate)+'.'+ext,rate,'pcm_s'+str(depth)+'be')
 for model in ['Cdj2000','XdjRx2','Cdj2000Nxs2','Cdj3000']:
  exp=(44100 if rate==88200 else 48000) if model in ['Cdj2000','XdjRx2'] and rate>48000 else rate
  output=produce(src,model,'--device')
  assert sf.info(output).samplerate==exp and sf.info(output).subtype=='PCM_'+str(depth)
  if exp==rate:assert sha(src)==sha(output)
produce(generate('odd-codec.aiff',44100,'pcm_s32be'),'Cdj3000','--device',True)
for hz in (176400,192000):
 for ext,codec in [('aiff','pcm_s24be'),('wav','pcm_s16le')]:
  sample=generate(str(hz)+'.'+ext,hz,codec)
  if ext=='wav':
   import wave
   if sample.read_bytes()[20:22]!=b'\xfe\xff':
    # Keep the exact extensible-WAV rejection vector independent of encoder defaults.
    import struct
    with wave.open(str(sample),'rb') as z:audio=z.readframes(z.getnframes())
    desc=struct.pack('<HHIIHHHHI',65534,1,hz,hz*2,2,16,22,16,4)+bytes.fromhex('0100000000001000800000aa00389b71')
    sample.write_bytes(b'RIFF'+struct.pack('<I',60+len(audio))+b'WAVEfmt '+struct.pack('<I',40)+desc+b'data'+struct.pack('<I',len(audio))+audio)
   if sample.read_bytes()[20:22]==b'\xfe\xff':
    produce(sample,'DenonEngineDj','--device',True)
   vals,actualrate=sf.read(sample,dtype='int16',always_2d=True)
   sample=tmp/('classic'+str(hz)+'.wav')
   with wave.open(str(sample),'wb') as wf:
    wf.setparams((vals.shape[1],2,hz,0,'NONE','NONE'));wf.writeframes(vals.tobytes())
  for model in ('DenonEngineDj','NumarkEngineDj'):
   exported=produce(sample,model,'--device')
   assert sha(exported)==sha(sample)
produce(src,'ComputerDjSoftware','--device',True)
sidein=tmp/'remaining.flac'
call(ff,'-v','error','-n','-threads','1','-i',plain,'-metadata','djtest=保留这个',sidein)
bridge=produce(sidein,'Wav24')
again=produce(bridge,'Aiff16')
assert json.loads(Path(str(again)+'.tags.json').read_bytes())['tags']['djtest']=='保留这个'
comp=Path(str(bridge)+'.tags.json');data=json.loads(comp.read_bytes())
data['tags']['djtest']='changed';comp.write_text(json.dumps(data))
produce(bridge,'Aiff24',reject=True)
small=generate('32.mp3',32000,'libmp3lame');assert sha(small)==sha(produce(small,'XdjRx2','--device'))
receipt=dict(exe=sha(exe),calls=len(log),status='PASS',cases=log)
(tmp/'RC4.json').write_text(json.dumps(receipt,ensure_ascii=False,indent=2),encoding='utf8')
print('PASS',len(log))
assert len(log)==63,len(log)

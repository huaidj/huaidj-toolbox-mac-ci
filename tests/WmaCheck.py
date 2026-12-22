"""Offline, generated WMAv2 and known RC4 regression fixture only."""
import sys,os,json,hashlib,shutil,tempfile,subprocess as sp,datetime
from pathlib import Path
import mutagen
from mutagen.asf import ASFByteArrayAttribute
S=Path.cwd().resolve()
env=dict(os.environ)
arc='isolated'
assert arc.isalnum()
base=Path(sys.argv[1]).parent
exe=Path(sys.argv[1]).resolve();ff=base/'tools/ffmpeg';fp=base/'tools/ffprobe'
tmp=Path(tempfile.mkdtemp(dir=S,prefix='asf-'));print(tmp,flush=True)
def call(*args,exit=0):
 p=sp.run(args,cwd=tmp,env=env,capture_output=True,timeout=90,creationflags=getattr(sp,'CREATE_NO_WINDOW',0))
 assert p.returncode==exit,(p.returncode,p.stdout,p.stderr[:200]);return p.stdout
def sha(p):
 with p.open('rb') as f:return hashlib.file_digest(f,'sha256').hexdigest()
def decode(p):
 raw=call(ff,'-v','error','-nostdin','-threads','1','-xerror','-i',p,'-map','0:a:0','-f','s24le','-')
 assert any(raw);return raw
def probe(p):
 return json.loads(call(fp,'-v','error','-show_entries','stream=codec_type,codec_name,channels,sample_rate,duration:format_tags=title,artist,album','-of','json',p))
def aud(data):return next(x for x in data['streams'] if x['codec_type']=='audio')
def art(p):return call(ff,'-v','error','-nostdin','-threads','1','-i',p,'-map','0:v:0','-frames:v','1','-c:v','copy','-f','image2pipe','-')
from PIL import Image
import io
src=tmp/'plain.wma'
call(ff,'-v','error','-n','-nostdin','-threads','1','-f','lavfi','-i','sine=frequency=513:sample_rate=44100:duration=1.78','-ac','2','-c:a','wmav2',src)
buf=io.BytesIO();Image.new('RGB',(24,24),(55,79,120)).save(buf,'JPEG')
cover=buf.getvalue()
a=mutagen.File(src);a['Title']='测试标题';a['Author']='测试作者';a['WM/AlbumTitle']='测试专辑'
a['WM/Picture']=[ASFByteArrayAttribute(bytes([3])+len(cover).to_bytes(4,'little')+'image/jpeg\\0\\0'.encode('utf-16le')+cover)];a.save()
photo=mutagen.File(src)['WM/Picture'][0].value
jpeg=art(src);items=[]
def check(p,formats,pic,rate='keep'):
 before=sha(p)
 source=probe(p);audio=aud(source);x=decode(p);hz=int(audio['sample_rate']);ch=audio['channels'];samples=len(x)//(ch*3)
 for fmt in formats:
  folder=tmp/str(len(items))
  result=json.loads(call(exe,'--convert',p,folder,fmt,rate))
  target=Path(result['OutputPath']);meta=probe(target);stream=aud(meta);y=decode(target)
  outHz=int(stream['sample_rate']);frames=len(y)//(ch*3)
  assert outHz==(hz if rate=='keep' else int(rate)) and stream['channels']==ch
  diff=frames-samples*outHz/hz
  assert -1.1<=diff<=(1025.1 if fmt=='M4a' else 1.1),(p,fmt,diff)
  if fmt in ('Wav24','Aiff24','Flac') and outHz==hz: assert x==y
  for k,v in source.get('format',{}).get('tags',{}).items():assert meta['format']['tags'].get(k)==v
  if pic:assert (Path(result['CoverPath']).read_bytes() if fmt.startswith('Wav') else art(target))==jpeg
  else:assert not result['CoverPath'] and not any(s['codec_type']=='video' for s in meta['streams'])
  assert before==sha(p)
  items.append(dict(input=p.name,fmt=fmt,hz=hz,declared=audio['duration'],decoded=samples,outputFrames=frames,outHz=outHz,cover=pic,sha256=sha(target)))
  print(p.name,fmt,samples,frames,flush=True)
check(src,['Aiff16','Aiff24','Wav16','Wav24','Flac','Mp3','M4a'],True)
for length,hz in [('0.18','44100'),('47.28','48000')]:
 for pic in [False,True]:
  p=tmp/f'自制-{length}-{pic}.wma'
  call(ff,'-v','error','-n','-nostdin','-threads','1','-f','lavfi','-i',f'sine=frequency=351:sample_rate={hz}:duration={length}','-ac','2','-c:a','wmav2',p)
  if pic:
   a=mutagen.File(p);a['Title']='午夜 飞行';a['Author']='坏音乐人';a['WM/AlbumTitle']='中文专辑';a['WM/Picture']=[ASFByteArrayAttribute(photo)];a.save()
  check(p,['Wav24','M4a'],pic)
  check(p,['Aiff24'],pic,'44100' if hz=='48000' else '48000')
rejects=[]
for i,loss in enumerate([1,3200,6400]):
 d=bytearray(src.read_bytes()[:-loss]);h=int.from_bytes(d[16:24],'little')
 if i==2:d[h+16:h+24]=(len(d)-h).to_bytes(8,'little')
 p=tmp/f'truncated-{loss}.wma';p.write_bytes(d)
 for fmt in ['Wav24','M4a']:
  out=tmp/f'fail-{loss}-{fmt}';resp=json.loads(call(exe,'--convert',p,out,fmt,'keep',exit=2))
  assert resp['Status']=='失败' and not resp['OutputPath'] and not list(out.iterdir()) and p.read_bytes()==d
  rejects.append([loss,fmt,resp['Message']])
summary=dict(utc=datetime.datetime.now(datetime.timezone.utc).isoformat(),exe=sha(exe),fixture=sha(src),valid=items,rejected=rejects)
(tmp/'wma.json').write_text(json.dumps(summary,ensure_ascii=False,indent=2),encoding='utf8')
print('PASS',len(items),len(rejects))
assert (len(items),len(rejects))==(19,6)

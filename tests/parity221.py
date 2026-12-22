"""Synthetic-only audio metadata, legacy confirmation and AAC Auto checks."""
from pathlib import Path
import sys,subprocess as sp,hashlib,json,shutil,numpy as np,soundfile as sf,mutagen
from mutagen.id3 import TIPL,TPE2,TPUB,TDRL,TSRC,TXXX,WOAR,APIC
from PIL import Image
exe=Path(sys.argv[1]);root=Path.cwd()/'studiotest';root.mkdir()
def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
def run(*args,data=None,ok=0):
 q=sp.run([exe,*args],input=data,capture_output=True,timeout=35)
 assert q.returncode==ok,(q.returncode,q.stdout[:320],q.stderr[:120])
 return json.loads(q.stdout)
def queued(*args):
 proc=sp.Popen([exe,'--queued','',*args],stdin=sp.PIPE,stdout=sp.PIPE,stderr=sp.PIPE)
 proc.wait(timeout=40)
 proc.stdin.close()
 reply=json.loads(proc.stdout.read());assert proc.returncode==0,reply
 return reply
wav=root/'proof.wav';sf.write(wav,np.zeros((44100,2)),44100,subtype='PCM_16')
pic=wav.with_suffix('.cover.jpg');Image.new('RGB',(64,64),(38,140,132)).save(pic)
side=Path(str(wav)+'.tags.json');side.write_text(json.dumps(dict(schema="huaidj.audio.tags.v1",audioSha256=sha(wav).upper(),tags={'djnote':'Fixture'})))
out=root/'out';out.mkdir()
preview=run('--migration-preview',wav,out);assert preview['ticket'] and not list(out.iterdir())
original=pic.read_bytes();Image.new('RGB',(64,64),(180,180,15)).save(pic)
run('--migration-commit',wav,out,data=('confirm '+preview['ticket']+'\n').encode(),ok=2);assert not list(out.iterdir())
pic.write_bytes(original)
preview=run('--migration-preview',wav,out)
result=run('--migration-commit',wav,out,data=('confirm '+preview['ticket']+'\n').encode())
assert result['state']=='已迁移'
published=Path(result['target'])
for ext in ['*.wav','*.aiff']:
 f=next(published.rglob(ext));assert sf.info(f).subtype=='PCM_16'
 assert str(mutagen.File(f).tags['TXXX:djnote'])=='Fixture'
run('--migration-preview',wav,out,ok=2)
source=root/'source.wav';shutil.copyfile(wav,source)
track=mutagen.File(source);track.add_tags()
for entry in [TIPL(encoding=3,people=[['producer','Maker']]),TPE2(encoding=3,text='Various'),TPUB(encoding=3,text='Label'),TDRL(encoding=3,text='2025-06-07'),TSRC(encoding=3,text='ZZAAA2500001'),TXXX(encoding=3,desc='catalog_number',text='QA-001'),WOAR(url='https://example.invalid/artist'),APIC(encoding=1,mime='image/jpeg',type=3,desc='Fixture',data=original)]:track.tags.add(entry)
track.save(v2_version=4)
meta=run('--track',source);assert 'AIFF' in meta['plans']['XdjRx2']['note']
item=queued('--device',source,out,'XdjRx2');dest=Path(item['OutputPath'])
new=mutagen.File(dest).tags;assert new['TIPL'].people==[['producer','Maker']] and str(new['TPE2'])=='Various'
assert str(new['TXXX:release_date'])=='2025-06-07' and 'TDRC' not in new
assert original==new.getall('APIC')[0].data==Path(item['CoverPath']).read_bytes()
assert np.array_equal(sf.read(source,dtype='int32')[0],sf.read(dest,dtype='int32')[0])
assert json.loads(Path(str(dest)+'.tags.json').read_bytes())['sourceSha256'].lower()==sha(source)
ff=exe.parent/'tools/ffmpeg'
for hz in (44100,48000):
 aac=root/f'demo{hz}.m4a'
 sp.run([ff,'-nostdin','-v','error','-i',wav,'-c:a','aac','-ar',str(hz),aac],check=True)
 reply=queued('--device',aac,out,'XdjRx2')
 data=sf.info(reply['OutputPath'])
 assert data.format=='AIFF' and data.subtype=='PCM_16' and data.samplerate==hz and data.channels==2
Path('report/parity221.json').write_text(json.dumps(dict(mismatchRefused=True,confirmed=True,originalCover=True,roles=True,date=True,aac=[44100,48000])))
print('PARITY PASS: legacy, confirmation, mismatch, original picture, tags, release date, AAC')

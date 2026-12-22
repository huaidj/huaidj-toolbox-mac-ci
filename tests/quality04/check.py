"""Python 3.9+. No installs. Only run against a previously verified local candidate."""
import os,json,subprocess as sp,hashlib,sys,platform,tempfile,shutil
from pathlib import Path
here=Path(__file__).resolve().parent
pin=json.loads((here/'matrix.json').read_bytes())
exe=Path(sys.argv[1]).resolve(strict=True)
expected=sys.argv[2].lower()
dest=Path(sys.argv[3]).resolve()
if dest.exists():raise SystemExit('Choose a fresh result path')
def sha(p):
 h=hashlib.sha256()
 with p.open('rb') as f:
  for b in iter(lambda:f.read(1<<20),b''):h.update(b)
 return h.hexdigest()
def check(ok,s):
 if not ok:raise RuntimeError(s)
def verify():
 check(sha(exe)==expected,'Engine hash mismatch')
 for n,h in pin['samples'].items():check(sha(here/'samples'/n)==h,n)
verify()
win=sys.platform=='win32'
suffix='.exe' if win else ''
helpers={f+suffix:sha(exe.parent/(f+suffix)) for f in ['ffmpeg','ffprobe']}
matches=[a for a,h in pin['decoders'].items() if helpers==h]
check(len(matches)==1,'Review new decoder hashes before testing')
def run(*args):
 e=os.environ.copy();e.pop('FFREPORT',None)
 r=sp.run([exe,*args],capture_output=True,stdin=sp.DEVNULL,env=e,timeout=35,creationflags=0x08000000 if win else 0)
 return r.returncode,json.loads(r.stdout)
def inspect(p):
 code,r=run('--inspect',p)
 check(code==0 and isinstance(r,list) and len(r)==5 and all(isinstance(s,str) for s in r),str(p.name))
 return r
rows={}
def expect(name,tag,*phrases):
 row=rows[name]
 check(row[0]==tag and all(x in ' '.join(row) for x in phrases),name+' '+repr(row))
for n in pin['samples']:
 rows[n]=inspect(here/'samples'/n)
for n in ('intact.flac','valid_stereo.flac'):
 expect(n,'未见异常','帧数吻合','2.00 秒')
expect('reference.wav','未见异常')
expect('whole.flac','需复核','96000','73728','少 22272 帧')
expect('off_one.flac','需复核','少 1 帧')
expect('understated.flac','需复核','多 24000 帧')
for n in ['unknown.flac','unknown_tail.flac']:
 expect(n,'无法判断','总帧数未知')
for n in ['crc_tail.flac','crc_mid.flac']:
 expect(n,'无法判断','CRC','检测未完成')
expect('inside.flac','无法判断','检测未完成')
for n in ['filter16.wav','filtered.flac']:expect(n,'无法判断','16 kHz','不能据此推断转码')
expect('filter12.wav','无法判断','高频弱')
for n,law in [('companded.wav','μ-law'),('alaw.wav','A-law')]:
 expect(n,'未见异常',law,'有损压扩','8 位码字','PCM')
 check('样本步长' not in ' '.join(rows[n]),n)
expect('unlisted.wav','无法判断','gsm_ms','有损编码')
for n,row in rows.items():
 if n.endswith('.flac'):check('完整解码' not in ' '.join(row),n)
retry=[]
with tempfile.TemporaryDirectory(dir=dest.parent) as d:
 p=Path(d)/'同路径 retry.flac'
 for n in ['crc_tail.flac','crc_tail.flac','intact.flac','whole.flac','intact.flac']:
  shutil.copyfile(here/'samples'/n,p)
  val=inspect(p);check(val==rows[n],n+' stale result')
  retry.append(dict(file=n,fields=val))
code,response=run('--inspect-gui',here/'samples'/'intact.flac')
check(code==3 and response.get('status')=='cancelled','closed input did not cancel')
verify()
with dest.open('x',encoding='utf8') as f:
 json.dump(dict(os=sys.platform,cpu=platform.machine(),helpers=helpers,helper_set=matches[0],engine=expected,inputs=pin['samples'],rows=rows,retry=retry,stdin_eof=response),f,ensure_ascii=False,indent=2)
print(len(rows),'passed, same-path retry',len(retry),'passed, GUI stdin EOF cancelled')

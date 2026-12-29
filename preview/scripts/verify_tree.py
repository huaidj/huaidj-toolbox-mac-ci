from pathlib import Path
import hashlib,sys,json
if not __debug__:raise SystemExit("Assertions are required")
c=Path(sys.argv[1]).absolute()
if c.is_symlink():raise ValueError('Refusing linked staging root')
c=c.resolve(strict=True)
p=c/'Resources/media-integrity.json'
doc=json.loads(p.read_text())
assert p.resolve()==p and p.is_file()
assert (doc['arch'],doc['layout'],doc['version'])==(sys.argv[2],sys.argv[3],'9.0.3')
if len(sys.argv)>4:assert p.read_bytes()==Path(sys.argv[4]).read_bytes()
keys={'Helpers/tools/ffmpeg','Helpers/tools/ffprobe'}
if doc['layout']=='shared':keys.add('Frameworks/libHuaiAV-9.dylib')
assert keys==set(doc['sha256'])
for path,h in doc['sha256'].items():
 f=c/path
 assert f.resolve()==f and hashlib.sha256(f.read_bytes()).hexdigest().upper()==h,path

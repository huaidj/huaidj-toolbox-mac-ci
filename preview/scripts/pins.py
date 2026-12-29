from pathlib import Path
from hashlib import sha256
import sys,json
c=Path(sys.argv[1]).absolute()
if c.is_symlink():raise ValueError('Refusing linked staging root')
c=c.resolve(strict=True)
app=Path(sys.argv[2])
mode=sys.argv[3]
assert mode in ('static','shared')
lib='libHuaiAV-9.'+('so' if sys.argv[4]=='linux' else 'dylib')
paths=['Helpers/tools/ffmpeg','Helpers/tools/ffprobe']+(['Frameworks/'+lib] if mode=='shared' else [])
pins={}
for name in paths:
 p=c/name
 assert p.resolve()==p and p.is_file()
 pins[name]=sha256(p.read_bytes()).hexdigest().upper()
(c/'Resources').mkdir(exist_ok=True)
(c/'Resources/media-integrity.json').write_text(json.dumps({'version':'9.0.3','arch':sys.argv[4],'layout':mode,'sha256':pins},indent=2))
vals=list(pins.values())+['']
(app/'engine/RuntimePins.cs').write_text('internal static class RuntimePins { public const string Ffmpeg="%s", Ffprobe="%s", Library="%s", LibraryName="%s"; }\n'%(vals[0],vals[1],vals[2],lib))
(app/'detector/src/media_pins.rs').write_text('const PINS: &[(&str,&str)] = &[\n'+''.join('    ("%s","%s"),\n'%x for x in pins.items())+'];\n')

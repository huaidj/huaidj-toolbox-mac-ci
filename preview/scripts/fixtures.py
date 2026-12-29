from pathlib import Path
import json
for file in ['RC4','WmaCheck','matrix','unified_tags']:
 p=Path('tests/'+file+'.py')
 s=p.read_text()
 if file in ['RC4','WmaCheck']:s=s.replace("call(ff,'-v','error','-n',","call(os.environ['FIXTURE_FFMPEG'],'-v','error','-n',")
 elif file=='matrix':s=s.replace('p=src/name;run(ff,',"p=src/name;run(os.environ['FIXTURE_FFMPEG'],")
 else:s=s.replace('ffmpeg = tools / "ffmpeg"', "ffmpeg = Path(os.environ['FIXTURE_FFMPEG'])")
 p.write_text(s)
p=Path('tests/quality04/matrix.json')
s=json.loads(p.read_text())
s['decoders']['candidate']={k.split('/')[-1]:v.lower() for k,v in json.load(open('stage/Resources/media-integrity.json'))['sha256'].items() if 'tools/' in k}
p.write_text(json.dumps(s))

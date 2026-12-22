import subprocess as sp,json,sys,hashlib
from pathlib import Path
exe=Path(sys.argv[1]).resolve()
gold=json.loads((Path(__file__).parent/'expected.json').read_bytes())
out={}
for row in json.loads(Path('fixtures.json').read_bytes()):
 name=row['name']
 path=(Path('samples')/name).resolve()
 proc=sp.run([exe,'--inspect',path],capture_output=True,stdin=sp.DEVNULL,timeout=60)
 assert proc.returncode==0
 result=json.loads(proc.stdout)
 assert len(result)==5
 out[name]=result
 print(name,result[0],result[2],flush=True)
Path('report/quality.json').write_text(json.dumps(out,ensure_ascii=False,indent=2))
assert len(out)==17
for name,v in out.items():assert v[0]==gold[name][0] and v[2]==gold[name][2],(name,v,gold[name])
for args in [[],['--inspect'],['--unknown'],['--inspect',path,'extra']]:
 r=sp.run([exe,*args],capture_output=True,timeout=4)
 assert r.returncode==2 and json.loads(r.stdout)['status']=='invalid_arguments'
r=sp.run([exe,'--inspect-gui',path],capture_output=True,timeout=8,stdin=sp.DEVNULL)
assert r.returncode==3
print('QUALITY PASS: 17 fixtures and 5 boundary cases',flush=True)

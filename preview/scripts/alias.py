"""Invoke the packaged inspector with the GUI protocol, stdin held open."""
import json,sys,tempfile,subprocess as sp
from pathlib import Path
if not __debug__:raise SystemExit('Assertions required')
c=Path(sys.argv[1]).resolve(strict=True)
sample=Path(sys.argv[2]).resolve(strict=True)
with tempfile.TemporaryDirectory() as td:
    link=Path(td)/'路径 Alias'
    link.symlink_to(c.parent.parent,target_is_directory=True)
    paths={'canonical':c,'outerAlias':link/c.parent.name/c.name}
    if sys.platform=='darwin':
        paths['tmp']=Path('/tmp')/c.relative_to('/private/tmp')
    records={}
    for name,entry in paths.items():
        assert entry.resolve(strict=True)==c
        with sp.Popen([entry/'Helpers/tools/huaidj-check','--inspect-gui',sample],stdin=sp.PIPE,stdout=sp.PIPE,stderr=sp.PIPE) as p:
            p.wait(timeout=45)
            result=json.load(p.stdout)
            assert p.returncode==0 and result[0]=='未见异常',(name,p.returncode,result)
            records[name]=result
    assert all(x==records['canonical'] for x in records.values())
    print(json.dumps(records,ensure_ascii=False,indent=2))

"""Only generated GSM-MS fixture. Compare raw CLI, bounded timestamp reset and application output."""
import hashlib, json, subprocess as sp, tempfile, sys, shutil
from pathlib import Path
if not __debug__:raise SystemExit("Assertions are required")
c=Path(sys.argv[1]).resolve()
tools=c/'Helpers/tools'
ff=tools/'ffmpeg'
probe=tools/'ffprobe'
def call(cmd):
    with sp.Popen(cmd,stdin=sp.PIPE,stdout=sp.PIPE,stderr=sp.PIPE) as p:
        if "--queued" in cmd:
            p.wait(timeout=30)
        stdout,stderr=p.communicate(timeout=30)
        assert p.returncode==0,(cmd,stdout[:200],stderr[:300])
    return stdout,stderr.decode()
def pcm(path):
    return call([ff,'-v','error','-i',path,'-map','0:a:0','-f','f64le','-c:a','pcm_f64le','pipe:1'])[0]
def digest(data):return hashlib.sha256(data).hexdigest()
def describe(path):
    return json.loads(call([probe,'-v','error','-show_entries','stream=sample_rate,channels,codec_name','-of','json',path])[0])['streams'][0]
with tempfile.TemporaryDirectory(prefix='GSM MS ') as tmp:
    root=Path(tmp).resolve()
    src=root/'gsm.wav'
    shutil.copyfile(Path(__file__).resolve().parents[1]/'fixtures/gsm-ms-8k.wav',src)
    obj=dict(fixture=digest(src.read_bytes()),input=describe(src),outputs={})
    assert obj["fixture"]=="bbc445b0b92783fb9dae65e63c2f92c43a5a938c241dd26d0d216d404ab2f9f2"
    assert obj['input']==dict(codec_name='gsm_ms',sample_rate='8000',channels=1)
    for ext,codec,extra in [('flac','flac',['-sample_fmt','s32']),('mp3','libmp3lame',['-b:a','320k','-id3v2_version','3'])]:
        rows={}
        for name,af in [('plain',[]),('reset',['-af','asetpts=N/SR/TB']),('helper',[])]:
            out=root/(name+'.'+ext)
            if name=='helper':
                res,log=call([c/'Helpers/HuaiDJ','--queued','','--convert',src,root/ext,ext.capitalize(),'44100'])
                item=json.loads(res)
                assert item['Status']=='成功',item
                out=Path(item['OutputPath'])
            else:
                _,log=call([ff,'-v','warning','-err_detect','explode','-i',src,'-map','0:a:0','-map_metadata','-1','-map_chapters','-1','-c:a',codec,'-threads','1','-ar','44100',*af,*extra,out])
            assert describe(out)==dict(codec_name=ext,sample_rate='44100',channels=1)
            data=pcm(out)
            assert len(data)==88200*8,(name,ext,len(data))
            row=dict(frames=len(data)//8,pcmSHA256=digest(data),fileSHA256=digest(out.read_bytes()))
            if name!='helper':
                row['dts']=sum('dts' in line.lower() for line in log.splitlines())
                if name=='reset':assert not row['dts'],log[:300]
            rows[name]=row
        assert len(set(r['pcmSHA256'] for r in rows.values()))==1,rows
        obj['outputs'][ext]=rows
    print(json.dumps(obj,indent=2))

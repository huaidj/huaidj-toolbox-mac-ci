"""Independent MBR/GPT parsing. fsck -n sees only a newly created sparse regular file, never a device."""
import base64, json, tempfile, pathlib, struct, zlib, sys, subprocess, stat, os
if not __debug__:raise SystemExit('assertions required')
def u(data,at,n=4):return int.from_bytes(data[at:at+n],'little')
def check(row,fsck):
    b=row['sector'];size=row['bytes'];n=size//b
    assert b in (512,4096) and size%b==0 and 0<size<=2**44+4096
    parts={int(k):base64.b64decode(v,validate=True) for k,v in row['blocks'].items()}
    last=0
    for k,v in sorted(parts.items()):
        assert k>=last and len(v)%b==0
        last=k+len(v)//b
        assert last<=n
    fat=size<=2_000_000_000_000
    gpt=n>2**32
    assert row['format']==('FAT32' if fat else 'exFAT')
    assert row['map']==('GPT' if gpt else 'MBR')
    m=parts[0]
    assert m[:446]==bytes(446) and m[446]==0 and not any(m[462:510]) and m[510:512]==b'\x55\xaa'
    start=1048576//b;length=n-start
    if gpt:
        assert m[450]==238 and u(m,454)==1 and u(m,458)==0xffffffff
        length-=1+16384//b
        for i,other,at in [(1,n-1,2),(n-1,1,n-1-16384//b)]:
            h=bytearray(parts[i][:92]);crc=u(h,16);h[16:20]=bytes(4)
            assert h[:8]==b'EFI PART' and zlib.crc32(h)==crc
            assert u(h,24,8)==i and u(h,32,8)==other and u(h,72,8)==at
            assert u(h,80)==128 and u(h,84)==128 and u(h,48,8)==start+length-1
            e=parts[at]
            assert e==parts[2] and zlib.crc32(e)==u(h,88) and not any(e[128:])
            assert e[:16].hex()=='a2a0d0ebe5b9334487c068b6b72699c7'
            assert (u(e,32,8),u(e,40,8),u(e,48,8))==(start,start+length-1,0)
    else:
        assert m[450]==(12 if fat else 7) and (u(m,454),u(m,458))==(start,length)
    assert (start,length)==(row['start'],row['length'])
    v=parts[start]
    if fat:
        assert (u(v,11,2),u(v,28),u(v,32))==(b,start,length)
        assert v==parts[start+6] and parts[start+1]==parts[start+7]
        assert v[16]==2 and parts[start+32]==parts[start+32+u(v,36)]
    else:
        assert v[3:11]==b'EXFAT   ' and 1<<v[108]==b and v==parts[start+12]
        assert (u(v,64,8),u(v,72,8))==(start,length)
    if fsck:
        with tempfile.TemporaryDirectory() as td:
            path=pathlib.Path(td)/'only-this-partition.img'
            with path.open('xb') as f:
                assert stat.S_ISREG(os.fstat(f.fileno()).st_mode)
                f.truncate(length*b)
                for k,data in parts.items():
                    if start<=k<start+length:
                        assert (k-start)*b+len(data)<=length*b
                        f.seek((k-start)*b);f.write(data)
            name='fsck.fat' if fat else 'fsck.exfat'
            proc=subprocess.run([name,'-n',path],stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=60,text=True)
            txt=proc.stdout.replace(str(path),'partition.img')
            assert proc.returncode==0,(name,txt)
            return txt.strip()
if __name__=='__main__':
    rows=json.loads(pathlib.Path(sys.argv[1]).read_text())
    assert len(rows)==13
    for r in rows:
        text=check(r,'--fsck' in sys.argv)
        print(r['bytes'],r['sector'],r['map'],r['format'],text or 'structure OK',flush=True)

"""Read only. Verify the unsigned staging tree, sealed tree, and extracted bundle."""
from pathlib import Path
import os,sys
import ctypes as c,os,runpy,sys
f=c.CDLL(None,use_errno=True).listxattr
f.argtypes=[c.c_char_p,c.c_void_p,c.c_size_t,c.c_int]
f.restype=c.c_ssize_t
def names(path,*,follow_symlinks):
 buf=c.create_string_buffer(131072)
 n=f(os.fsencode(path),buf,len(buf),0 if follow_symlinks else 1)
 if n<0:raise OSError(c.get_errno(),str(path))
 return [os.fsdecode(x) for x in buf.raw[:n].split(b'\0') if x]

def audit(root,listxattr=getattr(os,'listxattr',names)):
    root=Path(root)
    if root.is_symlink() or not root.is_dir():raise ValueError('invalid bundle root')
    for p in [root,*root.rglob('*')]:
        if p.is_symlink() or p.name.startswith('._') or not (p.is_dir() or p.is_file()):
            raise ValueError(f'Unexpected bundle entry {p.relative_to(root)}')
        bad={'com.apple.FinderInfo','com.apple.ResourceFork'}.intersection(listxattr(p,follow_symlinks=False))
        if bad:raise ValueError(f'Signing metadata {sorted(bad)} on {p.relative_to(root)}')
if __name__=='__main__':audit(sys.argv[1])

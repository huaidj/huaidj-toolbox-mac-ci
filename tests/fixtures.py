import os,wave,hashlib,json
from pathlib import Path
import numpy as np
rng=np.random.default_rng(222)
def emit(name,parts,depth=16,rate=44100,stereo=False):
 p=Path('samples')/(name+'.wav')
 with wave.open(str(p),'wb') as w:
  w.setparams((1+int(stereo),depth//8,rate,0,'NONE','NONE'))
  for kind,seconds in parts:
   for i in range(int(np.ceil(seconds))):
    n=min(rate,int((seconds-i)*rate+.5))
    x=rng.standard_normal(n)
    if kind.startswith('lp'):
     z=np.fft.rfft(x);z[int(kind[2:])*1000:]=0;x=np.fft.irfft(z,n=n)
    if kind=='silence':x*=0
    if kind=='tone':x=np.sin(2*np.pi*np.arange(n)*440/rate)
    if kind=='peak':x[0]=-10
    def ints(pad):return (np.clip(np.rint(x*.16*(1<<(depth-1))),-(1<<(depth-1)),(1<<(depth-1))-1).astype('<i4')>>pad)<<pad
    a=ints(8 if kind in ('padded','left_pad') else 0)
    if stereo:a=np.stack((a,ints(0) if kind=='left_pad' else -a),axis=1)
    b=a.astype('<i4').reshape(-1).view('u1').reshape(-1,4)[:,:depth//8].tobytes()
    w.writeframesraw(b)
 return dict(name=p.name,parts=parts,rate=rate,depth=depth,stereo=stereo,sha256=hashlib.file_digest(p.open('rb'),'sha256').hexdigest())
cases=[emit('early_wide',[('wide',65),('lp15',45)]),emit('late_wide',[('lp15',65),('wide',45)]),emit('silent_intro',[('silence',62),('wide',12)]),emit('long',[('wide',120),('lp17',120),('wide',120)]),emit('grid_change',[('padded',12),('wide',12)],24),emit('pad24',[('padded',5)],24),emit('native24',[('wide',5)],24),emit('asymmetric',[('left_pad',4)],24,48000,True),emit('antiphase',[('wide',4)],16,48000,True),emit('lowrate',[('wide',3)],16,32000),emit('tiny',[('wide',.03)]),emit('short_pad',[('padded',.5)],24),emit('silent',[('silence',2)]),emit('peak',[('peak',3)]),emit('tone',[('tone',4)]),emit('fixed_lp',[('lp15',6)]),emit('fullband',[('wide',6)])]
Path('fixtures.json').write_text(json.dumps(cases,indent=2))

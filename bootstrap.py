"""Build the CI comparison CLIs from pinned sources. No release assets are fetched."""
import hashlib
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess as sp
import sys
import tempfile

root = Path(__file__).resolve().parent
os.chdir(root)
if sys.platform != 'darwin' or not __debug__:
    raise SystemExit('Requires Darwin and Python assertions')
cpu = platform.machine()
rid = {'arm64': 'arm64', 'x86_64': 'x64'}[cpu]
os.environ['MACOSX_DEPLOYMENT_TARGET'] = '15.0'
preview = root / 'preview'
stage = root / 'stage'
tools = stage / 'Helpers/tools'
tools.mkdir(parents=True, exist_ok=False)
work = Path(tempfile.mkdtemp(prefix='HuaiDJ-source-'))
print('Build workspace', work, flush=True)

def run(*args, cwd=root):
    sp.run(args, cwd=cwd, check=True)

def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

# The CI reference layout statically links each CLI. The private preview
# builder verifies both CLIs and the shared dylib from the sealed B05R seed.
components = json.loads((preview / 'media.cdx.json').read_bytes())['components']
archives = {'FFmpeg': 'ffmpeg-9.0.3.tar.xz', 'LAME': 'lame.tar.gz', 'zlib': 'z.tar.gz'}
for name, file in archives.items():
    item = next(row for row in components if row['name'] == name)
    archive = work / file
    if 'MEDIA_SOURCE_DIR' in os.environ:
        shutil.copyfile(Path(os.environ['MEDIA_SOURCE_DIR']) / file, archive)
    else:
        url = next(ref['url'] for ref in item['externalReferences'] if ref['type'] == 'distribution')
        run('curl','--proto','=https','--proto-redir','=https','-fsSL','--retry','2','--max-time','180',url,'-o',archive)
    expected = next(h['content'] for h in item['hashes'] if h['alg']=='SHA-256')
    if sha(archive) != expected:
        raise ValueError('Source checksum mismatch: ' + name)
    run('tar','xf',archive,cwd=work)
prefix = work / 'deps'
lame = work / 'lame-3.100'
run('./configure','--prefix='+str(prefix),'--disable-shared','--disable-frontend',
    '--disable-decoder','--disable-gtktest','CFLAGS=-Os -Wno-error=implicit-function-declaration',cwd=lame)
run('make','-j2','install',cwd=lame)
zlib = work / 'zlib-1.3.1'
run('./configure','--static','--prefix='+str(prefix),cwd=zlib)
run('make','-j2','install',cwd=zlib)
ff = work / 'ffmpeg-9.0.3'
run('./configure','--extra-cflags=-I'+str(prefix/'include'),'--extra-ldflags=-L'+str(prefix/'lib'),
    *(preview / 'options').read_text().split(),cwd=ff)
run('make','-j2','ffmpeg','ffprobe',cwd=ff)
for name in ['ffmpeg','ffprobe']:
    dest = tools / name
    shutil.copy2(ff / name,dest)
    run('codesign','--force','--sign','-','--timestamp=none',dest)
    run('codesign','--verify','--strict',dest)
    report = sp.check_output([dest,'-version'],text=True)
    if report.split()[:3] != [name,'version','9.0.3'] or any(arg in report for arg in
            ['--enable-gpl','--enable-nonfree','--enable-version3']):
        raise ValueError('Unexpected media configuration')
    links = sp.check_output(['otool','-L',dest],text=True)
    if any(s in links for s in ['/opt/homebrew/', '/usr/local/', str(work)]):
        raise ValueError('Unexpected external dependency')

run(sys.executable,'preview/scripts/pins.py',stage,root,'static',cpu)
shutil.copyfile(preview/'media.cdx.json',stage/'Resources/input-media.cdx.json')
run('dotnet','publish','engine/HuaiDJ.csproj','-c','Release','-r','osx-'+rid,
    '--self-contained','true','-p:PublishSingleFile=true','-p:IncludeNativeLibrariesForSelfExtract=true',
    '-p:NuGetAudit=false','-m:2','-o',stage/'Helpers')
# Preserve the existing CLI workflow entrypoint without symlinks.
shutil.copy2(stage/'Helpers/HuaiDJ', stage/'HuaiDJ')
shutil.copytree(tools,stage/'tools')
fixture = shutil.which('ffmpeg')
if fixture is None and os.environ.get('GITHUB_ACTIONS') == 'true':
    run('brew','install','ffmpeg')
    fixture = shutil.which('ffmpeg')
if not fixture:
    raise SystemExit('Install a full ffmpeg for synthetic tests only')
if 'GITHUB_ENV' in os.environ:
    with open(os.environ['GITHUB_ENV'],'a') as f:
        print('FIXTURE_FFMPEG='+fixture,file=f)
run(sys.executable,'preview/scripts/fixtures.py')
run(sys.executable,'preview/scripts/verify_tree.py',stage,cpu,'static')
print('CI comparison tools ready',cpu,flush=True)

import plistlib, sys
from pathlib import Path
def require230(info):
    for k,v in dict(CFBundleIdentifier='com.huaidj.toolbox.offline', CFBundleExecutable='HuaiDJ',
                    CFBundleShortVersionString='2.3.1', CFBundleVersion='23101',
                    HuaiDJReleaseTag='v2.3.1-preview.1',
                    LSMinimumSystemVersion='15.0', CFBundlePackageType='APPL').items():
        if info.get(k)!=v:
            raise ValueError(f'{k} requires {v!r}, found {info.get(k)!r}')
    if any(k.startswith('SU') for k in info):
        raise ValueError('No updater configuration in this candidate')
if __name__=='__main__':
    require230(plistlib.loads(Path(sys.argv[1]).read_bytes()))

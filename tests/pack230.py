"""Read back the macOS application actually unzipped and launched (2.3.1-preview.1)."""
from pathlib import Path
import json, platform, plistlib, hashlib, sys, zipfile, subprocess
from PIL import Image

unpacked, c, archive, proof = map(Path, sys.argv[1:])


def sha(f):
    with f.open('rb') as r:
        return hashlib.file_digest(r, 'sha256').hexdigest()


version = plistlib.loads((unpacked / 'Contents/Info.plist').read_bytes())
from version230 import require230
require230(version)
assert (proof / 'b03-preview.json').is_file()
assert version['NSHumanReadableCopyright'] == '© 2026 坏DJ'
assert version['CFBundleDisplayName'] == '坏DJ转换工具箱'
assert version['CFBundleName'] == '坏DJ转换工具箱'
arch = platform.machine()
files = {}
for name in ['MacOS/HuaiDJ', 'Helpers/HuaiDJ', 'Helpers/tools/huaidj-check', 'Helpers/tools/ffmpeg', 'Helpers/tools/ffprobe']:
    f = unpacked / 'Contents' / name
    assert sha(f) == sha(c / name) and f.stat().st_mode & 0o111
    subprocess.run(['lipo', str(f), '-verify_arch', arch], check=True)
    files[name] = sha(f)
with zipfile.ZipFile(archive) as z:
    assert not z.testzip()
for n in [1, 2]:
    frame = Image.open(proof / f'page-{n}.png').convert('RGB')
    scale = frame.width / 1180
    for j in range(3 if n == 1 else 2):
        x, y = round(54 * scale), round((66 + j * 66) * scale)
        crop = frame.crop((x, y, x + round(370 * scale), y + round(54 * scale)))
        assert sum(1 for a, b, c in crop.getdata() if max(a, b, c) > 125) > 45, (n, j, 'rows not rendered')
assert 'GUI PASS' in (proof / 'launch.txt').read_text()
assert (proof / 'parity230.json').is_file() and (proof / 'usb.txt').is_file()
assert (proof / 'quality04.json').is_file()
result = dict(arch=arch, version='2.3.1-preview.1', build=version['CFBundleVersion'], copyright=version['NSHumanReadableCopyright'], archive=archive.name,
              bytes=archive.stat().st_size, sha256=sha(archive), files=files, zipIntegrity=True,
              queuePixels=True, threeFeaturesOnly=True)
(proof / 'sealed.json').write_text(json.dumps(result, indent=2))
print('MAC RECEIPT', arch, result['sha256'], result['bytes'])

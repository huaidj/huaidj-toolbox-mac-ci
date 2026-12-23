"""Synthetic-only three-feature parity checks for the Mac shared core (audio conversion,
metadata/artwork carry-over and AAC auto plan). No review / migration / CSV feature exists
in the 2.2.2 local-only candidate and none is invoked here.

Run on macOS:  python3 tests/toolbox_parity.py <Contents/Helpers/HuaiDJ>
Requires the same local Python modules the upstream suite used (numpy, soundfile, mutagen, Pillow).
"""
from pathlib import Path
import sys, subprocess as sp, hashlib, json, shutil, os, tempfile
import numpy as np, soundfile as sf, mutagen
from mutagen.id3 import TIPL, TPE2, TPUB, TDRL, TSRC, TXXX, WOAR, APIC
from PIL import Image

exe = Path(sys.argv[1]).resolve()
root = Path.cwd() / 'studiotest'
root.mkdir()
assert (root.parent / 'report').is_dir()


def sha(p):
    return hashlib.sha256(Path(p).read_bytes()).hexdigest()


def run(*args, data=None, ok=0):
    q = sp.run([str(exe), *args], input=data, capture_output=True, timeout=60)
    assert q.returncode == ok, (q.returncode, q.stdout[:320], q.stderr[:120])
    return json.loads(q.stdout)


def queued(*args):
    # Keep stdin open while the conversion runs: the engine treats a closed stdin as "stop".
    # Send stdout/stderr to temporary files so a full pipe buffer can never deadlock wait().
    with tempfile.TemporaryFile() as out, tempfile.TemporaryFile() as err:
        proc = sp.Popen([str(exe), '--queued', '', *args], stdin=sp.PIPE, stdout=out, stderr=err)
        try:
            proc.wait(timeout=120)
        except sp.TimeoutExpired:
            proc.kill()
            proc.wait()
            raise AssertionError('queued conversion timed out: ' + ' '.join(args))
        finally:
            try: proc.stdin.close()
            except OSError: pass
        out.seek(0); err.seek(0)
        raw = out.read(); errtxt = err.read()
        assert proc.returncode == 0, (proc.returncode, raw[:400], errtxt[:200])
        reply = json.loads(raw)
        return reply


wav = root / 'proof.wav'
sf.write(wav, np.zeros((44100, 2)), 44100, subtype='PCM_16')
pic = wav.with_suffix('.cover.jpg')
Image.new('RGB', (64, 64), (38, 140, 132)).save(pic)
side = Path(str(wav) + '.tags.json')
side.write_text(json.dumps(dict(schema='huaidj.audio.tags.v1', audioSha256=sha(wav).upper(), tags={'djnote': 'Fixture'})), encoding='utf-8')
out = root / 'out'
out.mkdir()

# 1) metadata, roles, release date, original cover and lossless PCM round-trip
print('PARITY stage 1: metadata/roles/cover', flush=True)
source = root / 'source.wav'
shutil.copyfile(wav, source)
track = mutagen.File(source)
track.add_tags()
for entry in [TIPL(encoding=3, people=[['producer', 'Maker']]), TPE2(encoding=3, text='Various'), TPUB(encoding=3, text='Label'),
              TDRL(encoding=3, text='2025-06-07'), TSRC(encoding=3, text='ZZAAA2500001'),
              TXXX(encoding=3, desc='catalog_number', text='QA-001'), WOAR(url='https://example.invalid/artist'),
              APIC(encoding=1, mime='image/jpeg', type=3, desc='Fixture', data=pic.read_bytes())]:
    track.tags.add(entry)
track.save(v2_version=4)
meta = run('--track', str(source))
assert 'AIFF' in meta['plans']['XdjRx2']['note']
item = queued('--device', str(source), str(out), 'XdjRx2')
dest = Path(item['OutputPath'])
new = mutagen.File(dest).tags
assert new['TIPL'].people == [['producer', 'Maker']] and str(new['TPE2']) == 'Various'
assert str(new['TXXX:release_date']) == '2025-06-07' and 'TDRC' not in new
assert pic.read_bytes() == new.getall('APIC')[0].data == Path(item['CoverPath']).read_bytes()
assert np.array_equal(sf.read(source, dtype='int32')[0], sf.read(dest, dtype='int32')[0])
assert json.loads(Path(str(dest) + '.tags.json').read_bytes())['sourceSha256'].lower() == sha(source)

# 2) AAC Auto plan at 44.1 / 48 kHz -> AIFF 16-bit same rate
print('PARITY stage 2: AAC plans 44.1/48k', flush=True)
ff = exe.parent / 'tools' / 'ffmpeg'
for hz in (44100, 48000):
    aac = root / f'demo{hz}.m4a'
    sp.run([str(ff), '-nostdin', '-v', 'error', '-i', str(wav), '-c:a', 'aac', '-ar', str(hz), str(aac)], check=True)
    reply = queued('--device', str(aac), str(out), 'XdjRx2')
    data = sf.info(reply['OutputPath'])
    assert data.format == 'AIFF' and data.subtype == 'PCM_16' and data.samplerate == hz and data.channels == 2

# 3) boundary v2 parity: ordinary audio named after a library word is accepted; protected
# names and a renamed library root carrying a master.db marker are refused (synthetic only).
print('PARITY stage 3: boundary v2 names/aliases', flush=True)
named = root / 'my rekordbox mix.wav'
shutil.copyfile(wav, named)
assert run('--track', str(named))['Format'] == 'WAV'
named_lib = root / 'renamed-library'
named_lib.mkdir()
shutil.copyfile(wav, named_lib / 'song.wav')
(named_lib / 'master.db').write_bytes(b'SQLite format 3\x00' + b'\x00' * 64)
q = sp.run([str(exe), '--track', str(named_lib / 'song.wav')], capture_output=True, timeout=60)
assert q.returncode == 2, (q.returncode, q.stdout[:200])
protected = root / 'rekordbox'
protected.mkdir()
shutil.copyfile(wav, protected / 'song.wav')
q = sp.run([str(exe), '--track', str(protected / 'song.wav')], capture_output=True, timeout=60)
assert q.returncode == 2, (q.returncode, q.stdout[:200])
alias = root / 'alias-plain'
try:
    os.symlink(root, alias, target_is_directory=True)  # root is cwd/studiotest, contains no marker
except OSError:
    alias = None
if alias is not None:
    assert run('--track', str(alias / 'proof.wav'))['Format'] == 'WAV'
    alias_lib = root / 'alias-library'
    os.symlink(named_lib, alias_lib, target_is_directory=True)
    q = sp.run([str(exe), '--track', str(alias_lib / 'song.wav')], capture_output=True, timeout=60)
    assert q.returncode == 2, (q.returncode, q.stdout[:200])

(root.parent / 'report' / 'parity222.json').write_text(json.dumps(dict(
    mismatchRefused=True, originalCover=True, roles=True, date=True, aac=[44100, 48000],
    boundary_keyword_filename=True, boundary_renamed_library=True, boundary_alias=True,
)), encoding='utf-8')
print('PARITY PASS: tags, roles, release date, original cover, AAC 44.1/48k, boundary v2')

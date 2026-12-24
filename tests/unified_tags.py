#!/usr/bin/env python3
"""Synthetic regression for unified naming, metadata fallback and AIFF export checks."""
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path


def run(cmd, **kw):
    return subprocess.run(cmd, text=True, encoding="utf-8", errors="replace", capture_output=True, **kw)


def main():
    engine = Path(sys.argv[1]).resolve()
    tools = engine.parent / "tools"
    ffmpeg = tools / "ffmpeg"
    ffprobe = tools / "ffprobe"
    if not engine.exists():
        raise SystemExit(f"missing engine: {engine}")
    checks = 0
    with tempfile.TemporaryDirectory(prefix="huai-unified-") as tmp:
        root = Path(tmp)
        # 1) tagged 48k/24-bit WAV -> AIFF24: original filename and tags preserved
        wav = root / "艺人甲 - 歌名甲.wav"
        r = run([str(ffmpeg), "-nostdin", "-hide_banner", "-loglevel", "error", "-y",
                 "-f", "lavfi", "-i", "sine=frequency=440:duration=0.8", "-ar", "48000", "-ac", "2",
                 "-c:a", "pcm_s24le", "-metadata", "title=歌名甲", "-metadata", "artist=艺人甲",
                 "-metadata", "album=专辑甲", str(wav)])
        assert r.returncode == 0, r.stderr
        out = root / "out1"
        out.mkdir()
        r = run([str(engine), "--convert", str(wav), str(out), "Aiff24", "48000"])
        assert r.returncode == 0, (r.returncode, r.stdout, r.stderr)
        payload = json.loads(r.stdout)
        assert payload["Status"] == "成功", payload
        aiff = out / "艺人甲 - 歌名甲.aiff"
        assert aiff.exists(), list(out.iterdir())
        checks += 1
        meta = json.loads(run([str(ffprobe), "-v", "error", "-show_entries",
                               "format_tags=title,artist,album", "-of", "json", str(aiff)]).stdout)
        tags = meta.get("format", {}).get("tags", {})
        assert tags.get("title") == "歌名甲", tags
        assert tags.get("artist") == "艺人甲", tags
        assert tags.get("album") == "专辑甲", tags
        checks += 1
        # 2) untagged "Artist - Title.wav" -> AIFF16: artist/title derive from filename
        wav2 = root / "无标签艺人 - 无标签歌名.wav"
        r = run([str(ffmpeg), "-nostdin", "-hide_banner", "-loglevel", "error", "-y",
                 "-f", "lavfi", "-i", "sine=frequency=550:duration=0.6", "-ar", "44100", "-ac", "2",
                 "-c:a", "pcm_s16le", str(wav2)])
        assert r.returncode == 0, r.stderr
        out2 = root / "out2"
        out2.mkdir()
        r = run([str(engine), "--convert", str(wav2), str(out2), "Aiff16", "44100"])
        assert r.returncode == 0, (r.returncode, r.stdout, r.stderr)
        aiff2 = out2 / "无标签艺人 - 无标签歌名.aiff"
        assert aiff2.exists(), list(out2.iterdir())
        checks += 1
        meta = json.loads(run([str(ffprobe), "-v", "error", "-show_entries",
                               "format_tags=title,artist", "-of", "json", str(aiff2)]).stdout)
        tags = meta.get("format", {}).get("tags", {})
        assert tags.get("title") == "无标签歌名", tags
        assert tags.get("artist") == "无标签艺人", tags
        checks += 1
        # 3) quality gate: 16-bit 44.1k cannot be upsampled/expanded to 24-bit 96k
        out3 = root / "out3"
        out3.mkdir()
        r = run([str(engine), "--convert", str(wav2), str(out3), "Wav24", "96000"])
        assert r.returncode == 2, (r.returncode, r.stdout, r.stderr)
        payload = json.loads(r.stdout)
        assert payload["Status"] == "失败", payload
        assert not any(out3.iterdir()), list(out3.iterdir())
        checks += 1
        # 4) 24-bit preset refused for a 16-bit source without device automation
        r = run([str(engine), "--convert", str(wav2), str(out3), "Aiff24", "44100"])
        assert r.returncode == 2, (r.returncode, r.stdout, r.stderr)
        assert json.loads(r.stdout)["Status"] == "失败"
        checks += 1
    print(f"PASS unified naming/tag/AIFF/quality-gate checks: {checks}/{checks}")


if __name__ == "__main__":
    main()

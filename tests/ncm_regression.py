#!/usr/bin/env python3
"""Synthetic NCM regression: lazy header inspection, decode, AIFF output name and tags."""
import json
import subprocess
import sys
import tempfile
from pathlib import Path


def run(cmd):
    return subprocess.run(cmd, text=True, encoding="utf-8", errors="replace", capture_output=True)


def main():
    engine = Path(sys.argv[1]).resolve()
    tools = engine.parent / "tools"
    fixture = Path(__file__).resolve().parent / "fixtures" / "合成艺人 - 合成歌名.ncm"
    assert fixture.exists(), fixture
    checks = 0
    r = run([str(engine), "--track", str(fixture)])
    assert r.returncode == 0, (r.returncode, r.stdout, r.stderr)
    meta = json.loads(r.stdout)
    assert meta["Title"] == "合成歌名", meta
    assert meta["Artist"] == "合成艺人", meta
    assert meta["Album"] == "合成专辑", meta
    assert meta["Format"].startswith("NCM"), meta
    assert meta["SampleRate"] == 0 and meta.get("plans") == {}, meta
    checks += 1
    with tempfile.TemporaryDirectory(prefix="huai-ncm-") as tmp:
        out = Path(tmp)
        r = run([str(engine), "--convert", str(fixture), str(out), "Aiff16", "44100"])
        assert r.returncode == 0, (r.returncode, r.stdout, r.stderr)
        payload = json.loads(r.stdout)
        assert payload["Status"] == "成功", payload
        aiff = out / "合成艺人 - 合成歌名.aiff"
        assert aiff.exists(), list(out.iterdir())
        meta = json.loads(run([str(tools / "ffprobe"), "-v", "error", "-show_entries",
                               "format_tags=title,artist,album", "-of", "json", str(aiff)]).stdout)
        tags = meta.get("format", {}).get("tags", {})
        assert tags.get("title") == "合成歌名", tags
        assert tags.get("artist") == "合成艺人", tags
        assert tags.get("album") == "合成专辑", tags
        checks += 1
    print(f"PASS synthetic NCM lazy-inspect/decode/AIFF checks: {checks}/{checks}")


if __name__ == "__main__":
    main()

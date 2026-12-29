set -euo pipefail
source "$W/env.sh"
mode=$1
c="$W/$mode/HuaiDJ.app/Contents"
s="$W/$mode-qa";mkdir -p "$s/report"
out="$W/report/$mode";mkdir -p "$out"
cp -RX "$W/app/tests/quality04" "$s/"
d="$c/Helpers/tools/huaidj-check"
codesign --verify --deep --strict "$W/$mode/HuaiDJ.app"
python3 "$QA_ROOT/scripts/metadata.py" "$W/$mode/HuaiDJ.app"
arch=$([ "$mode" = arm ] && echo arm64 || echo x86_64)
python3 "$QA_ROOT/scripts/verify_tree.py" "$c" "$arch" shared
for file in "$d" "$c/MacOS/HuaiDJ" "$c/Helpers/HuaiDJ" "$c/Helpers/tools/ffmpeg" "$c/Helpers/tools/ffprobe" "$c/Frameworks/libHuaiAV-9.dylib";do
 test "$(lipo -archs "$file")" = "$arch"
 codesign --verify --strict "$file"
done
python3 - "$s/quality04/matrix.json" "$c/Resources/media-integrity.json" <<'PY'
import sys,json,pathlib
p=pathlib.Path(sys.argv[1]);m=json.loads(p.read_bytes())
m['decoders']['candidate']={k.split('/')[-1]:v.lower() for k,v in json.load(open(sys.argv[2]))['sha256'].items() if 'tools/' in k}
p.write_text(json.dumps(m))
PY
python3 "$QA_ROOT/scripts/alias.py" "$c" "$s/quality04/samples/intact.flac" >"$out/alias.json"
python3 "$s/quality04/check.py" "$d" "$(shasum -a 256 "$d"|cut -c1-64)" "$out/quality.json"
python3 "$QA_ROOT/scripts/gsm.py" "$c" > "$out/gsm.json"
(cd "$s" && python3 "$W/app/tests/toolbox_parity.py" "$c/Helpers/HuaiDJ")
cp "$s/report/parity230.json" "$out/"
python3 "$QA_ROOT/scripts/isolation.py" "$c" "$s/quality04/samples/intact.flac" >"$out/isolation.json"
echo "$arch PASS"

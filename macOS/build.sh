#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
export MACOSX_DEPLOYMENT_TARGET=13.0
arch="$(uname -m)"
case "$arch" in
  arm64|x86_64) ;;
  *) echo "Unsupported macOS build architecture: $arch" >&2; exit 1 ;;
esac
apple_target="${arch}-apple-macosx${MACOSX_DEPLOYMENT_TARGET}"
check_deployment() {
  python3 - "$1" "$arch" "$MACOSX_DEPLOYMENT_TARGET" <<'PY'
import pathlib, plistlib, struct, sys
app, arch, minimum = sys.argv[1:]
contents = pathlib.Path(app) / "Contents"
info = plistlib.loads((contents / "Info.plist").read_bytes())
if info.get("LSMinimumSystemVersion") != minimum:
    sys.exit("Info.plist deployment target mismatch")
image = (contents / "MacOS" / "HuaiDJ").read_bytes()
magic, cpu, _, kind, count, size = struct.unpack_from("<6I", image)
if (magic, cpu, kind) != (0xfeedfacf, {"arm64": 0x100000c, "x86_64": 0x1000007}[arch], 2):
    sys.exit("Expected a thin macOS executable for " + arch)
pos, end, versions = 32, 32 + size, []
for _ in range(count):
    cmd, length = struct.unpack_from("<II", image, pos)
    if length < 8 or pos + length > end or end > len(image):
        sys.exit("Invalid Mach-O load commands")
    if cmd == 0x32:  # LC_BUILD_VERSION
        if length < 24:
            sys.exit("Truncated LC_BUILD_VERSION")
        versions.append(struct.unpack_from("<II", image, pos + 8))
    pos += length
major, minor = map(int, minimum.split("."))
if pos != end or versions != [(1, (major << 16) | (minor << 8))]:
    sys.exit(f"Expected macOS {minimum} for {arch}, found {versions}")
print(f"Deployment target verified: {arch} macOS {minimum}")
PY
}
APP="$ROOT/dist/HuaiDJ.app"
C="$APP/Contents"
mkdir -p "$C/MacOS" "$C/Resources" "$C/Helpers/tools" verification/report verification/samples
exec > >(tee "$ROOT/verification/desktop.txt") 2>&1
uname -m
xcrun swiftc --version
run_limited(){
 seconds=$1; shift
 echo "== STAGE START $(date -u +%H:%M:%S) $*"
 "$@" &
 pid=$!
 n=0
 while kill -0 "$pid" 2>/dev/null && [ "$n" -lt "$seconds" ]; do sleep 1; n=$((n+1)); done
 if kill -0 "$pid" 2>/dev/null; then
  echo "== STAGE TIMEOUT after ${seconds}s: $*"
  kill -9 "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  return 124
 fi
 wait "$pid"; rc=$?
 echo "== STAGE END $(date -u +%H:%M:%S) rc=$rc $*"
 return $rc
}
cp macOS/Toolbox.icns "$C/Resources/Toolbox.icns"
cp -R macOS/Art "$C/Resources/"
cp macOS/USBPolicy.js macOS/NOTICES.md "$C/Resources/"
 printf '%s\n' '坏DJ转换工具箱 2.3.0  ·  © 2026 坏DJ' '⌘O 添加音频，⌥1 转换，⌥2 音质检测，⌥3 U 盘工具。' 'U 盘工具仅操作真实设备；请先备份并核对盘符、型号与容量。' '临时签名，未获 Apple 公证。' > "$C/Resources/Usage.txt"
cp engine/devices.json "$C/Resources/devices.json"
cat >"$C/Info.plist" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>HuaiDJ</string>
<key>CFBundleDisplayName</key><string>坏DJ转换工具箱</string>
<key>CFBundleName</key><string>坏DJ转换工具箱</string>
<key>CFBundleIdentifier</key><string>com.huaidj.toolbox.offline</string>
                <key>CFBundleShortVersionString</key><string>2.3.0</string>
                <key>CFBundleVersion</key><string>230</string>
<key>NSHumanReadableCopyright</key><string>© 2026 坏DJ</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>Toolbox</string>
<key>NSHighResolutionCapable</key><true/>
<key>LSMinimumSystemVersion</key><string>13.0</string>
</dict></plist>
XML
plutil -lint "$C/Info.plist"
COMMON=(macOS/Toolbox.swift macOS/Home.swift macOS/Model.swift macOS/DiskPanel.swift macOS/Volume.swift macOS/QualityBrief.swift)
xcrun clang -target "$apple_target" -Os -c macOS/FatLayout.c -o fat.o
xcrun clang -target "$apple_target" -Os -c macOS/Image.c -o image.o
xcrun clang -target "$apple_target" -Os -DFAKE_ONLY -c macOS/Image.c -o fake.o
xcrun swiftc -target "$apple_target" -swift-version 5 -parse-as-library -import-objc-header macOS/Media.h -framework IOKit -O "${COMMON[@]}" fat.o image.o -o "$C/MacOS/HuaiDJ"
# fix4: restore the local-only three-feature QA harness (queue, USB simulation, screenshots).
xcrun swiftc -target "$apple_target" -swift-version 5 -parse-as-library -import-objc-header macOS/Media.h -DQA "${COMMON[@]}" macOS/QueueTest.swift macOS/MediaTest.swift fat.o fake.o -o QATool
cargo build --manifest-path detector/Cargo.toml --locked --release -j2
cp detector/target/release/huaidj-check "$C/Helpers/tools/"
cp stage/HuaiDJ "$C/Helpers/"
cp stage/tools/ffmpeg stage/tools/ffprobe "$C/Helpers/tools/"
cp LICENSE "$C/Resources/"
for f in "$C/Helpers/HuaiDJ" "$C/Helpers/tools/huaidj-check"; do
 codesign --force --sign - "$f"
done
codesign --force --sign - "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
check_deployment "$APP"
(
 cd verification
 python3 ../tests/fixtures.py
)
D="$C/Helpers/tools/huaidj-check"
shasum -a 256 "$D" "$C/Helpers/tools/ffmpeg" "$C/Helpers/tools/ffprobe" "$C/Helpers/HuaiDJ" "$C/MacOS/HuaiDJ" > verification/report/tools.sha256
file "$D" "$C/MacOS/HuaiDJ" "$C/Helpers/HuaiDJ" > verification/report/native.txt
for exe in "$D" "$C/MacOS/HuaiDJ" "$C/Helpers/HuaiDJ" "$C/Helpers/tools/ffmpeg" "$C/Helpers/tools/ffprobe";do
 lipo "$exe" -verify_arch "$(uname -m)"
done
run_limited 300 python3 tests/quality04/check.py "$D" "$(shasum -a 256 "$D" | cut -d' ' -f1)" verification/report/quality04.json
# Probe the actual Swift queue implementation using a separate executable.
PROBE="$ROOT/Probe.app/Contents"
mkdir -p "$PROBE/MacOS"
cp "$C/Info.plist" "$PROBE/"
cp -R "$C/Resources" "$C/Helpers" "$PROBE/"
cp QATool "$PROBE/MacOS/HuaiDJ"
run_limited 180 "$PROBE/MacOS/HuaiDJ" "$ROOT/verification"
# Test the packaged executable in its final layout, not the developer's working copy.
(
 cd verification
 run_limited 600 python3 -u ../tests/toolbox_parity.py "$C/Helpers/HuaiDJ"
 for suite in RC4 WmaCheck matrix; do
   run_limited 600 python3 -u "../tests/$suite.py" "$C/Helpers/HuaiDJ"
 done
)
(
 cd dist
 printf '%s\n' '坏DJ转换工具箱 · © 2026 坏DJ' '未获 Apple 公证。只写新文件，保留原件。' '按 Command + O 添加音频。Option + 1 转换，Option + 2 检测。' '停止后会保留已完成项。标签和封面可能随格式而变化。' '本机批次报告包含路径。分享报告前请遮盖个人信息。' > 使用说明.txt
 ditto -c -k --keepParent HuaiDJ.app HuaiDJ-macOS-"$(uname -m)".zip
 shasum -a 256 *.zip | tee ../verification/report/archive.sha256
 mkdir -p "$RUNNER_TEMP/ToolboxCheck"
 ditto -x -k HuaiDJ-macOS-"$(uname -m)".zip "$RUNNER_TEMP/ToolboxCheck"
 codesign --verify --deep --strict "$RUNNER_TEMP/ToolboxCheck/HuaiDJ.app"
check_deployment "$RUNNER_TEMP/ToolboxCheck/HuaiDJ.app"
 xcrun swift ../macOS/LaunchCheck.swift "$RUNNER_TEMP/ToolboxCheck/HuaiDJ.app" | tee ../verification/report/launch.txt
 run_limited 180 python3 ../tests/pack222.py "$RUNNER_TEMP/ToolboxCheck/HuaiDJ.app" "$C" HuaiDJ-macOS-"$(uname -m)".zip ../verification/report
)

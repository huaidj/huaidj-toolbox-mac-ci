#!/bin/bash
set -euo pipefail
cd -P "$(dirname "$0")/.."
ROOT="$PWD"
export MACOSX_DEPLOYMENT_TARGET=15.0
export MEDIA_LAYOUT="${MEDIA_LAYOUT:-static}" QA_ROOT="${QA_ROOT:-$ROOT/preview}"
export FIXTURE_FFMPEG="${FIXTURE_FFMPEG:-$(command -v ffmpeg)}"
case "$(uname -m)" in
 arm64) label=Apple-Silicon ;;
 x86_64) label=Intel ;;
 *) exit 2 ;;
esac
archive="HuaiDJ-Toolbox-2.3.1-preview.1-Mac-$label.zip"
python3 "$QA_ROOT/scripts/verify_tree.py" "$ROOT/stage" "$(uname -m)" "$MEDIA_LAYOUT"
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
cp -X macOS/Toolbox.icns "$C/Resources/Toolbox.icns"
cp -RX macOS/Art "$C/Resources/"
cp -X macOS/USBPolicy.js macOS/NOTICES.md "$C/Resources/"
 printf '%s\n' '坏DJ转换工具箱 2.3.1 Preview 1  ·  © 2026 坏DJ' '⌘O 添加音频，⌥1 转换，⌥2 音质检测，⌥3 U 盘工具。' '隔离测试，禁止使用真实设备。' '临时签名，未获 Apple 公证。' > "$C/Resources/Usage.txt"
cp -X engine/devices.json "$C/Resources/devices.json"
cat >"$C/Info.plist" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>HuaiDJ</string>
<key>CFBundleDisplayName</key><string>坏DJ转换工具箱</string>
<key>CFBundleName</key><string>坏DJ转换工具箱</string>
<key>CFBundleIdentifier</key><string>com.huaidj.toolbox.offline</string>
                <key>CFBundleShortVersionString</key><string>2.3.1</string>
<key>HuaiDJReleaseTag</key><string>v2.3.1-preview.1</string>
                <key>CFBundleVersion</key><string>23101</string>
<key>NSHumanReadableCopyright</key><string>© 2026 坏DJ</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>Toolbox</string>
<key>NSHighResolutionCapable</key><true/>
<key>LSMinimumSystemVersion</key><string>15.0</string>
</dict></plist>
XML
plutil -lint "$C/Info.plist"
python3 tests/version230.py "$C/Info.plist"
COMMON=(macOS/ReleaseCheck.swift macOS/UpdateMenu.swift macOS/Toolbox.swift macOS/Home.swift macOS/Model.swift macOS/DiskPanel.swift macOS/Volume.swift macOS/VirtualLayout.swift macOS/QualityBrief.swift)
xcrun clang -Os -c macOS/FatLayout.c -o fat.o
xcrun clang -Os -DFAKE_ONLY -c macOS/Image.c -o fake.o
xcrun swiftc -DSIMULATED_USB -target "$(uname -m)-apple-macosx15.0" -swift-version 5 -parse-as-library -import-objc-header macOS/Media.h -framework IOKit -O "${COMMON[@]}" fat.o fake.o -o "$C/MacOS/HuaiDJ"
# fix4: restore the local-only three-feature QA harness (queue, USB simulation, screenshots).
xcrun swiftc -DSIMULATED_USB -target "$(uname -m)-apple-macosx15.0" -swift-version 5 -parse-as-library -import-objc-header macOS/Media.h -DQA "${COMMON[@]}" macOS/QueueTest.swift macOS/MediaTest.swift macOS/B03Preview.swift macOS/B04Test.swift fat.o fake.o -o QATool
cargo build --manifest-path detector/Cargo.toml --locked --release -j2
cp -X detector/target/release/huaidj-check "$C/Helpers/tools/"
cp -X stage/Helpers/HuaiDJ "$C/Helpers/"
cp -X stage/Helpers/tools/ffmpeg stage/Helpers/tools/ffprobe "$C/Helpers/tools/"
cp -RX stage/Resources/. "$C/Resources/"
if [[ "$MEDIA_LAYOUT" == shared ]];then cp -RX stage/Frameworks "$C/"; fi
cp -X LICENSE "$C/Resources/"
python3 "$QA_ROOT/scripts/metadata.py" "$APP"
for f in "$C/Helpers/HuaiDJ" "$C/Helpers/tools/huaidj-check"; do
 codesign --force --sign - "$f"
done
codesign --force --sign - "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
(
 cd verification
 python3 ../tests/fixtures.py
)
D="$C/Helpers/tools/huaidj-check"
shasum -a 256 "$D" "$C/Helpers/tools/ffmpeg" "$C/Helpers/tools/ffprobe" "$C/Helpers/HuaiDJ" "$C/MacOS/HuaiDJ" > verification/report/tools.sha256
if [[ "$MEDIA_LAYOUT" == shared ]];then shasum -a 256 "$C/Frameworks/libHuaiAV-9.dylib" >> verification/report/tools.sha256; fi
file "$D" "$C/MacOS/HuaiDJ" "$C/Helpers/HuaiDJ" > verification/report/native.txt
for exe in "$D" "$C/MacOS/HuaiDJ" "$C/Helpers/HuaiDJ" "$C/Helpers/tools/ffmpeg" "$C/Helpers/tools/ffprobe";do
 lipo "$exe" -verify_arch "$(uname -m)"
done
run_limited 300 python3 tests/quality04/check.py "$D" "$(shasum -a 256 "$D" | cut -d' ' -f1)" verification/report/quality04.json
# Probe the actual Swift queue implementation using a separate executable.
PROBE="$ROOT/Probe.app/Contents"
mkdir -p "$PROBE/MacOS"
cp -X "$C/Info.plist" "$PROBE/"
cp -RX "$C/Resources" "$C/Helpers" "$PROBE/"
if [[ "$MEDIA_LAYOUT" == shared ]];then cp -RX "$C/Frameworks" "$PROBE/"; fi
cp -X QATool "$PROBE/MacOS/HuaiDJ"
run_limited 180 "$PROBE/MacOS/HuaiDJ" "$ROOT/verification"
# Test the packaged executable in its final layout, not the developer's working copy.
(
 cd verification
 run_limited 600 python3 -u ../tests/toolbox_parity.py "$C/Helpers/HuaiDJ"
 for suite in unified_tags RC4 WmaCheck matrix; do
   run_limited 600 python3 -u "../tests/$suite.py" "$C/Helpers/HuaiDJ"
 done
)
(
 cd dist
 printf '%s\n' '坏DJ转换工具箱 · © 2026 坏DJ' '预览版，未公证。只写新文件，保留原件。' '按 Command + O 添加音频。Option + 1 转换，Option + 2 检测。' '停止后会保留已完成项。标签和封面可能随格式而变化。' '本机批次报告包含路径。U 盘功能只使用虚拟设备。' > 使用说明.txt
 python3 "$QA_ROOT/scripts/metadata.py" "$APP"
 codesign --verify --deep --strict "$APP"
 ditto -c -k --keepParent HuaiDJ.app "$archive"
 shasum -a 256 *.zip | tee ../verification/report/archive.sha256
 mkdir -p "$RUNNER_TEMP/ToolboxCheck"
 ditto -x -k "$archive" "$RUNNER_TEMP/ToolboxCheck"
 python3 "$QA_ROOT/scripts/metadata.py" "$RUNNER_TEMP/ToolboxCheck/HuaiDJ.app"
 codesign --verify --deep --strict "$RUNNER_TEMP/ToolboxCheck/HuaiDJ.app"
 python3 ../tests/version230.py "$RUNNER_TEMP/ToolboxCheck/HuaiDJ.app/Contents/Info.plist"
 python3 "$QA_ROOT/scripts/verify_tree.py" "$RUNNER_TEMP/ToolboxCheck/HuaiDJ.app/Contents" "$(uname -m)" "$MEDIA_LAYOUT" "$ROOT/stage/Resources/media-integrity.json"
 xcrun swift ../macOS/LaunchCheck.swift "$RUNNER_TEMP/ToolboxCheck/HuaiDJ.app" | tee ../verification/report/launch.txt
 run_limited 180 python3 ../tests/pack230.py "$RUNNER_TEMP/ToolboxCheck/HuaiDJ.app" "$C" "$archive" ../verification/report
)

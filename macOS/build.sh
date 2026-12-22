#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
export MACOSX_DEPLOYMENT_TARGET=13.0
APP="$ROOT/dist/HuaiDJ.app"
C="$APP/Contents"
mkdir -p "$C/MacOS" "$C/Resources" "$C/Helpers/tools" verification/report verification/samples
exec > >(tee "$ROOT/verification/desktop.txt") 2>&1
uname -m
xcrun swiftc --version
cp macOS/Toolbox.icns "$C/Resources/Toolbox.icns"
cp engine/devices.json "$C/Resources/devices.json"
cat >"$C/Info.plist" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>HuaiDJ</string>
<key>CFBundleDisplayName</key><string>坏DJ工具箱</string>
<key>CFBundleName</key><string>坏DJ工具箱</string>
<key>CFBundleIdentifier</key><string>com.huaidj.toolbox.offline</string>
<key>CFBundleShortVersionString</key><string>1.1.0</string>
<key>CFBundleVersion</key><string>2</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>Toolbox</string>
<key>NSHighResolutionCapable</key><true/>
<key>LSMinimumSystemVersion</key><string>13.0</string>
</dict></plist>
XML
plutil -lint "$C/Info.plist"
xcrun swiftc -swift-version 5 -parse-as-library -O macOS/Toolbox.swift -o "$C/MacOS/HuaiDJ"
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
(
 cd verification
 python ../tests/fixtures.py
 python ../tests/quality.py "$C/Helpers/tools/huaidj-check"
)
# Probe the actual Swift queue implementation using a separate executable.
PROBE="$ROOT/Probe.app/Contents"
mkdir -p "$PROBE/MacOS"
cp "$C/Info.plist" "$PROBE/"
cp -R "$C/Resources" "$C/Helpers" "$PROBE/"
xcrun swiftc -swift-version 5 -D QA -parse-as-library macOS/Toolbox.swift macOS/QueueTest.swift -o "$PROBE/MacOS/HuaiDJ"
"$PROBE/MacOS/HuaiDJ" "$ROOT/verification"
# Test the packaged executable in its final layout, not the developer's working copy.
(
 cd verification
 for suite in RC4 WmaCheck matrix; do
  python -u "../tests/$suite.py" "$C/Helpers/HuaiDJ"
 done
)
(
 cd dist
 printf '%s\n' 'HuaiDJ · 坏DJ工具箱' '个人测试版，未公证。只写新文件，保留原件。' '按 Command + O 添加音频。Option + 1 转换，Option + 2 检测。' '停止后会保留已完成项。标签和封面可能随格式而变化。' '本机批次报告包含路径。仅供本人测试使用，不要对外分发。' > 使用说明.txt
 ditto -c -k --keepParent HuaiDJ.app HuaiDJ-macOS-"$(uname -m)".zip
 shasum -a 256 *.zip
)

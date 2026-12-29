#!/bin/bash
# Build a new GUI. Reuse only the exact B05R helpers, licenses and resources.
set -euo pipefail
export MACOSX_DEPLOYMENT_TARGET=15.0
test "$(uname -s)" = Darwin
src=$(cd "$(dirname "$0")/.." && pwd -P)
cd "$src"
test -z "$(git status --porcelain)"
sha=$(git rev-parse HEAD)
seed=$1
cpu=$2
case "$cpu" in
 arm64) mode=arm; label=Apple-Silicon; hash=0e20d009567be86afa28bc0d80ebf28d6544eed24beb0b541982c969108d904d ;;
 x86_64) mode=Intel; label=Intel; hash=5b648633889947aedec3f21f8d3f4d2dcc6b9a7e5e7b43db4c66c25de05ee378 ;;
 *) exit 2 ;;
esac
test "$(shasum -a 256 "$seed" | cut -c1-64)" = "$hash"
export W=$(mktemp -d /private/tmp/HuaiDJ-P231.XXXXXX)
echo "Workspace $W"
mkdir -p "$W"/{app,report,tmp,new/HuaiDJ.app/Contents/MacOS}
git archive "$sha" | tar xf - -C "$W/app"
ditto -x -k "$seed" "$W/seed"
export QA_ROOT="$W/app/preview" TMPDIR="$W/tmp/" PYTHONDONTWRITEBYTECODE=1
export FIXTURE_FFMPEG=$(command -v ffmpeg)
test -x "$FIXTURE_FFMPEG"
touch "$W/env.sh"
cd "$W/app"
base="$W/seed/HuaiDJ.app"
codesign --verify --deep --strict "$base"
python3 "$QA_ROOT/scripts/metadata.py" "$base"
python3 "$QA_ROOT/scripts/verify_tree.py" "$base/Contents" "$cpu" shared
app="$W/new/HuaiDJ.app"
c="$app/Contents"
cp -RX "$base"/Contents/{Frameworks,Helpers,Resources} "$c/"
cp -RX "$c" stage
python3 "$QA_ROOT/scripts/fixtures.py"
sed -n '/^<?xml/,/^<\/dict><\/plist>/p' macOS/build.sh > "$c/Info.plist"
plutil -lint "$c/Info.plist"
python3 tests/version230.py "$c/Info.plist"
printf '%s\n' '坏DJ转换工具箱 2.3.1 Preview 1 · © 2026 坏DJ' '⌘O 添加音频，⌥1 转换，⌥2 音质检测，⌥3 U 盘工具。' 'U 盘仅模拟，未公证。更新检查可关闭，仅手动下载。' "$sha" > "$c/Resources/Usage.txt"
xcrun clang -arch "$cpu" -Os -c macOS/FatLayout.c -o fat.o
xcrun clang -arch "$cpu" -Os -DFAKE_ONLY -c macOS/Image.c -o fake.o
common=(-module-cache-path "$W/modules" -target "$cpu-apple-macosx15.0" -swift-version 5 -parse-as-library)
xcrun swiftc "${common[@]}" macOS/ReleaseCheck.swift tests/ReleaseCheckTest.swift -o "$W/update-check"
"$W/update-check" | tee "$W/report/updates.txt"
xcrun swiftc "${common[@]}" -DSIMULATED_USB -import-objc-header macOS/Media.h -framework IOKit -O macOS/{Toolbox,ReleaseCheck,UpdateMenu,Home,Model,DiskPanel,Volume,VirtualLayout,QualityBrief}.swift fat.o fake.o -o "$c/MacOS/HuaiDJ"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
python3 "$QA_ROOT/scripts/metadata.py" "$app"
tag=$(plutil -extract HuaiDJReleaseTag raw "$c/Info.plist")
test "$tag" = v2.3.1-preview.1
zip="$W/HuaiDJ-Toolbox-${tag#v}-Mac-$label.zip"
ditto -c -k --keepParent "$app" "$zip"
ditto -x -k "$zip" "$W/$mode"
tested="$W/$mode/HuaiDJ.app"
python3 tests/version230.py "$tested/Contents/Info.plist"
for name in Frameworks Helpers; do diff -qr "$base/Contents/$name" "$tested/Contents/$name"; done
bash preview/scripts/test.sh "$mode"
bash preview/scripts/qa.sh "$mode" | tee "$W/report/queue.txt"
grep -q 'UPDATE QUEUE PASS' "$W/report/queue.txt"
grep -q '^USB CAPACITY PASS' "$W/report/queue.txt"
grep -q '^QUEUE PASS:' "$W/report/queue.txt"
(cd "$W/$mode-qa" && for suite in unified_tags WmaCheck; do
 python3 "$W/app/tests/$suite.py" "$tested/Contents/Helpers/HuaiDJ"
done)
xcrun swift preview/scripts/BackgroundLaunch.swift "$tested" | tee "$W/report/launch.txt"
printf '%s\n' "$sha" "$cpu" "$(uname -m)" "$tag" > "$W/report/build.txt"
shasum -a 256 "$zip" | tee "$W/report/SHA256SUMS"
wc -c "$zip"

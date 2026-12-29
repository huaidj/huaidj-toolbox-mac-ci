set -eo pipefail
source "$W/env.sh"
cd "$W/app"
mode=$1
a=$([ "$mode" = arm ] && echo arm64 || echo x86_64)
t="$W/qa-$mode"
mkdir -p "$t"/{report,samples,modules}
cd "$t"
python3 "$W/app/tests/fixtures.py"
cd "$W/app"
xcrun clang -arch "$a" -Os -c macOS/FatLayout.c -o "$t/fat.o"
xcrun clang -arch "$a" -Os -DFAKE_ONLY -c macOS/Image.c -o "$t/fake.o"
xcrun swiftc -module-cache-path "$t/modules" -DSIMULATED_USB -target "$a-apple-macosx15.0" -swift-version 5 -parse-as-library -import-objc-header macOS/Media.h -DQA macOS/{Toolbox,ReleaseCheck,UpdateMenu,Home,Model,DiskPanel,Volume,VirtualLayout,QualityBrief,QueueTest,MediaTest,B03Preview,B04Test}.swift "$t/fat.o" "$t/fake.o" -o "$t/QATool"
c="$W/$mode/HuaiDJ.app/Contents"
dest="$t/Probe.app/Contents"
mkdir -p "$dest/MacOS"
cp -RX "$c/Info.plist" "$c/Resources" "$c/Helpers" "$c/Frameworks" "$dest/"
cp -X "$t/QATool" "$dest/MacOS/HuaiDJ"
codesign --force --sign - "$t/Probe.app"
codesign --verify --deep --strict "$t/Probe.app"
ulimit -c 0
"$dest/MacOS/HuaiDJ" "$t"
python3 "$QA_ROOT/scripts/layout_check.py" "$t/report/b04-layouts.json"

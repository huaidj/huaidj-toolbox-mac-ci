#!/bin/bash
# Build the isolated integration QA app and its health/Sparkle fixture bundles.
# All outputs live under test-results/ (never committed). Test trust keys are created only
# at QA runtime under /private/tmp and are never embedded here.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
FW="$ROOT/vendor/sparkle/2.11.2/Sparkle.framework"
OUT="$ROOT/test-results"
FIX="$OUT/fixtures"
QA_APP="$OUT/UpdateBundleIntegrationQA.app"
[ -x "$FW/Versions/B/Sparkle" ] || { echo "ERROR: official Sparkle framework missing at $FW" >&2; exit 1; }
mkdir -p "$FIX" "$OUT"

swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos15.0" \
  "$ROOT/source/macOS/UpdateHealthProbe.swift" \
  "$ROOT/tests/HealthFixtureMain.swift" \
  -o "$FIX/HealthFixture"

"$ROOT/tests/build_sparkle_host_fixture.sh" "$FIX/SparkleHostFixture.app"

STAGE="$(mktemp -d /private/tmp/huaidj-int-qa-build.XXXXXX)"
trap 'rm -rf "$STAGE"' EXIT
BUILD_QA="$STAGE/UpdateBundleIntegrationQA.app"
mkdir -p "$BUILD_QA/Contents/MacOS" "$BUILD_QA/Contents/Frameworks" "$BUILD_QA/Contents/Resources"
/usr/bin/ditto --norsrc --noextattr "$FW" "$BUILD_QA/Contents/Frameworks/Sparkle.framework"
cat > "$BUILD_QA/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>club.huaidj.qa.updatebundleintegration</string>
<key>CFBundleName</key><string>UpdateBundleIntegrationQA</string>
<key>CFBundleExecutable</key><string>UpdateBundleIntegrationQA</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleShortVersionString</key><string>2.31.1</string>
<key>CFBundleVersion</key><string>23101.8</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
</dict></plist>
PLIST

swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos15.0" \
  -F "$ROOT/vendor/sparkle/2.11.2" -framework Sparkle -framework AppKit \
  -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  "$ROOT/source/macOS/UpdateSecurity.swift" \
  "$ROOT/source/macOS/UpdateLease.swift" \
  "$ROOT/source/macOS/UpdateTransaction.swift" \
  "$ROOT/source/macOS/UpdateBundleAdapter.swift" \
  "$ROOT/source/macOS/SparkleIntegration.swift" \
  "$ROOT/source/macOS/UpdateSecurityBridge.swift" \
  "$ROOT/source/macOS/UpdateHealthProbe.swift" \
  "$ROOT/tests/UpdateSecurityQASupport.swift" \
  "$ROOT/tests/UpdateBundleIntegrationQATests.swift" \
  "$ROOT/tests/UpdateBundleIntegrationQAMain.swift" \
  -o "$BUILD_QA/Contents/MacOS/UpdateBundleIntegrationQA"

/usr/bin/xattr -cr "$BUILD_QA"
/usr/bin/codesign --force --sign - "$BUILD_QA" >/dev/null
/usr/bin/codesign --verify --deep --strict "$BUILD_QA"
rm -rf "$QA_APP"
mkdir -p "$(dirname "$QA_APP")"
/usr/bin/ditto --norsrc --noextattr "$BUILD_QA" "$QA_APP"
/usr/bin/codesign --verify --deep --strict "$QA_APP"
echo "Built ad-hoc test QA app $QA_APP and fixtures under $FIX"

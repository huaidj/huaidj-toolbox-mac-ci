#!/bin/bash
# Build a tiny isolated host app fixture that links and embeds the official Sparkle 2.11.2
# framework. It is TEST-ONLY (ad-hoc signed) and its Info.plist carries no production trust;
# UpdateBundleIntegrationQA generates a temporary Ed25519 key at run time and rewrites the
# fixture Info.plist under /private/tmp before invoking the real SPUUpdater.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:-$ROOT/test-results/fixtures/SparkleHostFixture.app}"
FW="$ROOT/vendor/sparkle/2.11.2/Sparkle.framework"
[ -x "$FW/Versions/B/Sparkle" ] || { echo "ERROR: official Sparkle framework missing at $FW" >&2; exit 1; }

STAGE="$(mktemp -d /private/tmp/huaidj-sparkle-fixture-build.XXXXXX)"
trap 'rm -rf "$STAGE"' EXIT
BUILD_OUT="$STAGE/SparkleHostFixture.app"
mkdir -p "$BUILD_OUT/Contents/MacOS" "$BUILD_OUT/Contents/Frameworks" "$BUILD_OUT/Contents/Resources"
/usr/bin/ditto --norsrc --noextattr "$FW" "$BUILD_OUT/Contents/Frameworks/Sparkle.framework"
cat > "$BUILD_OUT/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>club.huaidj.qa.sparklehost</string>
<key>CFBundleName</key><string>SparkleHostFixture</string>
<key>CFBundleDisplayName</key><string>Sparkle Host Fixture (test only)</string>
<key>CFBundleExecutable</key><string>SparkleHostFixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleShortVersionString</key><string>2.31.1</string>
<key>CFBundleVersion</key><string>23101.8</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>SUFeedURL</key><string>https://127.0.0.1:9/updates/stable/appcast.xml</string>
<key>SUPublicEDKey</key><string></string>
<key>HuaiDJUpdateChannel</key><string>stable</string>
<key>SUAllowsAutomaticUpdates</key><string>NO</string>
<key>SUAutomaticallyUpdate</key><string>NO</string>
<key>SUEnableAutomaticChecks</key><string>NO</string>
<key>SUVerifyUpdateBeforeExtraction</key><string>YES</string>
<key>SUAllowsInsecureUpdates</key><string>NO</string>
<key>SURequireFeedBundleIdentifier</key><true/>
<key>SURequireSignedFeed</key><true/>
<key>SUSignedFeedFailureExpirationInterval</key><integer>0</integer>
</dict></plist>
PLIST

swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos15.0" \
  -F "$ROOT/vendor/sparkle/2.11.2" -framework Sparkle -framework AppKit \
  -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  "$ROOT/source/macOS/UpdateSecurity.swift" \
  "$ROOT/source/macOS/SparkleIntegration.swift" \
  "$ROOT/tests/SparkleHostFixtureMain.swift" \
  -o "$BUILD_OUT/Contents/MacOS/SparkleHostFixture"

/usr/bin/xattr -cr "$BUILD_OUT"
/usr/bin/codesign --force --sign - "$BUILD_OUT" >/dev/null
/usr/bin/codesign --verify --deep --strict "$BUILD_OUT"
rm -rf "$OUT"
mkdir -p "$(dirname "$OUT")"
/usr/bin/ditto --norsrc --noextattr "$BUILD_OUT" "$OUT"
/usr/bin/codesign --verify --deep --strict "$OUT"
echo "Built ad-hoc test fixture $OUT with embedded Sparkle 2.11.2"

#!/bin/bash
# Build the real SwiftUI host app bundle, linking and embedding the official Sparkle 2.11.2
# framework. The framework is an untracked local dependency under vendor/sparkle/2.11.2.
#
# Usage:
#   tests/build_host_app.sh [output.app]
# Env:
#   HUAIDJ_INFO_PLIST       Info.plist to embed (default source/macOS/Info.plist; fails closed for
#                           updates unless a release injects real signed trust + install paths).
#   HUAIDJ_CODESIGN_IDENTITY  codesign identity. Default "-" = ad-hoc TEST-ONLY signature. A
#                           production build MUST set a Developer ID Application identity,
#                           notarize and staple separately; this script never claims that.
#   HUAIDJ_RELEASE_BUILD=1  Refuse ad-hoc signing (production signing material must be supplied).
#   SPARKLE_FRAMEWORK       override framework path (must be official Sparkle >= 2.9).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:-$ROOT/test-results/HuaiDJToolbox.app}"
FW="${SPARKLE_FRAMEWORK:-$ROOT/vendor/sparkle/2.11.2/Sparkle.framework}"
PLIST="${HUAIDJ_INFO_PLIST:-$ROOT/source/macOS/Info.plist}"
IDENTITY="${HUAIDJ_CODESIGN_IDENTITY:--}"

if [ ! -x "$FW/Versions/B/Sparkle" ] || [ ! -f "$FW/Versions/B/Resources/Info.plist" ]; then
  echo "ERROR: official Sparkle framework missing at $FW (vendored dependency is local-only)" >&2
  exit 1
fi
SPARKLE_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$FW/Versions/B/Resources/Info.plist")"
if [ "$SPARKLE_VERSION" != "2.11.2" ]; then
  echo "ERROR: expected Sparkle 2.11.2, found $SPARKLE_VERSION" >&2
  exit 1
fi
if [ "${HUAIDJ_RELEASE_BUILD:-0}" = "1" ] && [ "$IDENTITY" = "-" ]; then
  echo "ERROR: release build requires HUAIDJ_CODESIGN_IDENTITY=Developer ID Application: ..." >&2
  exit 1
fi
case "$OUT" in
  /*) ;;
  *) OUT="$PWD/$OUT" ;;
esac
case "$OUT" in
  /Applications/*|"$HOME/Applications"/*)
    echo "ERROR: refusing to build into the user Applications directory" >&2; exit 1;;
esac

# Build and sign in /private/tmp: this worktree may live under FileProvider, which attaches
# FinderInfo xattrs to nested Sparkle bundles and makes codesign reject them as detritus.
# The finished signed bundle is copied back with extended attributes stripped.
STAGE="$(mktemp -d /private/tmp/huaidj-host-build.XXXXXX)"
trap 'rm -rf "$STAGE"' EXIT
BUILD_OUT="$STAGE/$(basename "$OUT")"
mkdir -p "$BUILD_OUT/Contents/MacOS" "$BUILD_OUT/Contents/Frameworks" "$BUILD_OUT/Contents/Resources"
/usr/bin/ditto --norsrc --noextattr "$FW" "$BUILD_OUT/Contents/Frameworks/Sparkle.framework"
cp "$PLIST" "$BUILD_OUT/Contents/Info.plist"

# Compile every host source file, including the real Sparkle manual bridge and health probe.
swiftc -O -swift-version 5 \
  -target "$(uname -m)-apple-macos15.0" \
  -F "$ROOT/vendor/sparkle/2.11.2" -framework Sparkle -framework SwiftUI -framework AppKit \
  -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  "$ROOT"/source/macOS/*.swift \
  -o "$BUILD_OUT/Contents/MacOS/HuaiDJToolbox"

# Sign inside-out. Ad-hoc is for isolated local tests only; production requires Developer ID,
# Hardened Runtime, notarization and stapling (NOT_RUN on this machine).
/usr/bin/xattr -cr "$BUILD_OUT"
if [ "$IDENTITY" = "-" ]; then
  /usr/bin/codesign --force --sign - "$BUILD_OUT" >/dev/null
else
  sign_one() {
    /usr/bin/codesign --force --options runtime --timestamp --sign "$IDENTITY" "$1" >/dev/null
  }
  B="$BUILD_OUT/Contents/Frameworks/Sparkle.framework/Versions/B"
  for xpc in "$B"/XPCServices/*.xpc; do [ -e "$xpc" ] && sign_one "$xpc"; done
  [ -e "$B/Updater.app" ] && sign_one "$B/Updater.app"
  [ -e "$B/Autoupdate" ] && sign_one "$B/Autoupdate"
  [ -e "$B/Updater.app/Contents/MacOS/Updater" ] && sign_one "$B/Updater.app/Contents/MacOS/Updater"
  sign_one "$BUILD_OUT/Contents/Frameworks/Sparkle.framework"
  sign_one "$BUILD_OUT"
fi

# Verify the canonical signed artifact before leaving /private/tmp.
/usr/bin/codesign --verify --deep --strict "$BUILD_OUT"
rm -rf "$OUT"
mkdir -p "$(dirname "$OUT")"
/usr/bin/ditto --norsrc --noextattr "$BUILD_OUT" "$OUT"
# FileProvider-backed worktrees may attach FinderInfo after ditto. Strip only that copy
# artifact (never signatures) and re-verify the delivered bundle, retrying briefly if the
# file provider re-attaches it asynchronously.
verified=0
for _ in 1 2 3 4 5 6 7 8 9 10; do
  xattr -dr com.apple.FinderInfo "$OUT" 2>/dev/null || true
  if /usr/bin/codesign --verify --deep --strict "$OUT" >/dev/null 2>&1; then
    verified=1
    break
  fi
  sleep 0.5
done
if [ "$verified" != 1 ]; then
  /usr/bin/codesign --verify --deep --strict "$OUT"
  exit 1
fi
echo "Built $OUT (Sparkle $SPARKLE_VERSION, identity=$IDENTITY)"

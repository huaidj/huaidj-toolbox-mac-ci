#!/bin/bash
# Reproducible offline Sparkle 2.11.2 real-framework compile + EdDSA signature-chain QA.
# Temporary Ed25519 test key is created ONLY under /private/tmp and removed by trap; it is
# never written into the worktree, production code, or Keychain. Nothing is installed.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
SP="$ROOT/vendor/sparkle/2.11.2"
TARBALL="$ROOT/vendor/sparkle/Sparkle-2.11.2.tar.xz"
EXPECTED_SHA="5bf1bedbee125ed4de7fa2499969976ba5bd8e2a5bd0c2e3a6ad8757178ac528"
mkdir -p vendor/sparkle
if [ ! -f "$SP/Sparkle.framework/Versions/B/Headers/Sparkle.h" ]; then
  if [ ! -f "$TARBALL" ]; then
    curl -fSL -o "$TARBALL" https://github.com/sparkle-project/Sparkle/releases/download/2.11.2/Sparkle-2.11.2.tar.xz
  fi
  mkdir -p "$SP"
  tar -xf "$TARBALL" -C "$SP"
fi
ACTUAL_SHA="$(shasum -a 256 "$TARBALL" | awk '{print $1}')"
[ "$ACTUAL_SHA" = "$EXPECTED_SHA" ] || { echo "Sparkle tarball SHA256 mismatch: $ACTUAL_SHA"; exit 1; }
echo "Sparkle tarball SHA256 verified: $ACTUAL_SHA"
mkdir -p test-results/sparkle-eddsa test-results/SparkleProbe.app/Contents/MacOS test-results/SparkleEdDSALayerQA.app/Contents/MacOS

TMP="$(mktemp -d /private/tmp/huaidj-sparkle-eddsa.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
chmod 700 "$TMP"

# 1. Temporary Ed25519 test seed (32 bytes, base64 text) confined to temp dir.
python3 - "$TMP" <<'PY'
import os, base64, sys
seed = os.urandom(32)
with open(os.path.join(sys.argv[1], 'ed25519-test-seed.txt'), 'wb') as f:
    f.write(base64.b64encode(seed) + b'\n')
PY
chmod 600 "$TMP/ed25519-test-seed.txt"
cat > "$TMP/derive.swift" <<'SWIFT'
import Foundation
import CryptoKit
let seed = Data(base64Encoded: try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))!
let key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
print(key.publicKey.rawRepresentation.base64EncodedString())
SWIFT
PUB="$(swift "$TMP/derive.swift" "$TMP/ed25519-test-seed.txt")"
printf '%s\n' "$PUB" > "$TMP/public-key.txt"

# 2. Real Sparkle sign_update over a test payload (pkg-format bytes).
head -c 2048 /dev/urandom > "$TMP/HuaiDJ-test-payload.pkg"
"$SP/bin/sign_update" --ed-key-file "$TMP/ed25519-test-seed.txt" "$TMP/HuaiDJ-test-payload.pkg" > "$TMP/sign_update_payload.txt" 2> "$TMP/sign_update_payload.err"
PAYLOAD_SIG="$(sed -E 's/.*sparkle:edSignature="([^"]+)".*/\1/' "$TMP/sign_update_payload.txt")"
"$SP/bin/sign_update" --ed-key-file "$TMP/ed25519-test-seed.txt" --verify "$TMP/HuaiDJ-test-payload.pkg" "$PAYLOAD_SIG" > "$TMP/sign_update_verify.log" 2>&1

# 3. Real Sparkle generate_appcast over a minimal test app archive, then sign the feed XML.
mkdir -p "$TMP/archives/HuaiDJTest.app/Contents/MacOS"
cat > "$TMP/archives/HuaiDJTest.app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>club.huaidj.sparkle-test-fixture</string>
<key>CFBundleName</key><string>HuaiDJTest</string>
<key>CFBundleExecutable</key><string>HuaiDJTest</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>2.31.2</string>
<key>CFBundleVersion</key><string>23101.9</string>
<key>SUPublicEDKey</key><string>$PUB</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
</dict></plist>
PLIST
printf '#!/bin/sh\nexit 0\n' > "$TMP/archives/HuaiDJTest.app/Contents/MacOS/HuaiDJTest"
chmod +x "$TMP/archives/HuaiDJTest.app/Contents/MacOS/HuaiDJTest"
(cd "$TMP/archives" && ditto -c -k --keepParent HuaiDJTest.app HuaiDJTest-2.31.2.zip)
"$SP/bin/generate_appcast" --ed-key-file "$TMP/ed25519-test-seed.txt" \
  --download-url-prefix "https://download.huaidj.club/updates/toolbox/full/" \
  --link "https://huaidj.club/" --disable-signing-warning -o "$TMP/appcast.xml" "$TMP/archives" > "$TMP/generate_appcast.log" 2>&1
cp "$TMP/appcast.xml" "$TMP/appcast-signed.xml"
"$SP/bin/sign_update" --ed-key-file "$TMP/ed25519-test-seed.txt" --disable-signing-warning "$TMP/appcast-signed.xml" > "$TMP/sign_update_appcast.log" 2>&1
"$SP/bin/sign_update" --ed-key-file "$TMP/ed25519-test-seed.txt" --verify "$TMP/appcast-signed.xml" > "$TMP/verify_appcast.log" 2>&1

# 4. Real-framework compile/link probe (never calls updater APIs).
swiftc -O -swift-version 5 -F "$ROOT/vendor/sparkle/2.11.2" -framework Sparkle \
  -Xlinker -rpath -Xlinker "$ROOT/vendor/sparkle/2.11.2" \
  -o test-results/SparkleProbe.app/Contents/MacOS/SparkleProbe \
  source/macOS/UpdateSecurity.swift source/macOS/SparkleIntegration.swift tests/SparkleProbeCompile.swift \
  > test-results/build-sparkle-probe.log 2>&1
./test-results/SparkleProbe.app/Contents/MacOS/SparkleProbe > test-results/qa-sparkle-probe.log 2>&1
otool -L test-results/SparkleProbe.app/Contents/MacOS/SparkleProbe | grep -i sparkle > test-results/otool-sparkle-probe.log

# 5. Dual-layer EdDSA QA: real Sparkle signatures + independent CryptoKit + pinned manifest verifier.
swiftc -O -swift-version 5 -F "$ROOT/vendor/sparkle/2.11.2" -framework Sparkle \
  -Xlinker -rpath -Xlinker "$ROOT/vendor/sparkle/2.11.2" \
  -o test-results/SparkleEdDSALayerQA.app/Contents/MacOS/SparkleEdDSALayerQA \
  source/macOS/UpdateSecurity.swift source/macOS/UpdateLease.swift source/macOS/UpdateTransaction.swift \
  source/macOS/UpdateBundleAdapter.swift source/macOS/UpdateHealthProbe.swift \
  source/macOS/SparkleIntegration.swift source/macOS/UpdateSecurityBridge.swift tests/SparkleEdDSALayerQA.swift \
  > test-results/build-sparkle-eddsa-qa.log 2>&1
SPARKLE_FIXTURE_DIR="$TMP" ./test-results/SparkleEdDSALayerQA.app/Contents/MacOS/SparkleEdDSALayerQA \
  > test-results/qa-sparkle-eddsa-layer.log 2>&1

# 6. Preserve only non-secret evidence (never the test private seed) in test-results.
DEST="test-results/sparkle-eddsa"
cp "$TMP/public-key.txt" "$TMP/sign_update_payload.txt" "$TMP/appcast.xml" "$TMP/appcast-signed.xml" \
   "$TMP/generate_appcast.log" "$TMP/sign_update_verify.log" "$TMP/sign_update_appcast.log" "$TMP/verify_appcast.log" \
   "$DEST/"
cp "$TMP/archives/HuaiDJTest-2.31.2.zip" "$DEST/HuaiDJTest-2.31.2.zip"
shasum -a 256 "$TMP/HuaiDJ-test-payload.pkg" "$TMP/archives/HuaiDJTest-2.31.2.zip" "$TMP/appcast.xml" "$TMP/appcast-signed.xml" "$TARBALL" \
  > "$DEST/SHA256SUMS.txt"
echo "TEMP_TEST_SEED_REMOVED_ON_EXIT=1 (path intentionally not retained)"
echo "SPARKLE_OFFLINE_QA_PASS"

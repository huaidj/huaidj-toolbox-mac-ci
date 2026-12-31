import Foundation
import CryptoKit

// Offline dual-layer verification for the real Sparkle 2.11.2 tool signatures and the
// independent pinned-key update manifest. Reads ONLY a temporary fixture directory named by
// SPARKLE_FIXTURE_DIR; contains no production or test key material. Nothing is installed.
@main
struct SparkleEdDSALayerQA {
    static func fail(_ message: String) -> Never {
        print("FAILED_CHECK \(message)")
        print("SPARKLE_EDDSA_LAYER_QA_FAIL")
        exit(1)
    }
    static func check(_ condition: Bool, _ message: String) {
        guard condition else { fail(message) }
        print("PASS \(message)")
    }
    static func catchSecurity(_ label: String, _ body: () throws -> Void) {
        do {
            try body()
            fail("\(label): expected rejection")
        } catch is UpdateSecurityError {
            print("PASS \(label)")
        } catch {
            fail("\(label): unexpected error \(error)")
        }
    }
    static func regexGroups(_ pattern: String, _ text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else {
            return nil
        }
        return (1..<match.numberOfRanges).map { index in
            guard let range = Range(match.range(at: index), in: text) else { return "" }
            return String(text[range])
        }
    }
    static func main() {
        guard let dirPath = ProcessInfo.processInfo.environment["SPARKLE_FIXTURE_DIR"] else {
            fail("SPARKLE_FIXTURE_DIR not set")
        }
        let dir = URL(fileURLWithPath: dirPath, isDirectory: true)
        do {
            // Test key material exists only in the temporary fixture directory.
            let seedText = try String(contentsOf: dir.appendingPathComponent("ed25519-test-seed.txt"), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let seed = Data(base64Encoded: seedText), seed.count == 32 else { fail("test seed fixture invalid") }
            let privateKey = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
            let publicData = privateKey.publicKey.rawRepresentation
            let publicB64 = publicData.base64EncodedString()
            let recordedPublic = try String(contentsOf: dir.appendingPathComponent("public-key.txt"), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            check(publicB64 == recordedPublic, "CryptoKit-derived Ed25519 public key matches temporary test fixture")

            let payload = try Data(contentsOf: dir.appendingPathComponent("HuaiDJ-test-payload.pkg"))
            let payloadText = try String(contentsOf: dir.appendingPathComponent("sign_update_payload.txt"), encoding: .utf8)
            guard let payloadGroups = regexGroups(#"sparkle:edSignature="([A-Za-z0-9+/=]+)" length="([0-9]+)""#, payloadText),
                  let payloadSig = Data(base64Encoded: payloadGroups[0]), payloadSig.count == 64,
                  payloadGroups[1] == String(payload.count) else { fail("sign_update payload output malformed") }
            check(privateKey.publicKey.isValidSignature(payloadSig, for: payload),
                  "Sparkle sign_update payload Ed25519 signature verifies independently with CryptoKit")
            var tamperedPayload = payload
            tamperedPayload[tamperedPayload.count - 1] ^= 0x01
            check(!privateKey.publicKey.isValidSignature(payloadSig, for: tamperedPayload),
                  "one-byte payload tamper fails Sparkle signature with pinned key")

            let appcastSigned = try String(contentsOf: dir.appendingPathComponent("appcast-signed.xml"), encoding: .utf8)
            guard let enclosureGroups = regexGroups(#"<enclosure [^>]*length="([0-9]+)"[^>]*sparkle:edSignature="([A-Za-z0-9+/=]+)""#, appcastSigned),
                  let enclosureSig = Data(base64Encoded: enclosureGroups[1]), enclosureSig.count == 64 else {
                fail("appcast enclosure signature missing")
            }
            let zipData = try Data(contentsOf: dir.appendingPathComponent("archives/HuaiDJTest-2.31.2.zip"))
            check(enclosureGroups[0] == String(zipData.count), "appcast enclosure length matches archive bytes")
            check(privateKey.publicKey.isValidSignature(enclosureSig, for: zipData),
                  "Sparkle generate_appcast enclosure Ed25519 signature verifies independently with CryptoKit")
            var tamperedZip = zipData
            tamperedZip[tamperedZip.count - 1] ^= 0x01
            check(!privateKey.publicKey.isValidSignature(enclosureSig, for: tamperedZip),
                  "one-byte archive tamper fails appcast enclosure signature")

            let originalFeed = try Data(contentsOf: dir.appendingPathComponent("appcast.xml"))
            guard let feedGroups = regexGroups(#"edSignature: ([A-Za-z0-9+/=]+)\nlength: ([0-9]+)"#, appcastSigned),
                  let feedSig = Data(base64Encoded: feedGroups[0]), feedSig.count == 64 else {
                fail("signed feed signature missing")
            }
            check(feedGroups[1] == String(originalFeed.count), "signed appcast feed length covers exact unsigned feed bytes")
            check(privateKey.publicKey.isValidSignature(feedSig, for: originalFeed),
                  "Sparkle sign_update signed appcast feed Ed25519 signature verifies independently with CryptoKit")
            var tamperedFeed = originalFeed
            tamperedFeed[10] ^= 0x01
            check(!privateKey.publicKey.isValidSignature(feedSig, for: tamperedFeed),
                  "one-byte feed tamper fails appcast feed signature")

            // Independent layer: HuaiDJ pinned public key manifest enforced by UpdateManifestVerifier.
            let feed = SparkleFeedConfiguration(feedURLString: "https://download.huaidj.club/stable/arm64/appcast.xml",
                                                publicEDKeyBase64: publicB64, channel: .stable, architecture: "arm64")
            var info = try feed.infoPlistValues()
            info["HuaiDJUpdateChannel"] = "stable"
            info["HuaiDJUpdateKeyID"] = "sparkle-test"
            let loaded = try UpdateGateConfiguration.load(infoDictionary: info)
            check(loaded.keyId == "sparkle-test" && loaded.policy.trust.keyIds == ["sparkle-test"] &&
                  loaded.policy.allowedPackageHosts == ["download.huaidj.club"] &&
                  loaded.policy.channel == .stable && loaded.policy.architecture == "arm64",
                  "UpdateGateConfiguration pins Sparkle test public key/channel/arch/host from Info.plist")
            check(info["SUAllowsAutomaticUpdates"] as? String == "NO" &&
                  info["SUAutomaticallyUpdate"] as? String == "NO" &&
                  info["SUEnableAutomaticChecks"] as? String == "NO" &&
                  info["SUVerifyUpdateBeforeExtraction"] as? String == "YES" &&
                  info["SUAllowsInsecureUpdates"] as? String == "NO" &&
                  info["SURequireFeedBundleIdentifier"] as? String == "YES" &&
                  info["SURequireSignedFeed"] as? String == "YES" &&
                  (info["SUSignedFeedFailureExpirationInterval"] as? Int) == 0,
                  "Sparkle Info.plist values disable automatic application and insecure extraction")

            let digest = UpdateCrypto.sha256Hex(payload)
            let notes = ["en": "Sparkle EdDSA offline fixture.", "zh-Hans": "Sparkle EdDSA 离线测试夹具。"]
            let manifestObject: [String: Any] = [
                "schema": 1, "appId": "club.huaidj.toolbox", "bundleId": "club.huaidj.toolbox",
                "platform": "macOS", "architecture": "arm64", "channel": "stable",
                "version": "2.31.2", "build": "23101.9", "sequence": 101, "minimumOS": "14.0",
                "package": ["kind": "full",
                            "url": "https://download.huaidj.club/updates/toolbox/full/HuaiDJ-test-payload.pkg",
                            "size": payload.count, "sha256": digest],
                "notes": notes, "notesDigest": UpdateCrypto.notesDigest(notes), "dataSchema": 1,
            ]
            let manifestBytes = try JSONSerialization.data(withJSONObject: manifestObject, options: [.sortedKeys])
            let envelope = try UpdateEnvelope.sign(manifestBytes: manifestBytes, keyId: "sparkle-test", privateKey: privateKey)
            let baseDigest = UpdateCrypto.sha256Hex(Data("known-good-base".utf8))
            let context = UpdateAcceptanceContext(
                installedVersion: UpdateVersion("2.31.1", requireThree: true)!,
                installedBuild: "23101.8", installedDataSchema: 1,
                lastAcceptedSequence: 100, lastAcceptedVersion: "2.31.1", lastAcceptedDigest: baseDigest,
                seenSequences: ["100": baseDigest], seenVersions: ["2.31.1": baseDigest],
                badDigests: [], badSequence: 0, badVersion: nil)
            let verified = try UpdateManifestVerifier.verifyUpdate(envelopeData: envelope, policy: loaded.policy, context: context)
            check(verified.manifest.version.raw == "2.31.2" && verified.manifest.sequence == 101 &&
                  verified.manifest.package.sha256 == digest && verified.manifest.package.size == Int64(payload.count) &&
                  verified.manifest.architecture == "arm64" && verified.manifest.channel == .stable,
                  "UpdateManifestVerifier accepts same test key pinned manifest with exact payload size/SHA256/identity")

            // Wrong key for the independent layer is rejected even though the signature is a valid Ed25519 sig.
            var wrongInfo = info
            let otherKey = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
            wrongInfo["SUPublicEDKey"] = otherKey
            let wrongLoaded = try UpdateGateConfiguration.load(infoDictionary: wrongInfo)
            var wrongPolicy = wrongLoaded.policy
            wrongPolicy.trust = UpdateTrustedKeys(keys: ["sparkle-test": Data(base64Encoded: otherKey)!])
            catchSecurity("manifest signed by test key rejected under different pinned public key") {
                _ = try UpdateManifestVerifier.verifyUpdate(envelopeData: envelope, policy: wrongPolicy, context: context)
            }

            // One-byte signature tamper and manifest tamper are rejected by the app verifier.
            guard var envelopeObject = try JSONSerialization.jsonObject(with: envelope) as? [String: Any],
                  let signatureText = envelopeObject["signature"] as? String,
                  var signatureBytes = Data(base64Encoded: signatureText) else { fail("envelope fixture malformed") }
            signatureBytes[0] ^= 0x01
            envelopeObject["signature"] = signatureBytes.base64EncodedString()
            let tamperedEnvelope = try JSONSerialization.data(withJSONObject: envelopeObject, options: [.sortedKeys])
            catchSecurity("one-byte manifest signature tamper rejected") {
                _ = try UpdateManifestVerifier.verifyEnvelopeAndParse(tamperedEnvelope, trust: loaded.policy.trust)
            }
            var modifiedManifest = manifestObject
            modifiedManifest["sequence"] = 102
            let modifiedBytes = try JSONSerialization.data(withJSONObject: modifiedManifest, options: [.sortedKeys])
            let staleSignatureEnvelope = try JSONSerialization.data(withJSONObject: [
                "schema": 1, "algorithm": "Ed25519", "keyId": "sparkle-test",
                "manifest": modifiedBytes.base64EncodedString(), "signature": (envelopeObject["signature"] as? String ?? "")
            ], options: [.sortedKeys])
            catchSecurity("manifest modified without re-signing rejected") {
                _ = try UpdateManifestVerifier.verifyEnvelopeAndParse(staleSignatureEnvelope, trust: loaded.policy.trust)
            }
            print("SPARKLE_EDDSA_LAYER_QA_PASS")
        } catch {
            fail("uncaught error \(error)")
        }
    }
}

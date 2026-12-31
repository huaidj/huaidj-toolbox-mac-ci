import Foundation
import CryptoKit

func qaExpectParseError(_ label: String, _ envelope: Data, trust: UpdateTrustedKeys,
                        matches: (UpdateSecurityError) -> Bool, line: UInt = #line) {
    do {
        _ = try UpdateManifestVerifier.verifyEnvelopeAndParse(envelope, trust: trust)
        qaExpect(false, "\(label): expected rejection", line: line)
    } catch let error as UpdateSecurityError {
        qaExpect(matches(error), "\(label): unexpected error \(error)", line: line)
    } catch {
        qaExpect(false, "\(label): non-security error \(error)", line: line)
    }
}

func qaExpectVerifyResign(_ update: QAUpdate, key: QAKey, policy: UpdatePolicy,
                          context: UpdateAcceptanceContext, _ label: String, line: UInt = #line) {
    qaExpectVerify(update, policy: policy, context: context, nil, label, line: line)
}

func testSignatureAndManifest() throws {
    let h = try QAHarness()
    defer { qaRemoveTree(h.root) }
    let policy = h.policy
    let context = qaCtx(base: h.base)
    let good = h.candidate()
    let verified = try UpdateManifestVerifier.verifyUpdate(envelopeData: good.envelope, policy: policy, context: context)
    qaExpect(verified.manifest.version.raw == "2.31.2" && verified.manifest.architecture == "arm64" &&
             verified.manifest.channel == .stable, "valid Ed25519 manifest verifies with exact expected identity")
    qaExpect(verified.manifest.package.sha256 == good.digest && verified.manifest.package.size == Int64(good.payload.count),
             "verified manifest carries exact package size and SHA256")
    qaExpect(verified.envelopeSHA256 == UpdateCrypto.sha256Hex(good.envelope), "envelope SHA256 recorded for rollback identity")

    let originalSig = qaEnvelopeSignature(good.envelope)
    // Exact original manifest bytes are signed: appended whitespace without re-signing is rejected.
    let whitespace = good.manifestBytes + Data(" \n".utf8)
    let staleSig = qaEnvelopeRebuild(good.envelope, manifest: whitespace, signature: originalSig)
    qaExpectParseError("appended whitespace without re-signing", staleSig, trust: policy.trust,
                       matches: { $0 == .invalidSignature })
    let reSigned = try UpdateEnvelope.sign(manifestBytes: whitespace, keyId: h.key.keyId, privateKey: h.key.privateKey)
    let reParsed = try UpdateManifestVerifier.verifyEnvelopeAndParse(reSigned, trust: policy.trust)
    qaExpect(reParsed.manifest.manifestSHA256 != verified.manifest.manifestSHA256 &&
             reParsed.manifest.version.raw == "2.31.2", "re-signed non-canonical bytes verify under their own hash")

    // Changing the manifest text while keeping the old signature fails.
    let originalText = String(data: good.manifestBytes, encoding: .utf8)!
    let tamperedText = originalText.replacingOccurrences(of: "\"version\":\"2.31.2\"", with: "\"version\":\"2.31.3\"")
    qaExpect(tamperedText != originalText, "fixture contains version text")
    let tamperedManifest = qaEnvelopeRebuild(good.envelope, manifest: Data(tamperedText.utf8), signature: originalSig)
    qaExpectParseError("tampered manifest text with stale signature", tamperedManifest, trust: policy.trust,
                       matches: { $0 == .invalidSignature })

    var flippedSig = originalSig
    flippedSig[0] ^= 0x01
    qaExpectParseError("flipped signature bit", qaEnvelopeRebuild(good.envelope, signature: flippedSig),
                       trust: policy.trust, matches: { $0 == .invalidSignature })
    qaExpectParseError("truncated signature", qaEnvelopeRebuild(good.envelope, signature: originalSig.prefix(63)),
                       trust: policy.trust, matches: { $0 == .invalidSignature })
    qaExpectParseError("empty signature", qaEnvelopeRebuild(good.envelope, signature: Data()),
                       trust: policy.trust, matches: { $0 == .invalidSignature || $0 == .unsupportedEnvelope })

    // Key rotation: an old key and a newly trusted key both verify; revocation and unknown keys fail closed.
    let rotated = qaMakeKey("rotated")
    let signedByRotated = qaMakeUpdate(key: h.key, payload: h.newPayload, signWith: rotated)
    qaExpectVerify(signedByRotated, policy: policy, context: context, .untrustedKey(rotated.keyId),
                   "key not in local trusted set rejected even if envelope names it")
    let bothTrusted = qaPolicy(h.key, trust: UpdateTrustedKeys(keys: [h.key.keyId: h.key.publicKey,
                                                                     rotated.keyId: rotated.publicKey]))
    qaExpectVerify(signedByRotated, policy: bothTrusted, context: context, nil,
                   "newly trusted key verifies during rotation")
    qaExpectVerify(good, policy: bothTrusted, context: context, nil,
                   "old key remains valid while trusted during rotation")
    let revoked = qaPolicy(h.key, trust: UpdateTrustedKeys(keys: [h.key.keyId: h.key.publicKey,
                                                                 rotated.keyId: rotated.publicKey],
                                                          revoked: [h.key.keyId]))
    qaExpectVerify(good, policy: revoked, context: context, .revokedKey(h.key.keyId),
                   "revoked key rejected even though present in trusted set")
    qaExpectVerify(signedByRotated, policy: revoked, context: context, nil,
                   "non-revoked rotated key still verifies")
    qaExpectVerify(good, policy: qaPolicy(h.key, trust: .production), context: context,
                   .untrustedKey(h.key.keyId), "empty production trust store fails closed")

    // Envelope structural validation and duplicate/unknown fields.
    let fields = qaEnvelopeFields(good.envelope)
    qaExpect(Set(fields.keys) == ["schema", "algorithm", "keyId", "manifest", "signature"],
             "envelope has only expected fields")
    var unknown = fields
    unknown["publicKey"] = "AAAA"
    let unknownData = try JSONSerialization.data(withJSONObject: unknown, options: [.sortedKeys])
    qaExpectParseError("unknown envelope field", unknownData, trust: policy.trust,
                       matches: { $0 == .unknownField("publicKey") })
    var badAlgorithm = fields
    badAlgorithm["algorithm"] = "RSA"
    let badAlgorithmData = try JSONSerialization.data(withJSONObject: badAlgorithm, options: [.sortedKeys])
    qaExpectParseError("non-Ed25519 algorithm", badAlgorithmData, trust: policy.trust,
                       matches: { $0 == .unsupportedEnvelope })
    var missingSignature = fields
    missingSignature.removeValue(forKey: "signature")
    let missingData = try JSONSerialization.data(withJSONObject: missingSignature, options: [.sortedKeys])
    qaExpectParseError("missing envelope signature", missingData, trust: policy.trust,
                       matches: { $0 == .missingField("signature") })
    var nonCanonicalBase64 = fields
    nonCanonicalBase64["manifest"] = (fields["manifest"] as! String) + "\n"
    let nonCanonicalData = try JSONSerialization.data(withJSONObject: nonCanonicalBase64, options: [.sortedKeys])
    qaExpectParseError("non-canonical manifest base64", nonCanonicalData, trust: policy.trust,
                       matches: { $0 == .unsupportedEnvelope })
    let envelopeText = String(data: good.envelope, encoding: .utf8)!
    let duplicateText = envelopeText.replacingOccurrences(of: "\"algorithm\":\"Ed25519\"",
                                                         with: "\"algorithm\":\"Ed25519\",\"algorithm\":\"Ed25519\"")
    qaExpect(duplicateText != envelopeText, "envelope text contains algorithm")
    qaExpectParseError("duplicate envelope field", Data(duplicateText.utf8), trust: policy.trust,
                       matches: { $0 == .duplicateField("algorithm") })

    // Oversized manifest payload inside the envelope is rejected before trusting it.
    let hugeManifest = Data(repeating: 0x20, count: 70_000) + Data("{}".utf8)
    let hugeEnvelope = try JSONSerialization.data(withJSONObject: [
        "schema": 1, "algorithm": "Ed25519", "keyId": h.key.keyId,
        "manifest": hugeManifest.base64EncodedString(),
        "signature": Data(repeating: 0, count: 64).base64EncodedString(),
    ], options: [.sortedKeys])
    let hugeError = qaVerifyError(qaMakeUpdate(key: h.key, payload: h.newPayload), policy: policy, context: context)
    qaExpect(hugeError == nil, "sanity fixture verifies")
    qaExpectParseError("oversized manifest bytes", hugeEnvelope, trust: policy.trust,
                       matches: { $0 == .unsupportedEnvelope || $0 == .manifestTooLarge || $0 == .invalidSignature })

    // Valid signature but malformed UTF-8/JSON inside the signed manifest fails closed.
    let badUTF8 = Data([0xFF, 0xFE, 0xFD])
    let signedBadUTF8 = try UpdateEnvelope.sign(manifestBytes: badUTF8, keyId: h.key.keyId, privateKey: h.key.privateKey)
    qaExpectParseError("signed invalid UTF-8 manifest", signedBadUTF8, trust: policy.trust,
                       matches: { if case .malformedJSON = $0 { return true }; return qaIsInvalidField($0) })
    let signedBadJSON = try UpdateEnvelope.sign(manifestBytes: Data("[]".utf8), keyId: h.key.keyId,
                                                privateKey: h.key.privateKey)
    qaExpectParseError("signed non-object JSON manifest", signedBadJSON, trust: policy.trust,
                       matches: { if case .malformedJSON = $0 { return true }; return qaIsInvalidField($0) })
}

func testManifestFields() throws {
    let h = try QAHarness()
    defer { qaRemoveTree(h.root) }
    let policy = h.policy
    let context = qaCtx(base: h.base)
    let payload = h.newPayload

    func check(_ label: String, _ update: QAUpdate, _ expected: UpdateSecurityError?,
               policy overridePolicy: UpdatePolicy? = nil,
               context overrideContext: UpdateAcceptanceContext? = nil, line: UInt = #line) {
        qaExpectVerify(update, policy: overridePolicy ?? policy, context: overrideContext ?? context,
                       expected, label, line: line)
    }

    check("missing sequence", qaMakeUpdate(key: h.key, payload: payload, removeRoot: ["sequence"]),
          .missingField("sequence"))
    check("missing notes", qaMakeUpdate(key: h.key, payload: payload, removeRoot: ["notes"]),
          .missingField("notes"))
    check("missing package", qaMakeUpdate(key: h.key, payload: payload, removeRoot: ["package"]),
          .missingField("package"))
    check("unknown root field", qaMakeUpdate(key: h.key, payload: payload, extraRoot: ["publicKey": "AAAA"]),
          .unknownField("publicKey"))
    check("unknown package field",
          qaMakeUpdate(key: h.key, payload: payload, extraPackage: ["mirror": "https://evil.example/x.pkg"]),
          .unknownField("mirror"))
    check("missing package sha256", qaMakeUpdate(key: h.key, payload: payload, removePackage: ["sha256"]),
          .missingField("sha256"))
    check("wrong appId", qaMakeUpdate(key: h.key, payload: payload, appId: "club.huaidj.other"),
          .appIdMismatch)
    check("wrong bundleId", qaMakeUpdate(key: h.key, payload: payload, bundleId: "club.huaidj.other"),
          .bundleIdMismatch)
    check("wrong platform", qaMakeUpdate(key: h.key, payload: payload, platform: "iOS"),
          .platformMismatch)
    check("wrong architecture", qaMakeUpdate(key: h.key, payload: payload, architecture: "x86_64"),
          .architectureMismatch)
    check("non-independent architecture string",
          qaMakeUpdate(key: h.key, payload: payload, architecture: "universal"), .invalidField("architecture"))
    check("preview manifest against stable local policy",
          qaMakeUpdate(key: h.key, payload: payload, channel: "preview"), .channelMismatch)
    check("stable manifest against preview local policy", h.candidate(), .channelMismatch,
          policy: qaPolicy(h.key, channel: .preview))
    check("preview manifest against preview local policy",
          qaMakeUpdate(key: h.key, payload: payload, channel: "preview"), nil,
          policy: qaPolicy(h.key, channel: .preview))
    check("unknown channel", qaMakeUpdate(key: h.key, payload: payload, channel: "beta"),
          .invalidField("channel"))
    check("minimumOS newer than host",
          qaMakeUpdate(key: h.key, payload: payload, minimumOS: "16.0.0"), .minimumOSUnsupported)
    check("minimumOS equal to host accepted",
          qaMakeUpdate(key: h.key, payload: payload, minimumOS: "15.0.0"), nil)
    check("invalid schema", qaMakeUpdate(key: h.key, payload: payload, schema: 2), .invalidField("schema"))
    check("short version", qaMakeUpdate(key: h.key, payload: payload, version: "2.31"),
          .invalidField("version"))
    check("bad build", qaMakeUpdate(key: h.key, payload: payload, build: "01.2"), .invalidField("build"))
    check("zero sequence", qaMakeUpdate(key: h.key, payload: payload, sequence: 0), .invalidField("sequence"))
    check("dataSchema zero", qaMakeUpdate(key: h.key, payload: payload, dataSchema: 0), .dataSchemaRejected)
    check("dataSchema above policy maximum", qaMakeUpdate(key: h.key, payload: payload, dataSchema: 2),
          .dataSchemaRejected, policy: qaPolicy(h.key, maximumDataSchema: 1))
    // Duplicate JSON keys are rejected even when the signed bytes would otherwise parse.
    let good = h.candidate()
    let goodText = String(data: good.manifestBytes, encoding: .utf8)!
    let duplicateText = goodText.replacingOccurrences(of: "\"version\":\"2.31.2\"",
                                                      with: "\"version\":\"2.31.2\",\"version\":\"2.31.2\"")
    qaExpect(duplicateText != goodText, "manifest text contains version")
    let duplicateUpdate = qaMakeUpdate(key: h.key, payload: payload, rawManifest: duplicateText)
    check("duplicate manifest field", duplicateUpdate, .duplicateField("version"))
    let duplicatePackage = goodText.replacingOccurrences(
        of: "\"sha256\":\"\(good.digest)\"",
        with: "\"sha256\":\"\(good.digest)\",\"sha256\":\"\(good.digest)\"")
    qaExpect(duplicatePackage != goodText, "manifest text contains sha256")
    check("duplicate nested package field",
          qaMakeUpdate(key: h.key, payload: payload, rawManifest: duplicatePackage),
          .duplicateField("sha256"))

    let badJSON = qaMakeUpdate(key: h.key, payload: payload, rawManifest: "{not json")
    qaExpectParseError("malformed signed manifest JSON", badJSON.envelope, trust: policy.trust,
                       matches: { if case .malformedJSON = $0 { return true }; return qaIsInvalidField($0) })
}

func testPackageURLNotesAndSize() throws {
    let h = try QAHarness()
    defer { qaRemoveTree(h.root) }
    let policy = h.policy
    let context = qaCtx(base: h.base)
    let payload = h.newPayload

    func check(_ label: String, _ update: QAUpdate, _ expected: UpdateSecurityError?,
               policy overridePolicy: UpdatePolicy? = nil, line: UInt = #line) {
        qaExpectVerify(update, policy: overridePolicy ?? policy, context: context, expected, label, line: line)
    }

    let validURL = "https://releases.huaidj.club/updates/toolbox/full/HuaiDJ-2.31.2.pkg"
    let badURLs: [(String, String)] = [
        ("http scheme instead of https", "http://releases.huaidj.club/updates/toolbox/full/HuaiDJ-2.31.2.pkg"),
        ("untrusted host", "https://evil.example/updates/toolbox/full/HuaiDJ-2.31.2.pkg"),
        ("suffix-confusion host", "https://releases.huaidj.club.evil.example/updates/toolbox/full/HuaiDJ-2.31.2.pkg"),
        ("non-full path", "https://releases.huaidj.club/updates/toolbox/delta/HuaiDJ-2.31.2.pkg"),
        ("path outside prefix", "https://releases.huaidj.club/other/HuaiDJ-2.31.2.pkg"),
        ("percent-encoded traversal", "https://releases.huaidj.club/updates/toolbox/full/%2e%2e/delta/HuaiDJ.pkg"),
        ("query string", validURL + "?mirror=https://evil.example/x"),
        ("fragment", validURL + "#frag"),
        ("userinfo", "https://user@releases.huaidj.club/updates/toolbox/full/HuaiDJ-2.31.2.pkg"),
        ("non-default port", "https://releases.huaidj.club:8443/updates/toolbox/full/HuaiDJ-2.31.2.pkg"),
        ("wrong extension", "https://releases.huaidj.club/updates/toolbox/full/HuaiDJ-2.31.2.exe"),
        ("backslash path", "https://releases.huaidj.club/updates/toolbox/full\\..\\delta\\HuaiDJ.pkg"),
    ]
    for (label, url) in badURLs {
        check("URL rejected: \(label)", qaMakeUpdate(key: h.key, payload: payload, url: url), .packageURLRejected)
    }
    check("full package on trusted host/path accepted",
          qaMakeUpdate(key: h.key, payload: payload, url: validURL), nil)
    check("delta kind rejected", qaMakeUpdate(key: h.key, payload: payload, kind: "delta"), .packageNotFull)
    check("uppercase sha256 rejected",
          qaMakeUpdate(key: h.key, payload: payload, sha256: h.candidate().digest.uppercased()),
          .invalidField("sha256"))
    check("notes digest mismatch",
          qaMakeUpdate(key: h.key, payload: payload, notesDigestOverride: String(repeating: "0", count: 64)),
          .notesDigestMismatch)
    check("notes missing required locale en", qaMakeUpdate(key: h.key, payload: payload, notes: ["zh-Hans": "x"]),
          .missingField("en"))
    check("notes missing required locale zh-Hans", qaMakeUpdate(key: h.key, payload: payload, notes: ["en": "x"]),
          .missingField("zh-Hans"))
    check("empty note text", qaMakeUpdate(key: h.key, payload: payload, notes: ["en": "", "zh-Hans": "x"]),
          .invalidField("notes.en"))
    check("unknown notes locale",
          qaMakeUpdate(key: h.key, payload: payload, notes: ["en": "x", "zh-Hans": "y", "fr": "z"]),
          .unknownField("fr"))
    check("size zero", qaMakeUpdate(key: h.key, payload: payload, size: 0), .packageSizeRejected)
    check("size above policy max",
          qaMakeUpdate(key: h.key, payload: payload, size: policy.maxPackageBytes + 1), .packageSizeRejected)
    check("size above hard 4GiB cap even with higher policy",
          qaMakeUpdate(key: h.key, payload: payload, size: 4 * 1024 * 1024 * 1024 + 1),
          .packageSizeRejected, policy: qaPolicy(h.key, maxPackageBytes: 8 * 1024 * 1024 * 1024))
    check("meta layer accepts consistent declared size and digest",
          qaMakeUpdate(key: h.key, payload: payload, size: Int64(payload.count - 10)), nil)
}

func testReplayAndRollbackIdentity() throws {
    let h = try QAHarness()
    defer { qaRemoveTree(h.root) }
    let policy = h.policy
    let base = h.base
    let candidate = h.candidate()
    let context = qaCtx(base: base)
    let badDigest = String(repeating: "a", count: 64)

    qaExpectVerify(candidate, policy: policy, context: context, nil, "newer version/sequence/digest accepted")
    qaExpectVerify(candidate, policy: policy, context: qaCtx(base: base, badDigests: [candidate.digest]),
                   .badPackageReplay, "known bad digest replay blocked")
    qaExpectVerify(candidate, policy: policy, context: qaCtx(base: base, lastDigest: candidate.digest),
                   .digestReplay, "same digest as latest accepted blocked")
    qaExpectVerify(candidate, policy: policy,
                   context: qaCtx(base: base, seenVersions: ["2.31.1": base.digest, "2.31.2": candidate.digest]),
                   .sequenceReplay, "same version and digest replay blocked")
    qaExpectVerify(candidate, policy: policy,
                   context: qaCtx(base: base, seenVersions: ["2.31.1": base.digest, "2.31.2": badDigest]),
                   .sameVersionDifferentDigest, "same version with different digest blocked")
    qaExpectVerify(candidate, policy: policy,
                   context: qaCtx(base: base, seenSequences: ["100": base.digest, "101": candidate.digest]),
                   .sequenceReplay, "same sequence and digest replay blocked")
    qaExpectVerify(candidate, policy: policy,
                   context: qaCtx(base: base, seenSequences: ["100": base.digest, "101": badDigest]),
                   .sameVersionDifferentDigest, "same sequence with different digest blocked")
    qaExpectVerify(candidate, policy: policy, context: qaCtx(base: base, badVersion: "2.31.2"),
                   .forwardRepairNotNewer, "version not greater than badVersion blocked")
    qaExpectVerify(candidate, policy: policy, context: qaCtx(base: base, badSequence: 101),
                   .sequenceReplay, "sequence not greater than badSequence blocked")
    qaExpectVerify(candidate, policy: policy,
                   context: qaCtx(base: base, installedVersion: "2.31.2", lastVersion: "2.31.2"),
                   .versionNotNewer, "same version as installed blocked")
    qaExpectVerify(candidate, policy: policy, context: qaCtx(base: base, lastVersion: "2.31.2"),
                   .versionNotNewer, "version not greater than last accepted blocked")
    qaExpectVerify(candidate, policy: policy, context: qaCtx(base: base, lastSequence: 101),
                   .sequenceReplay, "sequence not greater than last accepted blocked")
    let older = qaMakeUpdate(key: h.key, payload: qaPayload("older"), version: "2.31.0",
                             build: "23101.7", sequence: 102)
    qaExpectVerify(older, policy: policy, context: context, .versionNotNewer,
                   "downgrade with newer sequence blocked")
    let sameVersionNewDigest = qaMakeUpdate(key: h.key, payload: qaPayload("same-version"),
                                            version: "2.31.1", build: "23101.8", sequence: 102)
    qaExpectVerify(sameVersionNewDigest, policy: policy, context: context, .sameVersionDifferentDigest,
                   "same version as previously seen base with different digest blocked")
    let next = qaMakeUpdate(key: h.key, payload: qaPayload("next"), version: "2.31.3",
                            build: "23101.10", sequence: 102)
    qaExpectVerify(next, policy: policy, context: context, nil, "next version/sequence accepted")
    let nextReplayedSequence = qaMakeUpdate(key: h.key, payload: qaPayload("next-old-seq"),
                                            version: "2.31.3", build: "23101.10", sequence: 100)
    qaExpectVerify(nextReplayedSequence, policy: policy, context: context, .sequenceReplay,
                   "new version with replayed sequence blocked")

    // Rollback identity must match version, build, sequence, digest, size, data schema and envelope hash.
    let envelopeHash = UpdateCrypto.sha256Hex(base.envelope)
    let identity = KnownGoodIdentity(version: base.version, build: base.build, sequence: base.sequence,
                                     digest: base.digest, size: Int64(base.payload.count), dataSchema: 1,
                                     envelopeSHA256: envelopeHash)
    let rollbackVerified = try UpdateManifestVerifier.verifyRollback(envelopeData: base.envelope, policy: policy,
                                                                     expected: identity)
    qaExpect(rollbackVerified.manifest.version.raw == base.version && rollbackVerified.manifest.sequence == base.sequence,
             "matching signed known-good identity verifies for rollback")
    let wrongIdentityCases: [(String, KnownGoodIdentity)] = [
        ("version", KnownGoodIdentity(version: "2.31.0", build: base.build, sequence: base.sequence,
                                      digest: base.digest, size: Int64(base.payload.count), dataSchema: 1,
                                      envelopeSHA256: envelopeHash)),
        ("build", KnownGoodIdentity(version: base.version, build: "23101.7", sequence: base.sequence,
                                    digest: base.digest, size: Int64(base.payload.count), dataSchema: 1,
                                    envelopeSHA256: envelopeHash)),
        ("sequence", KnownGoodIdentity(version: base.version, build: base.build, sequence: 99,
                                       digest: base.digest, size: Int64(base.payload.count), dataSchema: 1,
                                       envelopeSHA256: envelopeHash)),
        ("digest", KnownGoodIdentity(version: base.version, build: base.build, sequence: base.sequence,
                                     digest: badDigest, size: Int64(base.payload.count), dataSchema: 1,
                                     envelopeSHA256: envelopeHash)),
        ("size", KnownGoodIdentity(version: base.version, build: base.build, sequence: base.sequence,
                                   digest: base.digest, size: Int64(base.payload.count) + 1, dataSchema: 1,
                                   envelopeSHA256: envelopeHash)),
        ("data schema", KnownGoodIdentity(version: base.version, build: base.build, sequence: base.sequence,
                                          digest: base.digest, size: Int64(base.payload.count), dataSchema: 2,
                                          envelopeSHA256: envelopeHash)),
        ("envelope hash", KnownGoodIdentity(version: base.version, build: base.build, sequence: base.sequence,
                                            digest: base.digest, size: Int64(base.payload.count), dataSchema: 1,
                                            envelopeSHA256: String(repeating: "b", count: 64))),
    ]
    for (label, wrong) in wrongIdentityCases {
        do {
            _ = try UpdateManifestVerifier.verifyRollback(envelopeData: base.envelope, policy: policy, expected: wrong)
            qaExpect(false, "rollback identity mismatch (\(label)) must be rejected")
        } catch let error as UpdateSecurityError {
            qaExpect(error == .rollbackIdentityMismatch, "rollback identity mismatch (\(label)): got \(error)")
        }
    }
    do {
        _ = try UpdateManifestVerifier.verifyRollback(envelopeData: base.envelope,
                                                     policy: qaPolicy(h.key, architecture: "x86_64"),
                                                     expected: identity)
        qaExpect(false, "rollback under wrong architecture policy must be rejected")
    } catch let error as UpdateSecurityError {
        qaExpect(error == .rollbackIdentityMismatch, "rollback arch policy mismatch rejected: got \(error)")
    }
    do {
        let otherKey = qaMakeKey("other")
        let forged = qaMakeUpdate(key: otherKey, payload: base.payload, version: base.version,
                                  build: base.build, sequence: base.sequence)
        let expected = KnownGoodIdentity(version: base.version, build: base.build, sequence: base.sequence,
                                         digest: base.digest, size: Int64(base.payload.count), dataSchema: 1,
                                         envelopeSHA256: UpdateCrypto.sha256Hex(forged.envelope))
        _ = try UpdateManifestVerifier.verifyRollback(envelopeData: forged.envelope, policy: policy, expected: expected)
        qaExpect(false, "rollback envelope signed by untrusted key must be rejected")
    } catch let error as UpdateSecurityError {
        let isUntrusted: Bool
        if case .untrustedKey = error { isUntrusted = true } else { isUntrusted = false }
        qaExpect(isUntrusted, "rollback envelope signed by untrusted key rejected: got \(error)")
    }
}

// MARK: - App wiring: manual-only security gate

func testManualSecurityGateWiring() throws {
    // 1. An unconfigured Info.plist (the shipped app currently has no pinned key) fails closed.
    let closedRoot = qaTempDir("gate-closed")
    defer { qaRemoveTree(closedRoot) }
    let closed = ManualUpdateSecurityGate(root: closedRoot, infoDictionary: [:])
    qaExpect(!ManualUpdateSecurityGate.automaticApplicationEnabled, "automatic application is disabled unconditionally")
    qaExpect(!closed.isInstallCapable && closed.configuration == nil, "empty Info.plist is not install capable")
    qaExpect(closed.statusText.contains("自动应用已禁用"), "unconfigured gate explains automatic application is disabled")
    qaExpect(try closed.recoverOnLaunch() == nil, "unconfigured gate recovery is a no-op")
    qaExpectError("unconfigured gate refuses stage", matches: { if case .leaseFailed = $0 { return true }; return false }) {
        _ = try closed.stageDownloadedUpdate(envelopeData: Data("{}".utf8))
    }
    qaExpectError("unconfigured gate refuses authorize without confirmation", matches: qaIsAuthorizationRequired) {
        _ = try closed.authorizeInstall(transactionId: "none", userConfirmed: false)
    }
    qaExpectError("unconfigured gate refuses confirmed authorize", matches: { if case .leaseFailed = $0 { return true }; return false }) {
        _ = try closed.authorizeInstall(transactionId: "none", userConfirmed: true)
    }
    qaExpectError("unconfigured gate refuses confirmed install", matches: { if case .leaseFailed = $0 { return true }; return false }) {
        _ = try closed.requestInstall(transactionId: "none", userConfirmed: true)
    }

    // 2. Safety flags in Info.plist are mandatory and strict.
    let h = try QAHarness()
    defer { qaRemoveTree(h.root) }
    let architecture = UpdatePolicy.hostArchitecture()
    let feedURL = "https://download.huaidj.club/stable/\(architecture)/appcast.xml"
    let feed = SparkleFeedConfiguration(feedURLString: feedURL,
                                        publicEDKeyBase64: h.key.publicKey.base64EncodedString(),
                                        channel: .stable, architecture: architecture)
    var info = try feed.infoPlistValues()
    info["HuaiDJUpdateChannel"] = "stable"
    info["HuaiDJUpdateKeyID"] = h.key.keyId
    let loaded = try UpdateGateConfiguration.load(infoDictionary: info)
    qaExpect(loaded.channel == .stable && loaded.keyId == h.key.keyId &&
             loaded.policy.trust.keyIds == [h.key.keyId] &&
             loaded.policy.allowedPackageHosts == ["download.huaidj.club"],
             "valid pinned configuration loads local channel/key/policy")
    for unsafeKey in ["SUAllowsAutomaticUpdates", "SUAutomaticallyUpdate", "SUEnableAutomaticChecks"] {
        var bad = info
        bad[unsafeKey] = "YES"
        qaExpect((try? UpdateGateConfiguration.load(infoDictionary: bad)) == nil,
                 "gate refuses \(unsafeKey)=YES")
    }
    var badVerify = info
    badVerify["SUVerifyUpdateBeforeExtraction"] = "NO"
    qaExpect((try? UpdateGateConfiguration.load(infoDictionary: badVerify)) == nil,
             "gate refuses disabled verification before extraction")
    var badKey = info
    badKey["SUPublicEDKey"] = Data([0, 1, 2]).base64EncodedString()
    qaExpect((try? UpdateGateConfiguration.load(infoDictionary: badKey)) == nil,
             "gate refuses non-Ed25519 public key")

    // 3. Configured gate with injected test adapters: staging never applies; every install entry
    //    requires userConfirmed=true; a foreign business lease blocks the install overlay.
    let gateRoot = qaTempDir("gate-config")
    defer { qaRemoveTree(gateRoot) }
    let platform = MockPlatform(identity: UpdateInstalledIdentity(version: "2.31.1", build: "23101.8", dataSchema: 1))
    let health = MockHealth(result: .healthy)
    let gate = ManualUpdateSecurityGate(root: gateRoot, configuration: loaded,
                                        applier: platform, health: health, adapter: platform)
    qaExpect(gate.isInstallCapable && !ManualUpdateSecurityGate.automaticApplicationEnabled,
             "configured gate is usable only through explicit manual calls")
    let hostBase = "https://download.huaidj.club/updates/toolbox/full/"
    let basePayload = qaPayload("gate-base")
    let base = qaMakeUpdate(key: h.key, payload: basePayload, architecture: architecture, version: "2.31.1", build: "23101.8",
                            sequence: 100,
                            url: hostBase + "HuaiDJ-2.31.1.pkg")
    let baseSource = gateRoot.appendingPathComponent("gate-base.pkg")
    try basePayload.write(to: baseSource)
    _ = try gate.bootstrapInstalledRelease(installed: platform.identity, knownGoodEnvelope: base.envelope,
                                           knownGoodPackageSource: baseSource)
    let payload = qaPayload("gate-new")
    let candidate = qaMakeUpdate(key: h.key, payload: payload, architecture: architecture, version: "2.31.2", build: "23101.9",
                                 sequence: 101,
                                 url: hostBase + "HuaiDJ-2.31.2.pkg")
    let staged = try gate.stageDownloadedUpdate(envelopeData: candidate.envelope,
                                               downloader: MockDownloader(payload: payload))
    qaExpect(staged.phase == .awaitingAuthorization && staged.installAuthorizationId == nil,
             "gate stage only quarantines and records no authorization")
    qaExpect(platform.applyCalls == 0 && platform.identity.version == "2.31.1",
             "gate staging never applies or changes installed identity")
    qaExpectError("gate authorize without confirmation refused", matches: qaIsAuthorizationRequired) {
        _ = try gate.authorizeInstall(transactionId: staged.transactionId, userConfirmed: false)
    }
    qaExpectError("gate install without confirmation refused", matches: qaIsAuthorizationRequired) {
        _ = try gate.requestInstall(transactionId: staged.transactionId, userConfirmed: false)
    }
    qaExpect(platform.applyCalls == 0, "refused confirmations never reach the applier")
    _ = try gate.authorizeInstall(transactionId: staged.transactionId, userConfirmed: true)
    let blocker = try UpdateLeaseCoordinator(root: gateRoot).acquireBusinessLease(role: .conversion, note: "gate wiring QA")
    do {
        _ = try gate.requestInstall(transactionId: staged.transactionId, userConfirmed: true)
        qaExpect(false, "foreign business lease must block the install overlay")
    } catch let error as UpdateSecurityError {
        qaExpect(qaLeaseBusyRoles(error)?.contains("conversion") == true, "install deferred with busy conversion role: \(error)")
    }
    blocker.release()
    qaExpect(platform.applyCalls == 0 && platform.identity.version == "2.31.1",
             "blocked install leaves installed identity untouched")
    let installed = try gate.requestInstall(transactionId: staged.transactionId, userConfirmed: true)
    qaExpect(installed.phase == .healthy && platform.applyCalls == 1 && platform.identity.version == "2.31.2",
             "explicit confirmed install with free business gate applies once and verifies healthy")

    // 4. Explicit cancel before commit blocks the queued install even with confirmation.
    let nextPayload = qaPayload("gate-cancel")
    let next = qaMakeUpdate(key: h.key, payload: nextPayload, architecture: architecture, version: "2.31.3", build: "23102.0",
                            sequence: 102,
                            url: hostBase + "HuaiDJ-2.31.3.pkg")
    let queued = try gate.stageDownloadedUpdate(envelopeData: next.envelope,
                                               downloader: MockDownloader(payload: nextPayload))
    _ = try gate.cancel(transactionId: queued.transactionId)
    qaExpectError("cancelled queued update cannot be installed by confirmation", matches: qaIsCancelled) {
        _ = try gate.requestInstall(transactionId: queued.transactionId, userConfirmed: true)
    }
    qaExpect(platform.applyCalls == 1 && platform.identity.version == "2.31.2",
             "cancelled update never applies and installed version remains healthy")
}

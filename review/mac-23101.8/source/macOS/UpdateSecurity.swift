import Foundation
import CryptoKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Secure update manifest verification for macOS.
// Trust is anchored in UpdateTrustedKeys (compiled / locally provisioned public keys).
// The signed envelope may never supply or alter trusted public keys.
// Production signing keys are intentionally NOT present in this tree; production trust
// therefore fails closed until the release owner provisions pinned public key(s).

enum UpdateChannel: String, Codable, CaseIterable {
    case stable
    case preview
}

struct UpdateVersion: Comparable, Equatable, CustomStringConvertible {
    let raw: String
    let components: [Int]

    init?(_ raw: String, requireThree: Bool = true) {
        guard raw.utf8.count <= 24 else { return nil }
        let pieces = raw.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard pieces.count == (requireThree ? 3 : 2) || pieces.count == 3 else { return nil }
        if requireThree && pieces.count != 3 { return nil }
        var values = [Int]()
        for piece in pieces {
            guard let n = Int(piece), n >= 0, n <= 999_999, String(n) == piece else { return nil }
            values.append(n)
        }
        while values.count < 3 { values.append(0) }
        self.raw = raw
        self.components = values
    }

    var normalized: String { components.map(String.init).joined(separator: ".") }
    var description: String { raw }

    static func < (lhs: UpdateVersion, rhs: UpdateVersion) -> Bool {
        lhs.components.lexicographicallyPrecedes(rhs.components)
    }
}

enum UpdateSecurityError: Error, Equatable, CustomStringConvertible {
    case malformedJSON(String)
    case duplicateField(String)
    case unknownField(String)
    case missingField(String)
    case invalidField(String)
    case manifestTooLarge
    case unsupportedEnvelope
    case untrustedKey(String)
    case revokedKey(String)
    case invalidSignature
    case appIdMismatch
    case bundleIdMismatch
    case platformMismatch
    case architectureMismatch
    case channelMismatch
    case minimumOSUnsupported
    case versionNotNewer
    case sequenceReplay
    case sameVersionDifferentDigest
    case digestReplay
    case badPackageReplay
    case forwardRepairNotNewer
    case packageNotFull
    case packageURLRejected
    case packageSizeRejected
    case notesDigestMismatch
    case dataSchemaRejected
    case rollbackIdentityMismatch
    case downloadFailed(String)
    case packageSizeMismatch
    case packageDigestMismatch
    case stagingFailure(String)
    case knownGoodUnavailable
    case knownGoodTampered
    case storeCorrupted
    case storeWriteFailed(String)
    case leaseBusy([String])
    case leaseFailed(String)
    case childTokenInvalid
    case childTokenReplayed
    case invalidPhase(String)
    case authorizationRequired
    case authorizationInvalid
    case cancelled
    case tooLateIrreversible(String)
    case migrationIncompatible
    case simulatedCrash(String)
    case applyFailed(String)
    case healthFailed
    case rollbackFailed(String)

    var description: String {
        switch self {
        case .malformedJSON(let detail): return "malformed JSON: \(detail)"
        case .duplicateField(let field): return "duplicate field: \(field)"
        case .unknownField(let field): return "unknown field: \(field)"
        case .missingField(let field): return "missing field: \(field)"
        case .invalidField(let field): return "invalid field: \(field)"
        case .manifestTooLarge: return "manifest too large"
        case .unsupportedEnvelope: return "unsupported envelope"
        case .untrustedKey(let id): return "untrusted key: \(id)"
        case .revokedKey(let id): return "revoked key: \(id)"
        case .invalidSignature: return "invalid signature"
        case .appIdMismatch: return "appId mismatch"
        case .bundleIdMismatch: return "bundleId mismatch"
        case .platformMismatch: return "platform mismatch"
        case .architectureMismatch: return "architecture mismatch"
        case .channelMismatch: return "channel mismatch"
        case .minimumOSUnsupported: return "minimum OS not supported"
        case .versionNotNewer: return "version not newer"
        case .sequenceReplay: return "sequence replay"
        case .sameVersionDifferentDigest: return "same version different digest"
        case .digestReplay: return "digest replay"
        case .badPackageReplay: return "known bad package replay"
        case .forwardRepairNotNewer: return "forward repair not newer than bad release"
        case .packageNotFull: return "package is not a full package"
        case .packageURLRejected: return "package URL rejected"
        case .packageSizeRejected: return "package size rejected"
        case .notesDigestMismatch: return "notes digest mismatch"
        case .dataSchemaRejected: return "data schema rejected"
        case .rollbackIdentityMismatch: return "rollback identity mismatch"
        case .downloadFailed(let detail): return "download failed: \(detail)"
        case .packageSizeMismatch: return "package size mismatch"
        case .packageDigestMismatch: return "package SHA256 mismatch"
        case .stagingFailure(let detail): return "staging failure: \(detail)"
        case .knownGoodUnavailable: return "known-good package unavailable"
        case .knownGoodTampered: return "known-good package tampered"
        case .storeCorrupted: return "persistent update state corrupted"
        case .storeWriteFailed(let detail): return "state write failed: \(detail)"
        case .leaseBusy(let roles): return "busy: \(roles.joined(separator: ","))"
        case .leaseFailed(let detail): return "lease failed: \(detail)"
        case .childTokenInvalid: return "child token invalid"
        case .childTokenReplayed: return "child token already used"
        case .invalidPhase(let phase): return "invalid phase: \(phase)"
        case .authorizationRequired: return "explicit user authorization required"
        case .authorizationInvalid: return "install authorization invalid"
        case .cancelled: return "transaction cancelled"
        case .tooLateIrreversible(let phase): return "too late to cancel: \(phase)"
        case .migrationIncompatible: return "data migration is not backward compatible"
        case .simulatedCrash(let point): return "simulated crash at \(point)"
        case .applyFailed(let detail): return "apply failed: \(detail)"
        case .healthFailed: return "health check failed"
        case .rollbackFailed(let detail): return "rollback failed: \(detail)"
        }
    }
}

// MARK: - Strict JSON

struct StrictJSONMember: Equatable {
    let key: String
    let value: StrictJSONValue
}

indirect enum StrictJSONValue: Equatable {
    case object([StrictJSONMember])
    case array([StrictJSONValue])
    case string(String)
    case integer(Int64)
    case number(String)
    case bool(Bool)
    case null
}

struct StrictJSONParser {
    private let bytes: [UInt8]
    private var index = 0
    private let maxDepth: Int

    static func parse(_ data: Data, maxBytes: Int = 262_144, maxDepth: Int = 16) throws -> StrictJSONValue {
        guard data.count <= maxBytes else { throw UpdateSecurityError.manifestTooLarge }
        guard !data.isEmpty else { throw UpdateSecurityError.malformedJSON("empty document") }
        if data.count >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF {
            throw UpdateSecurityError.malformedJSON("UTF-8 BOM is not accepted")
        }
        var parser = StrictJSONParser(bytes: [UInt8](data), maxDepth: maxDepth)
        return try parser.parseDocument()
    }

    private init(bytes: [UInt8], maxDepth: Int) {
        self.bytes = bytes
        self.maxDepth = maxDepth
    }

    private mutating func parseDocument() throws -> StrictJSONValue {
        skipWhitespace()
        let value = try parseValue(depth: 0)
        skipWhitespace()
        guard index == bytes.count else { throw UpdateSecurityError.malformedJSON("trailing data at \(index)") }
        return value
    }

    private mutating func skipWhitespace() {
        while index < bytes.count {
            switch bytes[index] {
            case 0x20, 0x09, 0x0A, 0x0D: index += 1
            default: return
            }
        }
    }

    private mutating func parseValue(depth: Int) throws -> StrictJSONValue {
        guard depth <= maxDepth else { throw UpdateSecurityError.malformedJSON("nesting too deep") }
        guard index < bytes.count else { throw UpdateSecurityError.malformedJSON("unexpected end") }
        switch bytes[index] {
        case 0x7B: return try parseObject(depth: depth)
        case 0x5B: return try parseArray(depth: depth)
        case 0x22: return .string(try parseString())
        case 0x74:
            try expectLiteral("true"); return .bool(true)
        case 0x66:
            try expectLiteral("false"); return .bool(false)
        case 0x6E:
            try expectLiteral("null"); return .null
        case 0x2D, 0x30...0x39:
            return try parseNumber()
        default:
            throw UpdateSecurityError.malformedJSON("unexpected byte at \(index)")
        }
    }

    private mutating func expectLiteral(_ literal: String) throws {
        let utf8 = Array(literal.utf8)
        guard index + utf8.count <= bytes.count, Array(bytes[index..<(index + utf8.count)]) == utf8 else {
            throw UpdateSecurityError.malformedJSON("bad literal at \(index)")
        }
        index += utf8.count
    }

    private mutating func parseObject(depth: Int) throws -> StrictJSONValue {
        index += 1
        skipWhitespace()
        var pairs = [StrictJSONMember]()
        var keys = Set<String>()
        if index < bytes.count, bytes[index] == 0x7D { index += 1; return .object(pairs) }
        while true {
            skipWhitespace()
            guard index < bytes.count, bytes[index] == 0x22 else {
                throw UpdateSecurityError.malformedJSON("object key must be string")
            }
            let key = try parseString()
            guard keys.insert(key).inserted else { throw UpdateSecurityError.duplicateField(key) }
            guard pairs.count < 128 else { throw UpdateSecurityError.malformedJSON("too many object members") }
            skipWhitespace()
            guard index < bytes.count, bytes[index] == 0x3A else {
                throw UpdateSecurityError.malformedJSON("missing colon after \(key)")
            }
            index += 1
            skipWhitespace()
            let value = try parseValue(depth: depth + 1)
            pairs.append(StrictJSONMember(key: key, value: value))
            skipWhitespace()
            guard index < bytes.count else { throw UpdateSecurityError.malformedJSON("unterminated object") }
            if bytes[index] == 0x2C { index += 1; continue }
            if bytes[index] == 0x7D { index += 1; return .object(pairs) }
            throw UpdateSecurityError.malformedJSON("expected , or } at \(index)")
        }
    }

    private mutating func parseArray(depth: Int) throws -> StrictJSONValue {
        index += 1
        skipWhitespace()
        var values = [StrictJSONValue]()
        if index < bytes.count, bytes[index] == 0x5D { index += 1; return .array(values) }
        while true {
            skipWhitespace()
            guard values.count < 128 else { throw UpdateSecurityError.malformedJSON("array too long") }
            values.append(try parseValue(depth: depth + 1))
            skipWhitespace()
            guard index < bytes.count else { throw UpdateSecurityError.malformedJSON("unterminated array") }
            if bytes[index] == 0x2C { index += 1; continue }
            if bytes[index] == 0x5D { index += 1; return .array(values) }
            throw UpdateSecurityError.malformedJSON("expected , or ] at \(index)")
        }
    }

    private mutating func parseString() throws -> String {
        index += 1
        var out = [UInt8]()
        out.reserveCapacity(64)
        while index < bytes.count {
            let b = bytes[index]
            if b == 0x22 {
                index += 1
                guard let text = String(bytes: out, encoding: .utf8) else {
                    throw UpdateSecurityError.malformedJSON("invalid UTF-8 in string")
                }
                guard out.count <= 32_768 else { throw UpdateSecurityError.malformedJSON("string too long") }
                return text
            }
            if b == 0x5C {
                index += 1
                guard index < bytes.count else { throw UpdateSecurityError.malformedJSON("unterminated escape") }
                let esc = bytes[index]
                index += 1
                switch esc {
                case 0x22: out.append(0x22)
                case 0x5C: out.append(0x5C)
                case 0x2F: out.append(0x2F)
                case 0x62: out.append(0x08)
                case 0x66: out.append(0x0C)
                case 0x6E: out.append(0x0A)
                case 0x72: out.append(0x0D)
                case 0x74: out.append(0x09)
                case 0x75:
                    let scalar = try parseUnicodeEscape()
                    out.append(contentsOf: Array(String(scalar).utf8))
                default:
                    throw UpdateSecurityError.malformedJSON("bad escape")
                }
                if out.count > 32_768 { throw UpdateSecurityError.malformedJSON("string too long") }
                continue
            }
            if b < 0x20 { throw UpdateSecurityError.malformedJSON("unescaped control character") }
            out.append(b)
            if out.count > 32_768 { throw UpdateSecurityError.malformedJSON("string too long") }
            index += 1
        }
        throw UpdateSecurityError.malformedJSON("unterminated string")
    }

    private mutating func parseHex4() throws -> UInt32 {
        guard index + 4 <= bytes.count else { throw UpdateSecurityError.malformedJSON("short \\u escape") }
        var value: UInt32 = 0
        for _ in 0..<4 {
            let b = bytes[index]
            index += 1
            value <<= 4
            switch b {
            case 0x30...0x39: value |= UInt32(b - 0x30)
            case 0x41...0x46: value |= UInt32(b - 0x41 + 10)
            case 0x61...0x66: value |= UInt32(b - 0x61 + 10)
            default: throw UpdateSecurityError.malformedJSON("bad hex digit")
            }
        }
        return value
    }

    private mutating func parseUnicodeEscape() throws -> Unicode.Scalar {
        let high = try parseHex4()
        if (0xD800...0xDBFF).contains(high) {
            guard index + 2 <= bytes.count, bytes[index] == 0x5C, bytes[index + 1] == 0x75 else {
                throw UpdateSecurityError.malformedJSON("unpaired high surrogate")
            }
            index += 2
            let low = try parseHex4()
            guard (0xDC00...0xDFFF).contains(low) else {
                throw UpdateSecurityError.malformedJSON("invalid low surrogate")
            }
            let scalarValue = 0x10000 + ((high - 0xD800) << 10) + (low - 0xDC00)
            guard let scalar = Unicode.Scalar(scalarValue) else {
                throw UpdateSecurityError.malformedJSON("invalid scalar")
            }
            return scalar
        }
        if (0xDC00...0xDFFF).contains(high) {
            throw UpdateSecurityError.malformedJSON("unpaired low surrogate")
        }
        guard let scalar = Unicode.Scalar(high) else {
            throw UpdateSecurityError.malformedJSON("invalid scalar")
        }
        return scalar
    }

    private mutating func parseNumber() throws -> StrictJSONValue {
        let start = index
        if bytes[index] == 0x2D { index += 1 }
        guard index < bytes.count else { throw UpdateSecurityError.malformedJSON("bad number") }
        if bytes[index] == 0x30 {
            index += 1
            if index < bytes.count, (0x30...0x39).contains(bytes[index]) {
                throw UpdateSecurityError.malformedJSON("leading zero in number")
            }
        } else if (0x31...0x39).contains(bytes[index]) {
            while index < bytes.count, (0x30...0x39).contains(bytes[index]) { index += 1 }
        } else {
            throw UpdateSecurityError.malformedJSON("bad number")
        }
        var isInteger = true
        if index < bytes.count, bytes[index] == 0x2E {
            isInteger = false
            index += 1
            let fracStart = index
            while index < bytes.count, (0x30...0x39).contains(bytes[index]) { index += 1 }
            guard index > fracStart else { throw UpdateSecurityError.malformedJSON("empty fraction") }
        }
        if index < bytes.count, bytes[index] == 0x65 || bytes[index] == 0x45 {
            isInteger = false
            index += 1
            if index < bytes.count, bytes[index] == 0x2B || bytes[index] == 0x2D { index += 1 }
            let expStart = index
            while index < bytes.count, (0x30...0x39).contains(bytes[index]) { index += 1 }
            guard index > expStart else { throw UpdateSecurityError.malformedJSON("empty exponent") }
        }
        guard index - start <= 32 else { throw UpdateSecurityError.malformedJSON("number too long") }
        let raw = String(decoding: bytes[start..<index], as: UTF8.self)
        if isInteger, let value = Int64(raw) { return .integer(value) }
        return .number(raw)
    }
}

// MARK: - Crypto helpers

enum UpdateCrypto {
    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func sha256File(_ url: URL, maxBytes: Int64? = nil) throws -> (size: Int64, digest: String) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var total: Int64 = 0
        while true {
            let chunk = try handle.read(upToCount: 1_048_576) ?? Data()
            if chunk.isEmpty { break }
            total += Int64(chunk.count)
            if let maxBytes, total > maxBytes { throw UpdateSecurityError.packageSizeRejected }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (total, digest)
    }

    static func constantTimeEquals(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count { diff |= a[i] ^ b[i] }
        return diff == 0
    }

    static func randomBytes(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) })
    }

    static func randomHex(_ count: Int) -> String {
        randomBytes(count).map { String(format: "%02x", $0) }.joined()
    }

    static func isLowercaseHex(_ s: String, count: Int) -> Bool {
        guard s.utf8.count == count else { return false }
        return s.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }

    static func isLowercaseHex(_ s: String, count: Int?) -> Bool {
        guard let count else {
            return !s.isEmpty && s.utf8.count % 2 == 0 && s.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
        }
        return isLowercaseHex(s, count: count)
    }

    static func notesDigest(_ notes: [String: String]) -> String {
        var canonical = Data()
        for key in notes.keys.sorted() {
            let text = notes[key] ?? ""
            let keyBytes = Data(key.utf8)
            let textBytes = Data(text.utf8)
            canonical.append(keyBytes)
            canonical.append(Data(":\(textBytes.count):".utf8))
            canonical.append(textBytes)
            canonical.append(Data("\n".utf8))
        }
        return sha256Hex(canonical)
    }
}

/// Fixed trusted Ed25519 public keys. The feed/envelope can never contribute keys.
struct UpdateTrustedKeys: Equatable {
    private let keys: [String: Data]
    let revoked: Set<String>

    init(keys: [String: Data], revoked: Set<String> = []) {
        var valid = [String: Data]()
        for (id, raw) in keys where raw.count == 32 && Self.validKeyId(id) {
            if !revoked.contains(id) { valid[id] = raw }
        }
        self.keys = valid
        self.revoked = revoked
    }

    /// No production public key is provisioned in this draft. Verification therefore fails closed.
    static let production = UpdateTrustedKeys(keys: [:], revoked: [])
    static let empty = UpdateTrustedKeys(keys: [:], revoked: [])

    var keyIds: [String] { keys.keys.sorted() }
    var isEmpty: Bool { keys.isEmpty }

    static func validKeyId(_ id: String) -> Bool {
        guard !id.isEmpty, id.utf8.count <= 64 else { return false }
        return id.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 0x30 && scalar.value <= 0x39) ||
            (scalar.value >= 0x41 && scalar.value <= 0x5A) ||
            (scalar.value >= 0x61 && scalar.value <= 0x7A) ||
            scalar == "." || scalar == "_" || scalar == "-"
        }
    }

    func verify(keyId: String, signature: Data, data: Data) throws {
        if revoked.contains(keyId) { throw UpdateSecurityError.revokedKey(keyId) }
        guard let raw = keys[keyId], let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else {
            throw UpdateSecurityError.untrustedKey(keyId)
        }
        guard signature.count == 64, publicKey.isValidSignature(signature, for: data) else {
            throw UpdateSecurityError.invalidSignature
        }
    }

    static func makeTestKey(keyId: String) -> (privateKey: Curve25519.Signing.PrivateKey, publicKey: Data, trust: UpdateTrustedKeys) {
        let privateKey = Curve25519.Signing.PrivateKey()
        let raw = privateKey.publicKey.rawRepresentation
        return (privateKey, raw, UpdateTrustedKeys(keys: [keyId: raw]))
    }
}

enum UpdateEnvelope {
    static let schema: Int64 = 1
    static let algorithm = "Ed25519"

    /// Signs the exact raw manifest bytes. Tooling/tests only; no production key is stored here.
    static func sign(manifestBytes: Data, keyId: String, privateKey: Curve25519.Signing.PrivateKey) throws -> Data {
        guard UpdateTrustedKeys.validKeyId(keyId) else { throw UpdateSecurityError.untrustedKey(keyId) }
        guard manifestBytes.count <= 65_536 else { throw UpdateSecurityError.manifestTooLarge }
        let signature = try privateKey.signature(for: manifestBytes)
        let object: [String: Any] = [
            "schema": schema,
            "algorithm": algorithm,
            "keyId": keyId,
            "manifest": manifestBytes.base64EncodedString(),
            "signature": signature.base64EncodedString(),
        ]
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    static func decodeStrictBase64(_ raw: String, maxBytes: Int) throws -> Data {
        guard raw.utf8.count <= ((maxBytes + 2) / 3) * 4 + 8,
              let data = Data(base64Encoded: raw),
              data.count <= maxBytes,
              data.base64EncodedString() == raw else {
            throw UpdateSecurityError.unsupportedEnvelope
        }
        return data
    }

    static func parseEnvelope(_ data: Data, trust: UpdateTrustedKeys) throws -> (manifestBytes: Data, keyId: String, signature: Data) {
        let value: StrictJSONValue
        do {
            value = try StrictJSONParser.parse(data, maxBytes: 131_072)
        } catch let error as UpdateSecurityError {
            // A duplicate JSON member is an ambiguity attack, not an unknown format.
            if case .duplicateField = error { throw error }
            throw UpdateSecurityError.unsupportedEnvelope
        }
        guard case .object(let pairs) = value else { throw UpdateSecurityError.unsupportedEnvelope }
        let allowed: Set<String> = ["schema", "algorithm", "keyId", "manifest", "signature"]
        var fields = [String: StrictJSONValue]()
        for member in pairs {
            guard allowed.contains(member.key) else { throw UpdateSecurityError.unknownField(member.key) }
            guard fields[member.key] == nil else { throw UpdateSecurityError.duplicateField(member.key) }
            fields[member.key] = member.value
        }
        for key in allowed where fields[key] == nil { throw UpdateSecurityError.missingField(key) }
        guard case .integer(let schema)? = fields["schema"], schema == Self.schema else {
            throw UpdateSecurityError.unsupportedEnvelope
        }
        guard case .string(let algorithm)? = fields["algorithm"], algorithm == Self.algorithm else {
            throw UpdateSecurityError.unsupportedEnvelope
        }
        guard case .string(let keyId)? = fields["keyId"], UpdateTrustedKeys.validKeyId(keyId) else {
            throw UpdateSecurityError.untrustedKey("invalid-key-id")
        }
        guard case .string(let manifestBase64)? = fields["manifest"],
              case .string(let signatureBase64)? = fields["signature"] else {
            throw UpdateSecurityError.unsupportedEnvelope
        }
        let manifestBytes = try decodeStrictBase64(manifestBase64, maxBytes: 65_536)
        let signature = try decodeStrictBase64(signatureBase64, maxBytes: 64)
        guard signature.count == 64 else { throw UpdateSecurityError.invalidSignature }
        try trust.verify(keyId: keyId, signature: signature, data: manifestBytes)
        return (manifestBytes, keyId, signature)
    }
}

// MARK: - Manifest

struct UpdatePackage: Equatable {
    let kind: String
    let url: URL
    let urlString: String
    let size: Int64
    let sha256: String
}

struct UpdateManifest: Equatable {
    let schema: Int
    let appId: String
    let bundleId: String
    let platform: String
    let architecture: String
    let channel: UpdateChannel
    let version: UpdateVersion
    let build: String
    let sequence: Int64
    let minimumOS: UpdateVersion
    let package: UpdatePackage
    let notes: [String: String]
    let notesDigest: String
    let dataSchema: Int
    let keyId: String
    let manifestSHA256: String
    let envelopeSHA256: String

    var identityVersion: String { version.raw }
}

struct VerifiedUpdate: Equatable {
    let manifest: UpdateManifest
    let manifestBytes: Data
    let envelopeBytes: Data
    let manifestSHA256: String
    let envelopeSHA256: String
}

struct UpdateAcceptanceContext {
    let installedVersion: UpdateVersion
    let installedBuild: String
    let installedDataSchema: Int
    let lastAcceptedSequence: Int64
    let lastAcceptedVersion: String?
    let lastAcceptedDigest: String?
    /// sequence -> digest for every manifest ever accepted or verified.
    let seenSequences: [String: String]
    /// version -> digest for every manifest ever accepted or verified.
    let seenVersions: [String: String]
    let badDigests: Set<String>
    let badSequence: Int64
    let badVersion: String?
}

struct UpdatePolicy {
    var expectedAppId: String = "club.huaidj.toolbox"
    var expectedBundleId: String = "club.huaidj.toolbox"
    var architecture: String
    var channel: UpdateChannel
    var osVersion: UpdateVersion
    var allowedPackageHosts: Set<String>
    var requiredFullPathPrefix: String = "/updates/toolbox/full/"
    var maxPackageBytes: Int64 = 2 * 1024 * 1024 * 1024
    var minPackageBytes: Int64 = 1
    var maximumDataSchema: Int = 1_000_000
    var trust: UpdateTrustedKeys

    static func hostArchitecture() -> String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unsupported"
        #endif
    }

    static func hostOSVersion() -> UpdateVersion {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return UpdateVersion("\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)") ?? UpdateVersion("15.0.0")!
    }
}

struct KnownGoodIdentity: Codable, Equatable {
    let version: String
    let build: String
    let sequence: Int64
    let digest: String
    let size: Int64
    let dataSchema: Int
    let envelopeSHA256: String
}

enum UpdateManifestVerifier {
    private static func fields(_ value: StrictJSONValue, allowed: Set<String>, required: Set<String>) throws -> [String: StrictJSONValue] {
        guard case .object(let pairs) = value else { throw UpdateSecurityError.malformedJSON("expected object") }
        var map = [String: StrictJSONValue]()
        for member in pairs {
            guard allowed.contains(member.key) else { throw UpdateSecurityError.unknownField(member.key) }
            guard map[member.key] == nil else { throw UpdateSecurityError.duplicateField(member.key) }
            map[member.key] = member.value
        }
        for key in required where map[key] == nil { throw UpdateSecurityError.missingField(key) }
        return map
    }

    private static func string(_ map: [String: StrictJSONValue], _ key: String) throws -> String {
        guard case .string(let s)? = map[key] else { throw UpdateSecurityError.invalidField(key) }
        return s
    }

    private static func integer(_ map: [String: StrictJSONValue], _ key: String) throws -> Int64 {
        guard case .integer(let n)? = map[key] else { throw UpdateSecurityError.invalidField(key) }
        return n
    }

    private static func bool(_ map: [String: StrictJSONValue], _ key: String) throws -> Bool {
        guard case .bool(let b)? = map[key] else { throw UpdateSecurityError.invalidField(key) }
        return b
    }

    static func parseManifest(_ manifestBytes: Data) throws -> UpdateManifest {
        guard manifestBytes.count <= 65_536 else { throw UpdateSecurityError.manifestTooLarge }
        let value = try StrictJSONParser.parse(manifestBytes, maxBytes: 65_536)
        let keys: Set<String> = [
            "schema", "appId", "bundleId", "platform", "architecture", "channel",
            "version", "build", "sequence", "minimumOS", "package", "notes",
            "notesDigest", "dataSchema",
        ]
        let map = try fields(value, allowed: keys, required: keys)
        let schema = try integer(map, "schema")
        guard schema == 1 else { throw UpdateSecurityError.invalidField("schema") }
        let appId = try string(map, "appId")
        let bundleId = try string(map, "bundleId")
        guard !appId.isEmpty, appId.utf8.count <= 128 else { throw UpdateSecurityError.invalidField("appId") }
        guard !bundleId.isEmpty, bundleId.utf8.count <= 128 else { throw UpdateSecurityError.invalidField("bundleId") }
        let platform = try string(map, "platform")
        guard platform == "macOS" else { throw UpdateSecurityError.platformMismatch }
        let architecture = try string(map, "architecture")
        guard ["arm64", "x86_64"].contains(architecture) else { throw UpdateSecurityError.invalidField("architecture") }
        let channelRaw = try string(map, "channel")
        guard let channel = UpdateChannel(rawValue: channelRaw) else { throw UpdateSecurityError.invalidField("channel") }
        let versionRaw = try string(map, "version")
        guard let version = UpdateVersion(versionRaw, requireThree: true) else { throw UpdateSecurityError.invalidField("version") }
        let build = try string(map, "build")
        guard build.utf8.count <= 24, build.range(of: #"\A[1-9][0-9]*(?:\.(?:0|[1-9][0-9]*)){0,2}\z"#, options: .regularExpression) != nil else {
            throw UpdateSecurityError.invalidField("build")
        }
        let sequence = try integer(map, "sequence")
        guard sequence >= 1, sequence <= 9_999_999_999_999 else { throw UpdateSecurityError.invalidField("sequence") }
        let minimumRaw = try string(map, "minimumOS")
        guard let minimumOS = UpdateVersion(minimumRaw, requireThree: false) else { throw UpdateSecurityError.invalidField("minimumOS") }
        let dataSchemaInt = try integer(map, "dataSchema")
        guard dataSchemaInt >= 1, dataSchemaInt <= 1_000_000 else { throw UpdateSecurityError.dataSchemaRejected }
        let dataSchema = Int(dataSchemaInt)

        guard case .object? = map["package"] else { throw UpdateSecurityError.invalidField("package") }
        let packageAllowed: Set<String> = ["kind", "url", "size", "sha256"]
        let packageMap = try fields(map["package"]!, allowed: packageAllowed, required: packageAllowed)
        let kind = try string(packageMap, "kind")
        guard kind == "full" else { throw UpdateSecurityError.packageNotFull }
        let urlString = try string(packageMap, "url")
        guard urlString.utf8.count <= 2048, let url = URL(string: urlString), url.absoluteString == urlString else {
            throw UpdateSecurityError.packageURLRejected
        }
        guard url.scheme == "https", let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              (url.port == nil || url.port == 443), url.fragment == nil, url.query == nil else {
            throw UpdateSecurityError.packageURLRejected
        }
        let size = try integer(packageMap, "size")
        let sha256 = try string(packageMap, "sha256")
        guard UpdateCrypto.isLowercaseHex(sha256, count: 64) else { throw UpdateSecurityError.invalidField("sha256") }
        let package = UpdatePackage(kind: kind, url: url, urlString: urlString, size: size, sha256: sha256)

        guard case .object? = map["notes"] else { throw UpdateSecurityError.invalidField("notes") }
        let notesMap = try fields(map["notes"]!, allowed: ["zh-Hans", "en"], required: ["zh-Hans", "en"])
        var notes = [String: String]()
        for locale in ["zh-Hans", "en"] {
            let text = try string(notesMap, locale)
            let bytes = text.utf8.count
            guard bytes >= 1, bytes <= 16_384 else { throw UpdateSecurityError.invalidField("notes.\(locale)") }
            notes[locale] = text
        }
        let notesDigest = try string(map, "notesDigest")
        guard UpdateCrypto.isLowercaseHex(notesDigest, count: 64) else { throw UpdateSecurityError.invalidField("notesDigest") }
        guard notesDigest == UpdateCrypto.notesDigest(notes) else { throw UpdateSecurityError.notesDigestMismatch }

        return UpdateManifest(
            schema: Int(schema), appId: appId, bundleId: bundleId, platform: platform,
            architecture: architecture, channel: channel, version: version, build: build,
            sequence: sequence, minimumOS: minimumOS, package: package, notes: notes,
            notesDigest: notesDigest, dataSchema: dataSchema, keyId: "",
            manifestSHA256: UpdateCrypto.sha256Hex(manifestBytes), envelopeSHA256: ""
        )
    }

    static func verifyEnvelopeAndParse(_ envelopeData: Data, trust: UpdateTrustedKeys) throws -> VerifiedUpdate {
        guard envelopeData.count <= 131_072 else { throw UpdateSecurityError.unsupportedEnvelope }
        let parsed = try UpdateEnvelope.parseEnvelope(envelopeData, trust: trust)
        var manifest = try parseManifest(parsed.manifestBytes)
        manifest = UpdateManifest(
            schema: manifest.schema, appId: manifest.appId, bundleId: manifest.bundleId,
            platform: manifest.platform, architecture: manifest.architecture, channel: manifest.channel,
            version: manifest.version, build: manifest.build, sequence: manifest.sequence,
            minimumOS: manifest.minimumOS, package: manifest.package, notes: manifest.notes,
            notesDigest: manifest.notesDigest, dataSchema: manifest.dataSchema, keyId: parsed.keyId,
            manifestSHA256: UpdateCrypto.sha256Hex(parsed.manifestBytes),
            envelopeSHA256: UpdateCrypto.sha256Hex(envelopeData)
        )
        return VerifiedUpdate(
            manifest: manifest, manifestBytes: parsed.manifestBytes, envelopeBytes: envelopeData,
            manifestSHA256: manifest.manifestSHA256, envelopeSHA256: manifest.envelopeSHA256
        )
    }

    static func validatePackageURL(_ package: UpdatePackage, policy: UpdatePolicy) throws {
        guard package.kind == "full" else { throw UpdateSecurityError.packageNotFull }
        guard let components = URLComponents(string: package.urlString),
              components.scheme == "https", let host = components.host?.lowercased(),
              policy.allowedPackageHosts.contains(host),
              components.user == nil, components.password == nil,
              components.port == nil || components.port == 443,
              components.query == nil, components.fragment == nil else {
            throw UpdateSecurityError.packageURLRejected
        }
        guard let decodedPath = components.percentEncodedPath.removingPercentEncoding else {
            throw UpdateSecurityError.packageURLRejected
        }
        let lowered = decodedPath.lowercased()
        let forbidden = ["delta", "patch", "incremental", "diff", "binarypatch"]
        let pieces = decodedPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard decodedPath.hasPrefix(policy.requiredFullPathPrefix),
              !decodedPath.contains("//"), !decodedPath.contains("/../"), !decodedPath.contains("/./"),
              !pieces.contains(".."), !pieces.contains("."), !lowered.contains("%2e"), !lowered.contains("%2f"),
              !forbidden.contains(where: { lowered.contains($0) }),
              ["pkg", "dmg", "zip"].contains((decodedPath as NSString).pathExtension.lowercased()) else {
            throw UpdateSecurityError.packageURLRejected
        }
        guard package.size >= policy.minPackageBytes, package.size <= policy.maxPackageBytes else {
            throw UpdateSecurityError.packageSizeRejected
        }
        guard package.size <= 4 * 1024 * 1024 * 1024, package.urlString.utf8.count <= 2048 else {
            throw UpdateSecurityError.packageSizeRejected
        }
    }

    static func verifyUpdate(envelopeData: Data, policy: UpdatePolicy, context: UpdateAcceptanceContext) throws -> VerifiedUpdate {
        guard ["arm64", "x86_64"].contains(policy.architecture) else { throw UpdateSecurityError.architectureMismatch }
        let verified = try verifyEnvelopeAndParse(envelopeData, trust: policy.trust)
        let manifest = verified.manifest
        guard manifest.appId == policy.expectedAppId else { throw UpdateSecurityError.appIdMismatch }
        guard manifest.bundleId == policy.expectedBundleId else { throw UpdateSecurityError.bundleIdMismatch }
        guard manifest.platform == "macOS" else { throw UpdateSecurityError.platformMismatch }
        guard manifest.architecture == policy.architecture else { throw UpdateSecurityError.architectureMismatch }
        // The local trusted channel is policy.channel; a manifest can never widen or override it.
        guard manifest.channel == policy.channel else { throw UpdateSecurityError.channelMismatch }
        guard manifest.minimumOS <= policy.osVersion else { throw UpdateSecurityError.minimumOSUnsupported }
        guard manifest.dataSchema <= policy.maximumDataSchema else { throw UpdateSecurityError.dataSchemaRejected }
        try validatePackageURL(manifest.package, policy: policy)

        let digest = manifest.package.sha256
        if context.badDigests.contains(digest) { throw UpdateSecurityError.badPackageReplay }
        if context.lastAcceptedDigest == digest { throw UpdateSecurityError.digestReplay }
        if let seen = context.seenVersions[manifest.version.raw] {
            if seen != digest { throw UpdateSecurityError.sameVersionDifferentDigest }
            throw UpdateSecurityError.sequenceReplay
        }
        if let seen = context.seenSequences[String(manifest.sequence)] {
            if seen != digest {
                // The same sequence number re-declared by a different version than the manifest
                // that originally owned it is a sequence replay. A digest conflict on a never-seen
                // version/sequence (e.g. a manifest that collides with a bad-package record) is
                // reported as a same-version/sequence digest anomaly.
                if context.seenVersions.contains(where: { $0.value == seen && $0.key != manifest.version.raw }) {
                    throw UpdateSecurityError.sequenceReplay
                }
                throw UpdateSecurityError.sameVersionDifferentDigest
            }
            throw UpdateSecurityError.sequenceReplay
        }
        if let badVersionRaw = context.badVersion, let badVersion = UpdateVersion(badVersionRaw, requireThree: true),
           manifest.version <= badVersion {
            throw UpdateSecurityError.forwardRepairNotNewer
        }
        if manifest.sequence <= context.badSequence { throw UpdateSecurityError.sequenceReplay }
        guard manifest.version > context.installedVersion else { throw UpdateSecurityError.versionNotNewer }
        if let lastRaw = context.lastAcceptedVersion, let last = UpdateVersion(lastRaw, requireThree: true),
           manifest.version <= last {
            throw UpdateSecurityError.versionNotNewer
        }
        if manifest.sequence <= context.lastAcceptedSequence { throw UpdateSecurityError.sequenceReplay }
        return verified
    }

    static func verifyRollback(envelopeData: Data, policy: UpdatePolicy, expected: KnownGoodIdentity) throws -> VerifiedUpdate {
        let verified = try verifyEnvelopeAndParse(envelopeData, trust: policy.trust)
        let manifest = verified.manifest
        guard manifest.appId == policy.expectedAppId, manifest.bundleId == policy.expectedBundleId,
              manifest.platform == "macOS", manifest.architecture == policy.architecture else {
            throw UpdateSecurityError.rollbackIdentityMismatch
        }
        guard manifest.version.raw == expected.version, manifest.build == expected.build,
              manifest.sequence == expected.sequence, manifest.package.sha256 == expected.digest,
              manifest.package.size == expected.size, manifest.dataSchema == expected.dataSchema,
              verified.envelopeSHA256 == expected.envelopeSHA256 else {
            throw UpdateSecurityError.rollbackIdentityMismatch
        }
        try validatePackageURL(manifest.package, policy: policy)
        return verified
    }
}

// MARK: - Download and quarantine staging

struct UpdateDownloadRequest: Equatable {
    let url: URL
    let expectedSize: Int64
    let maxBytes: Int64
}

protocol UpdateDownloading {
    func download(_ request: UpdateDownloadRequest, to destination: URL) throws
}

final class UpdateNoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Real HTTPS downloader used by the app. No redirects, no cookies, no credentials.
/// It never writes outside the quarantine destination supplied by the staging layer.
final class URLSessionUpdateDownloader: UpdateDownloading {
    func download(_ request: UpdateDownloadRequest, to destination: URL) throws {
        guard request.url.scheme == "https", request.maxBytes > 0 else {
            throw UpdateSecurityError.downloadFailed("invalid request")
        }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        let delegate = UpdateNoRedirectDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var req = URLRequest(url: request.url)
        req.setValue("HuaiDJ-Toolbox-Updater", forHTTPHeaderField: "User-Agent")
        let semaphore = DispatchSemaphore(value: 0)
        var temporary: URL?
        var failure: Error?
        var response: URLResponse?
        let task = session.downloadTask(with: req) { url, resp, error in
            temporary = url
            response = resp
            failure = error
            semaphore.signal()
        }
        task.resume()
        semaphore.wait()
        if let failure { throw UpdateSecurityError.downloadFailed(failure.localizedDescription) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == request.url else {
            throw UpdateSecurityError.downloadFailed("unexpected HTTP response or redirect")
        }
        if http.expectedContentLength >= 0 && http.expectedContentLength != request.expectedSize {
            throw UpdateSecurityError.packageSizeMismatch
        }
        guard let temporary else { throw UpdateSecurityError.downloadFailed("missing file") }
        defer { try? FileManager.default.removeItem(at: temporary) }
        let attrs = try FileManager.default.attributesOfItem(atPath: temporary.path)
        guard let size = (attrs[.size] as? NSNumber)?.int64Value, size >= 0 else {
            throw UpdateSecurityError.downloadFailed("bad temporary file")
        }
        guard size == request.expectedSize, size <= request.maxBytes else {
            throw UpdateSecurityError.packageSizeMismatch
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            throw UpdateSecurityError.downloadFailed("destination exists")
        }
        do {
            try FileManager.default.moveItem(at: temporary, to: destination)
        } catch {
            throw UpdateSecurityError.downloadFailed(error.localizedDescription)
        }
    }
}

struct StagedPackage: Equatable {
    let transactionId: String
    let verified: VerifiedUpdate
    let directory: URL
    let packageURL: URL
    let metadataURL: URL
    let size: Int64
    let sha256: String
}

enum StagingFault: Equatable {
    case none
    case failBeforeMetadataWrite
    case corruptMetadataReadback
}

struct StagingMetadata: Codable, Equatable {
    let schema: Int
    let transactionId: String
    let manifestEnvelope: Data
    let envelopeSHA256: String
    let manifestSHA256: String
    let version: String
    let build: String
    let sequence: Int64
    let size: Int64
    let sha256: String
}

struct UpdateStaging {
    let root: URL
    var stagingRoot: URL { root.appendingPathComponent("staging", isDirectory: true) }
    var knownGoodRoot: URL { root.appendingPathComponent("known-good", isDirectory: true) }

    init(root: URL) {
        self.root = root.standardizedFileURL
    }

    func ensureRoot() throws {
        try Self.makeDirectoryPrivate(root)
        try Self.makeDirectoryPrivate(stagingRoot)
        try Self.makeDirectoryPrivate(knownGoodRoot)
    }

    static func makeDirectoryPrivate(_ url: URL) throws {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: url.path, isDirectory: &isDir) {
            guard isDir.boolValue else { throw UpdateSecurityError.stagingFailure("not a directory: \(url.lastPathComponent)") }
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        } else {
            try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }
    }

    static func fsyncDirectory(_ url: URL) {
        let fd = open(url.path, O_RDONLY | O_DIRECTORY)
        if fd >= 0 {
            _ = fsync(fd)
            close(fd)
        }
    }

    static func fsyncFile(_ url: URL) throws {
        let fd = open(url.path, O_RDWR | O_NOFOLLOW)
        guard fd >= 0 else { throw UpdateSecurityError.stagingFailure("open fsync failed") }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw UpdateSecurityError.stagingFailure("fsync failed") }
    }

    static func isRegularFile(_ url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFREG
    }

    func stagingDirectory(for digest: String) -> URL {
        stagingRoot.appendingPathComponent(digest, isDirectory: true)
    }

    func destroyStaging(digest: String) throws {
        let dir = stagingDirectory(for: digest)
        guard UpdateCrypto.isLowercaseHex(digest, count: 64) else { throw UpdateSecurityError.stagingFailure("bad digest") }
        let fm = FileManager.default
        if fm.fileExists(atPath: dir.path) {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            if let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: nil) {
                for case let item as URL in enumerator {
                    try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: item.path)
                }
            }
            try fm.removeItem(at: dir)
        }
        guard !fm.fileExists(atPath: dir.path) else {
            throw UpdateSecurityError.stagingFailure("could not destroy staging")
        }
    }

    func cleanupOrphanStaging(keeping digest: String? = nil) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: stagingRoot.path) else { return }
        let entries = try fm.contentsOfDirectory(at: stagingRoot, includingPropertiesForKeys: nil)
        for entry in entries where entry.lastPathComponent != digest {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: entry.path)
            if let enumerator = fm.enumerator(at: entry, includingPropertiesForKeys: nil) {
                for case let item as URL in enumerator {
                    try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: item.path)
                }
            }
            try? fm.removeItem(at: entry)
        }
    }

    func stage(verified: VerifiedUpdate, transactionId: String, downloader: UpdateDownloading,
               policy: UpdatePolicy, fault: StagingFault = .none) throws -> StagedPackage {
        try ensureRoot()
        try cleanupOrphanStaging()
        let manifest = verified.manifest
        let digest = manifest.package.sha256
        let dir = stagingDirectory(for: digest)
        let fm = FileManager.default
        if fm.fileExists(atPath: dir.path) {
            try destroyStaging(digest: digest)
        }
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        let part = dir.appendingPathComponent("package.part")
        let final = dir.appendingPathComponent("package.bin")
        do {
            let request = UpdateDownloadRequest(url: manifest.package.url, expectedSize: manifest.package.size,
                                                maxBytes: min(policy.maxPackageBytes, 4 * 1024 * 1024 * 1024))
            try downloader.download(request, to: part)
            try Self.verifyPackageFile(part, expectedSize: manifest.package.size, expectedDigest: digest)
            try Self.fsyncFile(part)
            try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: part.path)
            try fm.moveItem(at: part, to: final)
            Self.fsyncDirectory(dir)
            // Re-read after rename: TOCTOU-safe before returning a staged handle.
            try Self.verifyPackageFile(final, expectedSize: manifest.package.size, expectedDigest: digest)
            if fault == .failBeforeMetadataWrite {
                throw UpdateSecurityError.stagingFailure("injected before metadata write")
            }
            let metadata = StagingMetadata(
                schema: 1, transactionId: transactionId, manifestEnvelope: verified.envelopeBytes,
                envelopeSHA256: verified.envelopeSHA256, manifestSHA256: verified.manifestSHA256,
                version: manifest.version.raw, build: manifest.build, sequence: manifest.sequence,
                size: manifest.package.size, sha256: digest
            )
            let metadataURL = dir.appendingPathComponent("stage.json")
            let encoded = try JSONEncoder().encode(metadata)
            try Self.writeAtomic(encoded, to: metadataURL, permissions: 0o600)
            if fault == .corruptMetadataReadback {
                throw UpdateSecurityError.stagingFailure("injected metadata readback mismatch")
            }
            let readback = try Data(contentsOf: metadataURL)
            guard let decoded = try? JSONDecoder().decode(StagingMetadata.self, from: readback),
                  decoded == metadata,
                  UpdateCrypto.sha256Hex(readback) == UpdateCrypto.sha256Hex(encoded) else {
                throw UpdateSecurityError.stagingFailure("metadata readback mismatch")
            }
            try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
            Self.fsyncDirectory(stagingRoot)
            return StagedPackage(transactionId: transactionId, verified: verified, directory: dir,
                                 packageURL: final, metadataURL: metadataURL,
                                 size: manifest.package.size, sha256: digest)
        } catch {
            try? destroyStaging(digest: digest)
            throw error
        }
    }

    static func verifyPackageFile(_ url: URL, expectedSize: Int64, expectedDigest: String) throws {
        guard isRegularFile(url) else { throw UpdateSecurityError.stagingFailure("package is not a regular file") }
        let measured: (size: Int64, digest: String)
        do {
            measured = try UpdateCrypto.sha256File(url, maxBytes: expectedSize)
        } catch UpdateSecurityError.packageSizeRejected {
            // A download longer than the signed manifest length is a length mismatch for this
            // package, never a reason to accept or retry the bad artifact.
            throw UpdateSecurityError.packageSizeMismatch
        }
        guard measured.size == expectedSize else { throw UpdateSecurityError.packageSizeMismatch }
        guard measured.digest == expectedDigest else { throw UpdateSecurityError.packageDigestMismatch }
    }

    func verifyStaged(_ staged: StagedPackage) throws {
        guard staged.directory.standardizedFileURL == stagingDirectory(for: staged.sha256).standardizedFileURL else {
            throw UpdateSecurityError.stagingFailure("staged directory mismatch")
        }
        try Self.verifyPackageFile(staged.packageURL, expectedSize: staged.verified.manifest.package.size,
                                   expectedDigest: staged.verified.manifest.package.sha256)
        let readback = try Data(contentsOf: staged.metadataURL)
        guard let decoded = try? JSONDecoder().decode(StagingMetadata.self, from: readback),
              decoded.transactionId == staged.transactionId,
              decoded.envelopeSHA256 == staged.verified.envelopeSHA256,
              decoded.manifestSHA256 == staged.verified.manifestSHA256,
              decoded.size == staged.size, decoded.sha256 == staged.sha256,
              decoded.version == staged.verified.manifest.version.raw,
              decoded.sequence == staged.verified.manifest.sequence else {
            throw UpdateSecurityError.stagingFailure("staging metadata mismatch")
        }
        guard UpdateCrypto.sha256Hex(decoded.manifestEnvelope) == decoded.envelopeSHA256 else {
            throw UpdateSecurityError.stagingFailure("staging envelope digest mismatch")
        }
    }

    func loadStaged(digest: String, trust: UpdateTrustedKeys) throws -> StagedPackage {
        guard UpdateCrypto.isLowercaseHex(digest, count: 64) else { throw UpdateSecurityError.stagingFailure("bad digest") }
        let dir = stagingDirectory(for: digest)
        let metadataURL = dir.appendingPathComponent("stage.json")
        let packageURL = dir.appendingPathComponent("package.bin")
        let readback = try Data(contentsOf: metadataURL)
        let decoded = try JSONDecoder().decode(StagingMetadata.self, from: readback)
        guard decoded.sha256 == digest, decoded.schema == 1,
              decoded.size > 0 else { throw UpdateSecurityError.stagingFailure("bad staging metadata") }
        guard decoded.manifestEnvelope.count <= 131_072,
              UpdateCrypto.sha256Hex(decoded.manifestEnvelope) == decoded.envelopeSHA256 else {
            throw UpdateSecurityError.stagingFailure("bad staged envelope")
        }
        let verified = try UpdateManifestVerifier.verifyEnvelopeAndParse(decoded.manifestEnvelope, trust: trust)
        guard verified.envelopeSHA256 == decoded.envelopeSHA256,
              verified.manifestSHA256 == decoded.manifestSHA256,
              verified.manifest.package.sha256 == digest,
              verified.manifest.package.size == decoded.size,
              verified.manifest.version.raw == decoded.version,
              verified.manifest.build == decoded.build,
              verified.manifest.sequence == decoded.sequence else {
            throw UpdateSecurityError.stagingFailure("staged metadata identity mismatch")
        }
        let staged = StagedPackage(
            transactionId: decoded.transactionId,
            verified: verified,
            directory: dir, packageURL: packageURL, metadataURL: metadataURL,
            size: decoded.size, sha256: decoded.sha256
        )
        try verifyStaged(staged)
        return staged
    }

    static func writeAtomic(_ data: Data, to url: URL, permissions: Int = 0o600) throws {
        let fm = FileManager.default
        let directory = url.deletingLastPathComponent()
        let temp = directory.appendingPathComponent(".tmp-\(UUID().uuidString)")
        // Create writable first; final (possibly read-only) permissions are applied with fchmod
        // after the bytes are written and fsynced, before the atomic rename.
        let createPermissions = permissions | 0o200
        guard fm.fileExists(atPath: temp.path) == false,
              fm.createFile(atPath: temp.path, contents: Data(), attributes: [.posixPermissions: createPermissions]) else {
            throw UpdateSecurityError.storeWriteFailed("create temp failed")
        }
        let fd = open(temp.path, O_WRONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            let code = errno
            throw UpdateSecurityError.storeWriteFailed("open temp failed (\(code): \(String(cString: strerror(code))))")
        }
        var success = false
        defer {
            close(fd)
            if !success { unlink(temp.path) }
        }
        let bytes = [UInt8](data)
        var written = 0
        while written < bytes.count {
            let n = bytes.withUnsafeBytes { raw in
                write(fd, raw.baseAddress!.advanced(by: written), bytes.count - written)
            }
            if n <= 0 {
                if errno == EINTR { continue }
                throw UpdateSecurityError.storeWriteFailed("write failed")
            }
            written += n
        }
        guard fsync(fd) == 0 else { throw UpdateSecurityError.storeWriteFailed("fsync failed") }
        guard fchmod(fd, mode_t(permissions)) == 0 else { throw UpdateSecurityError.storeWriteFailed("fchmod failed") }
        close(fd)
        guard rename(temp.path, url.path) == 0 else { throw UpdateSecurityError.storeWriteFailed("rename failed") }
        fsyncDirectory(directory)
        let readback = try Data(contentsOf: url)
        guard readback == data else { throw UpdateSecurityError.storeWriteFailed("readback mismatch") }
        _ = fm
        success = true
    }
}

// MARK: - Known-good store (read-only manual rollback packages)

struct KnownGoodPackage: Equatable {
    let identity: KnownGoodIdentity
    let manifestEnvelope: Data
    let packageURL: URL
    let directory: URL
}

final class UpdateKnownGoodStore {
    let root: URL
    let staging: UpdateStaging

    init(root: URL) {
        self.root = root.standardizedFileURL
        self.staging = UpdateStaging(root: root)
    }

    var knownGoodRoot: URL { root.appendingPathComponent("known-good", isDirectory: true) }

    func directory(for digest: String) -> URL {
        knownGoodRoot.appendingPathComponent(digest, isDirectory: true)
    }

    func store(envelopeBytes: Data, verified: VerifiedUpdate, packageSource: URL,
               policy: UpdatePolicy) throws -> KnownGoodPackage {
        try staging.ensureRoot()
        let manifest = verified.manifest
        let digest = manifest.package.sha256
        try UpdateStaging.verifyPackageFile(packageSource, expectedSize: manifest.package.size,
                                           expectedDigest: digest)
        let dir = directory(for: digest)
        let fm = FileManager.default
        if fm.fileExists(atPath: dir.path) {
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            if let existing = try? load(identity: KnownGoodIdentity(
                version: manifest.version.raw, build: manifest.build, sequence: manifest.sequence,
                digest: digest, size: manifest.package.size, dataSchema: manifest.dataSchema,
                envelopeSHA256: verified.envelopeSHA256), policy: policy) {
                return existing
            }
            try? fm.removeItem(at: dir)
        }
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let pkg = dir.appendingPathComponent("package.bin")
            let env = dir.appendingPathComponent("manifest.envelope")
            let idURL = dir.appendingPathComponent("identity.json")
            try fm.copyItem(at: packageSource, to: pkg)
            try UpdateStaging.fsyncFile(pkg)
            try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: pkg.path)
            try UpdateStaging.writeAtomic(envelopeBytes, to: env, permissions: 0o444)
            let identity = KnownGoodIdentity(
                version: manifest.version.raw, build: manifest.build, sequence: manifest.sequence,
                digest: digest, size: manifest.package.size, dataSchema: manifest.dataSchema,
                envelopeSHA256: verified.envelopeSHA256
            )
            let encoded = try JSONEncoder().encode(identity)
            try UpdateStaging.writeAtomic(encoded, to: idURL, permissions: 0o444)
            try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
            UpdateStaging.fsyncDirectory(knownGoodRoot)
            try UpdateStaging.verifyPackageFile(pkg, expectedSize: manifest.package.size, expectedDigest: digest)
            return KnownGoodPackage(identity: identity, manifestEnvelope: envelopeBytes, packageURL: pkg, directory: dir)
        } catch {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            try? fm.removeItem(at: dir)
            throw error
        }
    }

    func load(identity: KnownGoodIdentity, policy: UpdatePolicy) throws -> KnownGoodPackage {
        let dir = directory(for: identity.digest)
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir.path) else { throw UpdateSecurityError.knownGoodUnavailable }
        let pkg = dir.appendingPathComponent("package.bin")
        let envURL = dir.appendingPathComponent("manifest.envelope")
        let idURL = dir.appendingPathComponent("identity.json")
        guard let envelope = try? Data(contentsOf: envURL),
              let idData = try? Data(contentsOf: idURL),
              let storedIdentity = try? JSONDecoder().decode(KnownGoodIdentity.self, from: idData),
              storedIdentity == identity,
              UpdateCrypto.sha256Hex(envelope) == identity.envelopeSHA256 else {
            throw UpdateSecurityError.knownGoodTampered
        }
        let verified: VerifiedUpdate
        do {
            verified = try UpdateManifestVerifier.verifyRollback(envelopeData: envelope, policy: policy, expected: identity)
        } catch {
            throw UpdateSecurityError.knownGoodTampered
        }
        do {
            try UpdateStaging.verifyPackageFile(pkg, expectedSize: identity.size, expectedDigest: identity.digest)
        } catch {
            throw UpdateSecurityError.knownGoodTampered
        }
        guard verified.manifest.package.sha256 == identity.digest else {
            throw UpdateSecurityError.knownGoodTampered
        }
        return KnownGoodPackage(identity: identity, manifestEnvelope: envelope, packageURL: pkg, directory: dir)
    }
}

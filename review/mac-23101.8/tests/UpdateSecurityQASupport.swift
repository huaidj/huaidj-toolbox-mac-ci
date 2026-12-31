import Foundation
import CryptoKit
import Darwin

// Offline QA support for the update security core. All keys are generated at runtime in
// this process and exist only in memory / temporary directories; none are production keys.

var qaPassed = 0
var qaFailed: [String] = []

func qaExpect(_ condition: Bool, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
    if condition {
        qaPassed += 1
    } else {
        let text = "\(message) [line \(line)]"
        qaFailed.append(text)
        print("FAIL \(text)")
    }
}

func qaExpectError(_ message: String, file: StaticString = #filePath, line: UInt = #line,
                   matches: (UpdateSecurityError) -> Bool = { _ in true },
                   _ body: () throws -> Void) {
    do {
        try body()
        qaExpect(false, "\(message): expected error but call succeeded", line: line)
    } catch let error as UpdateSecurityError {
        qaExpect(matches(error), "\(message): unexpected error \(error)", line: line)
    } catch {
        qaExpect(false, "\(message): unexpected non-security error \(error)", line: line)
    }
}

func qaTempDir(_ label: String) -> URL {
    let base = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    let url = base.appendingPathComponent("huai-update-qa-\(label)-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func qaRemoveTree(_ url: URL) {
    let fm = FileManager.default
    guard fm.fileExists(atPath: url.path) else { return }
    if let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: nil) {
        for case let item as URL in enumerator {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: item.path)
        }
    }
    try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    try? fm.removeItem(at: url)
}

func qaPayload(_ label: String, size: Int = 4096) -> Data {
    let seed = UInt8(label.utf8.reduce(0) { ($0 &+ Int($1)) % 251 })
    var data = Data(count: size)
    for index in 0..<size {
        data[index] = UInt8((index &* 131 &+ Int(seed)) % 251)
    }
    return data
}

struct QAKey {
    let keyId: String
    let privateKey: Curve25519.Signing.PrivateKey
    let publicKey: Data
    let trust: UpdateTrustedKeys
}

func qaMakeKey(_ label: String = "k") -> QAKey {
    let keyId = "qa-\(label)-\(UpdateCrypto.randomHex(4))"
    let made = UpdateTrustedKeys.makeTestKey(keyId: keyId)
    return QAKey(keyId: keyId, privateKey: made.privateKey, publicKey: made.publicKey, trust: made.trust)
}

func qaPolicy(_ key: QAKey, architecture: String = "arm64", channel: UpdateChannel = .stable,
              osVersion: String = "15.0.0", allowedHosts: Set<String> = ["releases.huaidj.club"],
              trust: UpdateTrustedKeys? = nil, maxPackageBytes: Int64 = 2 * 1024 * 1024 * 1024,
              maximumDataSchema: Int = 1_000_000) -> UpdatePolicy {
    UpdatePolicy(expectedAppId: "club.huaidj.toolbox", expectedBundleId: "club.huaidj.toolbox",
                 architecture: architecture, channel: channel, osVersion: UpdateVersion(osVersion)!,
                 allowedPackageHosts: allowedHosts, requiredFullPathPrefix: "/updates/toolbox/full/",
                 maxPackageBytes: maxPackageBytes, minPackageBytes: 1,
                 maximumDataSchema: maximumDataSchema, trust: trust ?? key.trust)
}

struct QAUpdate {
    let manifestBytes: Data
    let envelope: Data
    let payload: Data
    let digest: String
    let version: String
    let build: String
    let sequence: Int64
}

let qaDefaultNotes: [String: String] = [
    "en": "Stability and security improvements.",
    "zh-Hans": "稳定性与安全性改进。",
]

func qaMakeUpdate(key: QAKey, payload: Data,
                  appId: String = "club.huaidj.toolbox",
                  bundleId: String = "club.huaidj.toolbox",
                  platform: String = "macOS",
                  architecture: String = "arm64",
                  channel: String = "stable",
                  version: String = "2.31.2",
                  build: String = "23101.9",
                  sequence: Int64 = 101,
                  minimumOS: String = "14.0",
                  url: String? = nil,
                  kind: String = "full",
                  size: Int64? = nil,
                  sha256: String? = nil,
                  notes: [String: String] = qaDefaultNotes,
                  notesDigestOverride: String? = nil,
                  dataSchema: Int = 1,
                  schema: Int = 1,
                  extraRoot: [String: Any] = [:],
                  removeRoot: [String] = [],
                  extraPackage: [String: Any] = [:],
                  removePackage: [String] = [],
                  rawManifest: String? = nil,
                  signWith: QAKey? = nil) -> QAUpdate {
    let digest = sha256 ?? UpdateCrypto.sha256Hex(payload)
    let sizeValue = size ?? Int64(payload.count)
    let urlString = url ?? "https://releases.huaidj.club/updates/toolbox/full/HuaiDJ-\(version).pkg"
    var package: [String: Any] = ["kind": kind, "url": urlString, "size": sizeValue, "sha256": digest]
    for key in removePackage { package.removeValue(forKey: key) }
    for (k, v) in extraPackage { package[k] = v }
    var manifest: [String: Any] = [
        "schema": schema, "appId": appId, "bundleId": bundleId, "platform": platform,
        "architecture": architecture, "channel": channel, "version": version, "build": build,
        "sequence": sequence, "minimumOS": minimumOS, "package": package, "notes": notes,
        "notesDigest": notesDigestOverride ?? UpdateCrypto.notesDigest(notes), "dataSchema": dataSchema,
    ]
    for key in removeRoot { manifest.removeValue(forKey: key) }
    for (k, v) in extraRoot { manifest[k] = v }
    let manifestBytes: Data
    if let rawManifest {
        manifestBytes = Data(rawManifest.utf8)
    } else {
        manifestBytes = try! JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
    }
    let signer = signWith ?? key
    let envelope = try! UpdateEnvelope.sign(manifestBytes: manifestBytes, keyId: signer.keyId, privateKey: signer.privateKey)
    return QAUpdate(manifestBytes: manifestBytes, envelope: envelope, payload: payload, digest: digest,
                    version: version, build: build, sequence: sequence)
}

func qaVerifyError(_ update: QAUpdate, policy: UpdatePolicy, context: UpdateAcceptanceContext) -> UpdateSecurityError? {
    do {
        _ = try UpdateManifestVerifier.verifyUpdate(envelopeData: update.envelope, policy: policy, context: context)
        return nil
    } catch let error as UpdateSecurityError {
        return error
    } catch {
        return .invalidField("non-security error: \(error)")
    }
}

func qaExpectVerify(_ update: QAUpdate, policy: UpdatePolicy, context: UpdateAcceptanceContext,
                    _ expected: UpdateSecurityError?, _ label: String, line: UInt = #line) {
    let actual = qaVerifyError(update, policy: policy, context: context)
    qaExpect(actual == expected, "\(label): expected \(String(describing: expected)), got \(String(describing: actual))", line: line)
}

func qaExpectVerifyReject(_ update: QAUpdate, policy: UpdatePolicy, context: UpdateAcceptanceContext,
                          _ label: String, line: UInt = #line) {
    let actual = qaVerifyError(update, policy: policy, context: context)
    qaExpect(actual != nil, "\(label): expected rejection, got success", line: line)
}

func qaCtx(base: QAUpdate, installedVersion: String = "2.31.1", installedBuild: String = "23101.8",
           dataSchema: Int = 1, lastSequence: Int64 = 100, lastVersion: String? = "2.31.1",
           lastDigest: String? = nil, seenSequences: [String: String]? = nil,
           seenVersions: [String: String]? = nil, badDigests: Set<String> = [],
           badSequence: Int64 = 0, badVersion: String? = nil) -> UpdateAcceptanceContext {
    UpdateAcceptanceContext(
        installedVersion: UpdateVersion(installedVersion, requireThree: true)!,
        installedBuild: installedBuild, installedDataSchema: dataSchema,
        lastAcceptedSequence: lastSequence, lastAcceptedVersion: lastVersion,
        lastAcceptedDigest: lastDigest ?? base.digest,
        seenSequences: seenSequences ?? [String(base.sequence): base.digest],
        seenVersions: seenVersions ?? [base.version: base.digest],
        badDigests: badDigests, badSequence: badSequence, badVersion: badVersion
    )
}

func qaIsInvalidField(_ error: UpdateSecurityError?) -> Bool {
    if case .invalidField? = error { return true }
    return false
}
func qaIsDownloadFailed(_ error: UpdateSecurityError?) -> Bool {
    if case .downloadFailed? = error { return true }
    return false
}
func qaIsApplyFailed(_ error: UpdateSecurityError?) -> Bool {
    if case .applyFailed? = error { return true }
    return false
}
func qaIsRollbackFailed(_ error: UpdateSecurityError?) -> Bool {
    if case .rollbackFailed? = error { return true }
    return false
}
func qaIsStagingFailure(_ error: UpdateSecurityError?) -> Bool {
    if case .stagingFailure? = error { return true }
    return false
}
func qaIsStoreCorrupted(_ error: Error) -> Bool {
    if let sec = error as? UpdateSecurityError, case .storeCorrupted = sec { return true }
    return false
}
func qaLeaseBusyRoles(_ error: UpdateSecurityError) -> [String]? {
    if case .leaseBusy(let roles) = error { return roles }
    return nil
}
func qaIsSimulatedCrash(_ error: UpdateSecurityError, _ point: UpdateFaultPoint) -> Bool {
    error == .simulatedCrash(point.rawValue)
}
func qaIsTooLate(_ error: UpdateSecurityError, phase: String) -> Bool {
    error == .tooLateIrreversible(phase)
}
func qaIsAuthorizationRequired(_ error: UpdateSecurityError) -> Bool {
    error == .authorizationRequired
}
func qaIsCancelled(_ error: UpdateSecurityError) -> Bool {
    error == .cancelled
}
func qaIsMigrationIncompatible(_ error: UpdateSecurityError) -> Bool {
    error == .migrationIncompatible
}
func qaIsChildInvalid(_ error: UpdateSecurityError) -> Bool {
    error == .childTokenInvalid
}

// MARK: - Envelope helpers

func qaEnvelopeFields(_ data: Data) -> [String: Any] {
    (try! JSONSerialization.jsonObject(with: data)) as! [String: Any]
}

func qaEnvelopeSignature(_ envelope: Data) -> Data {
    let dict = qaEnvelopeFields(envelope)
    return Data(base64Encoded: dict["signature"] as! String)!
}

func qaEnvelopeRebuild(_ envelope: Data, manifest: Data? = nil, signature: Data? = nil,
                       swap: [String: Any] = [:]) -> Data {
    var dict = qaEnvelopeFields(envelope)
    if let manifest { dict["manifest"] = manifest.base64EncodedString() }
    if let signature { dict["signature"] = signature.base64EncodedString() }
    for (key, value) in swap {
        if let text = value as? String, text == "__DELETE__" {
            dict.removeValue(forKey: key)
        } else {
            dict[key] = value
        }
    }
    return try! JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys])
}

// MARK: - Simulated platform, health and downloader

enum MockDownloadMode {
    case ok
    case corruptByte
    case truncate(Int)
    case oversize
    case networkFailure
}

final class MockDownloader: UpdateDownloading {
    let payload: Data
    let mode: MockDownloadMode
    init(payload: Data, mode: MockDownloadMode = .ok) {
        self.payload = payload
        self.mode = mode
    }
    func download(_ request: UpdateDownloadRequest, to destination: URL) throws {
        switch mode {
        case .ok:
            try payload.write(to: destination)
        case .corruptByte:
            var data = payload
            data[data.count - 1] ^= 0xFF
            try data.write(to: destination)
        case .truncate(let length):
            try Data(payload.prefix(max(0, length))).write(to: destination)
        case .oversize:
            var data = payload
            data.append(0x00)
            try data.write(to: destination)
        case .networkFailure:
            throw NSError(domain: "qa.network", code: 1, userInfo: [NSLocalizedDescriptionKey: "simulated network failure"])
        }
    }
}

final class MockPlatform: UpdateApplying, UpdatePlatformAdapter {
    var identity: UpdateInstalledIdentity
    var applyCalls = 0
    var rollbackCalls = 0
    var onApply: (() -> Void)?
    var onRollback: (() -> Void)?
    var throwOnApply = false
    var throwOnRollback = false
    var corruptIdentityAfterApply = false
    var corruptIdentityOnRollback = false

    init(identity: UpdateInstalledIdentity) {
        self.identity = identity
    }

    func readInstalledIdentity() -> UpdateInstalledIdentity? {
        identity
    }

    func applyUpdate(transaction: UpdateTransactionRecord, verified: VerifiedUpdate, packageURL: URL) throws {
        applyCalls += 1
        onApply?()
        if throwOnApply {
            throw NSError(domain: "qa.apply", code: 1, userInfo: [NSLocalizedDescriptionKey: "simulated apply failure"])
        }
        if corruptIdentityAfterApply {
            identity = UpdateInstalledIdentity(version: transaction.version, build: "wrong-build", dataSchema: transaction.dataSchema)
            return
        }
        identity = UpdateInstalledIdentity(version: transaction.version, build: transaction.build, dataSchema: transaction.dataSchema)
    }

    func rollbackUpdate(transaction: UpdateTransactionRecord, verified: VerifiedUpdate, packageURL: URL,
                        knownGood: KnownGoodIdentity) throws {
        rollbackCalls += 1
        onRollback?()
        if throwOnRollback {
            throw NSError(domain: "qa.rollback", code: 1, userInfo: [NSLocalizedDescriptionKey: "simulated rollback failure"])
        }
        if corruptIdentityOnRollback {
            identity = UpdateInstalledIdentity(version: knownGood.version, build: "wrong-old-build", dataSchema: knownGood.dataSchema)
            return
        }
        identity = UpdateInstalledIdentity(version: knownGood.version, build: knownGood.build, dataSchema: knownGood.dataSchema)
    }
}

final class MockHealth: UpdateHealthChecking {
    var result: UpdateHealthResult
    var checkCalls = 0
    init(result: UpdateHealthResult = .healthy) {
        self.result = result
    }
    func checkHealth(expected: UpdateTransactionRecord) -> UpdateHealthResult {
        checkCalls += 1
        return result
    }
}

// MARK: - Harness

final class QAHarness {
    let root: URL
    let key: QAKey
    let policy: UpdatePolicy
    let basePayload: Data
    let newPayload: Data
    let base: QAUpdate
    let platform: MockPlatform
    let health: MockHealth
    let migration: (Int, Int) -> Bool
    var engine: SecureUpdateEngine
    var businessBlockedDuringApply: Bool?
    var businessBlockedDuringRollback: Bool?

    init(healthResult: UpdateHealthResult = .healthy,
         migration: @escaping (Int, Int) -> Bool = { $0 == $1 },
         baseSchema: Int = 1) throws {
        let root = qaTempDir("engine")
        let key = qaMakeKey()
        let policy = qaPolicy(key)
        let basePayload = qaPayload("base")
        let newPayload = qaPayload("new")
        let base = qaMakeUpdate(key: key, payload: basePayload, version: "2.31.1", build: "23101.8",
                                sequence: 100, dataSchema: baseSchema)
        let platform = MockPlatform(identity: UpdateInstalledIdentity(version: "2.31.1", build: "23101.8", dataSchema: baseSchema))
        let health = MockHealth(result: healthResult)
        let source = root.appendingPathComponent("input-known-good.pkg")
        try basePayload.write(to: source)
        let engine = SecureUpdateEngine(root: root, policy: policy, applier: platform, health: health,
                                        adapter: platform, migrationEvaluator: migration)
        _ = try engine.bootstrap(installed: platform.identity, knownGoodEnvelope: base.envelope,
                                 knownGoodPackageSource: source)
        self.root = root
        self.key = key
        self.policy = policy
        self.basePayload = basePayload
        self.newPayload = newPayload
        self.base = base
        self.platform = platform
        self.health = health
        self.migration = migration
        self.engine = engine
    }

    func makeEngine() -> SecureUpdateEngine {
        SecureUpdateEngine(root: root, policy: policy, applier: platform, health: health,
                           adapter: platform, migrationEvaluator: migration)
    }

    /// Models kernel release of all flocks held by the current engine (process death) and rebuilds
    /// a fresh coordinator/engine over the same persistent directory.
    @discardableResult
    func rebuild() -> SecureUpdateEngine {
        engine.simulateProcessCrash()
        let fresh = makeEngine()
        engine = fresh
        return fresh
    }

    func candidate(version: String = "2.31.2", build: String = "23101.9", sequence: Int64 = 101,
                   payload: Data? = nil, dataSchema: Int = 1, architecture: String = "arm64",
                   channel: String = "stable", minimumOS: String = "14.0") -> QAUpdate {
        qaMakeUpdate(key: key, payload: payload ?? newPayload, architecture: architecture,
                     channel: channel, version: version, build: build, sequence: sequence,
                     minimumOS: minimumOS, dataSchema: dataSchema)
    }

    func downloader(_ payload: Data? = nil, _ mode: MockDownloadMode = .ok) -> MockDownloader {
        MockDownloader(payload: payload ?? newPayload, mode: mode)
    }

    func stage(_ update: QAUpdate, id: String? = nil) throws -> UpdateTransactionRecord {
        try engine.stageUpdate(envelopeData: update.envelope, transactionId: id, downloader: downloader(update.payload))
    }

    /// A successful install (apply + healthy version health) for the current candidate.
    func stageAndInstall(version: String = "2.31.2", build: String = "23101.9", sequence: Int64 = 101,
                         payload: Data? = nil) throws -> UpdateTransactionRecord {
        let update = candidate(version: version, build: build, sequence: sequence, payload: payload)
        let tx = try stage(update)
        return try engine.requestInstall(transactionId: tx.transactionId, userConfirmed: true)
    }

    func probeBusiness(_ id: String = "qa-probe-business") -> UpdateSecurityError? {
        let coordinator = UpdateLeaseCoordinator(root: root)
        do {
            let lease = try coordinator.acquireBusinessLease(role: .qualityCheck, id: id, note: "qa probe")
            lease.release()
            return nil
        } catch let error as UpdateSecurityError {
            return error
        } catch {
            return .leaseFailed("\(error)")
        }
    }

    func stagingPackageURL(_ update: QAUpdate) -> URL {
        engine.staging.stagingDirectory(for: update.digest).appendingPathComponent("package.bin")
    }
}

// MARK: - Subprocess helper test binary

func qaExecutablePath() -> String {
    Bundle.main.executablePath ?? CommandLine.arguments[0]
}

final class HelperProc {
    let process = Process()
    let outPipe = Pipe()
    let inPipe = Pipe()
    private var buffer = Data()

    init(root: URL, mode: String, leaseId: String? = nil, extraEnv: [String: String] = [:]) throws {
        process.executableURL = URL(fileURLWithPath: qaExecutablePath())
        var env = ProcessInfo.processInfo.environment
        env["HUAIDJ_QA_HELPER"] = "1"
        env["HUAIDJ_QA_MODE"] = mode
        env["HUAIDJ_QA_ROOT"] = root.path
        if let leaseId { env["HUAIDJ_QA_LEASE_ID"] = leaseId }
        for (key, value) in extraEnv { env[key] = value }
        process.environment = env
        process.standardOutput = outPipe
        process.standardError = outPipe
        process.standardInput = inPipe
        try process.run()
        if mode == "admit-wait" || mode == "hold-business" || mode == "hold-install" {
            guard let line = readLine(timeout: 6), line == "READY" else {
                throw NSError(domain: "qa.helper", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "helper \(mode) did not become READY"])
            }
        }
    }

    var pid: Int32 { process.processIdentifier }

    func readLine(timeout: TimeInterval) -> String? {
        let fd = outPipe.fileHandleForReading.fileDescriptor
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if let newline = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer.subdata(in: buffer.startIndex..<newline)
                buffer.removeSubrange(buffer.startIndex...newline)
                return String(data: lineData, encoding: .utf8)
            }
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { return nil }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, Int32(max(1, remaining * 1000)))
            if ready < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if ready == 0 { return nil }
            let chunk = outPipe.fileHandleForReading.availableData
            if chunk.isEmpty {
                return buffer.isEmpty ? nil : String(data: buffer, encoding: .utf8)
            }
            buffer.append(chunk)
        }
    }

    func send(_ line: String) {
        guard process.isRunning else { return }
        inPipe.fileHandleForWriting.write(Data((line + "\n").utf8))
    }

    func admit(_ environment: [String: String]) -> (code: Int32?, output: [String]) {
        let data = try! JSONSerialization.data(withJSONObject: environment, options: [.sortedKeys])
        send("ADMIT " + data.base64EncodedString())
        var lines: [String] = []
        while let line = readLine(timeout: 6) {
            lines.append(line)
            if line.hasPrefix("EXITCODE ") {
                return (Int32(line.dropFirst("EXITCODE ".count)), lines)
            }
        }
        return (nil, lines)
    }

    func terminateAndWait() {
        if process.isRunning {
            process.terminate()
            process.waitUntilExit()
        }
    }

    func waitExit(timeout: TimeInterval = 6) -> Int32 {
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline { usleep(20_000) }
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
        return process.terminationStatus
    }

    deinit {
        if process.isRunning {
            process.terminate()
            process.waitUntilExit()
        }
    }
}

func qaRunOneShot(root: URL, mode: String, extraEnv: [String: String] = [:]) throws -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: qaExecutablePath())
    var env = ProcessInfo.processInfo.environment
    env["HUAIDJ_QA_HELPER"] = "1"
    env["HUAIDJ_QA_MODE"] = mode
    env["HUAIDJ_QA_ROOT"] = root.path
    for (key, value) in extraEnv { env[key] = value }
    process.environment = env
    let out = Pipe()
    process.standardOutput = out
    process.standardError = out
    try process.run()
    process.waitUntilExit()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
}

/// Entry point for subprocess helpers, dispatched from `UpdateSecurityQA.main` before tests run.
func qaRunHelper() -> Int32 {
    let env = ProcessInfo.processInfo.environment
    guard let mode = env["HUAIDJ_QA_MODE"], let rootPath = env["HUAIDJ_QA_ROOT"] else {
        print("HELPER_BAD_ENV")
        return 2
    }
    let root = URL(fileURLWithPath: rootPath, isDirectory: true)
    let coordinator = UpdateLeaseCoordinator(root: root)
    switch mode {
    case "hold-business":
        do {
            let lease = try coordinator.acquireBusinessLease(
                role: .conversion, id: env["HUAIDJ_QA_LEASE_ID"] ?? "helper-conversion-001",
                note: "qa helper holds business lease")
            print("READY")
            fflush(stdout)
            withExtendedLifetime(lease) {
                while true { sleep(1) }
            }
            return 0
        } catch {
            print("HELPER_ERROR \(error)")
            fflush(stdout)
            return 2
        }
    case "hold-install":
        do {
            let lease = try coordinator.acquireInstallLease(timeoutSeconds: 5, note: "qa helper holds install lease")
            print("READY")
            fflush(stdout)
            withExtendedLifetime(lease) {
                while true { sleep(1) }
            }
            return 0
        } catch {
            print("HELPER_ERROR \(error)")
            fflush(stdout)
            return 2
        }
    case "admit-wait":
        print("READY")
        fflush(stdout)
        while let line = readLine() {
            if line == "EXIT" { return 0 }
            if line.hasPrefix("ADMIT ") {
                let raw = String(line.dropFirst("ADMIT ".count))
                guard let data = Data(base64Encoded: raw),
                      let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: String] else {
                    print("EXITCODE 9")
                    fflush(stdout)
                    continue
                }
                let code = UpdateLeaseCoordinator.childAdmissionCLI(root: root, environment: object)
                print("EXITCODE \(code)")
                fflush(stdout)
            }
        }
        return 0
    case "probe-install":
        do {
            let lease = try coordinator.acquireInstallLease(timeoutSeconds: 0, note: "qa one-shot probe")
            lease.release()
            print("ACQUIRED")
            return 0
        } catch {
            print("BUSY \(error)")
            return 3
        }
    case "probe-business":
        do {
            let lease = try coordinator.acquireBusinessLease(
                role: .conversion, id: "helper-probe-\(getpid())", note: "qa one-shot probe")
            lease.release()
            print("ACQUIRED")
            return 0
        } catch {
            print("BUSY \(error)")
            return 3
        }
    case "issue-and-die":
        do {
            let lease = try coordinator.acquireBusinessLease(
                role: .conversion, id: "mgr-die-001", note: "qa dying manager")
            guard let pidRaw = env["HUAIDJ_QA_TARGET_PID"], let target = Int32(pidRaw) else {
                print("HELPER_BAD_ENV")
                return 2
            }
            let admission = try lease.issueChildAdmission(role: .helper, childPid: target)
            let data = try JSONSerialization.data(withJSONObject: admission.environment, options: [.sortedKeys])
            print("ENV \(data.base64EncodedString())")
            fflush(stdout)
            return 0
        } catch {
            print("HELPER_ERROR \(error)")
            return 2
        }
    default:
        print("HELPER_UNKNOWN_MODE")
        return 2
    }
}

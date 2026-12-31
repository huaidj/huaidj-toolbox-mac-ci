import Foundation
import CryptoKit

// Isolated real-bundle integration QA for the macOS update gate. Everything is created under
// /private/tmp; every Ed25519 key is generated per run; codesign uses ad-hoc signing only.
// This file never touches /Applications, production feeds, production keys or user preferences.

private let bqFM = FileManager.default

private func bqReviewRoot() -> URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
}

private func bqSuite(_ label: String) throws -> URL {
    let raw = "/private/tmp/hua-update-int-\(label)-\(UUID().uuidString.prefix(8).lowercased())"
    try bqFM.createDirectory(atPath: raw, withIntermediateDirectories: true,
                             attributes: [.posixPermissions: 0o700])
    return URL(fileURLWithPath: raw, isDirectory: true).standardizedFileURL
}

struct BQRunResult {
    let status: Int32
    let stdout: String
    let stderr: String
}

@discardableResult
private func bqRun(_ executable: String, _ arguments: [String], environment: [String: String]? = nil,
                   timeout: TimeInterval = 30) throws -> BQRunResult {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    if let environment { process.environment = environment }
    let out = Pipe(); let err = Pipe()
    process.standardOutput = out; process.standardError = err
    try process.run()
    let deadline = Date().addingTimeInterval(timeout)
    while process.isRunning && Date() < deadline { usleep(20_000) }
    if process.isRunning {
        process.terminate()
        usleep(300_000)
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        process.waitUntilExit()
        throw NSError(domain: "BQ", code: 124,
                      userInfo: [NSLocalizedDescriptionKey: "process timed out: \(executable) \(arguments)"])
    }
    process.waitUntilExit()
    let outData = out.fileHandleForReading.readDataToEndOfFile()
    let errData = err.fileHandleForReading.readDataToEndOfFile()
    return BQRunResult(status: process.terminationStatus,
                       stdout: String(data: outData, encoding: .utf8) ?? "",
                       stderr: String(data: errData, encoding: .utf8) ?? "")
}

private func bqInfoPlist(app: URL) throws -> [String: Any] {
    let data = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
    guard let dict = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
        throw NSError(domain: "BQ", code: 1, userInfo: [NSLocalizedDescriptionKey: "invalid Info.plist at \(app.path)"])
    }
    return dict
}

private func bqWriteInfoPlist(app: URL, _ info: [String: Any]) throws {
    let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    try data.write(to: app.appendingPathComponent("Contents/Info.plist"), options: .atomic)
}

private func bqSign(_ app: URL) throws {
    var result = BQRunResult(status: 1, stdout: "", stderr: "")
    for _ in 0..<6 {
        _ = try bqRun("/usr/bin/xattr", ["-cr", app.path])
        // Sign the outer app only: re-signing nested Sparkle with --deep drops the hardened
        // runtime flag from its XPC services and breaks Sparkle's installer connection.
        result = try bqRun("/usr/bin/codesign", ["--force", "--sign", "-", app.path], timeout: 30)
        if result.status == 0 { break }
        usleep(200_000)
    }
    guard result.status == 0 else {
        throw NSError(domain: "BQ", code: 2, userInfo: [NSLocalizedDescriptionKey: "codesign failed: \(result.stderr)"])
    }
    let verify = try bqRun("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path], timeout: 30)
    guard verify.status == 0 else {
        throw NSError(domain: "BQ", code: 3, userInfo: [NSLocalizedDescriptionKey: "codesign verify failed: \(verify.stderr)"])
    }
}

private let bqFixtureExecutable: URL = {
    bqReviewRoot().appendingPathComponent("test-results/fixtures/HealthFixture")
}()

private func bqMakeApp(at app: URL, version: String, build: String, schema: Int, healthMode: String) throws {
    guard bqFM.isExecutableFile(atPath: bqFixtureExecutable.path) else {
        throw NSError(domain: "BQ", code: 10,
                      userInfo: [NSLocalizedDescriptionKey: "missing HealthFixture; run tests/build_update_bundle_integration_qa.sh first"])
    }
    try bqFM.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
    try bqFM.createDirectory(at: app.appendingPathComponent("Contents/Resources"), withIntermediateDirectories: true)
    let executable = app.appendingPathComponent("Contents/MacOS/HuaiDJToolbox")
    try bqFM.copyItem(at: bqFixtureExecutable, to: executable)
    try bqFM.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    let info: [String: Any] = [
        "CFBundleIdentifier": "club.huaidj.toolbox",
        "CFBundleExecutable": "HuaiDJToolbox",
        "CFBundleName": "HuaiDJToolbox",
        "CFBundleDisplayName": "HuaiDJ Toolbox QA Fixture",
        "CFBundlePackageType": "APPL",
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleShortVersionString": version,
        "CFBundleVersion": build,
        "LSMinimumSystemVersion": "15.0",
        "HuaiDJDataSchema": NSNumber(value: schema),
    ]
    try bqWriteInfoPlist(app: app, info)
    if healthMode != "normal" {
        let modeURL = app.appendingPathComponent("Contents/Resources/health-mode.txt")
        try Data((healthMode + "\n").utf8).write(to: modeURL)
    }
    try bqSign(app)
}

private func bqZip(_ app: URL, to zip: URL) throws {
    _ = try bqRun("/usr/bin/xattr", ["-cr", app.path])
    let result = try bqRun("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", app.path, zip.path], timeout: 60)
    guard result.status == 0, bqFM.fileExists(atPath: zip.path) else {
        throw NSError(domain: "BQ", code: 11, userInfo: [NSLocalizedDescriptionKey: "ditto zip failed: \(result.stderr)"])
    }
}

private func bqDirectProbe(_ app: URL, expectedVersion: String, expectedBuild: String,
                           schema: Int = 1, timeout: TimeInterval = 15) throws -> (ok: Bool, detail: String) {
    let rootRaw = "/private/tmp/hua-update-probe-\(UUID().uuidString.prefix(8).lowercased())"
    try bqFM.createDirectory(atPath: rootRaw, withIntermediateDirectories: true)
    let root = URL(fileURLWithPath: rootRaw, isDirectory: true)
    defer { qaRemoveTree(root) }
    let marker = root.appendingPathComponent("marker.json")
    let home = root.appendingPathComponent("home")
    try bqFM.createDirectory(at: home, withIntermediateDirectories: true)
    let exe = app.appendingPathComponent("Contents/MacOS/HuaiDJToolbox")
    let env: [String: String] = [
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        "HOME": home.path,
        "TMPDIR": root.path + "/",
        "LANG": "en_US.UTF-8",
        "HUAIDJ_UPDATE_HEALTH_PROBE": "1",
        "HUAIDJ_UPDATE_HEALTH_MARKER": marker.path,
        "HUAIDJ_UPDATE_HEALTH_PROBE_TEMP": root.path,
        "HUAIDJ_UPDATE_HEALTH_MARKER_NAME": "marker.json",
        "HUAIDJ_UPDATE_EXPECTED_BUNDLE_ID": "club.huaidj.toolbox",
        "HUAIDJ_UPDATE_EXPECTED_VERSION": expectedVersion,
        "HUAIDJ_UPDATE_EXPECTED_BUILD": expectedBuild,
        "HUAIDJ_UPDATE_EXPECTED_DATA_SCHEMA": String(schema),
    ]
    let result = try bqRun(exe.path, ["--update-health-probe"], environment: env, timeout: timeout)
    guard result.status == 0,
          let data = try? Data(contentsOf: marker),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          (obj["status"] as? String) == "ok",
          (obj["protocol"] as? NSNumber)?.intValue == 1,
          (obj["bundleId"] as? String) == "club.huaidj.toolbox",
          (obj["version"] as? String) == expectedVersion,
          (obj["build"] as? String) == expectedBuild,
          (obj["dataSchema"] as? NSNumber)?.intValue == schema else {
        return (false, "exit=\(result.status) stdout=\(result.stdout) stderr=\(result.stderr)")
    }
    return (true, "exit=0 marker ok pid=\((obj["pid"] as? NSNumber)?.intValue ?? -1)")
}

struct BQScenario {
    let suite: URL
    let installRoot: URL
    let installedApp: URL
    let gateRoot: URL
    let key: QAKey
    let arch: String
    let base: QAUpdate
    let candidate: QAUpdate
    let info: [String: Any]
    let gate: ManualUpdateSecurityGate
}

private func bqInfo(publicKey: String, keyId: String, arch: String, installRoot: URL,
                    installedApp: URL, timeout: TimeInterval = 1) -> [String: Any] {
    [
        "CFBundleIdentifier": "club.huaidj.toolbox",
        "CFBundleExecutable": "HuaiDJToolbox",
        "CFBundleShortVersionString": "2.31.1",
        "CFBundleVersion": "23101.8",
        "SUFeedURL": "https://download.huaidj.club/updates/stable/\(arch)/appcast.xml",
        "SUPublicEDKey": publicKey,
        "HuaiDJUpdateKeyID": keyId,
        "HuaiDJUpdateChannel": "stable",
        "SUAllowsAutomaticUpdates": false,
        "SUAutomaticallyUpdate": false,
        "SUEnableAutomaticChecks": false,
        "SUVerifyUpdateBeforeExtraction": true,
        "SURequireFeedBundleIdentifier": true,
        "SURequireSignedFeed": true,
        "SUSignedFeedFailureExpirationInterval": 0,
        "SUAllowsInsecureUpdates": false,
        "HuaiDJUpdateInstallRoot": installRoot.path,
        "HuaiDJUpdateInstalledAppPath": installedApp.path,
        "HuaiDJUpdateRequireCodeSignature": true,
        "HuaiDJUpdateHealthProbeTimeout": timeout,
    ]
}

private func bqScenario(_ label: String, candidateMode: String = "normal",
                        candidateVersion: String = "2.31.2", candidateBuild: String = "23101.9",
                        timeout: TimeInterval = 1) throws -> BQScenario {
    let suite = try bqSuite(label)
    let installRoot = suite.appendingPathComponent("install", isDirectory: true)
    try bqFM.createDirectory(at: installRoot, withIntermediateDirectories: true)
    let installedApp = installRoot.appendingPathComponent("HuaiDJToolbox.app", isDirectory: true)
    try bqMakeApp(at: installedApp, version: "2.31.1", build: "23101.8", schema: 1, healthMode: "normal")
    let baseZip = suite.appendingPathComponent("HuaiDJ-2.31.1.zip")
    try bqZip(installedApp, to: baseZip)

    let candSrc = suite.appendingPathComponent("candidate-src", isDirectory: true)
    let candApp = candSrc.appendingPathComponent("HuaiDJToolbox.app", isDirectory: true)
    try bqMakeApp(at: candApp, version: candidateVersion, build: candidateBuild, schema: 1, healthMode: candidateMode)
    let candZip = suite.appendingPathComponent("HuaiDJ-\(candidateVersion).zip")
    try bqZip(candApp, to: candZip)

    let key = qaMakeKey("bundle")
    let arch = UpdatePolicy.hostArchitecture()
    let base = qaMakeUpdate(key: key, payload: try Data(contentsOf: baseZip), architecture: arch,
                            channel: "stable", version: "2.31.1", build: "23101.8", sequence: 100,
                            url: "https://download.huaidj.club/updates/toolbox/full/HuaiDJ-2.31.1.pkg",
                            dataSchema: 1)
    let candidate = qaMakeUpdate(key: key, payload: try Data(contentsOf: candZip), architecture: arch,
                                 channel: "stable", version: candidateVersion, build: candidateBuild,
                                 sequence: 101,
                                 url: "https://download.huaidj.club/updates/toolbox/full/HuaiDJ-\(candidateVersion).pkg",
                                 dataSchema: 1)
    let info = bqInfo(publicKey: key.publicKey.base64EncodedString(), keyId: key.keyId, arch: arch,
                      installRoot: installRoot, installedApp: installedApp, timeout: timeout)
    let gateRoot = suite.appendingPathComponent("gate", isDirectory: true)
    try bqFM.createDirectory(at: gateRoot, withIntermediateDirectories: true)
    let gate = ManualUpdateSecurityGate.live(root: gateRoot, infoDictionary: info)
    qaExpect(gate.isInstallCapable, "live() constructs real BundleUpdateInstaller from temp Info.plist trust/config (\(label))")
    let baseIdentity = UpdateInstalledIdentity(version: "2.31.1", build: "23101.8", dataSchema: 1)
    _ = try gate.bootstrapInstalledRelease(installed: baseIdentity, knownGoodEnvelope: base.envelope,
                                           knownGoodPackageSource: baseZip)
    return BQScenario(suite: suite, installRoot: installRoot, installedApp: installedApp,
                      gateRoot: gateRoot, key: key, arch: arch, base: base, candidate: candidate,
                      info: info, gate: gate)
}

private func bqCandidateIdentity(_ version: String = "2.31.2", build: String = "23101.9") -> UpdateInstalledIdentity {
    UpdateInstalledIdentity(version: version, build: build, dataSchema: 1)
}

private func bqBool(_ raw: Any?) -> Bool? {
    if let b = raw as? Bool { return b }
    if let n = raw as? NSNumber { return n.boolValue }
    if let t = raw as? String {
        switch t.uppercased() { case "YES", "TRUE", "1": return true; case "NO", "FALSE", "0": return false; default: return nil }
    }
    return nil
}

private func bqFails(_ body: () throws -> Void) -> Bool {
    do { try body(); return false } catch { return true }
}

private func bqIsAuthRequired(_ body: () throws -> Void) -> Bool {
    do { try body(); return false }
    catch let error as UpdateSecurityError { if case .authorizationRequired = error { return true }; return false }
    catch { return false }
}

private func bqLeaseBusy(_ body: () throws -> Void) -> Bool {
    do { try body(); return false }
    catch let error as UpdateSecurityError { if case .leaseBusy = error { return true }; return false }
    catch { return false }
}

private func bqHealthFailed(_ body: () throws -> Void) -> Bool {
    do { try body(); return false }
    catch let error as UpdateSecurityError { if case .healthFailed = error { return true }; return false }
    catch { return false }
}

private func bqCancelled(_ body: () throws -> Void) -> Bool {
    do { try body(); return false }
    catch let error as UpdateSecurityError { if case .cancelled = error { return true }; return false }
    catch { return false }
}

private func testLiveConfigurationFailClosedAndHostBundle() throws {
    let review = bqReviewRoot()
    let hostApp = review.appendingPathComponent("test-results/HuaiDJToolbox.app")
    let hostInfoPath = hostApp.appendingPathComponent("Contents/Info.plist")
    qaExpect(bqFM.fileExists(atPath: hostInfoPath.path), "built real host app exists for plist/health verification")
    let hostInfo = try bqInfoPlist(app: hostApp)
    qaExpect(bqBool(hostInfo["SUAllowsAutomaticUpdates"]) == false &&
             bqBool(hostInfo["SUAutomaticallyUpdate"]) == false &&
             bqBool(hostInfo["SUEnableAutomaticChecks"]) == false,
             "built host Info.plist disables Sparkle automatic check/download/install")
    qaExpect(bqBool(hostInfo["SUVerifyUpdateBeforeExtraction"]) == true &&
             bqBool(hostInfo["SURequireSignedFeed"]) == true &&
             bqBool(hostInfo["SUAllowsInsecureUpdates"]) == false &&
             (hostInfo["SUSignedFeedFailureExpirationInterval"] as? NSNumber)?.intValue == 0,
             "built host Info.plist requires signed verification and rejects insecureInfo updates")
    qaExpect(hostInfo["SUPublicEDKey"] == nil && hostInfo["HuaiDJUpdateInstallRoot"] == nil,
             "production/current host bundle carries no fake trust key or install root")
    var productionConfigRejected = false
    do { _ = try UpdateGateConfiguration.load(infoDictionary: hostInfo) } catch { productionConfigRejected = true }
    qaExpect(productionConfigRejected, "unconfigured shipped host Info.plist is rejected by UpdateGateConfiguration.load")
    let productionGate = ManualUpdateSecurityGate.live(root: try bqSuite("prod"), infoDictionary: hostInfo)
    let productionRecovery = try productionGate.recoverOnLaunch()
    qaExpect(!productionGate.isInstallCapable && productionRecovery == nil,
             "live() stays disabled fail-closed with unconfigured production Info.plist")
    qaExpect(ManualUpdateSecurityGate.automaticApplicationEnabled == false,
             "automatic application is unconditionally disabled")

    // Real headless probe of the full host app executable (no UI, no network, marker only).
    let hostProbe = try bqDirectProbe(hostApp, expectedVersion: "2.31.1", expectedBuild: "23101.8")
    qaExpect(hostProbe.ok, "real HuaiDJToolbox app executes --update-health-probe headless: \(hostProbe.detail)")

    let suite = try bqSuite("unsafeInfo")
    defer { qaRemoveTree(suite) }
    let installRoot = suite.appendingPathComponent("install", isDirectory: true)
    try bqFM.createDirectory(at: installRoot, withIntermediateDirectories: true)
    let app = installRoot.appendingPathComponent("HuaiDJToolbox.app", isDirectory: true)
    try bqMakeApp(at: app, version: "2.31.1", build: "23101.8", schema: 1, healthMode: "normal")
    let key = qaMakeKey("unsafeInfo")
    let arch = UpdatePolicy.hostArchitecture()
    var unsafeInfo = bqInfo(publicKey: key.publicKey.base64EncodedString(), keyId: key.keyId, arch: arch,
                        installRoot: installRoot, installedApp: app)
    let gateRoot = suite.appendingPathComponent("gate", isDirectory: true)
    try bqFM.createDirectory(at: gateRoot, withIntermediateDirectories: true)
    qaExpect(ManualUpdateSecurityGate.live(root: gateRoot, infoDictionary: unsafeInfo).isInstallCapable,
             "control: valid temp trust+install config constructs live installer")
    var boolUnsafeInfo = unsafeInfo; boolUnsafeInfo["SUAllowsAutomaticUpdates"] = true
    qaExpect(!ManualUpdateSecurityGate.live(root: gateRoot, infoDictionary: boolUnsafeInfo).isInstallCapable,
             "unsafeInfo SUAllowsAutomaticUpdates=true disables gate")
    var stringUnsafeInfo = unsafeInfo; stringUnsafeInfo["SUAutomaticallyUpdate"] = "YES"
    qaExpect(!ManualUpdateSecurityGate.live(root: gateRoot, infoDictionary: stringUnsafeInfo).isInstallCapable,
             "unsafeInfo SUAutomaticallyUpdate=YES disables gate")
    var insecureInfo = unsafeInfo; insecureInfo["SUAllowsInsecureUpdates"] = "YES"
    qaExpect(!ManualUpdateSecurityGate.live(root: gateRoot, infoDictionary: insecureInfo).isInstallCapable,
             "unsafeInfo SUAllowsInsecureUpdates=YES disables gate")
    var missingKeyInfo = unsafeInfo; missingKeyInfo.removeValue(forKey: "SUPublicEDKey")
    qaExpect(!ManualUpdateSecurityGate.live(root: gateRoot, infoDictionary: missingKeyInfo).isInstallCapable,
             "missing SUPublicEDKey disables gate")
    var badKeyInfo = unsafeInfo; badKeyInfo["SUPublicEDKey"] = Data(repeating: 1, count: 31).base64EncodedString()
    qaExpect(!ManualUpdateSecurityGate.live(root: gateRoot, infoDictionary: badKeyInfo).isInstallCapable,
             "non-32-byte Ed25519 key disables gate")
    var noInstallInfo = unsafeInfo; noInstallInfo.removeValue(forKey: "HuaiDJUpdateInstallRoot")
    let noInstallGate = ManualUpdateSecurityGate.live(root: gateRoot, infoDictionary: noInstallInfo)
    qaExpect(!noInstallGate.isInstallCapable &&
             bqFails { _ = try noInstallGate.stageLocalUpdate(envelopeData: Data("{}".utf8), packageFileURL: suite.appendingPathComponent("missing.zip")) },
             "valid trust without install adapter stays fail-closed for install/staging")
    unsafeInfo["HuaiDJUpdateInstallRoot"] = "/Applications"
    qaExpect(!ManualUpdateSecurityGate.live(root: gateRoot, infoDictionary: unsafeInfo).isInstallCapable,
             "unsafeInfo non-test install root is rejected")
}

private func testLiveManualInstallAndRestartNoAutoApply() throws {
    let s = try bqScenario("manual-install")
    defer { qaRemoveTree(s.suite) }
    let baseID = UpdateInstalledIdentity(version: "2.31.1", build: "23101.8", dataSchema: 1)
    let newID = bqCandidateIdentity()
    qaExpect(s.gate.installedIdentity() == baseID, "installed identity read from real isolated app bundle")
    qaExpect(!s.gate.hasActiveGateLeases(), "no gate leases before business/install operations")

    // A business lease blocks manual apply and Sparkle information checks share this gate root.
    let coordinator = UpdateLeaseCoordinator(root: s.gateRoot)
    let business = try coordinator.acquireBusinessLease(role: .conversion, id: "integration-conversion", note: "QA conversion")
    let tx = try s.gate.stageLocalUpdate(envelopeData: s.candidate.envelope,
                                         packageFileURL: s.suite.appendingPathComponent("HuaiDJ-2.31.2.zip"))
    qaExpect(tx.phase == .awaitingAuthorization, "manual local staging stops at awaitingAuthorization")
    qaExpect(s.gate.installedIdentity() == baseID, "staging verified package never modifies installed app")
    qaExpect(s.gate.hasActiveGateLeases(), "active business lease is visible to UI/Sparkle check gate")
    qaExpect(bqLeaseBusy {
        _ = try s.gate.requestInstall(transactionId: tx.transactionId, userConfirmed: true)
    }, "manual install is refused while conversion business lease is held")
    qaExpect(s.gate.installedIdentity() == baseID, "lease-busy refusal leaves installed app unchanged")
    qaExpect(try s.gate.currentSnapshot()?.transaction?.phase == .awaitingLease,
             "busy manual install is tracked as awaitingLease, not applied")
    business.release()
    qaExpect(!s.gate.hasActiveGateLeases(), "releasing business lease clears active gate state")

    qaExpect(bqIsAuthRequired {
        _ = try s.gate.requestInstall(transactionId: tx.transactionId, userConfirmed: false)
    }, "per-attempt userConfirmed=false is rejected")
    qaExpect(s.gate.installedIdentity() == baseID, "unconfirmed install attempt changes nothing")

    // Fresh gate instance over the same persistent state = restart before installation.
    let restarted = ManualUpdateSecurityGate.live(root: s.gateRoot, infoDictionary: s.info)
    let prepared = try restarted.prepareOnLaunch()
    qaExpect(prepared.state?.transaction?.phase == .awaitingAuthorization,
             "restart recovery clears install authorization and keeps valid staged update un-applied")
    qaExpect(prepared.report?.actions.contains("no-autoapply") == true ||
             prepared.report?.actions.contains("cleared-install-authorization") == true,
             "restart recovery explicitly reports no-autoapply")
    qaExpect(restarted.installedIdentity() == baseID, "restart without user confirmation leaves old app installed")
    qaExpect(bqIsAuthRequired {
        _ = try restarted.requestInstall(transactionId: tx.transactionId, userConfirmed: false)
    }, "restarted gate still requires explicit user confirmation")

    let installed = try restarted.requestInstall(transactionId: tx.transactionId, userConfirmed: true)
    qaExpect(installed.phase == .healthy, "explicit manual confirmation applies then confirms runtime health")
    qaExpect(restarted.installedIdentity() == newID, "installed bundle is the real new version after apply")
    qaExpect(!restarted.hasActiveGateLeases(), "overlay install lease released after healthy commit")
    let probe = try bqDirectProbe(s.installedApp, expectedVersion: "2.31.2", expectedBuild: "23101.9")
    qaExpect(probe.ok, "new installed bundle passes real headless health probe: \(probe.detail)")

    let afterHealthy = try restarted.prepareOnLaunch()
    qaExpect(afterHealthy.state?.transaction?.phase == .healthy && restarted.installedIdentity() == newID,
             "restart after healthy install does not reapply or regress")
}

private func testBusinessCancelReleasesWithoutApply() throws {
    let s = try bqScenario("cancel-lease")
    defer { qaRemoveTree(s.suite) }
    let baseID = UpdateInstalledIdentity(version: "2.31.1", build: "23101.8", dataSchema: 1)
    let coordinator = UpdateLeaseCoordinator(root: s.gateRoot)
    let business = try coordinator.acquireBusinessLease(role: .qualityCheck, id: "integration-qc", note: "QA quality check")
    let tx = try s.gate.stageLocalUpdate(envelopeData: s.candidate.envelope,
                                         packageFileURL: s.suite.appendingPathComponent("HuaiDJ-2.31.2.zip"))
    qaExpect(bqLeaseBusy {
        _ = try s.gate.requestInstall(transactionId: tx.transactionId, userConfirmed: true)
    }, "manual install queued behind held quality-check lease")
    let cancelled = try s.gate.cancel(transactionId: tx.transactionId, reason: "QA user cancelled while busy")
    qaExpect(cancelled >= 1, "cancel while awaitingLease records cancellation epoch")
    qaExpect(try s.gate.currentSnapshot()?.transaction?.phase == .cancelled,
             "cancelled transaction is persisted before business lease releases")
    business.release()
    qaExpect(!s.gate.hasActiveGateLeases(), "after business release and cancel no active lease is retained")
    qaExpect(!s.gate.hasActiveGateLeases(), "cancelled install holds no overlay lease")
    qaExpect(bqCancelled {
        _ = try s.gate.requestInstall(transactionId: tx.transactionId, userConfirmed: true)
    }, "cancelled transaction cannot be applied after release/retry")
    let fresh = ManualUpdateSecurityGate.live(root: s.gateRoot, infoDictionary: s.info)
    let prep = try fresh.prepareOnLaunch()
    qaExpect(prep.state?.transaction?.phase == .cancelled, "restart recovery preserves cancelled phase")
    qaExpect(fresh.installedIdentity() == baseID, "cancelled transaction never changes installed app across restart")
    qaExpect(!fresh.hasActiveGateLeases(), "no install overlay lease survives restart of cancelled transaction")
}

private func testHealthFailureRollbackVariants() throws {
    let variants: [(mode: String, label: String, timeout: TimeInterval)] = [
        ("exit-9", "crash", 1),
        ("timeout", "timeout", 1),
        ("wrong-marker", "wrong-version marker", 1),
        ("exit-0-no-marker", "legacy/no marker", 1),
    ]
    for variant in variants {
        let s = try bqScenario("health-\(variant.label)", candidateMode: variant.mode, timeout: variant.timeout)
        defer { qaRemoveTree(s.suite) }
        let baseID = UpdateInstalledIdentity(version: "2.31.1", build: "23101.8", dataSchema: 1)
        let newID = bqCandidateIdentity()
        let tx = try s.gate.stageLocalUpdate(envelopeData: s.candidate.envelope,
                                             packageFileURL: s.suite.appendingPathComponent("HuaiDJ-2.31.2.zip"))
        let failed = bqHealthFailed {
            _ = try s.gate.requestInstall(transactionId: tx.transactionId, userConfirmed: true)
        }
        qaExpect(failed, "health variant \(variant.label): executable probe failure is reported as healthFailed")
        qaExpect(s.gate.installedIdentity() == newID, "health variant \(variant.label): failed new bundle is left for explicit recovery")
        qaExpect(try s.gate.currentSnapshot()?.transaction?.phase == .rollbackPending,
                 "health variant \(variant.label): transaction waits in rollbackPending")
        qaExpect(s.gate.hasActiveGateLeases(), "health variant \(variant.label): failed install retains exclusive overlay lease until explicit rollback")
    qaExpect(bqLeaseBusy {
        _ = try UpdateLeaseCoordinator(root: s.gateRoot).acquireBusinessLease(role: .conversion, id: "post-failure-busy", note: "QA")
    }, "health variant \(variant.label): business work is refused while rollbackPending holds the overlay")
        let failedProbe = try bqDirectProbe(s.installedApp, expectedVersion: "2.31.2", expectedBuild: "23101.9")
        qaExpect(!failedProbe.ok, "health variant \(variant.label): independent real probe also rejects failed bundle")

        // Fresh gate = restart after health failure (the old process' kernel locks are gone).
        // Recovery must not auto-rollback or auto-apply.
        s.gate.simulateProcessCrashForQA()
        let fresh = ManualUpdateSecurityGate.live(root: s.gateRoot, infoDictionary: s.info)
        let prepared = try fresh.prepareOnLaunch()
        qaExpect(prepared.report?.finalPhase == .rollbackPending,
                 "health variant \(variant.label): restart keeps rollbackPending awaiting explicit confirmation")
        qaExpect(fresh.installedIdentity() == newID, "health variant \(variant.label): restart does not auto-rollback")
        qaExpect(bqIsAuthRequired {
            _ = try fresh.rollback(transactionId: tx.transactionId, userConfirmed: false)
        }, "health variant \(variant.label): rollback without confirmation is refused")
        let rolled = try fresh.rollback(transactionId: tx.transactionId, userConfirmed: true)
        qaExpect(rolled.phase == .rolledBack, "health variant \(variant.label): confirmed rollback completes to known-good")
        qaExpect(fresh.installedIdentity() == baseID, "health variant \(variant.label): known-good base app restored")
        qaExpect(!fresh.hasActiveGateLeases(), "health variant \(variant.label): rollback releases overlay lease")
        let baseProbe = try bqDirectProbe(s.installedApp, expectedVersion: "2.31.1", expectedBuild: "23101.8")
        qaExpect(baseProbe.ok, "health variant \(variant.label): restored known-good app passes real health probe")
    }
}

private func testRealSparkleManualHostWithTempTrust() throws {
    let review = bqReviewRoot()
    let fixtureSource = review.appendingPathComponent("test-results/fixtures/SparkleHostFixture.app")
    qaExpect(bqFM.fileExists(atPath: fixtureSource.path),
             "SparkleHostFixture.app built with embedded official Sparkle 2.11.2 exists")
    guard bqFM.fileExists(atPath: fixtureSource.path) else { return }
    let suite = try bqSuite("sparkle-host")
    defer { qaRemoveTree(suite) }
    let app = suite.appendingPathComponent("SparkleHostFixture.app", isDirectory: true)
    try bqFM.copyItem(at: fixtureSource, to: app)
    let key = qaMakeKey("sparkle-temp")
    let arch = UpdatePolicy.hostArchitecture()
    var info = try bqInfoPlist(app: app)
    // This feed is an intentionally closed local port: Sparkle must start and fail the
    // information check cleanly, never reaching an install or a production feed.
    info["SUFeedURL"] = "https://127.0.0.1:9/updates/stable/\(arch)/appcast.xml"
    info["SUPublicEDKey"] = key.publicKey.base64EncodedString()
    info["HuaiDJUpdateChannel"] = "stable"
    info["SUAllowsAutomaticUpdates"] = "NO"
    info["SUAutomaticallyUpdate"] = "NO"
    info["SUEnableAutomaticChecks"] = "NO"
    info["SUVerifyUpdateBeforeExtraction"] = "YES"
    info["SUAllowsInsecureUpdates"] = "NO"
    info["SURequireFeedBundleIdentifier"] = "YES"
    info["SURequireSignedFeed"] = "YES"
    info["SUSignedFeedFailureExpirationInterval"] = 0
    try bqWriteInfoPlist(app: app, info)
    try bqSign(app)
    let gateConfig = try UpdateGateConfiguration.load(infoDictionary: info)
    qaExpect(gateConfig.channel == .stable && gateConfig.policy.architecture == arch,
             "temporary Ed25519 Info.plist trust loads through real UpdateGateConfiguration")
    var unsafeInfo = info; unsafeInfo["SUEnableAutomaticChecks"] = "YES"
    var rejected = false
    do { _ = try UpdateGateConfiguration.load(infoDictionary: unsafeInfo) } catch { rejected = true }
    qaExpect(rejected, "Sparkle automatic check flag is rejected by gate configuration")

    let executable = app.appendingPathComponent("Contents/MacOS/SparkleHostFixture")
    qaExpect(bqFM.isExecutableFile(atPath: executable.path), "Sparkle host fixture executable exists")
    let beforeHash = UpdateCrypto.sha256Hex(try Data(contentsOf: executable))
    let home = suite.appendingPathComponent("home", isDirectory: true)
    let tmp = suite.appendingPathComponent("tmp", isDirectory: true)
    try bqFM.createDirectory(at: home, withIntermediateDirectories: true)
    try bqFM.createDirectory(at: tmp, withIntermediateDirectories: true)
    let run = try bqRun(executable.path, [], environment: [
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        "HOME": home.path,
        "TMPDIR": tmp.path + "/",
        "LANG": "en_US.UTF-8",
    ], timeout: 30)
    let combined = run.stdout + "\n" + run.stderr
    qaExpect(run.status == 0, "real Sparkle 2.11.2 host fixture starts and completes manual info check (exit=\(run.status)): \(combined.prefix(400))")
    qaExpect(combined.contains("SPARKLE_BRIDGE_OPERATIONAL=true"),
             "real SPUUpdater started with temporary Info.plist trust in isolated app bundle")
    qaExpect(combined.contains("SPARKLE_PROBE_STARTED=true") && combined.contains("OUTCOME:"),
             "real Sparkle manual information check invoked its callback without install")
    qaExpect(!combined.contains("已安装") && !combined.contains("installing"),
             "real Sparkle probe never installed or downloaded an update")
    let afterHash = UpdateCrypto.sha256Hex(try Data(contentsOf: executable))
    qaExpect(beforeHash == afterHash, "real Sparkle information check did not alter the host app executable")
}

private func testNegotiatedPackageIdentityRejections() throws {
    // Verify real BundleUpdateInstaller rejects wrong bundle/arch/channel/OS and tampered zip before swap.
    let s = try bqScenario("identity-rejections")
    defer { qaRemoveTree(s.suite) }
    let baseID = UpdateInstalledIdentity(version: "2.31.1", build: "23101.8", dataSchema: 1)
    let arch = s.arch
    func signed(_ label: String, version: String = "2.31.2", build: String = "23101.9",
                seq: Int64 = 101, architecture: String? = nil, channel: String = "stable",
                minimumOS: String = "14.0", dataSchema: Int = 1, payload: Data? = nil) -> QAUpdate {
        qaMakeUpdate(key: s.key, payload: payload ?? s.candidate.payload, architecture: architecture ?? arch,
                     channel: channel, version: version, build: build, sequence: seq,
                     minimumOS: minimumOS, url: "https://download.huaidj.club/updates/toolbox/full/HuaiDJ-\(version).pkg",
                     dataSchema: dataSchema)
    }
    var rejectedCount = 0
    let badIdentityUpdates: [QAUpdate] = [
        signed("arch", architecture: arch == "arm64" ? "x86_64" : "arm64"),
        signed("channel", channel: "preview"),
        signed("os", minimumOS: "99.0"),
        signed("version", version: "2.31.0", build: "23101.7", seq: 102),
        signed("sequence", seq: 100),
    ]
    let badLabels = ["arch", "channel", "os", "version", "sequence"]
    for (idx, bad) in badIdentityUpdates.enumerated() {
        do {
            _ = try s.gate.stageLocalUpdate(envelopeData: bad.envelope,
                                            packageFileURL: s.suite.appendingPathComponent("HuaiDJ-2.31.2.zip"))
            print("IDENTITY_BAD_ACCEPTED[\(idx):\(badLabels[idx])]")
        } catch {
            rejectedCount += 1
            print("IDENTITY_BAD_REJECTED[\(idx):\(badLabels[idx])]: \(error)")
        }
    }
    qaExpect(rejectedCount == badIdentityUpdates.count, "wrong arch/channel/OS/lower version/old sequence are rejected before staging")
    qaExpect(s.gate.installedIdentity() == baseID, "rejected manifests never alter installed bundle")
    // Contract: an incompatible data schema may be staged manually, but is recorded as
    // migration-incompatible so rollback/downgrade is blocked (never overwrites newer data).
    let schemaTx = try s.gate.stageLocalUpdate(envelopeData: signed("data-schema", dataSchema: 2).envelope,
                                               packageFileURL: s.suite.appendingPathComponent("HuaiDJ-2.31.2.zip"))
    qaExpect(schemaTx.migrationCompatible == false && schemaTx.oldDataSchema == 1 && schemaTx.dataSchema == 2,
             "incompatible data schema is flagged migration-incompatible by real staging")
    _ = try s.gate.cancel(transactionId: schemaTx.transactionId, reason: "cleanup schema probe")
    qaExpect(s.gate.installedIdentity() == baseID, "cancelled schema probe never alters installed bundle")
    // Valid candidate with a zip whose bytes were modified after signing: manifest size/digest mismatch.
    let raw = try Data(contentsOf: s.suite.appendingPathComponent("HuaiDJ-2.31.2.zip"))
    var tampered = raw; tampered[raw.count / 2] ^= 0x01
    let tamperedURL = s.suite.appendingPathComponent("tampered-one-byte.zip")
    try tampered.write(to: tamperedURL)
    let before = s.suite.appendingPathComponent("HuaiDJ-2.31.2.zip").appendingPathComponent("noop")
    _ = before
    var tamperRejected = false
    do { _ = try s.gate.stageLocalUpdate(envelopeData: s.candidate.envelope, packageFileURL: tamperedURL) }
    catch { tamperRejected = true }
    qaExpect(tamperRejected, "one-byte tampered candidate package is rejected by real staging")
    qaExpect(s.gate.installedIdentity() == baseID, "tampered package never reaches installed bundle")
}

func runBundleIntegrationTests() throws {
    print("SECTION live configuration fail-closed + real host plist/probe")
    try testLiveConfigurationFailClosedAndHostBundle()
    print("SECTION live manual install authorization + restart no-autoapply")
    try testLiveManualInstallAndRestartNoAutoApply()
    print("SECTION business busy refusal, cancel epoch, release/restart")
    try testBusinessCancelReleasesWithoutApply()
    print("SECTION real health failure variants + explicit rollback")
    try testHealthFailureRollbackVariants()
    print("SECTION real Sparkle host bundle with temp Ed25519 Info.plist trust")
    try testRealSparkleManualHostWithTempTrust()
    print("SECTION real identity/tamper rejections")
    try testNegotiatedPackageIdentityRejections()
}

import Foundation
import CryptoKit
import Darwin

// Offline engine, transaction and cross-process lease QA. Nothing in this file touches a real
// installation, a network endpoint, a production signing key or a production update feed.

func testStageQuarantineAndNoAutoApply() throws {
    let h = try QAHarness()
    defer { qaRemoveTree(h.root) }
    let c = h.candidate()
    let tx = try h.stage(c)
    qaExpect(tx.phase == .awaitingAuthorization, "stage lands in awaitingAuthorization (got \(tx.phase))")
    qaExpect(tx.installStarted == false && tx.installAuthorizationId == nil, "staged update is not authorized")
    qaExpect(tx.oldVersion == "2.31.1" && tx.oldBuild == "23101.8" && tx.oldDataSchema == 1,
             "old identity/schema recorded in transaction")
    qaExpect(tx.version == "2.31.2" && tx.build == "23101.9" && tx.sequence == 101 &&
             tx.packageSHA256 == c.digest && tx.migrationCompatible,
             "new identity/sequence/digest/migration flag recorded")
    let s0 = try h.engine.snapshot()
    qaExpect(s0.transaction?.phase == .awaitingAuthorization && s0.transaction?.transactionId == tx.transactionId,
             "state persisted as awaitingAuthorization")
    qaExpect(h.platform.applyCalls == 0 && h.platform.rollbackCalls == 0, "staging never applies")
    let pkg = h.stagingPackageURL(c)
    let attrs = try FileManager.default.attributesOfItem(atPath: pkg.path)
    let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
    qaExpect(FileManager.default.fileExists(atPath: pkg.path), "staged package exists in quarantine directory")
    qaExpect(perms == 0o444, "staged package is read-only (got \(String(describing: perms)))")
    qaExpect(try Data(contentsOf: pkg) == h.newPayload, "staged package bytes match verified payload")

    // Restart and recovery must never auto-apply a quarantined download.
    _ = h.rebuild()
    let report = try h.engine.recover()
    qaExpect(report.finalPhase == .awaitingAuthorization && report.actions.contains("no-autoapply"),
             "recover keeps quarantined update awaiting explicit authorization: \(report.actions)")
    qaExpect(h.platform.applyCalls == 0 && h.platform.identity.version == "2.31.1",
             "restart/recover does not auto-apply")
    let s1 = try h.engine.snapshot()
    qaExpect(s1.transaction?.installAuthorizationId == nil, "recovery clears install authorization")
    qaExpectError("install without explicit confirmation refused", matches: qaIsAuthorizationRequired) {
        _ = try h.engine.authorizeInstall(transactionId: tx.transactionId, userConfirmed: false)
    }
    qaExpectError("requestInstall without explicit confirmation refused", matches: qaIsAuthorizationRequired) {
        _ = try h.engine.requestInstall(transactionId: tx.transactionId, userConfirmed: false)
    }
    qaExpect(h.platform.applyCalls == 0, "unconfirmed requests never apply")

    // Authorization alone is persisted but is not applied until the explicit install request runs.
    _ = try h.engine.authorizeInstall(transactionId: tx.transactionId, userConfirmed: true)
    qaExpect(try h.engine.snapshot().transaction?.installAuthorizationId != nil, "explicit authorization persisted")
    _ = h.rebuild()
    let report2 = try h.engine.recover()
    qaExpect(report2.finalPhase == .awaitingAuthorization &&
             report2.actions.contains("cleared-install-authorization") &&
             report2.actions.contains("no-autoapply"),
             "restart clears prior authorization: \(report2.actions)")
    qaExpect(h.platform.applyCalls == 0, "restart after authorization never auto-applies")

    _ = try h.engine.requestInstall(transactionId: tx.transactionId, userConfirmed: true)
    let s2 = try h.engine.snapshot()
    qaExpect(s2.transaction?.phase == .healthy && s2.installedVersion == "2.31.2" &&
             s2.installedBuild == "23101.9", "explicit authorized install reaches healthy")
    qaExpect(h.platform.applyCalls == 1 && h.platform.rollbackCalls == 0 &&
             h.platform.identity.version == "2.31.2", "apply once and no rollback")
    qaExpect(s2.lastAcceptedSequence == 101 && s2.lastAcceptedVersion == "2.31.2" &&
             s2.lastAcceptedDigest == c.digest, "accepted version/sequence/digest updated")
    qaExpect(s2.lastKnownGood?.version == "2.31.1" && s2.lastKnownGood?.digest == h.base.digest,
             "known-good retained for manual recovery")
    qaExpect(!FileManager.default.fileExists(atPath: h.engine.staging.stagingDirectory(for: c.digest).path),
             "staging cleaned after healthy")
    qaExpect(h.probeBusiness("after-healthy") == nil, "overlay lease released after healthy")
    qaExpectError("replayed accepted digest rejected", matches: { $0 == .digestReplay }) {
        _ = try h.stage(c)
    }
    let sameVersionDifferentPayload = qaMakeUpdate(key: h.key, payload: qaPayload("different-2.31.2"),
                                                   version: "2.31.2", build: "23101.10", sequence: 102)
    qaExpectError("same version with different digest after healthy rejected",
                  matches: { $0 == .sameVersionDifferentDigest }) {
        _ = try h.stage(sameVersionDifferentPayload)
    }
}

private func qaRunStagingFailureCase(_ mode: MockDownloadMode, fault: StagingFault = .none,
                                     label: String, markedBad: Bool,
                                     matches: @escaping (UpdateSecurityError) -> Bool) throws {
    let h = try QAHarness()
    defer { qaRemoveTree(h.root) }
    let c = h.candidate()
    qaExpectError("\(label) rejected", matches: matches) {
        _ = try h.engine.stageUpdate(envelopeData: c.envelope,
                                     downloader: MockDownloader(payload: h.newPayload, mode: mode),
                                     stagingFault: fault)
    }
    let s = try h.engine.snapshot()
    qaExpect(s.transaction?.phase == .failed && s.transaction?.installStarted == false,
             "\(label): failed transaction persisted before install")
    qaExpect(h.platform.applyCalls == 0 && h.platform.identity.version == "2.31.1",
             "\(label): never applied")
    qaExpect(!FileManager.default.fileExists(atPath: h.engine.staging.stagingDirectory(for: c.digest).path),
             "\(label): failed staging destroyed")
    qaExpect(s.badDigests.contains(c.digest) == markedBad, "\(label): badDigests marked=\(markedBad)")
    qaExpect(s.transaction?.lastError != nil, "\(label): failure reason persisted")
    if markedBad {
        qaExpectError("\(label): bad digest retry rejected", matches: { $0 == .badPackageReplay }) {
            _ = try h.engine.stageUpdate(envelopeData: c.envelope, downloader: h.downloader(c.payload))
        }
        qaExpect(h.platform.applyCalls == 0, "\(label): rejected retry never applied")
        _ = h.rebuild()
        let report = try h.engine.recover()
        qaExpect(report.finalPhase == .failed && report.actions.contains("pre-install-failure-no-rollback"),
                 "\(label): recovery releases overlay for pre-install failure: \(report.actions)")
        qaExpect(h.platform.applyCalls == 0, "\(label): no apply after restart")
        qaExpect(h.probeBusiness("\(label.replacingOccurrences(of: " ", with: "-"))-probe") == nil, "\(label): no overlay lease retained after recovery")
    } else {
        _ = try h.engine.stageUpdate(envelopeData: c.envelope, downloader: h.downloader(c.payload))
        let s2 = try h.engine.snapshot()
        qaExpect(s2.transaction?.phase == .awaitingAuthorization && !s2.badDigests.contains(c.digest),
                 "\(label): transient failure retry succeeds")
        qaExpect(s2.lastAcceptedVersion == "2.31.2" && s2.lastAcceptedSequence == 101,
                 "\(label): successful retry records accepted version/sequence")
        _ = h.rebuild()
        let report = try h.engine.recover()
        qaExpect(report.finalPhase == .awaitingAuthorization && report.actions.contains("no-autoapply"),
                 "\(label): retried staging awaits authorization after restart: \(report.actions)")
        qaExpect(h.platform.applyCalls == 0, "\(label): retried staging is never auto-applied")
        qaExpect(h.probeBusiness("\(label.replacingOccurrences(of: " ", with: "-"))-probe") == nil, "\(label): no overlay lease after restart")
    }
}

func testStagingFailures() throws {
    try qaRunStagingFailureCase(.corruptByte, label: "one-byte-corrupt package", markedBad: true,
                                matches: { $0 == .packageDigestMismatch })
    try qaRunStagingFailureCase(.truncate(200), label: "truncated package", markedBad: true,
                                matches: { $0 == .packageSizeMismatch })
    try qaRunStagingFailureCase(.oversize, label: "oversized package", markedBad: true,
                                matches: { $0 == .packageSizeMismatch })
    try qaRunStagingFailureCase(.networkFailure, label: "network failure", markedBad: false,
                                matches: qaIsDownloadFailed)
    try qaRunStagingFailureCase(.ok, fault: .failBeforeMetadataWrite, label: "staging metadata write failure",
                                markedBad: true, matches: qaIsStagingFailure)
    try qaRunStagingFailureCase(.ok, fault: .corruptMetadataReadback, label: "staging metadata readback mismatch",
                                markedBad: true, matches: qaIsStagingFailure)
}

func testStagingCrashRecovery() throws {
    let crashPoints: [(UpdateFaultPoint, UpdatePhase)] = [
        (.afterStagedBeforeVerified, .staged),
        (.afterVerifiedBeforeAwaitingAuthorization, .verified),
    ]
    for (point, expectedPhase) in crashPoints {
        let h = try QAHarness()
        defer { qaRemoveTree(h.root) }
        let c = h.candidate()
        h.engine.fault = point
        qaExpectError("crash at \(point.rawValue)", matches: { qaIsSimulatedCrash($0, point) }) {
            _ = try h.stage(c)
        }
        let s = try h.engine.snapshot()
        qaExpect(s.transaction?.phase == expectedPhase,
                 "phase \(expectedPhase.rawValue) persisted before crash (got \(String(describing: s.transaction?.phase)))")
        qaExpect(FileManager.default.fileExists(atPath: h.stagingPackageURL(c).path),
                 "staging survives simulated process death at \(point.rawValue)")
        _ = h.rebuild()
        let report = try h.engine.recover()
        qaExpect(report.finalPhase == .awaitingAuthorization &&
                 report.actions.contains("recovered-verified-staging") &&
                 report.actions.contains("no-autoapply"),
                 "crash at \(point.rawValue) recovers to awaitingAuthorization: \(report.actions)")
        qaExpect(h.platform.applyCalls == 0 && h.platform.identity.version == "2.31.1",
                 "crash at \(point.rawValue) never auto-applies")
        let s2 = try h.engine.snapshot()
        qaExpect(s2.transaction?.installAuthorizationId == nil && s2.transaction?.installStarted == false,
                 "crash at \(point.rawValue): authorization/install flags cleared")
        _ = try h.engine.requestInstall(transactionId: s2.transaction!.transactionId, userConfirmed: true)
        qaExpect(h.platform.applyCalls == 1 && h.platform.identity.version == "2.31.2",
                 "crash at \(point.rawValue): explicit confirmation completes install")
    }
}

func testTamperedQuarantine() throws {
    let h = try QAHarness()
    defer { qaRemoveTree(h.root) }
    let c = h.candidate()
    let tx = try h.stage(c)
    let dir = h.engine.staging.stagingDirectory(for: c.digest)
    let pkg = h.stagingPackageURL(c)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: pkg.path)
    var bytes = try Data(contentsOf: pkg)
    bytes[bytes.count - 1] ^= 0xFF
    try bytes.write(to: pkg)

    qaExpectError("tampered staged package refused at authorization", matches: { $0 == .packageDigestMismatch }) {
        _ = try h.engine.authorizeInstall(transactionId: tx.transactionId, userConfirmed: true)
    }
    qaExpectError("tampered staged package refused at install", matches: { $0 == .packageDigestMismatch }) {
        _ = try h.engine.requestInstall(transactionId: tx.transactionId, userConfirmed: true)
    }
    qaExpect(h.platform.applyCalls == 0, "tampered staged package never applied")
    qaExpect(try h.engine.snapshot().transaction?.phase == .awaitingAuthorization,
             "tampered staging failure does not enter install")
    qaExpect(h.probeBusiness("tamper-probe-1") == nil, "overlay lease not acquired for tampered staging")

    _ = h.rebuild()
    let report = try h.engine.recover()
    qaExpect(report.finalPhase == .failed &&
             report.actions.contains("discarded-invalid-staging") &&
             report.actions.contains("no-autoapply"),
             "restart discards tampered staging: \(report.actions)")
    let s = try h.engine.snapshot()
    qaExpect(s.badDigests.contains(c.digest), "tampered staged package digest marked bad")
    qaExpect(!FileManager.default.fileExists(atPath: dir.path), "tampered staging destroyed on recovery")
    qaExpect(h.platform.applyCalls == 0, "tampered staging recovery never applies")
    qaExpect(h.probeBusiness("tamper-probe-2") == nil, "no overlay lease after discarded tampering")
}

func testCancelPreInstall() throws {
    let h = try QAHarness()
    defer { qaRemoveTree(h.root) }
    let c = h.candidate()
    let tx = try h.stage(c)
    let epoch = try h.engine.cancel(transactionId: tx.transactionId, reason: "qa pre-install cancel")
    qaExpect(epoch == 1, "cancel increments persisted epoch")
    let s = try h.engine.snapshot()
    qaExpect(s.cancelEpoch == epoch && s.cancels.count == 1 && s.cancels.last?.transactionId == tx.transactionId &&
             s.cancels.last?.epoch == epoch, "cancel record persisted")
    qaExpect(s.transaction?.phase == .cancelled && s.transaction?.installAuthorizationId == nil &&
             s.transaction?.cancelledAt != nil, "transaction cancelled and authorization cleared")
    qaExpect(try h.engine.cancel(transactionId: tx.transactionId, reason: "again") == epoch,
             "cancel is idempotent and returns same epoch")
    qaExpect(try h.engine.snapshot().cancels.count == 1, "idempotent cancel does not duplicate record")
    qaExpect(!FileManager.default.fileExists(atPath: h.engine.staging.stagingDirectory(for: c.digest).path),
             "staging destroyed by cancel")
    qaExpectError("authorize after cancel refused", matches: qaIsCancelled) {
        _ = try h.engine.authorizeInstall(transactionId: tx.transactionId, userConfirmed: true)
    }
    qaExpectError("install after cancel refused", matches: qaIsCancelled) {
        _ = try h.engine.requestInstall(transactionId: tx.transactionId, userConfirmed: true)
    }
    qaExpectError("retry after cancel refused", matches: qaIsCancelled) {
        _ = try h.engine.retryInstall(transactionId: tx.transactionId, userConfirmed: true)
    }
    _ = h.rebuild()
    let report = try h.engine.recover()
    qaExpect(report.finalPhase == .cancelled && report.actions.contains("cancelled-no-autoapply"),
             "restart keeps cancelled transaction suppressed: \(report.actions)")
    qaExpect(try h.engine.snapshot().cancelEpoch == epoch, "cancel epoch survives restart")
    qaExpectError("install after restart still refused", matches: qaIsCancelled) {
        _ = try h.engine.requestInstall(transactionId: tx.transactionId, userConfirmed: true)
    }
    qaExpectError("retry after restart still refused", matches: qaIsCancelled) {
        _ = try h.engine.retryInstall(transactionId: tx.transactionId, userConfirmed: true)
    }
    qaExpectError("authorize after restart still refused", matches: qaIsCancelled) {
        _ = try h.engine.authorizeInstall(transactionId: tx.transactionId, userConfirmed: true)
    }
    qaExpect(h.platform.applyCalls == 0 && h.platform.identity.version == "2.31.1",
             "cancelled transaction never applied, including after restart")
    qaExpectError("same package cannot be restaged as a new transaction", matches: { $0 == .sequenceReplay }) {
        _ = try h.engine.stageUpdate(envelopeData: c.envelope, downloader: h.downloader(c.payload))
    }
    qaExpect(h.probeBusiness("after-cancel-probe") == nil, "no install overlay lease remains after cancel")
    qaExpect(try h.engine.snapshot().transaction?.phase == .cancelled, "state remains cancelled")
}

func testCancelWhileAwaitingLease() throws {
    let h = try QAHarness()
    defer { qaRemoveTree(h.root) }
    let c = h.candidate()
    let tx = try h.stage(c)
    let helper = try HelperProc(root: h.root, mode: "hold-business", leaseId: "helper-cancel-lease-01")
    defer { helper.terminateAndWait() }
    qaExpectError("install deferred while conversion helper lease held",
                  matches: { qaLeaseBusyRoles($0)?.contains("conversion") == true }) {
        _ = try h.engine.requestInstall(transactionId: tx.transactionId, userConfirmed: true, leaseTimeoutSeconds: 0.05)
    }
    let sLease = try h.engine.snapshot()
    qaExpect(sLease.transaction?.phase == .awaitingLease && sLease.transaction?.installAuthorizationId != nil &&
             sLease.transaction?.installStarted == false,
             "deferred install persisted as awaitingLease with authorization but no apply")
    qaExpect(h.platform.applyCalls == 0, "no apply while deferred")
    let epoch = try h.engine.cancel(transactionId: tx.transactionId, reason: "cancel queued install")
    let sCancelled = try h.engine.snapshot()
    qaExpect(epoch == 1 && sCancelled.transaction?.phase == .cancelled,
             "cancellation clears queued install")
    helper.terminateAndWait()
    qaExpect(h.probeBusiness("after-helper-dead") == nil, "helper termination releases its business lease")
    qaExpectError("pending requestInstall after cancel refused", matches: qaIsCancelled) {
        _ = try h.engine.requestInstall(transactionId: tx.transactionId, userConfirmed: true)
    }
    qaExpectError("retry after queued cancel refused", matches: qaIsCancelled) {
        _ = try h.engine.retryInstall(transactionId: tx.transactionId, userConfirmed: true)
    }
    qaExpect(h.platform.applyCalls == 0, "queued cancel never applies even after lease becomes free")
    _ = h.rebuild()
    let report = try h.engine.recover()
    qaExpect(report.finalPhase == .cancelled && report.actions.contains("cancelled-no-autoapply"),
             "restart after queued cancel stays cancelled: \(report.actions)")
    qaExpectError("install after restart refused", matches: qaIsCancelled) {
        _ = try h.engine.requestInstall(transactionId: tx.transactionId, userConfirmed: true)
    }
    qaExpect(h.platform.applyCalls == 0, "restart after queued cancel never auto-applies")
}

func testCancelPastCommit() throws {
    do {
        let h = try QAHarness()
        defer { qaRemoveTree(h.root) }
        let c = h.candidate()
        let tx = try h.stage(c)
        h.health.result = .unhealthy("boot loop")
        qaExpectError("health failure moves install to rollbackPending", matches: { $0 == .healthFailed }) {
            _ = try h.engine.requestInstall(transactionId: tx.transactionId, userConfirmed: true)
        }
        let s = try h.engine.snapshot()
        qaExpect(s.transaction?.phase == .rollbackPending && s.transaction?.installStarted == true &&
                 s.transaction?.healthConfirmedAt == nil, "failed health lands in rollbackPending")
        qaExpectError("cancel past rollbackPending refused",
                      matches: { qaIsTooLate($0, phase: "rollbackPending") }) {
            _ = try h.engine.cancel(transactionId: tx.transactionId, reason: "too late")
        }
        qaExpect(try h.engine.snapshot().transaction?.phase == .rollbackPending &&
                 (try h.engine.snapshot().cancelEpoch) == 0,
                 "refused cancel leaves rollbackPending and epoch unchanged")
        _ = try h.engine.rollback(transactionId: tx.transactionId, userConfirmed: true)
        qaExpect(try h.engine.snapshot().transaction?.phase == .rolledBack &&
                 h.platform.identity.version == "2.31.1", "explicit rollback completes transaction")
    }
    do {
        let h = try QAHarness()
        defer { qaRemoveTree(h.root) }
        let c = h.candidate()
        let tx = try h.stage(c)
        h.engine.fault = .afterInstallingBeforeApply
        qaExpectError("crash after commit point",
                      matches: { qaIsSimulatedCrash($0, .afterInstallingBeforeApply) }) {
            _ = try h.engine.requestInstall(transactionId: tx.transactionId, userConfirmed: true)
        }
        let s = try h.engine.snapshot()
        qaExpect(s.transaction?.phase == .installing && s.transaction?.installStarted == true &&
                 h.platform.applyCalls == 0, "installing persisted before apply")
        qaExpectError("cancel at installing refused", matches: { qaIsTooLate($0, phase: "installing") }) {
            _ = try h.engine.cancel(transactionId: tx.transactionId, reason: "too late")
        }
        _ = h.rebuild()
        let report = try h.engine.recover()
        qaExpect(report.finalPhase == .rollbackPending && report.actions.contains("verified-install-failed"),
                 "crash in installing moves to rollbackPending: \(report.actions)")
        qaExpectError("cancel during rollbackPending still refused",
                      matches: { qaIsTooLate($0, phase: "rollbackPending") }) {
            _ = try h.engine.cancel(transactionId: tx.transactionId, reason: "too late")
        }
        qaExpect(h.platform.applyCalls == 0, "incomplete install is never re-applied")
        qaExpectError("rollback requires explicit confirmation", matches: qaIsAuthorizationRequired) {
            _ = try h.engine.rollback(transactionId: tx.transactionId, userConfirmed: false)
        }
        _ = try h.engine.rollback(transactionId: tx.transactionId, userConfirmed: true)
        let s2 = try h.engine.snapshot()
        qaExpect(s2.transaction?.phase == .rolledBack && s2.transaction?.rollbackAuthorizationId != nil &&
                 s2.transaction?.rolledBackFromPhase == .rollbackPending,
                 "explicit rollback from rollbackPending completes")
        qaExpect(h.platform.rollbackCalls == 1 && h.platform.identity.version == "2.31.1" &&
                 h.probeBusiness("post-rollback") == nil,
                 "rollback restores known-good and releases overlay lease")
    }
}

func testOverlayBlocksBusiness() throws {
    let h = try QAHarness()
    defer { qaRemoveTree(h.root) }
    let c = h.candidate()
    let tx = try h.stage(c)
    h.platform.onApply = {
        let probe = UpdateLeaseCoordinator(root: h.root)
        do {
            let lease = try probe.acquireBusinessLease(role: .qualityCheck, id: "during-apply-probe")
            lease.release()
            h.businessBlockedDuringApply = false
        } catch {
            h.businessBlockedDuringApply = true
        }
    }
    _ = try h.engine.requestInstall(transactionId: tx.transactionId, userConfirmed: true)
    qaExpect(h.platform.applyCalls == 1 && h.businessBlockedDuringApply == true,
             "new business lease is refused while install overlay is held")
    qaExpect(h.probeBusiness("after-apply") == nil, "business lease works after overlay release")

    let h2 = try QAHarness()
    defer { qaRemoveTree(h2.root) }
    let c2 = h2.candidate()
    let tx2 = try h2.stage(c2)
    h2.health.result = .unhealthy("qa")
    qaExpectError("health failure", matches: { $0 == .healthFailed }) {
        _ = try h2.engine.requestInstall(transactionId: tx2.transactionId, userConfirmed: true)
    }
    h2.platform.onRollback = {
        let probe = UpdateLeaseCoordinator(root: h2.root)
        do {
            let lease = try probe.acquireBusinessLease(role: .conversion, id: "during-rollback-probe")
            lease.release()
            h2.businessBlockedDuringRollback = false
        } catch {
            h2.businessBlockedDuringRollback = true
        }
    }
    _ = try h2.engine.rollback(transactionId: tx2.transactionId, userConfirmed: true)
    qaExpect(h2.platform.rollbackCalls == 1 && h2.businessBlockedDuringRollback == true,
             "new business lease is refused during rollback overlay")
    qaExpect(h2.probeBusiness("after-rollback") == nil, "business lease works after rollback overlay release")
}

func testInstallFaultPoints() throws {
    // 1. Crash after persisting authorization, before entering installing.
    do {
        let h = try QAHarness()
        defer { qaRemoveTree(h.root) }
        let c = h.candidate()
        let tx = try h.stage(c)
        h.engine.fault = .afterAuthorizationBeforeInstalling
        qaExpectError("crash after authorization",
                      matches: { qaIsSimulatedCrash($0, .afterAuthorizationBeforeInstalling) }) {
            _ = try h.engine.requestInstall(transactionId: tx.transactionId, userConfirmed: true)
        }
        let s = try h.engine.snapshot()
        qaExpect(s.transaction?.phase == .awaitingAuthorization &&
                 s.transaction?.installAuthorizationId != nil &&
                 s.transaction?.installStarted == false && h.platform.applyCalls == 0,
                 "crash leaves authorization persisted before installing")
        qaExpect(h.probeBusiness("probe-auth-crash") != nil, "overlay lease held at crash moment")
        _ = h.rebuild()
        let report = try h.engine.recover()
        qaExpect(report.finalPhase == .awaitingAuthorization &&
                 report.actions.contains("cleared-install-authorization") &&
                 report.actions.contains("no-autoapply"),
                 "recovery clears authorization before installing: \(report.actions)")
        qaExpect(h.platform.applyCalls == 0, "no auto-apply after crash before installing")
        _ = try h.engine.requestInstall(transactionId: tx.transactionId, userConfirmed: true)
        qaExpect(h.platform.applyCalls == 1 && h.platform.identity.version == "2.31.2" &&
                 h.probeBusiness("post-auth-crash") == nil, "explicit reauthorization completes install")
    }
    // 2. Crash after installing persisted, before apply. Must roll back, never re-apply.
    do {
        let h = try QAHarness()
        defer { qaRemoveTree(h.root) }
        let c = h.candidate()
        let tx = try h.stage(c)
        h.engine.fault = .afterInstallingBeforeApply
        qaExpectError("crash after installing",
                      matches: { qaIsSimulatedCrash($0, .afterInstallingBeforeApply) }) {
            _ = try h.engine.requestInstall(transactionId: tx.transactionId, userConfirmed: true)
        }
        qaExpect(h.platform.applyCalls == 0 && h.platform.identity.version == "2.31.1",
                 "apply never started before crash point")
        _ = h.rebuild()
        let report = try h.engine.recover()
        qaExpect(report.finalPhase == .rollbackPending &&
                 report.actions.contains("verified-install-failed") &&
                 report.actions.contains("rollback-pending"),
                 "installing crash recovers to rollbackPending: \(report.actions)")
        qaExpect(h.platform.applyCalls == 0 && h.health.checkCalls >= 1, "no re-apply; health path exercised")
        qaExpect(h.probeBusiness("installing-crash-overlay") != nil, "overlay lease held while rollback pending")
        qaExpectError("rollback requires confirmation after crash", matches: qaIsAuthorizationRequired) {
            _ = try h.engine.rollback(transactionId: tx.transactionId, userConfirmed: false)
        }
        _ = try h.engine.rollback(transactionId: tx.transactionId, userConfirmed: true)
        qaExpect(h.platform.rollbackCalls == 1 && h.platform.identity.version == "2.31.1" &&
                 h.probeBusiness("installing-crash-after") == nil,
                 "explicit rollback completes and frees overlay")
    }
    // 3. Crashes at awaitingHealth before health confirmation.
    for point in [UpdateFaultPoint.afterApplyBeforeAwaitingHealth, .afterAwaitingHealthBeforeHealthy] {
        let h = try QAHarness()
        defer { qaRemoveTree(h.root) }
        let c = h.candidate()
        let tx = try h.stage(c)
        h.engine.fault = point
        qaExpectError("crash at \(point.rawValue)", matches: { qaIsSimulatedCrash($0, point) }) {
            _ = try h.engine.requestInstall(transactionId: tx.transactionId, userConfirmed: true)
        }
        let s = try h.engine.snapshot()
        qaExpect(s.transaction?.phase == .awaitingHealth && h.platform.applyCalls == 1 &&
                 h.platform.identity.version == "2.31.2",
                 "crash at \(point.rawValue) leaves awaitingHealth with applied version")
        _ = h.rebuild()
        let report = try h.engine.recover()
        qaExpect(report.finalPhase == .healthy && report.actions.contains("verified-version-health"),
                 "crash at \(point.rawValue) verifies version+health and becomes healthy: \(report.actions)")
        qaExpect(h.platform.applyCalls == 1 && h.platform.rollbackCalls == 0 &&
                 h.platform.identity.version == "2.31.2", "healthy recovery does not re-apply or roll back")
        let s2 = try h.engine.snapshot()
        qaExpect(s2.transaction?.phase == .healthy && s2.installedVersion == "2.31.2" &&
                 h.probeBusiness("health-crash-after-\(point.rawValue)") == nil,
                 "healthy recovery persists acceptance and releases overlay")
    }
    // 4. Crash after healthy persisted, before overlay lease release.
    do {
        let h = try QAHarness()
        defer { qaRemoveTree(h.root) }
        let c = h.candidate()
        let tx = try h.stage(c)
        h.engine.fault = .afterHealthyBeforeLeaseRelease
        qaExpectError("crash before lease release",
                      matches: { qaIsSimulatedCrash($0, .afterHealthyBeforeLeaseRelease) }) {
            _ = try h.engine.requestInstall(transactionId: tx.transactionId, userConfirmed: true)
        }
        let s = try h.engine.snapshot()
        qaExpect(s.transaction?.phase == .healthy && s.installedVersion == "2.31.2" &&
                 h.platform.applyCalls == 1, "healthy committed before lease release crash")
        qaExpect(h.probeBusiness("healthy-lease-held") != nil, "old process still holds overlay until it dies")
        _ = h.rebuild()
        let report = try h.engine.recover()
        qaExpect(report.finalPhase == .healthy && report.actions == ["terminal-phase"],
                 "recovery of committed healthy transaction is a no-op: \(report.actions)")
        qaExpect(h.platform.applyCalls == 1 && h.platform.rollbackCalls == 0 &&
                 h.probeBusiness("healthy-after-crash") == nil,
                 "committed healthy install is not re-applied/rolled back and OS lock died with process")
    }
}

func testApplyAndHealthFailures() throws {
    // Applying throws.
    do {
        let h = try QAHarness()
        defer { qaRemoveTree(h.root) }
        let c = h.candidate()
        let tx = try h.stage(c)
        h.platform.throwOnApply = true
        qaExpectError("apply failure enters rollbackPending", matches: qaIsApplyFailed) {
            _ = try h.engine.requestInstall(transactionId: tx.transactionId, userConfirmed: true)
        }
        let s = try h.engine.snapshot()
        qaExpect(s.transaction?.phase == .rollbackPending && s.transaction?.installStarted == true &&
                 s.badDigests.contains(c.digest), "apply failure marked bad and moved to rollbackPending")
        qaExpect(h.platform.applyCalls == 1 && h.platform.rollbackCalls == 0 &&
                 h.platform.identity.version == "2.31.1", "failed apply left old version installed")
        qaExpect(h.probeBusiness("apply-fail-overlay") != nil, "overlay lease retained while rollback pending")
        qaExpectError("rollback needs confirmation after apply failure", matches: qaIsAuthorizationRequired) {
            _ = try h.engine.rollback(transactionId: tx.transactionId, userConfirmed: false)
        }
        _ = try h.engine.rollback(transactionId: tx.transactionId, userConfirmed: true)
        let s2 = try h.engine.snapshot()
        qaExpect(s2.transaction?.phase == .rolledBack && h.platform.rollbackCalls == 1 &&
                 h.platform.identity.version == "2.31.1" && s2.badDigests.contains(c.digest),
                 "explicit rollback after apply failure restores old version and keeps blacklist")
        qaExpect(h.probeBusiness("apply-fail-after") == nil, "overlay released after rollback")
        qaExpectError("bad package is never retried", matches: { $0 == .badPackageReplay || $0 == .invalidPhase("rolledBack") }) {
            _ = try h.engine.retryInstall(transactionId: tx.transactionId, userConfirmed: true)
        }
    }
    // New version applied but unhealthy.
    do {
        let h = try QAHarness()
        defer { qaRemoveTree(h.root) }
        let c = h.candidate()
        let tx = try h.stage(c)
        h.health.result = .unhealthy("crash loop")
        qaExpectError("unhealthy new version reported", matches: { $0 == .healthFailed }) {
            _ = try h.engine.requestInstall(transactionId: tx.transactionId, userConfirmed: true)
        }
        let s = try h.engine.snapshot()
        qaExpect(s.transaction?.phase == .rollbackPending && s.transaction?.installStarted == true &&
                 s.badDigests.contains(c.digest) && h.platform.applyCalls == 1 && h.health.checkCalls == 1,
                 "unhealthy version enters rollbackPending and is marked bad")
        qaExpect(h.platform.identity.version == "2.31.2", "unhealthy new version remains installed pending rollback")
        _ = try h.engine.rollback(transactionId: tx.transactionId, userConfirmed: true)
        let s2 = try h.engine.snapshot()
        qaExpect(s2.transaction?.phase == .rolledBack && h.platform.rollbackCalls == 1 &&
                 h.platform.identity.version == "2.31.1" && h.probeBusiness("unhealthy-after") == nil,
                 "explicit rollback restores known-good and releases overlay")
        qaExpectError("cancel after rolledBack still refused", matches: { qaIsTooLate($0, phase: "rolledBack") }) {
            _ = try h.engine.cancel(transactionId: tx.transactionId, reason: "late")
        }
    }
    // Apply reports success but installed identity does not match the transaction.
    do {
        let h = try QAHarness()
        defer { qaRemoveTree(h.root) }
        let c = h.candidate()
        let tx = try h.stage(c)
        h.platform.corruptIdentityAfterApply = true
        qaExpectError("healthy-looking but wrong installed build rejected", matches: { $0 == .healthFailed }) {
            _ = try h.engine.requestInstall(transactionId: tx.transactionId, userConfirmed: true)
        }
        let s = try h.engine.snapshot()
        qaExpect(s.transaction?.phase == .rollbackPending && h.platform.identity.build == "wrong-build",
                 "identity mismatch enters rollbackPending without accepting version")
        qaExpect(s.lastAcceptedVersion == "2.31.1" && s.lastAcceptedSequence == 100,
                 "wrong installed identity was not recorded as accepted")
        _ = try h.engine.rollback(transactionId: tx.transactionId, userConfirmed: true)
        qaExpect(h.platform.rollbackCalls == 1 && h.platform.identity.version == "2.31.1" &&
                 h.platform.identity.build == "23101.8" && h.probeBusiness("identity-mismatch-after") == nil,
                 "rollback restores exact known-good version and build")
    }
}

private func qaMakeRollbackPending(_ h: QAHarness) throws -> (candidate: QAUpdate, tx: UpdateTransactionRecord) {
    let c = h.candidate()
    let staged = try h.stage(c)
    h.health.result = .unhealthy("qa unhealthy")
    qaExpectError("setup: health failure enters rollbackPending", matches: { $0 == .healthFailed }) {
        _ = try h.engine.requestInstall(transactionId: staged.transactionId, userConfirmed: true)
    }
    let s = try h.engine.snapshot()
    qaExpect(s.transaction?.phase == .rollbackPending && h.platform.applyCalls == 1 &&
             h.platform.identity.version == "2.31.2", "setup: rollbackPending after unhealthy new version")
    return (c, s.transaction!)
}

func testRollbackFaultPoints() throws {
    for point in [UpdateFaultPoint.afterRollbackPendingBeforeRollingBack, .beforeRollbackApply,
                  .afterRollbackApplyBeforeRolledBack, .afterRolledBackBeforeLeaseRelease] {
        let h = try QAHarness()
        defer { qaRemoveTree(h.root) }
        let (_, tx) = try qaMakeRollbackPending(h)
        h.engine.fault = point
        qaExpectError("rollback crash at \(point.rawValue)", matches: { qaIsSimulatedCrash($0, point) }) {
            _ = try h.engine.rollback(transactionId: tx.transactionId, userConfirmed: true)
        }
        switch point {
        case .afterRollbackPendingBeforeRollingBack:
            let s = try h.engine.snapshot()
            qaExpect(s.transaction?.phase == .rollbackPending && s.transaction?.rollbackConfirmedAt == nil &&
                     h.platform.rollbackCalls == 0, "crash before rollback start leaves rollbackPending unconfirmed")
            _ = h.rebuild()
            let report = try h.engine.recover()
            qaExpect(report.finalPhase == .rollbackPending &&
                     report.actions.contains("awaiting-explicit-rollback-confirmation") &&
                     report.deferredReason == nil && h.platform.rollbackCalls == 0,
                     "recovery never rolls back without persisted explicit confirmation: \(report.actions)")
            qaExpect(h.probeBusiness("rb-fault-\(point.rawValue)") != nil,
                     "overlay lease held while awaiting explicit rollback confirmation")
            _ = try h.engine.rollback(transactionId: tx.transactionId, userConfirmed: true)
            let s2 = try h.engine.snapshot()
            qaExpect(s2.transaction?.phase == .rolledBack && h.platform.rollbackCalls == 1 &&
                     h.platform.identity.version == "2.31.1", "explicit rollback completes after crash before start")
            qaExpect(h.probeBusiness("rb-fault-after-\(point.rawValue)") == nil,
                     "business lease released after rollback")
        case .beforeRollbackApply:
            let s = try h.engine.snapshot()
            qaExpect(s.transaction?.phase == .rollingBack && s.transaction?.rollbackConfirmedAt != nil &&
                     h.platform.rollbackCalls == 0 && h.platform.identity.version == "2.31.2",
                     "crash before rollback apply leaves confirmed rollingBack")
            _ = h.rebuild()
            let report = try h.engine.recover()
            qaExpect(report.finalPhase == .rolledBack && report.actions.contains("completed-confirmed-rollback") &&
                     h.platform.rollbackCalls == 1 && h.platform.identity.version == "2.31.1" &&
                     h.platform.applyCalls == 1, "recovery completes confirmed rollback once: \(report.actions)")
            qaExpect(h.probeBusiness("rb-fault-after-\(point.rawValue)") == nil,
                     "business lease released after recovered rollback")
        case .afterRollbackApplyBeforeRolledBack:
            let s = try h.engine.snapshot()
            qaExpect(s.transaction?.phase == .rollingBack && h.platform.rollbackCalls == 1 &&
                     h.platform.identity.version == "2.31.1", "crash after rollback apply but before rolledBack")
            _ = h.rebuild()
            let report = try h.engine.recover()
            qaExpect(report.finalPhase == .rolledBack &&
                     report.actions.contains("verified-known-good-identity") &&
                     report.actions.contains("rolled-back") && h.platform.rollbackCalls == 1 &&
                     h.platform.identity.version == "2.31.1",
                     "recovery recognizes old identity and does not re-run rollback: \(report.actions)")
            qaExpect(h.probeBusiness("rb-fault-after-\(point.rawValue)") == nil,
                     "business lease released after rolledBack recovery")
        case .afterRolledBackBeforeLeaseRelease:
            let s = try h.engine.snapshot()
            qaExpect(s.transaction?.phase == .rolledBack && h.platform.rollbackCalls == 1 &&
                     h.platform.identity.version == "2.31.1", "rolledBack committed before lease release crash")
            qaExpect(h.probeBusiness("rb-lease-held") != nil, "old process still holds overlay before dying")
            _ = h.rebuild()
            let report = try h.engine.recover()
            qaExpect(report.finalPhase == .rolledBack && report.actions == ["terminal-phase"] &&
                     h.platform.rollbackCalls == 1 && h.probeBusiness("rb-fault-after-lease") == nil,
                     "terminal rolledBack recovery is a no-op and OS lock release frees overlay: \(report.actions)")
        default:
            qaExpect(false, "unexpected rollback fault point \(point.rawValue)")
        }
    }

    // Rollback applier throws, then explicit recovery retries the already-confirmed rollback.
    do {
        let h = try QAHarness()
        defer { qaRemoveTree(h.root) }
        let (_, tx) = try qaMakeRollbackPending(h)
        h.platform.throwOnRollback = true
        qaExpectError("rollback apply failure reported", matches: qaIsRollbackFailed) {
            _ = try h.engine.rollback(transactionId: tx.transactionId, userConfirmed: true)
        }
        let s = try h.engine.snapshot()
        qaExpect(s.transaction?.phase == .rollingBack && s.transaction?.rollbackConfirmedAt != nil &&
                 s.transaction?.lastError?.contains("rollback apply failed") == true,
                 "failed rollback stays confirmed rollingBack with error")
        qaExpect(h.platform.rollbackCalls == 1 && h.platform.identity.version == "2.31.2",
                 "failed rollback did not change installed identity")
        qaExpect(h.probeBusiness("rb-fail-probe") != nil, "overlay lease remains held after failed rollback")
        h.platform.throwOnRollback = false
        _ = h.rebuild()
        let report = try h.engine.recover()
        qaExpect(report.finalPhase == .rolledBack && report.actions.contains("completed-confirmed-rollback"),
                 "recovery retries confirmed rollback: \(report.actions)")
        qaExpect(h.platform.rollbackCalls == 2 && h.platform.identity.version == "2.31.1",
                 "confirmed rollback completes on recovery")
        qaExpect(h.probeBusiness("rb-fail-after") == nil, "overlay lease released after recovered rollback")
    }

    // Rollback applies but reports the wrong old identity: block and require manual handling.
    do {
        let h = try QAHarness()
        defer { qaRemoveTree(h.root) }
        let (_, tx) = try qaMakeRollbackPending(h)
        h.platform.corruptIdentityOnRollback = true
        qaExpectError("rollback identity mismatch reported", matches: {
            if case .rollbackFailed(let message) = $0 { return message.contains("identity mismatch") }
            return false
        }) {
            _ = try h.engine.rollback(transactionId: tx.transactionId, userConfirmed: true)
        }
        qaExpect(try h.engine.snapshot().transaction?.phase == .rollingBack &&
                 h.platform.rollbackCalls == 1, "identity mismatch after rollback keeps rollingBack")
        _ = h.rebuild()
        let report = try h.engine.recover()
        qaExpect(report.finalPhase == .rollingBack && report.deferredReason == "rollback-identity-mismatch" &&
                 report.actions.contains("rollback-identity-mismatch") && h.platform.rollbackCalls == 2,
                 "recovery reports identity mismatch and does not loop: \(report.actions)")
        qaExpect(h.probeBusiness("rb-mismatch-probe") != nil, "overlay lease held on unresolved rollback mismatch")
        h.platform.corruptIdentityOnRollback = false
        _ = try h.engine.rollback(transactionId: tx.transactionId, userConfirmed: true)
        qaExpect(try h.engine.snapshot().transaction?.phase == .rolledBack &&
                 h.platform.identity.version == "2.31.1" && h.platform.rollbackCalls == 3,
                 "explicit retry after fixing platform completes rollback")
        qaExpect(h.probeBusiness("rb-mismatch-after") == nil, "overlay lease released after manual rollback retry")
    }

    // Tampered known-good package blocks rollback; it is never applied.
    do {
        let h = try QAHarness()
        defer { qaRemoveTree(h.root) }
        let (_, tx) = try qaMakeRollbackPending(h)
        let fm = FileManager.default
        let kgDir = h.engine.knownGood.directory(for: h.base.digest)
        let kgPkg = kgDir.appendingPathComponent("package.bin")
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: kgDir.path)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: kgPkg.path)
        var bytes = try Data(contentsOf: kgPkg)
        bytes[0] ^= 0xFF
        try bytes.write(to: kgPkg)
        qaExpectError("tampered known-good blocks rollback", matches: { $0 == .knownGoodTampered }) {
            _ = try h.engine.rollback(transactionId: tx.transactionId, userConfirmed: true)
        }
        qaExpect(h.platform.rollbackCalls == 0 && h.platform.identity.version == "2.31.2",
                 "tampered known-good is never applied")
        let s = try h.engine.snapshot()
        qaExpect(s.transaction?.phase == .rollbackPending && s.transaction?.lastError?.contains("known-good") == true,
                 "rollback remains pending after known-good rejection")
        qaExpect(h.probeBusiness("kg-probe") != nil, "overlay lease retained while rollback is blocked")
        _ = h.rebuild()
        let report = try h.engine.recover()
        qaExpect(report.finalPhase == .rollbackPending &&
                 report.actions.contains("awaiting-explicit-rollback-confirmation") &&
                 h.platform.rollbackCalls == 0,
                 "recovery still requires explicit rollback and does not apply tampered known-good: \(report.actions)")
        qaExpectError("explicit retry still refuses tampered known-good", matches: { $0 == .knownGoodTampered }) {
            _ = try h.engine.rollback(transactionId: tx.transactionId, userConfirmed: true)
        }
        qaExpect(h.platform.rollbackCalls == 0 && h.platform.identity.version == "2.31.2",
                 "repeat rollback attempt never applied tampered known-good")
    }
}

func testMigrationIncompatible() throws {
    let h = try QAHarness()
    defer { qaRemoveTree(h.root) }
    let c = h.candidate(dataSchema: 2)
    let tx = try h.stage(c)
    qaExpect(tx.migrationCompatible == false && tx.oldDataSchema == 1 && tx.dataSchema == 2,
             "migration incompatibility flag recorded at staging")
    h.health.result = .unhealthy("post-migration boot loop")
    qaExpectError("unhealthy migrated version enters rollbackPending", matches: { $0 == .healthFailed }) {
        _ = try h.engine.requestInstall(transactionId: tx.transactionId, userConfirmed: true)
    }
    let s = try h.engine.snapshot()
    qaExpect(s.transaction?.phase == .rollbackPending && s.transaction?.migrationCompatible == false &&
             h.platform.identity.dataSchema == 2 && h.platform.applyCalls == 1,
             "migration-incompatible failed install stays pending")
    qaExpectError("rollback blocked by incompatible data migration", matches: qaIsMigrationIncompatible) {
        _ = try h.engine.rollback(transactionId: tx.transactionId, userConfirmed: true)
    }
    qaExpect(h.platform.rollbackCalls == 0 && h.platform.identity.dataSchema == 2,
             "rollback never overwrites newer migrated data")
    qaExpectError("cancel past commit still refused", matches: { qaIsTooLate($0, phase: "rollbackPending") }) {
        _ = try h.engine.cancel(transactionId: tx.transactionId, reason: "late")
    }
    _ = h.rebuild()
    let report = try h.engine.recover()
    qaExpect(report.finalPhase == .rollbackPending && report.deferredReason == "migration-incompatible" &&
             h.platform.rollbackCalls == 0,
             "recovery blocks rollback and demands manual handling: \(String(describing: report.deferredReason))")
    qaExpectError("manual rollback retry still blocked", matches: qaIsMigrationIncompatible) {
        _ = try h.engine.rollback(transactionId: tx.transactionId, userConfirmed: true)
    }
    qaExpect(h.platform.rollbackCalls == 0 && h.platform.identity.dataSchema == 2 &&
             h.probeBusiness("migration-blocked") != nil,
             "no rollback occurred and overlay remains held for manual handling")
}

func testStateCorruptionAndAtomicPersistence() throws {
    do {
        let h = try QAHarness()
        defer { qaRemoveTree(h.root) }
        let c = h.candidate()
        let tx = try h.stage(c)
        let stateURL = h.engine.store.stateURL
        let backupURL = h.engine.store.backupURL
        let fm = FileManager.default
        qaExpect(fm.fileExists(atPath: stateURL.path) && fm.fileExists(atPath: backupURL.path),
                 "state.json and previous state copy exist")
        let mainAttrs = try fm.attributesOfItem(atPath: stateURL.path)
        qaExpect((mainAttrs[.posixPermissions] as? NSNumber)?.intValue == 0o600, "state.json permissions are 0600")
        let entriesBefore = try fm.contentsOfDirectory(atPath: h.root.path)
        qaExpect(!entriesBefore.contains { $0.hasSuffix(".tmp") }, "no temporary files left after atomic writes")

        try Data("{\"schema\":1,\"corrupted\":".utf8).write(to: stateURL)
        do {
            _ = try h.engine.snapshotStrict()
            qaExpect(false, "strict snapshot must reject corrupted main state")
        } catch {
            qaExpect(qaIsStoreCorrupted(error), "strict snapshot reports storeCorrupted (got \(error))")
        }
        _ = h.rebuild()
        let report = try h.engine.recover()
        qaExpect(report.recoveredFromCorruption && report.previousPhase == .verified &&
                 report.finalPhase == .awaitingAuthorization,
                 "recover falls back to previous verified state and revalidates staged package")
        qaExpect(report.actions.contains("recovered-verified-staging") &&
                 report.actions.contains("no-autoapply"),
                 "corrupt-state recovery never auto-applies: \(report.actions)")
        let restored = try h.engine.snapshotStrict()
        qaExpect(restored?.transaction?.phase == .awaitingAuthorization &&
                 restored?.transaction?.transactionId == tx.transactionId, "state repaired after recovery")
        qaExpect(h.platform.applyCalls == 0 && h.platform.identity.version == "2.31.1",
                 "corrupt state recovery did not apply")
        let list = try fm.contentsOfDirectory(atPath: h.root.path)
        qaExpect(!list.contains { $0.hasSuffix(".tmp") }, "no temp files left after recovery")
    }
    do {
        let h = try QAHarness()
        defer { qaRemoveTree(h.root) }
        let c = h.candidate()
        _ = try h.stage(c)
        try Data("corrupt-main".utf8).write(to: h.engine.store.stateURL)
        try Data("corrupt-backup".utf8).write(to: h.engine.store.backupURL)
        _ = h.rebuild()
        qaExpectError("both state copies corrupted", matches: { $0 == .storeCorrupted }) {
            _ = try h.engine.recover()
        }
        qaExpect(h.platform.applyCalls == 0, "double state corruption never applies")
    }
    do {
        let h = try QAHarness()
        defer { qaRemoveTree(h.root) }
        let c = h.candidate()
        _ = try h.stage(c)
        try Data("corrupt-backup".utf8).write(to: h.engine.store.backupURL)
        let s = try h.engine.snapshotStrict()
        qaExpect(s?.transaction?.phase == .awaitingAuthorization, "valid main state used when backup is corrupt")
        _ = h.rebuild()
        let report = try h.engine.recover()
        qaExpect(report.finalPhase == .awaitingAuthorization && !report.recoveredFromCorruption &&
                 report.actions.contains("no-autoapply"),
                 "recovery with corrupt backup but valid main still awaits authorization")
        qaExpect(h.platform.applyCalls == 0, "no auto-apply with corrupt backup")
    }
}

func testForwardRepair() throws {
    do {
        let h = try QAHarness()
        defer { qaRemoveTree(h.root) }
        let (badUpdate, badTx) = try qaMakeRollbackPending(h)
        let badDigest = badUpdate.digest
        let s0 = try h.engine.snapshot()
        qaExpect(s0.badVersion == "2.31.2" && s0.badSequence == 101 && s0.badDigests.contains(badDigest),
                 "failed install marked bad version/sequence/digest")
        qaExpect(h.probeBusiness("repair-initial-probe") != nil,
                 "business lease blocked while failed install overlay is unresolved")

        let sameVersion = qaMakeUpdate(key: h.key, payload: qaPayload("repair-same-ver"), version: "2.31.2",
                                       build: "23101.10", sequence: 102)
        qaExpectError("same-version repair rejected",
                      matches: { $0 == .forwardRepairNotNewer || $0 == .sameVersionDifferentDigest || $0 == .versionNotNewer }) {
            _ = try h.stage(sameVersion)
        }
        let replayDigest = qaMakeUpdate(key: h.key, payload: badUpdate.payload, version: "2.31.3",
                                        build: "23101.10", sequence: 102)
        qaExpectError("replaying bad digest rejected", matches: { $0 == .badPackageReplay }) {
            _ = try h.stage(replayDigest)
        }
        let olderVersion = qaMakeUpdate(key: h.key, payload: qaPayload("repair-older"), version: "2.31.1",
                                        build: "23101.8", sequence: 102)
        qaExpectError("older-version repair rejected",
                      matches: { $0 == .forwardRepairNotNewer || $0 == .sameVersionDifferentDigest || $0 == .versionNotNewer }) {
            _ = try h.stage(olderVersion)
        }
        let sameSequence = qaMakeUpdate(key: h.key, payload: qaPayload("repair-same-seq"), version: "2.31.3",
                                        build: "23101.10", sequence: 101)
        qaExpectError("replayed sequence repair rejected",
                      matches: { $0 == .forwardRepairNotNewer || $0 == .sequenceReplay || $0 == .sameVersionDifferentDigest }) {
            _ = try h.stage(sameSequence)
        }
        var s = try h.engine.snapshot()
        qaExpect(s.transaction?.transactionId == badTx.transactionId && s.transaction?.phase == .rollbackPending &&
                 s.supersededFailedTransaction == nil && h.platform.applyCalls == 1 && h.platform.rollbackCalls == 0,
                 "rejected repairs leave original failed transaction untouched")

        let repairPayload = qaPayload("repair-ok")
        let corruptRepairPayload = qaPayload("repair-corrupt")
        let corruptRepair = qaMakeUpdate(key: h.key, payload: corruptRepairPayload, version: "2.31.3",
                                         build: "23101.10", sequence: 102)
        qaExpectError("corrupt repair rejected at staging", matches: { $0 == .packageDigestMismatch }) {
            _ = try h.engine.stageUpdate(envelopeData: corruptRepair.envelope,
                                         downloader: MockDownloader(payload: corruptRepair.payload, mode: .corruptByte))
        }
        s = try h.engine.snapshot()
        qaExpect(s.transaction?.transactionId == badTx.transactionId && s.transaction?.phase == .rollbackPending,
                 "failed repair keeps previous rollbackPending path")
        qaExpect(s.badDigests.contains(corruptRepair.digest) && s.badVersion == "2.31.3" &&
                 s.badSequence == 102, "corrupt repair digest/version/sequence marked bad")
        qaExpect(s.supersededFailedTransaction == nil && h.platform.rollbackCalls == 0,
                 "corrupt repair never silently replaces with rollback")
        qaExpect(!FileManager.default.fileExists(atPath: h.engine.staging.stagingDirectory(for: corruptRepair.digest).path),
                 "corrupt repair staging destroyed")

        let repair = qaMakeUpdate(key: h.key, payload: repairPayload, version: "2.31.4",
                                  build: "23101.11", sequence: 103)
        let repairTx = try h.stage(repair)
        s = try h.engine.snapshot()
        qaExpect(repairTx.phase == .awaitingAuthorization &&
                 s.transaction?.transactionId == repairTx.transactionId &&
                 s.transaction?.phase == .awaitingAuthorization, "valid newer repair staged as replacement")
        qaExpect(s.supersededFailedTransaction?.transactionId == badTx.transactionId &&
                 s.supersededFailedTransaction?.phase == .rollbackPending,
                 "old failed transaction preserved while repair awaits authorization")
        qaExpect(h.platform.applyCalls == 1 && h.platform.rollbackCalls == 0,
                 "repair staging does not apply or count as rollback")

        h.health.result = .healthy
        let done = try h.engine.requestInstall(transactionId: repairTx.transactionId, userConfirmed: true)
        s = try h.engine.snapshot()
        qaExpect(done.phase == .healthy && s.transaction?.phase == .healthy &&
                 s.transaction?.version == "2.31.4" && s.transaction?.sequence == 103 &&
                 s.supersededFailedTransaction == nil,
                 "forward repair reaches healthy and clears superseded failure")
        qaExpect(s.installedVersion == "2.31.4" && s.lastAcceptedSequence == 103 &&
                 h.platform.identity.version == "2.31.4", "repaired version becomes installed/accepted")
        qaExpect(h.platform.applyCalls == 2 && h.platform.rollbackCalls == 0,
                 "repair applied forward once; never rolled back")
        qaExpect(s.badDigests.contains(badDigest) && s.badDigests.contains(corruptRepair.digest),
                 "bad packages stay blacklisted after repair")
        qaExpect(h.probeBusiness("after-repair") == nil, "business lease released after repaired healthy install")
        qaExpectError("previous failed transaction is no longer current", matches: { $0 == .invalidPhase("no matching transaction") }) {
            _ = try h.engine.rollback(transactionId: badTx.transactionId, userConfirmed: true)
        }
        let notNewer = qaMakeUpdate(key: h.key, payload: qaPayload("repair-too-old"), version: "2.31.4",
                                    build: "23101.12", sequence: 104)
        qaExpectError("same version/different digest after healthy repair rejected",
                      matches: { $0 == .sameVersionDifferentDigest }) {
            _ = try h.stage(notNewer)
        }
    }

    // Cancelling a staged repair restores the prior failed transaction and its rollback path.
    do {
        let h = try QAHarness()
        defer { qaRemoveTree(h.root) }
        let (_, badTx) = try qaMakeRollbackPending(h)
        let repair = qaMakeUpdate(key: h.key, payload: qaPayload("repair-cancel"), version: "2.31.3",
                                  build: "23101.10", sequence: 102)
        let repairTx = try h.stage(repair)
        qaExpect(try h.engine.snapshot().supersededFailedTransaction?.transactionId == badTx.transactionId,
                 "repair staged over superseded failure")
        let epoch = try h.engine.cancel(transactionId: repairTx.transactionId, reason: "cancel repair")
        var s = try h.engine.snapshot()
        qaExpect(epoch == 1 && s.cancelEpoch == 1, "cancelling repair records cancel epoch")
        qaExpect(s.transaction?.transactionId == badTx.transactionId &&
                 s.transaction?.phase == .rollbackPending && s.supersededFailedTransaction == nil,
                 "cancelled repair restores previous rollbackPending transaction")
        qaExpect(!FileManager.default.fileExists(atPath: h.engine.staging.stagingDirectory(for: repair.digest).path),
                 "cancelled repair staging destroyed")
        qaExpect(h.platform.applyCalls == 1 && h.platform.rollbackCalls == 0,
                 "cancelled repair never applied or rolled back")
        qaExpectError("cancelled repair cannot be installed",
                      matches: { $0 == .invalidPhase("no matching transaction") || $0 == .cancelled }) {
            _ = try h.engine.requestInstall(transactionId: repairTx.transactionId, userConfirmed: true)
        }
        qaExpectError("cancelled repair cannot retry",
                      matches: { $0 == .invalidPhase("no matching transaction") || $0 == .cancelled }) {
            _ = try h.engine.retryInstall(transactionId: repairTx.transactionId, userConfirmed: true)
        }
        qaExpectError("cancelled repair package cannot be replayed", matches: { $0 == .sequenceReplay }) {
            _ = try h.stage(repair)
        }
        _ = try h.engine.rollback(transactionId: badTx.transactionId, userConfirmed: true)
        s = try h.engine.snapshot()
        qaExpect(s.transaction?.phase == .rolledBack && h.platform.rollbackCalls == 1 &&
                 h.platform.identity.version == "2.31.1",
                 "explicit rollback of original failed install succeeds after repair cancel")
        qaExpect(h.probeBusiness("after-cancel-repair") == nil, "business lease released after rollback")
    }
}

func testCrossProcessLeaseExclusion() throws {
    let root = qaTempDir("leases")
    defer { qaRemoveTree(root) }
    let coord = UpdateLeaseCoordinator(root: root)

    // Helper process holds a conversion business lease.
    let holder = try HelperProc(root: root, mode: "hold-business", leaseId: "helper-conversion-201")
    qaExpect(coord.activeLeases().contains { $0.id == "helper-conversion-201" && $0.role == "conversion" && $0.pid == holder.pid },
             "helper business lease recorded with its pid")
    qaExpectError("install lease refused while helper conversion lease held",
                  matches: { qaLeaseBusyRoles($0)?.contains("conversion") == true }) {
        _ = try coord.acquireInstallLease(timeoutSeconds: 0)
    }
    holder.terminateAndWait()
    let installLease = try coord.acquireInstallLease(timeoutSeconds: 0, note: "parent install")
    qaExpect(installLease.snapshot.role == "installOrRollback", "install lease acquired after helper death releases flock")
    let blockedBusiness = try qaRunOneShot(root: root, mode: "probe-business")
    qaExpect(blockedBusiness.status == 3 && blockedBusiness.output.contains("BUSY"),
             "separate process business helper rejected while parent holds install overlay: \(blockedBusiness.output)")
    qaExpectError("parent business lease rejected while install overlay held", matches: { qaLeaseBusyRoles($0) != nil }) {
        _ = try coord.acquireBusinessLease(role: .conversion, id: "parent-probe-conv")
    }
    installLease.release()

    // Parent holds a business lease; separate process install attempt is rejected.
    let parentBusiness = try coord.acquireBusinessLease(role: .qualityCheck, id: "parent-quality-301", note: "qa business")
    let installChild = try qaRunOneShot(root: root, mode: "probe-install")
    qaExpect(installChild.status == 3 && installChild.output.contains("BUSY") &&
             (installChild.output.contains("qualityCheck") || installChild.output.contains("conversion")),
             "separate process install helper rejected while parent business lease held: \(installChild.output)")
    parentBusiness.release()
    let installAfter = try qaRunOneShot(root: root, mode: "probe-install")
    qaExpect(installAfter.status == 0 && installAfter.output.contains("ACQUIRED"),
             "separate process install helper succeeds after parent business lease released")

    // Helper process holds install lease; business attempts (parent and helper) are rejected.
    let installHolder = try HelperProc(root: root, mode: "hold-install")
    qaExpectError("business lease refused while helper holds install overlay",
                  matches: { qaLeaseBusyRoles($0)?.contains("installOrRollback") == true }) {
        _ = try coord.acquireBusinessLease(role: .conversion, id: "parent-probe-conv-2")
    }
    let blockedBusiness2 = try qaRunOneShot(root: root, mode: "probe-business")
    qaExpect(blockedBusiness2.status == 3, "separate process business helper rejected while helper holds install overlay")
    installHolder.terminateAndWait()
    let afterInstallDeath = try coord.acquireBusinessLease(role: .conversion, id: "parent-conv-302")
    qaExpect(afterInstallDeath.snapshot.role == "conversion", "OS releases install flock when holding helper is killed")
    afterInstallDeath.release()

    // Multiple business roles coexist; duplicate active ids are rejected.
    let c1 = try coord.acquireBusinessLease(role: .conversion, id: "coexist-conv")
    let q1 = try coord.acquireBusinessLease(role: .qualityCheck, id: "coexist-qc")
    let d1 = try coord.acquireBusinessLease(role: .diskOperation, id: "coexist-disk")
    qaExpect(Set(coord.activeLeases().map { $0.role }) == ["conversion", "qualityCheck", "diskOperation"],
             "independent business roles coexist")
    qaExpectError("duplicate active lease id rejected", matches: { $0 == .leaseFailed("lease id already active") }) {
        _ = try coord.acquireBusinessLease(role: .otherInstance, id: "coexist-conv")
    }
    c1.release()
    q1.release()
    d1.release()

    // Stale metadata without a live kernel lock is cleaned.
    let stale = UpdateLeaseSnapshot(id: "stale-ghost", role: "helper", pid: 999_999, token: "deadbeef",
                                    acquiredAt: 0, note: "stale")
    let staleURL = coord.leasesDir.appendingPathComponent("stale-ghost.json")
    try JSONEncoder().encode(stale).write(to: staleURL)
    coord.cleanupStaleLeases()
    qaExpect(!FileManager.default.fileExists(atPath: staleURL.path) &&
             !coord.activeLeases().contains { $0.id == "stale-ghost" },
             "stale metadata without live flock is cleaned")
}

func testManagerChildToken() throws {
    let root = qaTempDir("child-token")
    defer { qaRemoveTree(root) }
    let coord = UpdateLeaseCoordinator(root: root)
    let lease = try coord.acquireBusinessLease(role: .conversion, id: "mgr-001", note: "manager")
    defer { lease.release() }

    let child = try HelperProc(root: root, mode: "admit-wait")
    defer { child.terminateAndWait() }
    let env0: [String: String] = [
        "HUAIDJ_UPDATE_ADMISSION_TOKEN": String(repeating: "a", count: 64),
        "HUAIDJ_UPDATE_ADMISSION_LEASE": "mgr-001",
        "HUAIDJ_UPDATE_ADMISSION_CHILD_PID": "\(child.pid)",
        "HUAIDJ_UPDATE_ADMISSION_ROLE": "helper",
    ]
    let rejectedSpoof = child.admit(env0)
    qaExpect(rejectedSpoof.code == 3 && rejectedSpoof.output.joined(separator: " ").contains("CHILD_REJECTED"),
             "child-supplied guessed token without manager issue is rejected: \(rejectedSpoof.output)")
    qaExpect(!rejectedSpoof.output.joined(separator: " ").contains("CHILD_ADMITTED") && !rejectedSpoof.output.joined(separator: " ").contains("nonce"),
             "rejected admission never admits or reveals a nonce")

    let admission = try lease.issueChildAdmission(role: .helper, childPid: child.pid)
    let env = admission.environment
    qaExpect(admission.token == env["HUAIDJ_UPDATE_ADMISSION_TOKEN"] &&
             admission.leaseId == env["HUAIDJ_UPDATE_ADMISSION_LEASE"] &&
             admission.leaseId == "mgr-001" && admission.childPid == child.pid && admission.role == .helper &&
             admission.nonce != admission.token,
             "manager issues one-time token/nonce bound to lease, child pid and role")
    qaExpectError("token bound to another child pid rejected without consuming",
                  matches: qaIsChildInvalid) {
        _ = try coord.consumeChildAdmission(token: admission.token, leaseId: admission.leaseId,
                                            childPid: child.pid + 1)
    }
    qaExpectError("token bound to another role rejected without consuming",
                  matches: qaIsChildInvalid) {
        _ = try coord.consumeChildAdmission(token: admission.token, leaseId: admission.leaseId,
                                            childPid: child.pid, expectedRole: .diskOperation)
    }
    let admitted = child.admit(env)
    qaExpect(admitted.code == 0 && admitted.output.joined(separator: " ").contains("CHILD_ADMITTED helper \(admission.nonce)"),
             "matching child admission accepted once: \(admitted.output)")
    let replayed = child.admit(env)
    qaExpect(replayed.code == 4 && replayed.output.joined(separator: " ").contains("CHILD_REJECTED replayed"),
             "replayed admission token rejected: \(replayed.output)")

    // Revocation invalidates outstanding tokens.
    let second = try lease.issueChildAdmission(role: .helper, childPid: child.pid)
    coord.revokeChildAdmissions(leaseId: lease.id)
    let revoked = child.admit(second.environment)
    qaExpect(revoked.code == 3 && revoked.output.joined(separator: " ").contains("CHILD_REJECTED"),
             "revoked one-time token rejected: \(revoked.output)")

    // Released manager lease cannot issue or validate tokens.
    let third = try lease.issueChildAdmission(role: .helper, childPid: child.pid)
    lease.release()
    let orphaned = child.admit(third.environment)
    qaExpect(orphaned.code == 3 && orphaned.output.joined(separator: " ").contains("CHILD_REJECTED"),
             "token from a released manager lease is rejected: \(orphaned.output)")
    qaExpectError("issued admission cannot be minted from a released lease",
                  matches: { $0 == .leaseFailed("lease released") }) {
        _ = try lease.issueChildAdmission(role: .helper, childPid: child.pid)
    }

    // Manager dies after issuing a token: persisted token must not be usable by the orphaned child.
    let dying = try HelperProc(root: root, mode: "admit-wait")
    defer { dying.terminateAndWait() }
    let issueProcess = try qaRunOneShot(root: root, mode: "issue-and-die", extraEnv: ["HUAIDJ_QA_TARGET_PID": "\(dying.pid)"])
    qaExpect(issueProcess.status == 0, "manager helper issued admission and exited")
    let envLine = issueProcess.output.split(separator: "\n").first { $0.hasPrefix("ENV ") }
    qaExpect(envLine != nil, "manager helper emitted admission env: \(issueProcess.output)")
    if let envLine {
        let b64 = String(envLine.dropFirst("ENV ".count))
        if let data = Data(base64Encoded: b64),
           let env = (try? JSONSerialization.jsonObject(with: data)) as? [String: String] {
            let orphanResult = dying.admit(env)
            qaExpect(orphanResult.code == 3 && orphanResult.output.joined(separator: " ").contains("CHILD_REJECTED"),
                     "token issued by now-dead manager process is rejected: \(orphanResult.output)")
        } else {
            qaExpect(false, "could not decode admission env from manager helper")
        }
    }
}

func runAllSecurityQATests() {
    let tests: [(String, () throws -> Void)] = [
        ("signature_and_manifest", testSignatureAndManifest),
        ("manifest_fields", testManifestFields),
        ("package_url_notes_size", testPackageURLNotesAndSize),
        ("replay_and_rollback_identity", testReplayAndRollbackIdentity),
        ("stage_quarantine_no_autoapply", testStageQuarantineAndNoAutoApply),
        ("staging_failures_and_cleanup", testStagingFailures),
        ("staging_crash_recovery", testStagingCrashRecovery),
        ("tampered_quarantine", testTamperedQuarantine),
        ("cancel_pre_install_idempotent_persistent", testCancelPreInstall),
        ("cancel_while_awaiting_lease", testCancelWhileAwaitingLease),
        ("cancel_past_commit_point", testCancelPastCommit),
        ("overlay_blocks_business", testOverlayBlocksBusiness),
        ("install_fault_points", testInstallFaultPoints),
        ("apply_and_health_failures", testApplyAndHealthFailures),
        ("rollback_fault_points", testRollbackFaultPoints),
        ("migration_incompatible", testMigrationIncompatible),
        ("state_corruption_atomic_persistence", testStateCorruptionAndAtomicPersistence),
        ("forward_repair", testForwardRepair),
        ("cross_process_lease_exclusion", testCrossProcessLeaseExclusion),
        ("manager_child_one_time_token", testManagerChildToken),
        ("manual_security_gate_wiring", testManualSecurityGateWiring),
    ]
    var ran = 0
    var failedTests = 0
    for (name, body) in tests {
        ran += 1
        let before = qaFailed.count
        do {
            try body()
        } catch {
            qaExpect(false, "\(name): uncaught error \(error)")
        }
        let testFailed = qaFailed.count > before
        if testFailed { failedTests += 1 }
        print("TEST \(name): \(testFailed ? "FAIL" : "PASS")")
    }
    print("RESULT checks_passed=\(qaPassed) checks_failed=\(qaFailed.count) tests=\(ran) tests_failed=\(failedTests)")
    if qaFailed.isEmpty {
        print("UPDATE_SECURITY_QA_PASS")
        exit(0)
    } else {
        for failure in qaFailed { print("FAILED_CHECK \(failure)") }
        print("UPDATE_SECURITY_QA_FAIL")
        exit(1)
    }
}

@main
struct UpdateSecurityQAMain {
    static func main() {
        if ProcessInfo.processInfo.environment["HUAIDJ_QA_HELPER"] == "1" {
            exit(qaRunHelper())
        }
        runAllSecurityQATests()
    }
}

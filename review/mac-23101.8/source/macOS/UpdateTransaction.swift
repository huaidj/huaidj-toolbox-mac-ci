import Foundation

// Persistent, crash-recoverable update transaction state machine.
// No real application replacement is implemented here: installation and rollback are driven
// through injected UpdateApplying / UpdateHealthChecking / UpdatePlatformAdapter protocols.
// QA uses a fixture adapter in a temporary directory; production live install is NOT wired on.

struct UpdateInstalledIdentity: Codable, Equatable {
    var version: String
    var build: String
    var dataSchema: Int
}

enum UpdateHealthResult: Equatable {
    case healthy
    case unhealthy(String)
}

protocol UpdateApplying {
    func applyUpdate(transaction: UpdateTransactionRecord, verified: VerifiedUpdate, packageURL: URL) throws
    func rollbackUpdate(transaction: UpdateTransactionRecord, verified: VerifiedUpdate, packageURL: URL, knownGood: KnownGoodIdentity) throws
}

protocol UpdateHealthChecking {
    func checkHealth(expected: UpdateTransactionRecord) -> UpdateHealthResult
}

protocol UpdatePlatformAdapter {
    func readInstalledIdentity() -> UpdateInstalledIdentity?
}

enum UpdatePhase: String, Codable, CaseIterable {
    case staged
    case verified
    case awaitingAuthorization
    case awaitingLease
    case installing
    case awaitingHealth
    case healthy
    case failed
    case rollbackPending
    case rollingBack
    case rolledBack
    case cancelled

    /// Phases at or after the atomic install commit point. Cancellation must be refused here.
    var isPastCommitPoint: Bool {
        switch self {
        case .installing, .awaitingHealth, .healthy, .failed, .rollbackPending, .rollingBack, .rolledBack:
            return true
        case .staged, .verified, .awaitingAuthorization, .awaitingLease, .cancelled:
            return false
        }
    }
}

enum UpdateFaultPoint: String, Codable, CaseIterable {
    case none
    case afterStagedBeforeVerified
    case afterVerifiedBeforeAwaitingAuthorization
    case afterAuthorizationBeforeInstalling
    case afterInstallingBeforeApply
    case afterApplyBeforeAwaitingHealth
    case afterAwaitingHealthBeforeHealthy
    case afterHealthyBeforeLeaseRelease
    case afterFailedBeforeRollbackPending
    case afterRollbackPendingBeforeRollingBack
    case beforeRollbackApply
    case afterRollbackApplyBeforeRolledBack
    case afterRolledBackBeforeLeaseRelease
}

struct CancelRecord: Codable, Equatable {
    let epoch: Int
    let transactionId: String
    let timestamp: Double
    let reason: String
    let source: String
}

struct UpdateTransactionRecord: Codable, Equatable {
    var schema: Int
    var transactionId: String
    var phase: UpdatePhase
    var revision: Int
    var createdAt: Double
    var updatedAt: Double

    var envelopeBytes: Data
    var envelopeSHA256: String
    var manifestSHA256: String
    var appId: String
    var bundleId: String
    var platform: String
    var architecture: String
    var channelRaw: String
    var version: String
    var build: String
    var sequence: Int64
    var minimumOS: String
    var packageURLString: String
    var packageSize: Int64
    var packageSHA256: String
    var notesDigest: String
    var dataSchema: Int

    var oldVersion: String
    var oldBuild: String
    var oldDataSchema: Int
    var migrationCompatible: Bool

    var cancelEpoch: Int
    var cancelledAt: Double?
    var installStarted: Bool
    var installAuthorizationId: String?
    var installAuthorizationExpiresAt: Double?
    var installAuthorizedAt: Double?
    var applyAttempts: Int
    var healthConfirmedAt: Double?
    var lastError: String?
    var lastTransitionReason: String?

    var rollbackIdentity: KnownGoodIdentity?
    var rollbackAuthorizationId: String?
    var rollbackConfirmedAt: Double?
    var rolledBackFromPhase: UpdatePhase?
}

struct PersistedUpdateState: Codable, Equatable {
    var schema: Int
    var stateRevision: Int
    var installedVersion: String
    var installedBuild: String
    var installedDataSchema: Int
    var lastAcceptedSequence: Int64
    var lastAcceptedVersion: String?
    var lastAcceptedDigest: String?
    var seenSequences: [String: String]
    var seenVersions: [String: String]
    var badDigests: [String]
    var badVersion: String?
    var badSequence: Int64
    var cancelEpoch: Int
    var cancels: [CancelRecord]
    var lastKnownGood: KnownGoodIdentity?
    var transaction: UpdateTransactionRecord?
    /// Preserved when a forward repair supersedes an unresolved failed install, so cancelling or
    /// failing the repair before commit can always return to the rollbackPending path.
    var supersededFailedTransaction: UpdateTransactionRecord?
    var updatedAt: Double
}

struct UpdateStateLoad {
    let state: PersistedUpdateState?
    let recoveredFromCorruption: Bool
}

struct UpdateRecoveryReport: Equatable {
    let recoveredFromCorruption: Bool
    let previousPhase: UpdatePhase?
    let finalPhase: UpdatePhase?
    let actions: [String]
    let deferredReason: String?
}

final class UpdateStateStore {
    let root: URL
    let stateURL: URL
    let backupURL: URL
    let lockURL: URL
    private let localLock = NSRecursiveLock()
    private var lockDepth = 0
    private var lockFD: Int32 = -1

    init(root: URL) {
        let r = root.standardizedFileURL
        self.root = r
        self.stateURL = r.appendingPathComponent("state.json")
        self.backupURL = r.appendingPathComponent("state.prev")
        self.lockURL = r.appendingPathComponent("state.lock")
    }

    func ensureDirectories() throws {
        try UpdateStaging.makeDirectoryPrivate(root)
    }

    func withExclusiveLock<T>(_ body: () throws -> T) rethrows -> T {
        localLock.lock()
        defer { localLock.unlock() }
        if lockDepth > 0 {
            lockDepth += 1
            defer { lockDepth -= 1 }
            return try body()
        }
        try? ensureDirectories()
        guard let fd = PosixFlock.openFile(lockURL) else {
            // Without the state lock file we cannot serialize cross-process state writes.
            lockDepth = 1
            defer { lockDepth = 0 }
            return try body()
        }
        PosixFlock.lockBlocking(fd: fd, exclusive: true)
        lockFD = fd
        lockDepth = 1
        defer {
            lockDepth = 0
            lockFD = -1
            PosixFlock.unlock(fd: fd)
            close(fd)
        }
        return try body()
    }

    private func decodeValid(_ data: Data) -> PersistedUpdateState? {
        guard let state = try? JSONDecoder().decode(PersistedUpdateState.self, from: data),
              state.schema == 1,
              state.cancelEpoch >= 0,
              state.lastAcceptedSequence >= 0,
              state.badSequence >= 0,
              state.cancelEpoch >= state.cancels.map({ $0.epoch }).max() ?? 0,
              UpdateVersion(state.installedVersion, requireThree: true) != nil,
              state.badDigests.allSatisfy({ UpdateCrypto.isLowercaseHex($0, count: 64) }),
              state.seenSequences.values.allSatisfy({ UpdateCrypto.isLowercaseHex($0, count: 64) }),
              state.seenVersions.values.allSatisfy({ UpdateCrypto.isLowercaseHex($0, count: 64) }) else {
            return nil
        }
        for tx in [state.transaction, state.supersededFailedTransaction].compactMap({ $0 }) {
            guard tx.schema == 1, tx.transactionId.utf8.count <= 64,
                  UpdateCrypto.isLowercaseHex(tx.packageSHA256, count: 64),
                  UpdateCrypto.isLowercaseHex(tx.envelopeSHA256, count: 64),
                  UpdateCrypto.isLowercaseHex(tx.manifestSHA256, count: 64),
                  tx.packageSize > 0, tx.sequence >= 1 else { return nil }
        }
        return state
    }

    /// Reads state.json; if missing or corrupt, falls back to the last known-good backup.
    func loadIfExists() throws -> UpdateStateLoad {
        try ensureDirectories()
        let fm = FileManager.default
        let mainExists = fm.fileExists(atPath: stateURL.path)
        let backupExists = fm.fileExists(atPath: backupURL.path)
        if mainExists {
            if let data = try? Data(contentsOf: stateURL), let state = decodeValid(data) {
                return UpdateStateLoad(state: state, recoveredFromCorruption: false)
            }
            if backupExists, let data = try? Data(contentsOf: backupURL), let state = decodeValid(data) {
                return UpdateStateLoad(state: state, recoveredFromCorruption: true)
            }
            throw UpdateSecurityError.storeCorrupted
        }
        if backupExists, let data = try? Data(contentsOf: backupURL), let state = decodeValid(data) {
            return UpdateStateLoad(state: state, recoveredFromCorruption: true)
        }
        return UpdateStateLoad(state: nil, recoveredFromCorruption: false)
    }

    func loadStrict() throws -> PersistedUpdateState? {
        guard FileManager.default.fileExists(atPath: stateURL.path) else { return nil }
        guard let data = try? Data(contentsOf: stateURL), let state = decodeValid(data) else {
            throw UpdateSecurityError.storeCorrupted
        }
        return state
    }

    /// Atomic save with fsync + rename + readback. The previous valid state.json is preserved as state.prev.
    func save(_ state: PersistedUpdateState) throws {
        try ensureDirectories()
        var copy = state
        if let tx = copy.transaction {
            guard copy.schema == 1, tx.schema == 1 else { throw UpdateSecurityError.storeCorrupted }
            if copy.lastKnownGood == nil { copy.lastKnownGood = nil }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let encoded = try encoder.encode(copy)
        guard decodeValid(encoded) == copy else { throw UpdateSecurityError.storeWriteFailed("state failed self-validation") }
        let fm = FileManager.default
        if fm.fileExists(atPath: stateURL.path),
           let current = try? Data(contentsOf: stateURL), decodeValid(current) != nil {
            try UpdateStaging.writeAtomic(current, to: backupURL, permissions: 0o600)
        }
        try UpdateStaging.writeAtomic(encoded, to: stateURL, permissions: 0o600)
        guard let readback = try? Data(contentsOf: stateURL),
              let decoded = decodeValid(readback), decoded == copy else {
            throw UpdateSecurityError.storeWriteFailed("state readback mismatch")
        }
    }
}

private enum UpdateBookkeeping {
    static func markSeen(state: inout PersistedUpdateState, version: String, sequence: Int64, digest: String) {
        state.seenVersions[version] = digest
        state.seenSequences[String(sequence)] = digest
    }

    static func isCancelled(state: PersistedUpdateState, tx: UpdateTransactionRecord) -> Bool {
        if tx.cancelledAt != nil { return true }
        if state.cancels.contains(where: { $0.transactionId == tx.transactionId }) { return true }
        return tx.cancelEpoch < state.cancelEpoch
    }
}

final class SecureUpdateEngine {
    let root: URL
    let policy: UpdatePolicy
    let store: UpdateStateStore
    let staging: UpdateStaging
    let knownGood: UpdateKnownGoodStore
    let leases: UpdateLeaseCoordinator
    let applier: UpdateApplying
    let health: UpdateHealthChecking
    let adapter: UpdatePlatformAdapter
    let migrationEvaluator: (Int, Int) -> Bool
    var now: () -> Date
    var fault: UpdateFaultPoint = .none
    private var overlayLease: UpdateInstallLease?

    init(root: URL, policy: UpdatePolicy, applier: UpdateApplying, health: UpdateHealthChecking,
         adapter: UpdatePlatformAdapter,
         migrationEvaluator: @escaping (Int, Int) -> Bool = { oldSchema, newSchema in oldSchema == newSchema }) {
        self.root = root.standardizedFileURL
        self.policy = policy
        self.store = UpdateStateStore(root: self.root)
        self.staging = UpdateStaging(root: self.root)
        self.knownGood = UpdateKnownGoodStore(root: self.root)
        self.leases = UpdateLeaseCoordinator(root: self.root)
        self.applier = applier
        self.health = health
        self.adapter = adapter
        self.migrationEvaluator = migrationEvaluator
        self.now = { Date() }
    }

    deinit {
        overlayLease?.release()
    }

    /// Simulates process death from the kernel's point of view: releases all held flock leases while
    /// leaving persisted state untouched. QA calls this after an injected crash before rebuilding.
    func simulateProcessCrash() {
        overlayLease?.release()
        overlayLease = nil
    }

    private func crashIf(_ point: UpdateFaultPoint) throws {
        guard point != .none, fault == point else { return }
        throw UpdateSecurityError.simulatedCrash(point.rawValue)
    }

    private func saveLocked(_ state: inout PersistedUpdateState, tx: inout UpdateTransactionRecord) throws {
        let timestamp = now().timeIntervalSince1970
        tx.updatedAt = timestamp
        tx.revision += 1
        state.transaction = tx
        state.updatedAt = timestamp
        state.stateRevision += 1
        try store.save(state)
    }

    private func saveStateOnly(_ state: inout PersistedUpdateState) throws {
        state.updatedAt = now().timeIntervalSince1970
        state.stateRevision += 1
        try store.save(state)
    }

    private func loadStateLocked() throws -> (state: PersistedUpdateState, recovered: Bool) {
        let loaded = try store.loadIfExists()
        guard let state = loaded.state else { throw UpdateSecurityError.storeCorrupted }
        if loaded.recoveredFromCorruption {
            try store.save(state)
        }
        return (state, loaded.recoveredFromCorruption)
    }

    private func defaultStateLocked() -> PersistedUpdateState {
        let installed = adapter.readInstalledIdentity()
        return PersistedUpdateState(
            schema: 1, stateRevision: 0,
            installedVersion: installed?.version ?? "1.0.0",
            installedBuild: installed?.build ?? "1",
            installedDataSchema: installed?.dataSchema ?? 0,
            lastAcceptedSequence: 0, lastAcceptedVersion: nil, lastAcceptedDigest: nil,
            seenSequences: [:], seenVersions: [:], badDigests: [], badVersion: nil,
            badSequence: 0, cancelEpoch: 0, cancels: [], lastKnownGood: nil,
            transaction: nil, supersededFailedTransaction: nil, updatedAt: now().timeIntervalSince1970
        )
    }

    private func loadOrCreateStateLocked() throws -> (state: PersistedUpdateState, recovered: Bool) {
        let loaded = try store.loadIfExists()
        if let state = loaded.state {
            if loaded.recoveredFromCorruption { try store.save(state) }
            return (state, loaded.recoveredFromCorruption)
        }
        return (defaultStateLocked(), false)
    }

    private func acceptanceContext(_ state: PersistedUpdateState) -> UpdateAcceptanceContext {
        UpdateAcceptanceContext(
            installedVersion: UpdateVersion(state.installedVersion) ?? UpdateVersion("1.0.0")!,
            installedBuild: state.installedBuild,
            installedDataSchema: state.installedDataSchema,
            lastAcceptedSequence: state.lastAcceptedSequence,
            lastAcceptedVersion: state.lastAcceptedVersion,
            lastAcceptedDigest: state.lastAcceptedDigest,
            seenSequences: state.seenSequences,
            seenVersions: state.seenVersions,
            badDigests: Set(state.badDigests),
            badSequence: state.badSequence,
            badVersion: state.badVersion
        )
    }

    // MARK: Bootstrap and snapshots

    /// Initializes persistent state. Optionally installs the read-only known-good copy used only for
    /// explicit manual rollback. Safe to call repeatedly; after first initialization it is a no-op load.
    @discardableResult
    func bootstrap(installed: UpdateInstalledIdentity, knownGoodEnvelope: Data? = nil,
                   knownGoodPackageSource: URL? = nil) throws -> PersistedUpdateState {
        try store.withExclusiveLock {
            let loaded = try store.loadIfExists()
            if var state = loaded.state {
                if loaded.recoveredFromCorruption { try store.save(state) }
                state.updatedAt = now().timeIntervalSince1970
                return state
            }
            guard UpdateVersion(installed.version, requireThree: true) != nil else {
                throw UpdateSecurityError.invalidField("installed.version")
            }
            var state = defaultStateLocked()
            state.installedVersion = installed.version
            state.installedBuild = installed.build
            state.installedDataSchema = installed.dataSchema
            if knownGoodEnvelope != nil || knownGoodPackageSource != nil {
                guard let envelope = knownGoodEnvelope, let source = knownGoodPackageSource else {
                    throw UpdateSecurityError.knownGoodUnavailable
                }
                let verified = try UpdateManifestVerifier.verifyEnvelopeAndParse(envelope, trust: policy.trust)
                let m = verified.manifest
                let identity = KnownGoodIdentity(
                    version: m.version.raw, build: m.build, sequence: m.sequence,
                    digest: m.package.sha256, size: m.package.size, dataSchema: m.dataSchema,
                    envelopeSHA256: verified.envelopeSHA256
                )
                guard identity.version == installed.version, identity.build == installed.build,
                      identity.dataSchema == installed.dataSchema else {
                    throw UpdateSecurityError.rollbackIdentityMismatch
                }
                _ = try UpdateManifestVerifier.verifyRollback(envelopeData: envelope, policy: policy, expected: identity)
                _ = try knownGood.store(envelopeBytes: envelope, verified: verified, packageSource: source, policy: policy)
                let loadedKnownGood = try knownGood.load(identity: identity, policy: policy)
                state.lastKnownGood = loadedKnownGood.identity
                state.lastAcceptedSequence = identity.sequence
                state.lastAcceptedVersion = identity.version
                state.lastAcceptedDigest = identity.digest
                UpdateBookkeeping.markSeen(state: &state, version: identity.version, sequence: identity.sequence, digest: identity.digest)
            }
            try saveStateOnly(&state)
            return state
        }
    }

    func snapshot() throws -> PersistedUpdateState {
        try store.withExclusiveLock {
            try loadStateLocked().state
        }
    }

    /// Read-only snapshot that distinguishes a corrupt main state file (recovery happens in recover()).
    func snapshotStrict() throws -> PersistedUpdateState? {
        try store.withExclusiveLock {
            try store.loadStrict()
        }
    }

    // MARK: Staging

    @discardableResult
    func stageUpdate(envelopeData: Data, transactionId requestedId: String? = nil,
                     downloader: UpdateDownloading, stagingFault: StagingFault = .none) throws -> UpdateTransactionRecord {
        try store.withExclusiveLock {
            var (state, _) = try loadOrCreateStateLocked()
            var forwardRepairFrom: UpdateTransactionRecord?
            if let existing = state.transaction {
                let forwardRepair = existing.installStarted &&
                    (existing.phase == .failed || existing.phase == .rollbackPending)
                if existing.phase.isPastCommitPoint && existing.phase != .failed && existing.phase != .rolledBack &&
                    existing.phase != .healthy {
                    if !forwardRepair {
                        throw UpdateSecurityError.invalidPhase(existing.phase.rawValue)
                    }
                }
                if forwardRepair { forwardRepairFrom = existing }
                if existing.phase == .rolledBack || existing.phase == .healthy || existing.phase == .cancelled {
                    // Terminal transactions may be superseded by a new explicit staging attempt.
                }
            }
            // Refresh installed identity observed from the platform before computing acceptance.
            if let actual = adapter.readInstalledIdentity(), UpdateVersion(actual.version, requireThree: true) != nil {
                state.installedVersion = actual.version
                state.installedBuild = actual.build
                state.installedDataSchema = actual.dataSchema
            }
            let context = acceptanceContext(state)
            let verified = try UpdateManifestVerifier.verifyUpdate(envelopeData: envelopeData, policy: policy, context: context)
            let manifest = verified.manifest
            if let old = forwardRepairFrom {
                // Forward repair is only a strictly newer, differently-digested full package.
                // It is never a synonym for rollback.
                guard let badVersion = UpdateVersion(old.version, requireThree: true),
                      manifest.version > badVersion, manifest.sequence > old.sequence else {
                    throw UpdateSecurityError.forwardRepairNotNewer
                }
                guard manifest.package.sha256 != old.packageSHA256 else {
                    throw UpdateSecurityError.badPackageReplay
                }
            }
            let txId = requestedId ?? UUID().uuidString.lowercased()
            guard txId.utf8.count <= 64, !txId.isEmpty else { throw UpdateSecurityError.invalidField("transactionId") }
            let timestamp = now().timeIntervalSince1970
            var tx = UpdateTransactionRecord(
                schema: 1, transactionId: txId, phase: .staged, revision: 1,
                createdAt: timestamp, updatedAt: timestamp,
                envelopeBytes: envelopeData, envelopeSHA256: verified.envelopeSHA256,
                manifestSHA256: verified.manifestSHA256, appId: manifest.appId, bundleId: manifest.bundleId,
                platform: manifest.platform, architecture: manifest.architecture,
                channelRaw: manifest.channel.rawValue, version: manifest.version.raw, build: manifest.build,
                sequence: manifest.sequence, minimumOS: manifest.minimumOS.raw,
                packageURLString: manifest.package.urlString, packageSize: manifest.package.size,
                packageSHA256: manifest.package.sha256, notesDigest: manifest.notesDigest,
                dataSchema: manifest.dataSchema,
                oldVersion: state.installedVersion, oldBuild: state.installedBuild,
                oldDataSchema: state.installedDataSchema,
                migrationCompatible: migrationEvaluator(state.installedDataSchema, manifest.dataSchema),
                cancelEpoch: state.cancelEpoch, cancelledAt: nil, installStarted: false,
                installAuthorizationId: nil, installAuthorizationExpiresAt: nil, installAuthorizedAt: nil,
                applyAttempts: 0, healthConfirmedAt: nil, lastError: nil, lastTransitionReason: nil,
                rollbackIdentity: state.lastKnownGood, rollbackAuthorizationId: nil,
                rollbackConfirmedAt: nil, rolledBackFromPhase: nil
            )
            let isForwardRepair = forwardRepairFrom != nil
            if !isForwardRepair {
                // Remove any previous staging content before starting a new one.
                if let old = state.transaction {
                    try? staging.destroyStaging(digest: old.packageSHA256)
                }
                state.supersededFailedTransaction = nil
                state.transaction = tx
                try saveLocked(&state, tx: &tx)
            }
            let staged: StagedPackage
            do {
                staged = try staging.stage(verified: verified, transactionId: txId, downloader: downloader,
                                           policy: policy, fault: stagingFault)
                try staging.verifyStaged(staged)
            } catch let error as UpdateSecurityError {
                if isForwardRepair {
                    // Keep the previous failed/rollbackPending transaction untouched. A broken
                    // repair download must not erase the known-good rollback path.
                    if Self.isIntegrityFailure(error) {
                        Self.markBad(state: &state, tx: tx)
                        try? saveStateOnly(&state)
                    }
                    throw error
                }
                tx.phase = .failed
                tx.installStarted = false
                tx.lastError = "staging failed: \(error)"
                tx.rollbackIdentity = state.lastKnownGood
                if Self.isIntegrityFailure(error) {
                    Self.markBad(state: &state, tx: tx)
                }
                try saveLocked(&state, tx: &tx)
                throw error
            } catch {
                if isForwardRepair { throw UpdateSecurityError.downloadFailed("\(error)") }
                tx.phase = .failed
                tx.installStarted = false
                tx.lastError = "download failed: \(error)"
                try saveLocked(&state, tx: &tx)
                throw UpdateSecurityError.downloadFailed("\(error)")
            }
            if isForwardRepair, let old = forwardRepairFrom {
                // Only after the replacement package is fully staged and verified do we replace the
                // unresolved failed transaction. Its record is preserved for cancellation recovery.
                state.supersededFailedTransaction = old
                tx.phase = .staged
                tx.lastTransitionReason = "forward repair staged after failed install"
                state.transaction = tx
                try saveLocked(&state, tx: &tx)
            }
            try crashIf(.afterStagedBeforeVerified)
            tx.phase = .verified
            tx.lastTransitionReason = "package length and SHA256 verified"
            try saveLocked(&state, tx: &tx)
            try crashIf(.afterVerifiedBeforeAwaitingAuthorization)
            tx.phase = .awaitingAuthorization
            tx.lastTransitionReason = "staged in quarantine; explicit authorization required"
            UpdateBookkeeping.markSeen(state: &state, version: tx.version, sequence: tx.sequence, digest: tx.packageSHA256)
            // A fully verified staged manifest consumes its version/sequence even while it waits
            // for authorization. lastAcceptedDigest is only advanced at the healthy commit point so
            // a cancelled/replayed package is still classified as a seen-version replay.
            state.lastAcceptedVersion = tx.version
            state.lastAcceptedSequence = tx.sequence
            try saveLocked(&state, tx: &tx)
            return tx
        }
    }

    private static func isIntegrityFailure(_ error: UpdateSecurityError) -> Bool {
        switch error {
        case .packageSizeMismatch, .packageSizeRejected, .packageDigestMismatch, .stagingFailure: return true
        default: return false
        }
    }

    private static func markBad(state: inout PersistedUpdateState, tx: UpdateTransactionRecord) {
        if !state.badDigests.contains(tx.packageSHA256) {
            state.badDigests.append(tx.packageSHA256)
            state.badDigests.sort()
        }
        state.badVersion = tx.version
        state.badSequence = tx.sequence
    }

    private func verifyStagedTransactionLocked(_ tx: UpdateTransactionRecord) throws -> (StagedPackage, VerifiedUpdate) {
        let staged = try staging.loadStaged(digest: tx.packageSHA256, trust: policy.trust)
        try staging.verifyStaged(staged)
        guard staged.transactionId == tx.transactionId else {
            throw UpdateSecurityError.stagingFailure("transaction id mismatch")
        }
        let verified = staged.verified
        let m = verified.manifest
        guard verified.envelopeSHA256 == tx.envelopeSHA256,
              verified.manifestSHA256 == tx.manifestSHA256,
              m.appId == tx.appId, m.bundleId == tx.bundleId, m.platform == tx.platform,
              m.architecture == tx.architecture, m.channel.rawValue == tx.channelRaw,
              m.version.raw == tx.version, m.build == tx.build, m.sequence == tx.sequence,
              m.minimumOS.raw == tx.minimumOS, m.package.urlString == tx.packageURLString,
              m.package.size == tx.packageSize, m.package.sha256 == tx.packageSHA256,
              m.notesDigest == tx.notesDigest, m.dataSchema == tx.dataSchema else {
            throw UpdateSecurityError.stagingFailure("manifest/transaction mismatch")
        }
        guard m.appId == policy.expectedAppId, m.bundleId == policy.expectedBundleId,
              m.platform == "macOS", m.architecture == policy.architecture,
              m.channel == policy.channel, m.minimumOS <= policy.osVersion,
              m.dataSchema <= policy.maximumDataSchema else {
            throw UpdateSecurityError.stagingFailure("policy revalidation failed")
        }
        try UpdateManifestVerifier.validatePackageURL(m.package, policy: policy)
        return (staged, verified)
    }

    // MARK: Authorization and install

    @discardableResult
    func authorizeInstall(transactionId: String, userConfirmed: Bool, ttlSeconds: Double = 120) throws -> UpdateTransactionRecord {
        try store.withExclusiveLock {
            var (state, _) = try loadOrCreateStateLocked()
            guard var tx = state.transaction, tx.transactionId == transactionId else {
                throw UpdateSecurityError.invalidPhase("no matching transaction")
            }
            if UpdateBookkeeping.isCancelled(state: state, tx: tx) {
                try cancelPersistedLocked(state: &state, tx: &tx, reason: "already cancelled", source: "gate")
                throw UpdateSecurityError.cancelled
            }
            guard userConfirmed else { throw UpdateSecurityError.authorizationRequired }
            guard tx.phase == .awaitingAuthorization else {
                throw UpdateSecurityError.invalidPhase(tx.phase.rawValue)
            }
            _ = try verifyStagedTransactionLocked(tx)
            tx.installAuthorizationId = "auth-" + UpdateCrypto.randomHex(16)
            tx.installAuthorizedAt = now().timeIntervalSince1970
            tx.installAuthorizationExpiresAt = now().timeIntervalSince1970 + ttlSeconds
            tx.lastTransitionReason = "user authorized install"
            try saveLocked(&state, tx: &tx)
            return tx
        }
    }

    private func releaseOverlay(_ lease: UpdateInstallLease) {
        lease.release()
        if overlayLease === lease { overlayLease = nil }
    }

    @discardableResult
    func requestInstall(transactionId: String, userConfirmed: Bool, ttlSeconds: Double = 120,
                        leaseTimeoutSeconds: Double = 0) throws -> UpdateTransactionRecord {
        try store.withExclusiveLock {
            var (state, _) = try loadOrCreateStateLocked()
            guard var tx = state.transaction, tx.transactionId == transactionId else {
                throw UpdateSecurityError.invalidPhase("no matching transaction")
            }
            if UpdateBookkeeping.isCancelled(state: state, tx: tx) {
                try cancelPersistedLocked(state: &state, tx: &tx, reason: "already cancelled", source: "gate")
                throw UpdateSecurityError.cancelled
            }
            let timestamp = now().timeIntervalSince1970
            switch tx.phase {
            case .awaitingAuthorization:
                guard userConfirmed else { throw UpdateSecurityError.authorizationRequired }
                _ = try verifyStagedTransactionLocked(tx)
                tx.installAuthorizationId = "auth-" + UpdateCrypto.randomHex(16)
                tx.installAuthorizedAt = timestamp
                tx.installAuthorizationExpiresAt = timestamp + ttlSeconds
                try saveLocked(&state, tx: &tx)
            case .awaitingLease:
                guard let auth = tx.installAuthorizationId, !auth.isEmpty,
                      let expires = tx.installAuthorizationExpiresAt, expires > timestamp else {
                    tx.phase = .awaitingAuthorization
                    tx.installAuthorizationId = nil
                    tx.installAuthorizationExpiresAt = nil
                    tx.installAuthorizedAt = nil
                    tx.lastError = "install authorization expired"
                    try saveLocked(&state, tx: &tx)
                    throw UpdateSecurityError.authorizationInvalid
                }
                if userConfirmed, let elapsed = tx.installAuthorizedAt {
                    tx.installAuthorizationExpiresAt = timestamp + ttlSeconds
                    _ = elapsed
                }
                _ = try verifyStagedTransactionLocked(tx)
            default:
                throw UpdateSecurityError.invalidPhase(tx.phase.rawValue)
            }
            let stagedAndVerified = try verifyStagedTransactionLocked(tx)
            let lease: UpdateInstallLease
            if let held = overlayLease {
                lease = held
            } else {
                do {
                    lease = try leases.acquireInstallLease(timeoutSeconds: leaseTimeoutSeconds, note: tx.transactionId)
                } catch UpdateSecurityError.leaseBusy(let roles) {
                    tx.phase = .awaitingLease
                    tx.lastError = "busy: \(roles.joined(separator: ","))"
                    tx.lastTransitionReason = "install deferred until business leases are released"
                    try saveLocked(&state, tx: &tx)
                    throw UpdateSecurityError.leaseBusy(roles)
                }
                overlayLease = lease
            }
            // Re-check cancellation after acquiring the overlay (gate is now exclusive).
            guard !UpdateBookkeeping.isCancelled(state: state, tx: tx) else {
                try cancelPersistedLocked(state: &state, tx: &tx, reason: "cancelled before install", source: "gate")
                if overlayLease === lease { releaseOverlay(lease) }
                throw UpdateSecurityError.cancelled
            }
            try crashIf(.afterAuthorizationBeforeInstalling)
            tx.phase = .installing
            tx.installStarted = true
            tx.applyAttempts += 1
            tx.lastError = nil
            tx.lastTransitionReason = "installer overlay acquired; commit point"
            try saveLocked(&state, tx: &tx)
            try crashIf(.afterInstallingBeforeApply)

            do {
                try applier.applyUpdate(transaction: tx, verified: stagedAndVerified.1, packageURL: stagedAndVerified.0.packageURL)
            } catch let error as UpdateSecurityError where error == .simulatedCrash("") {
                throw error
            } catch {
                try recordInstallFailureLocked(&state, tx: &tx, reason: "apply failed: \(error)")
                try crashIf(.afterFailedBeforeRollbackPending)
                tx.phase = .rollbackPending
                tx.lastTransitionReason = "awaiting explicit rollback confirmation"
                try saveLocked(&state, tx: &tx)
                throw UpdateSecurityError.applyFailed("\(error)")
            }

            tx.phase = .awaitingHealth
            tx.lastTransitionReason = "applied; awaiting health confirmation"
            try saveLocked(&state, tx: &tx)
            try crashIf(.afterApplyBeforeAwaitingHealth)

            let healthResult = health.checkHealth(expected: tx)
            let actual = adapter.readInstalledIdentity()
            var healthy = false
            if case .healthy = healthResult, let actual, Self.matchesNew(actual, tx: tx) {
                healthy = true
            }
            if !healthy {
                let reason: String
                if case .unhealthy(let detail) = healthResult { reason = "health check failed: \(detail)" }
                else if actual == nil { reason = "installed identity unavailable after apply" }
                else { reason = "installed identity mismatch after apply" }
                try recordInstallFailureLocked(&state, tx: &tx, reason: reason)
                try crashIf(.afterFailedBeforeRollbackPending)
                tx.phase = .rollbackPending
                tx.lastTransitionReason = "awaiting explicit rollback confirmation"
                try saveLocked(&state, tx: &tx)
                throw UpdateSecurityError.healthFailed
            }
            try crashIf(.afterAwaitingHealthBeforeHealthy)
            tx.phase = .healthy
            tx.healthConfirmedAt = now().timeIntervalSince1970
            tx.lastError = nil
            tx.lastTransitionReason = "healthy and committed"
            state.installedVersion = tx.version
            state.installedBuild = tx.build
            state.installedDataSchema = tx.dataSchema
            state.lastAcceptedSequence = tx.sequence
            state.lastAcceptedVersion = tx.version
            state.lastAcceptedDigest = tx.packageSHA256
            state.supersededFailedTransaction = nil
            UpdateBookkeeping.markSeen(state: &state, version: tx.version, sequence: tx.sequence, digest: tx.packageSHA256)
            try saveLocked(&state, tx: &tx)
            try? staging.destroyStaging(digest: tx.packageSHA256)
            try crashIf(.afterHealthyBeforeLeaseRelease)
            releaseOverlay(lease)
            return tx
        }
    }

    private static func matchesNew(_ actual: UpdateInstalledIdentity, tx: UpdateTransactionRecord) -> Bool {
        actual.version == tx.version && actual.build == tx.build && actual.dataSchema == tx.dataSchema
    }

    private static func matchesOld(_ actual: UpdateInstalledIdentity, tx: UpdateTransactionRecord) -> Bool {
        actual.version == tx.oldVersion && actual.build == tx.oldBuild && actual.dataSchema == tx.oldDataSchema
    }

    private func recordInstallFailureLocked(_ state: inout PersistedUpdateState, tx: inout UpdateTransactionRecord, reason: String) throws {
        tx.phase = .failed
        tx.lastError = reason
        tx.rollbackIdentity = tx.rollbackIdentity ?? state.lastKnownGood
        Self.markBad(state: &state, tx: tx)
        // The staged version/sequence was provisionally consumed while awaiting authorization.
        // A failed install/health check is never healthy-accepted, so the accepted high-water mark
        // falls back to the verified known-good identity (the bad digest stays blacklisted in
        // seenVersions/seenSequences/badDigests).
        if let knownGood = state.lastKnownGood {
            state.lastAcceptedVersion = knownGood.version
            state.lastAcceptedSequence = knownGood.sequence
        }
        try saveLocked(&state, tx: &tx)
    }

    // MARK: Cancellation

    @discardableResult
    func cancel(transactionId: String? = nil, reason: String = "user cancelled") throws -> Int {
        try store.withExclusiveLock {
            var (state, _) = try loadOrCreateStateLocked()
            guard var tx = state.transaction else {
                if transactionId != nil { throw UpdateSecurityError.invalidPhase("no transaction") }
                state.cancelEpoch += 1
                state.cancels.append(CancelRecord(epoch: state.cancelEpoch, transactionId: "", timestamp: now().timeIntervalSince1970, reason: reason, source: "user"))
                try saveStateOnly(&state)
                return state.cancelEpoch
            }
            if let requested = transactionId, requested != tx.transactionId {
                throw UpdateSecurityError.invalidPhase("transaction id mismatch")
            }
            if tx.phase == .cancelled {
                if let record = state.cancels.last(where: { $0.transactionId == tx.transactionId }) {
                    return record.epoch
                }
                return state.cancelEpoch
            }
            if tx.phase.isPastCommitPoint {
                throw UpdateSecurityError.tooLateIrreversible(tx.phase.rawValue)
            }
            let newEpoch = state.cancelEpoch + 1
            state.cancelEpoch = newEpoch
            state.cancels.append(CancelRecord(epoch: newEpoch, transactionId: tx.transactionId,
                                              timestamp: now().timeIntervalSince1970, reason: reason, source: "user"))
            tx.cancelEpoch = newEpoch
            tx.cancelledAt = now().timeIntervalSince1970
            tx.phase = .cancelled
            tx.lastError = "cancelled: \(reason)"
            tx.lastTransitionReason = "cancelled before commit point; retries suppressed"
            tx.installAuthorizationId = nil
            tx.installAuthorizationExpiresAt = nil
            tx.installAuthorizedAt = nil
            UpdateBookkeeping.markSeen(state: &state, version: tx.version, sequence: tx.sequence, digest: tx.packageSHA256)
            state.badDigests.removeAll { $0 == tx.packageSHA256 }
            try saveLocked(&state, tx: &tx)
            try? staging.destroyStaging(digest: tx.packageSHA256)
            restoreSupersededAfterCancelLocked(state: &state)
            return newEpoch
        }
    }

    /// Called when persisted cancel state already covers the transaction (queued/background/retry path).
    private func cancelPersistedLocked(state: inout PersistedUpdateState, tx: inout UpdateTransactionRecord,
                                       reason: String, source: String) throws {
        guard tx.phase != .cancelled else { return }
        guard !tx.phase.isPastCommitPoint else {
            throw UpdateSecurityError.tooLateIrreversible(tx.phase.rawValue)
        }
        let existingEpoch = state.cancels.last(where: { $0.transactionId == tx.transactionId })?.epoch
        let epoch = existingEpoch ?? (state.cancelEpoch + 1)
        if existingEpoch == nil {
            state.cancelEpoch = epoch
            state.cancels.append(CancelRecord(epoch: epoch, transactionId: tx.transactionId,
                                              timestamp: now().timeIntervalSince1970, reason: reason, source: source))
        }
        tx.cancelEpoch = epoch
        tx.cancelledAt = tx.cancelledAt ?? now().timeIntervalSince1970
        tx.phase = .cancelled
        tx.lastError = tx.lastError ?? "cancelled: \(reason)"
        tx.lastTransitionReason = "cancelled before commit point; retries suppressed"
        tx.installAuthorizationId = nil
        tx.installAuthorizationExpiresAt = nil
        tx.installAuthorizedAt = nil
        UpdateBookkeeping.markSeen(state: &state, version: tx.version, sequence: tx.sequence, digest: tx.packageSHA256)
        try saveLocked(&state, tx: &tx)
        try? staging.destroyStaging(digest: tx.packageSHA256)
        restoreSupersededAfterCancelLocked(state: &state)
    }

    /// A cancelled/failed forward repair returns to the still-unresolved previous failed install
    /// so manual rollback remains available. The repair itself is covered by the cancel record.
    private func restoreSupersededAfterCancelLocked(state: inout PersistedUpdateState) {
        guard var fallback = state.supersededFailedTransaction else { return }
        if fallback.phase == .failed { fallback.phase = .rollbackPending }
        fallback.lastTransitionReason = "forward repair cancelled before commit; previous failed install still requires explicit rollback"
        fallback.lastError = "forward repair cancelled"
        state.supersededFailedTransaction = nil
        state.transaction = fallback
        try? saveStateOnly(&state)
    }

    /// Explicit retry/pending entry point. Retries are refused after cancellation or a bad-package verdict.
    @discardableResult
    func retryInstall(transactionId: String, userConfirmed: Bool = true) throws -> UpdateTransactionRecord {
        try store.withExclusiveLock {
            let (state, _) = try loadOrCreateStateLocked()
            guard let tx = state.transaction, tx.transactionId == transactionId else {
                throw UpdateSecurityError.invalidPhase("no matching transaction")
            }
            if UpdateBookkeeping.isCancelled(state: state, tx: tx) || tx.phase == .cancelled {
                throw UpdateSecurityError.cancelled
            }
            if state.badDigests.contains(tx.packageSHA256) || tx.phase == .failed || tx.phase == .rollbackPending {
                throw UpdateSecurityError.badPackageReplay
            }
            return try requestInstall(transactionId: transactionId, userConfirmed: userConfirmed)
        }
    }

    // MARK: Rollback

    @discardableResult
    func rollback(transactionId: String, userConfirmed: Bool) throws -> UpdateTransactionRecord {
        try store.withExclusiveLock {
            var (state, _) = try loadOrCreateStateLocked()
            guard var tx = state.transaction, tx.transactionId == transactionId else {
                throw UpdateSecurityError.invalidPhase("no matching transaction")
            }
            guard userConfirmed else { throw UpdateSecurityError.authorizationRequired }
            guard tx.installStarted else { throw UpdateSecurityError.invalidPhase("install never started") }
            guard tx.phase == .failed || tx.phase == .rollbackPending || tx.phase == .rollingBack else {
                throw UpdateSecurityError.invalidPhase(tx.phase.rawValue)
            }
            let lease: UpdateInstallLease
            if let held = overlayLease {
                lease = held
            } else {
                lease = try leases.acquireInstallLease(timeoutSeconds: 0, note: "rollback-\(tx.transactionId)")
                overlayLease = lease
            }
            if !tx.migrationCompatible {
                if tx.phase == .failed {
                    tx.phase = .rollbackPending
                    tx.lastError = "migration incompatible; manual handling required"
                    try saveLocked(&state, tx: &tx)
                }
                throw UpdateSecurityError.migrationIncompatible
            }
            guard let identity = tx.rollbackIdentity else {
                throw UpdateSecurityError.knownGoodUnavailable
            }
            let kg: KnownGoodPackage
            let kgVerified: VerifiedUpdate
            do {
                kg = try knownGood.load(identity: identity, policy: policy)
                kgVerified = try UpdateManifestVerifier.verifyRollback(envelopeData: kg.manifestEnvelope, policy: policy, expected: identity)
            } catch {
                tx.lastError = "known-good unavailable or tampered: \(error)"
                try saveLocked(&state, tx: &tx)
                throw UpdateSecurityError.knownGoodTampered
            }
            if tx.phase == .failed {
                tx.phase = .rollbackPending
                tx.lastTransitionReason = "awaiting explicit rollback confirmation"
                try saveLocked(&state, tx: &tx)
            }
            try crashIf(.afterRollbackPendingBeforeRollingBack)
            let previousPhase = tx.phase
            let timestamp = now().timeIntervalSince1970
            tx.phase = .rollingBack
            tx.rollbackAuthorizationId = "rollback-" + UpdateCrypto.randomHex(16)
            tx.rollbackConfirmedAt = timestamp
            tx.rolledBackFromPhase = previousPhase == .rollingBack ? tx.rolledBackFromPhase : previousPhase
            tx.lastTransitionReason = "explicit rollback confirmed to verified known-good"
            try saveLocked(&state, tx: &tx)
            try crashIf(.beforeRollbackApply)
            do {
                try applier.rollbackUpdate(transaction: tx, verified: kgVerified, packageURL: kg.packageURL, knownGood: identity)
            } catch {
                tx.lastError = "rollback apply failed: \(error)"
                try saveLocked(&state, tx: &tx)
                throw UpdateSecurityError.rollbackFailed("\(error)")
            }
            guard let actual = adapter.readInstalledIdentity(), Self.matchesOld(actual, tx: tx) else {
                tx.lastError = "rollback identity mismatch after apply"
                try saveLocked(&state, tx: &tx)
                throw UpdateSecurityError.rollbackFailed("installed identity mismatch after rollback")
            }
            try crashIf(.afterRollbackApplyBeforeRolledBack)
            tx.phase = .rolledBack
            tx.lastError = nil
            tx.lastTransitionReason = "rolled back to verified known-good"
            state.installedVersion = tx.oldVersion
            state.installedBuild = tx.oldBuild
            state.installedDataSchema = tx.oldDataSchema
            state.supersededFailedTransaction = nil
            try saveLocked(&state, tx: &tx)
            try crashIf(.afterRolledBackBeforeLeaseRelease)
            releaseOverlay(lease)
            return tx
        }
    }

    // MARK: Crash recovery

    func recover() throws -> UpdateRecoveryReport {
        try store.withExclusiveLock {
            let loaded = try store.loadIfExists()
            guard var state = loaded.state else {
                return UpdateRecoveryReport(recoveredFromCorruption: false, previousPhase: nil, finalPhase: nil,
                                            actions: ["no-persisted-state"], deferredReason: nil)
            }
            if loaded.recoveredFromCorruption {
                try store.save(state)
            }
            leases.cleanupStaleLeases()
            guard var tx = state.transaction else {
                return UpdateRecoveryReport(recoveredFromCorruption: loaded.recoveredFromCorruption, previousPhase: nil,
                                            finalPhase: nil, actions: ["no-transaction"], deferredReason: nil)
            }
            let previousPhase = tx.phase
            var actions = [String]()

            // Abort pre-commit transactions covered by a persisted cancellation epoch.
            if !tx.phase.isPastCommitPoint && UpdateBookkeeping.isCancelled(state: state, tx: tx) {
                if tx.phase != .cancelled {
                    tx.phase = .cancelled
                    tx.cancelledAt = tx.cancelledAt ?? now().timeIntervalSince1970
                    tx.installAuthorizationId = nil
                    tx.installAuthorizationExpiresAt = nil
                    tx.installAuthorizedAt = nil
                    tx.lastTransitionReason = "recovered cancelled transaction; retries suppressed"
                    UpdateBookkeeping.markSeen(state: &state, version: tx.version, sequence: tx.sequence, digest: tx.packageSHA256)
                    try saveLocked(&state, tx: &tx)
                    actions.append("marked-cancelled")
                }
                try? staging.destroyStaging(digest: tx.packageSHA256)
                var finalPhase: UpdatePhase = tx.phase
                if var fallback = state.supersededFailedTransaction {
                    if fallback.phase == .failed { fallback.phase = .rollbackPending }
                    fallback.lastTransitionReason = "forward repair cancelled; awaiting explicit rollback"
                    state.supersededFailedTransaction = nil
                    state.transaction = fallback
                    try? saveStateOnly(&state)
                    finalPhase = fallback.phase
                    actions.append("restored-previous-failed-install")
                }
                return UpdateRecoveryReport(recoveredFromCorruption: loaded.recoveredFromCorruption,
                                            previousPhase: previousPhase, finalPhase: finalPhase,
                                            actions: actions + ["cancelled-no-autoapply"], deferredReason: nil)
            }

            switch tx.phase {
            case .cancelled:
                try? staging.destroyStaging(digest: tx.packageSHA256)
                var finalPhase: UpdatePhase = .cancelled
                if var fallback = state.supersededFailedTransaction {
                    if fallback.phase == .failed { fallback.phase = .rollbackPending }
                    fallback.lastTransitionReason = "forward repair cancelled; awaiting explicit rollback"
                    state.supersededFailedTransaction = nil
                    state.transaction = fallback
                    try? saveStateOnly(&state)
                    finalPhase = fallback.phase
                }
                return UpdateRecoveryReport(recoveredFromCorruption: loaded.recoveredFromCorruption,
                                            previousPhase: previousPhase, finalPhase: finalPhase,
                                            actions: ["cancelled-no-autoapply"], deferredReason: nil)

            case .staged, .verified:
                // Only a fully verified quarantine package may be presented for authorization again;
                // recovery never starts installation.
                do {
                    _ = try verifyStagedTransactionLocked(tx)
                    tx.phase = .awaitingAuthorization
                    tx.installAuthorizationId = nil
                    tx.installAuthorizationExpiresAt = nil
                    tx.installAuthorizedAt = nil
                    tx.lastTransitionReason = "recovered pre-install package; awaiting explicit authorization"
                    UpdateBookkeeping.markSeen(state: &state, version: tx.version, sequence: tx.sequence, digest: tx.packageSHA256)
                    try saveLocked(&state, tx: &tx)
                    actions.append("recovered-verified-staging")
                    return UpdateRecoveryReport(recoveredFromCorruption: loaded.recoveredFromCorruption,
                                                previousPhase: previousPhase, finalPhase: tx.phase,
                                                actions: actions + ["no-autoapply"], deferredReason: nil)
                } catch {
                    try? staging.destroyStaging(digest: tx.packageSHA256)
                    tx.phase = .failed
                    tx.installStarted = false
                    tx.lastError = "incomplete or invalid staging recovered: \(error)"
                    tx.lastTransitionReason = "pre-install failure; no auto-apply"
                    try saveLocked(&state, tx: &tx)
                    return UpdateRecoveryReport(recoveredFromCorruption: loaded.recoveredFromCorruption,
                                                previousPhase: previousPhase, finalPhase: .failed,
                                                actions: ["discarded-incomplete-staging", "no-autoapply"], deferredReason: nil)
                }

            case .awaitingAuthorization, .awaitingLease:
                do {
                    _ = try verifyStagedTransactionLocked(tx)
                    tx.phase = .awaitingAuthorization
                    tx.installAuthorizationId = nil
                    tx.installAuthorizationExpiresAt = nil
                    tx.installAuthorizedAt = nil
                    tx.lastTransitionReason = "restarted before install; authorization cleared; no auto-apply"
                    UpdateBookkeeping.markSeen(state: &state, version: tx.version, sequence: tx.sequence, digest: tx.packageSHA256)
                    try saveLocked(&state, tx: &tx)
                    return UpdateRecoveryReport(recoveredFromCorruption: loaded.recoveredFromCorruption,
                                                previousPhase: previousPhase, finalPhase: tx.phase,
                                                actions: ["cleared-install-authorization", "no-autoapply"], deferredReason: nil)
                } catch {
                    try? staging.destroyStaging(digest: tx.packageSHA256)
                    tx.phase = .failed
                    tx.installStarted = false
                    tx.lastError = "staged package failed revalidation at startup: \(error)"
                    if let sec = error as? UpdateSecurityError, Self.isIntegrityFailure(sec) {
                        Self.markBad(state: &state, tx: tx)
                    }
                    try saveLocked(&state, tx: &tx)
                    return UpdateRecoveryReport(recoveredFromCorruption: loaded.recoveredFromCorruption,
                                                previousPhase: previousPhase, finalPhase: .failed,
                                                actions: ["discarded-invalid-staging", "no-autoapply"], deferredReason: nil)
                }

            case .healthy, .rolledBack:
                if let held = overlayLease {
                    actions.append("released-stale-overlay-lease")
                    releaseOverlay(held)
                }
                if state.supersededFailedTransaction != nil {
                    state.supersededFailedTransaction = nil
                    try? saveStateOnly(&state)
                }
                try? staging.destroyStaging(digest: tx.packageSHA256)
                return UpdateRecoveryReport(recoveredFromCorruption: loaded.recoveredFromCorruption,
                                            previousPhase: previousPhase, finalPhase: tx.phase,
                                            actions: actions + ["terminal-phase"], deferredReason: nil)

            case .installing, .awaitingHealth, .failed, .rollbackPending, .rollingBack:
                let lease: UpdateInstallLease
                if let held = overlayLease {
                    lease = held
                } else {
                    do {
                        lease = try leases.acquireInstallLease(timeoutSeconds: 0, note: "recovery-\(tx.transactionId)")
                    } catch UpdateSecurityError.leaseBusy(let roles) {
                        return UpdateRecoveryReport(recoveredFromCorruption: loaded.recoveredFromCorruption,
                                                    previousPhase: previousPhase, finalPhase: tx.phase,
                                                    actions: ["recovery-deferred"], deferredReason: "busy: \(roles.joined(separator: ","))")
                    }
                    overlayLease = lease
                }
                if tx.phase == .failed && !tx.installStarted {
                    if var fallback = state.supersededFailedTransaction {
                        if fallback.phase == .failed { fallback.phase = .rollbackPending }
                        fallback.lastTransitionReason = "forward repair failed before commit; awaiting explicit rollback"
                        state.supersededFailedTransaction = nil
                        state.transaction = fallback
                        try? saveStateOnly(&state)
                        return UpdateRecoveryReport(recoveredFromCorruption: loaded.recoveredFromCorruption,
                                                    previousPhase: previousPhase, finalPhase: fallback.phase,
                                                    actions: actions + ["restored-previous-failed-install", "awaiting-explicit-rollback-confirmation"],
                                                    deferredReason: nil)
                    }
                    if overlayLease === lease { releaseOverlay(lease) }
                    return UpdateRecoveryReport(recoveredFromCorruption: loaded.recoveredFromCorruption,
                                                previousPhase: previousPhase, finalPhase: .failed,
                                                actions: ["pre-install-failure-no-rollback"], deferredReason: nil)
                }
                let actual = adapter.readInstalledIdentity()
                switch tx.phase {
                case .installing, .awaitingHealth:
                    let healthResult = health.checkHealth(expected: tx)
                    if case .healthy = healthResult, let actual, Self.matchesNew(actual, tx: tx) {
                        tx.phase = .healthy
                        tx.healthConfirmedAt = now().timeIntervalSince1970
                        tx.lastError = nil
                        tx.lastTransitionReason = "recovered healthy install"
                        state.installedVersion = tx.version
                        state.installedBuild = tx.build
                        state.installedDataSchema = tx.dataSchema
                        state.lastAcceptedSequence = tx.sequence
                        state.lastAcceptedVersion = tx.version
                        state.lastAcceptedDigest = tx.packageSHA256
                        state.supersededFailedTransaction = nil
                        UpdateBookkeeping.markSeen(state: &state, version: tx.version, sequence: tx.sequence, digest: tx.packageSHA256)
                        try saveLocked(&state, tx: &tx)
                        try? staging.destroyStaging(digest: tx.packageSHA256)
                        releaseOverlay(lease)
                        return UpdateRecoveryReport(recoveredFromCorruption: loaded.recoveredFromCorruption,
                                                    previousPhase: previousPhase, finalPhase: .healthy,
                                                    actions: actions + ["verified-version-health", "healthy"], deferredReason: nil)
                    }
                    let reason: String
                    if case .unhealthy(let detail) = healthResult { reason = "recovered health check failed: \(detail)" }
                    else if actual == nil { reason = "recovered installed identity unavailable" }
                    else if let actual, Self.matchesOld(actual, tx: tx) { reason = "install did not complete; previous version still present" }
                    else { reason = "recovered installed identity mismatch" }
                    try recordInstallFailureLocked(&state, tx: &tx, reason: reason)
                    tx.phase = .rollbackPending
                    tx.lastTransitionReason = "recovery found failed install; explicit rollback required"
                    try saveLocked(&state, tx: &tx)
                    return UpdateRecoveryReport(recoveredFromCorruption: loaded.recoveredFromCorruption,
                                                previousPhase: previousPhase, finalPhase: .rollbackPending,
                                                actions: actions + ["verified-install-failed", "rollback-pending"], deferredReason: nil)

                case .failed:
                    tx.phase = .rollbackPending
                    tx.lastTransitionReason = "recovery moved failed install to rollbackPending"
                    try saveLocked(&state, tx: &tx)
                    return UpdateRecoveryReport(recoveredFromCorruption: loaded.recoveredFromCorruption,
                                                previousPhase: previousPhase, finalPhase: .rollbackPending,
                                                actions: actions + ["rollback-pending-awaiting-confirmation"], deferredReason: nil)

                case .rollbackPending:
                    let deferred: String? = tx.migrationCompatible ? nil : "migration-incompatible"
                    return UpdateRecoveryReport(recoveredFromCorruption: loaded.recoveredFromCorruption,
                                                previousPhase: previousPhase, finalPhase: .rollbackPending,
                                                actions: actions + ["awaiting-explicit-rollback-confirmation"], deferredReason: deferred)

                case .rollingBack:
                    guard let identity = tx.rollbackIdentity else {
                        tx.phase = .rollbackPending
                        tx.lastError = "rollback identity missing"
                        try saveLocked(&state, tx: &tx)
                        return UpdateRecoveryReport(recoveredFromCorruption: loaded.recoveredFromCorruption,
                                                    previousPhase: previousPhase, finalPhase: .rollbackPending,
                                                    actions: actions + ["rollback-identity-missing"], deferredReason: "known-good-unavailable")
                    }
                    guard tx.migrationCompatible else {
                        tx.phase = .rollbackPending
                        tx.lastError = "migration incompatible; manual handling required"
                        try saveLocked(&state, tx: &tx)
                        return UpdateRecoveryReport(recoveredFromCorruption: loaded.recoveredFromCorruption,
                                                    previousPhase: previousPhase, finalPhase: .rollbackPending,
                                                    actions: actions + ["rollback-blocked-migration"], deferredReason: "migration-incompatible")
                    }
                    if let actual, Self.matchesOld(actual, tx: tx) {
                        tx.phase = .rolledBack
                        tx.lastError = nil
                    tx.lastTransitionReason = "recovered rollback completion"
                    state.installedVersion = tx.oldVersion
                    state.installedBuild = tx.oldBuild
                    state.installedDataSchema = tx.oldDataSchema
                    state.supersededFailedTransaction = nil
                    try saveLocked(&state, tx: &tx)
                        releaseOverlay(lease)
                        return UpdateRecoveryReport(recoveredFromCorruption: loaded.recoveredFromCorruption,
                                                    previousPhase: previousPhase, finalPhase: .rolledBack,
                                                    actions: actions + ["verified-known-good-identity", "rolled-back"], deferredReason: nil)
                    }
                    guard tx.rollbackConfirmedAt != nil else {
                        tx.phase = .rollbackPending
                        tx.lastTransitionReason = "rollback was not confirmed; awaiting confirmation"
                        try saveLocked(&state, tx: &tx)
                        return UpdateRecoveryReport(recoveredFromCorruption: loaded.recoveredFromCorruption,
                                                    previousPhase: previousPhase, finalPhase: .rollbackPending,
                                                    actions: actions + ["rollback-confirmation-missing"], deferredReason: nil)
                    }
                    let kg: KnownGoodPackage
                    let kgVerified: VerifiedUpdate
                    do {
                        kg = try knownGood.load(identity: identity, policy: policy)
                        kgVerified = try UpdateManifestVerifier.verifyRollback(envelopeData: kg.manifestEnvelope, policy: policy, expected: identity)
                    } catch {
                        tx.phase = .rollbackPending
                        tx.lastError = "known-good unavailable or tampered at recovery: \(error)"
                        try saveLocked(&state, tx: &tx)
                        return UpdateRecoveryReport(recoveredFromCorruption: loaded.recoveredFromCorruption,
                                                    previousPhase: previousPhase, finalPhase: .rollbackPending,
                                                    actions: actions + ["known-good-rejected"], deferredReason: "known-good-unavailable")
                    }
                    do {
                        try applier.rollbackUpdate(transaction: tx, verified: kgVerified, packageURL: kg.packageURL, knownGood: identity)
                    } catch {
                        tx.lastError = "recovery rollback failed: \(error)"
                        try saveLocked(&state, tx: &tx)
                        return UpdateRecoveryReport(recoveredFromCorruption: loaded.recoveredFromCorruption,
                                                    previousPhase: previousPhase, finalPhase: tx.phase,
                                                    actions: actions + ["rollback-apply-failed"], deferredReason: "rollback-apply-failed")
                    }
                    guard let after = adapter.readInstalledIdentity(), Self.matchesOld(after, tx: tx) else {
                        tx.lastError = "recovery rollback identity mismatch"
                        try saveLocked(&state, tx: &tx)
                        return UpdateRecoveryReport(recoveredFromCorruption: loaded.recoveredFromCorruption,
                                                    previousPhase: previousPhase, finalPhase: tx.phase,
                                                    actions: actions + ["rollback-identity-mismatch"], deferredReason: "rollback-identity-mismatch")
                    }
                    tx.phase = .rolledBack
                    tx.lastError = nil
                    tx.lastTransitionReason = "recovered rollback completion"
                    state.installedVersion = tx.oldVersion
                    state.installedBuild = tx.oldBuild
                    state.installedDataSchema = tx.oldDataSchema
                    state.supersededFailedTransaction = nil
                    try saveLocked(&state, tx: &tx)
                    releaseOverlay(lease)
                    return UpdateRecoveryReport(recoveredFromCorruption: loaded.recoveredFromCorruption,
                                                previousPhase: previousPhase, finalPhase: .rolledBack,
                                                actions: actions + ["completed-confirmed-rollback"], deferredReason: nil)

                default:
                    break
                }
                return UpdateRecoveryReport(recoveredFromCorruption: loaded.recoveredFromCorruption,
                                            previousPhase: previousPhase, finalPhase: tx.phase,
                                            actions: actions, deferredReason: nil)
            }
        }
    }
}

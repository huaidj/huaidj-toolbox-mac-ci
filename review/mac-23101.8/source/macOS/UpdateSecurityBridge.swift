import Foundation

// Manual-only update gate wiring for the app host.
//
// Security boundary:
// - Trust is pinned in the app's Info.plist: SUPublicEDKey (base64 Ed25519, 32 bytes),
//   SUFeedURL (https://.../<channel>/<arch>/...xml), HuaiDJUpdateChannel (stable|preview) and
//   optional HuaiDJUpdateRevokedPublicKeys. The signed feed/package can never supply or alter them.
// - Sparkle automatic install/check flags must be explicitly disabled in Info.plist
//   (SUAllowsAutomaticUpdates=NO, SUAutomaticallyUpdate=NO, SUEnableAutomaticChecks=NO,
//   SUVerifyUpdateBeforeExtraction=YES, SUAllowsInsecureUpdates=NO). Automatic application is
//   always disabled in this bridge.
// - Verification/staging and installation are separate explicit manual steps. Staging never
//   applies. authorizeInstall/requestInstall/retryInstall/rollback all require userConfirmed=true.
// - The gate shares UpdateGatePaths.root (and therefore the cross-process lease directory) with
//   conversion, quality check, cancel cleanup, USB format/eject and other app instances.
// - With the shipped production Info.plist no production trusted key or installation root is
//   configured, so the gate fails closed until a signed release injects those values. When a host
//   supplies a valid trust + install configuration, `live` constructs the real bundle installer,
//   health checker and platform adapter below; tests do this only with temporary keys and app
//   bundles under /private/tmp.

struct UpdateGateConfiguration {
    let channel: UpdateChannel
    let keyId: String
    let feed: SparkleFeedConfiguration
    let policy: UpdatePolicy

    private static func boolValue(_ raw: Any?) -> Bool? {
        if let value = raw as? Bool { return value }
        if let value = raw as? String {
            switch value.uppercased() {
            case "YES", "TRUE", "1": return true
            case "NO", "FALSE", "0": return false
            default: return nil
            }
        }
        if let value = raw as? NSNumber { return value.boolValue }
        return nil
    }

    static func load(infoDictionary: [String: Any]?) throws -> UpdateGateConfiguration {
        guard let info = infoDictionary else {
            throw UpdateSecurityError.untrustedKey("SUPublicEDKey")
        }
        // Refuse any configuration that could let Sparkle check/download/install on its own.
        guard boolValue(info["SUAllowsAutomaticUpdates"]) == false,
              boolValue(info["SUAutomaticallyUpdate"]) == false,
              boolValue(info["SUEnableAutomaticChecks"]) == false,
              boolValue(info["SUVerifyUpdateBeforeExtraction"]) == true,
              boolValue(info["SURequireFeedBundleIdentifier"]) == true,
              boolValue(info["SURequireSignedFeed"]) == true,
              boolValue(info["SUAllowsInsecureUpdates"]) == false else {
            throw UpdateSecurityError.invalidField("Sparkle automatic update policy")
        }
        guard let feedURL = info["SUFeedURL"] as? String,
              let publicKey = info["SUPublicEDKey"] as? String,
              let channelRaw = info["HuaiDJUpdateChannel"] as? String,
              let channel = UpdateChannel(rawValue: channelRaw) else {
            throw UpdateSecurityError.invalidField("SUFeedURL/SUPublicEDKey/HuaiDJUpdateChannel")
        }
        let keyId = (info["HuaiDJUpdateKeyID"] as? String) ?? "primary"
        guard !keyId.isEmpty, keyId.utf8.count <= 64,
              keyId.unicodeScalars.allSatisfy({ s in
                  (s.value >= 0x30 && s.value <= 0x39) || (s.value >= 0x41 && s.value <= 0x5A) ||
                  (s.value >= 0x61 && s.value <= 0x7A) || s == "." || s == "_" || s == "-"
              }) else {
            throw UpdateSecurityError.invalidField("HuaiDJUpdateKeyID")
        }
        guard let keyData = Data(base64Encoded: publicKey), keyData.count == 32,
              keyData.base64EncodedString() == publicKey else {
            throw UpdateSecurityError.untrustedKey("SUPublicEDKey")
        }
        let revokedRaw = (info["HuaiDJUpdateRevokedPublicKeys"] as? [String]) ?? []
        let architecture = UpdatePolicy.hostArchitecture()
        let feed = SparkleFeedConfiguration(feedURLString: feedURL,
                                            publicEDKeyBase64: publicKey,
                                            channel: channel,
                                            architecture: architecture)
        _ = try feed.infoPlistValues()
        let trust = UpdateTrustedKeys(keys: [keyId: keyData], revoked: Set(revokedRaw))
        let policy = SparkleFeedConfiguration.productionPolicyDefaults(channel: channel, trust: trust)
        guard policy.architecture == architecture else {
            throw UpdateSecurityError.architectureMismatch
        }
        return UpdateGateConfiguration(channel: channel, keyId: keyId, feed: feed, policy: policy)
    }
}

/// Copies an explicitly user-selected package into the engine's quarantine staging directory.
/// The package still has to match the signed manifest's exact length and SHA-256 (checked by the
/// engine); this type only prevents symlinks, oversized copies and non-regular files.
struct LocalFileUpdateDownloader: UpdateDownloading {
    let packageFileURL: URL

    func download(_ request: UpdateDownloadRequest, to destination: URL) throws {
        let source = packageFileURL.standardizedFileURL
        guard source.path.hasPrefix("/"), !source.path.contains("/../"),
              !FileManager.default.fileExists(atPath: destination.path) else {
            throw UpdateSecurityError.downloadFailed("invalid local package destination")
        }
        let attrs: [FileAttributeKey: Any]
        do { attrs = try FileManager.default.attributesOfItem(atPath: source.path) }
        catch { throw UpdateSecurityError.downloadFailed("local package unavailable") }
        guard (attrs[.type] as? FileAttributeType) == .typeRegular,
              let size = (attrs[.size] as? NSNumber)?.int64Value,
              size >= 0, size == request.expectedSize, size <= request.maxBytes else {
            throw UpdateSecurityError.downloadFailed("local package size invalid")
        }
        try FileManager.default.copyItem(at: source, to: destination)
        let copied = try FileManager.default.attributesOfItem(atPath: destination.path)
        guard (copied[.type] as? FileAttributeType) == .typeRegular,
              (copied[.size] as? NSNumber)?.int64Value == request.expectedSize else {
            try? FileManager.default.removeItem(at: destination)
            throw UpdateSecurityError.packageSizeMismatch
        }
    }
}

final class ManualUpdateSecurityGate {
    /// Constant by design: this host never downloads or applies an update automatically.
    static let automaticApplicationEnabled = false

    let root: URL
    let configuration: UpdateGateConfiguration?
    private let engine: SecureUpdateEngine?
    let unavailableReason: String?

    init(root: URL = UpdateGatePaths.root,
         configuration: UpdateGateConfiguration?,
         applier: UpdateApplying? = nil,
         health: UpdateHealthChecking? = nil,
         adapter: UpdatePlatformAdapter? = nil) {
        self.root = root.standardizedFileURL
        self.configuration = configuration
        guard let configuration else {
            self.engine = nil
            self.unavailableReason = "安全更新未配置：Info.plist 缺少固定公钥、签名 feed 或安全 Sparkle 开关。"
            return
        }
        guard let applier, let health, let adapter else {
            self.engine = nil
            self.unavailableReason = "安全更新已配置签名信任，但真实 Sparkle 安装/健康适配器未接入（NOT_RUN）；安装与回滚保持禁用。"
            return
        }
        self.engine = SecureUpdateEngine(root: self.root, policy: configuration.policy,
                                         applier: applier, health: health, adapter: adapter)
        self.unavailableReason = nil
    }

    convenience init(root: URL = UpdateGatePaths.root,
                     infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
                     applier: UpdateApplying? = nil,
                     health: UpdateHealthChecking? = nil,
                     adapter: UpdatePlatformAdapter? = nil) {
        let configuration = try? UpdateGateConfiguration.load(infoDictionary: infoDictionary)
        self.init(root: root, configuration: configuration, applier: applier, health: health, adapter: adapter)
    }

    /// Production/test wiring selected by Info.plist. Missing trust, missing/invalid install
    /// configuration, or an unsafe install root always leaves the gate disabled (fail closed);
    /// it never falls back to a fake installer.
    static func live(root: URL = UpdateGatePaths.root,
                     infoDictionary: [String: Any]? = Bundle.main.infoDictionary) -> ManualUpdateSecurityGate {
        guard let configuration = try? UpdateGateConfiguration.load(infoDictionary: infoDictionary) else {
            return ManualUpdateSecurityGate(root: root, configuration: nil)
        }
        guard let installConfiguration = try? BundleInstallationConfiguration.load(infoDictionary: infoDictionary) else {
            return ManualUpdateSecurityGate(root: root, configuration: configuration)
        }
        do {
            let installer = try BundleUpdateInstaller(gateRoot: root,
                                                      configuration: installConfiguration,
                                                      expectedAppId: configuration.policy.expectedAppId,
                                                      expectedBundleId: configuration.policy.expectedBundleId)
            return ManualUpdateSecurityGate(root: root, configuration: configuration,
                                            applier: installer, health: installer, adapter: installer)
        } catch {
            return ManualUpdateSecurityGate(root: root, configuration: configuration)
        }
    }

    var isInstallCapable: Bool { engine != nil && configuration != nil }

    var statusText: String {
        if engine != nil {
            return "安全更新：仅手动检查与逐次确认安装，自动应用已禁用。"
        }
        return (unavailableReason ?? "安全更新不可用") + " 自动应用已禁用，仅可手动查看版本说明。"
    }

    private func requireEngine() throws -> SecureUpdateEngine {
        guard let engine else {
            throw UpdateSecurityError.leaseFailed(unavailableReason ?? "secure update gate unavailable")
        }
        return engine
    }

    /// Explicit recovery request (no automatic apply). Returns nil when the gate is not configured.
    func recoverOnLaunch() throws -> UpdateRecoveryReport? {
        guard let engine else { return nil }
        return try engine.recover()
    }

    /// Called once when the app UI starts. Initializes persistent state from the installed bundle
    /// when absent, then runs the engine's explicit recovery pass (which never auto-applies).
    func prepareOnLaunch() throws -> (report: UpdateRecoveryReport?, state: PersistedUpdateState?) {
        let engine = try requireEngine()
        if (try engine.snapshotStrict()) == nil {
            guard let installed = engine.adapter.readInstalledIdentity() else {
                throw UpdateSecurityError.invalidField("installed bundle identity unavailable")
            }
            _ = try engine.bootstrap(installed: installed)
        }
        let report = try engine.recover()
        let state = try engine.snapshot()
        return (report, state)
    }

    func currentSnapshot() throws -> PersistedUpdateState? {
        guard let engine else { return nil }
        return try engine.snapshotStrict()
    }

    func installedIdentity() -> UpdateInstalledIdentity? {
        engine?.adapter.readInstalledIdentity()
    }

    /// QA-only: drops in-process flock leases exactly like kernel process death while keeping all
    /// persisted transaction state, so integration tests can rebuild a fresh gate for a restart.
    func simulateProcessCrashForQA() {
        engine?.simulateProcessCrash()
    }

    /// True while any business operation, queued/pending install lease or another process holds
    /// the shared gate. Manual Sparkle information checks are refused in that state.
    func hasActiveGateLeases() -> Bool {
        let coordinator = UpdateLeaseCoordinator(root: root)
        coordinator.cleanupStaleLeases()
        return !coordinator.activeLeases().isEmpty
    }

    /// File-based staging for a manually supplied package (for example an offline signed update
    /// bundle or a package saved by the user). The same signature, length and SHA-256 checks are
    /// enforced by the engine; only a regular non-symlink file is copied. It never applies.
    @discardableResult
    func stageLocalUpdate(envelopeData: Data, packageFileURL: URL,
                          transactionId: String? = nil,
                          stagingFault: StagingFault = .none) throws -> UpdateTransactionRecord {
        try requireEngine().stageUpdate(envelopeData: envelopeData, transactionId: transactionId,
                                        downloader: LocalFileUpdateDownloader(packageFileURL: packageFileURL),
                                        stagingFault: stagingFault)
    }

    @discardableResult
    func bootstrapInstalledRelease(installed: UpdateInstalledIdentity,
                                   knownGoodEnvelope: Data? = nil,
                                   knownGoodPackageSource: URL? = nil) throws -> PersistedUpdateState {
        try requireEngine().bootstrap(installed: installed, knownGoodEnvelope: knownGoodEnvelope,
                                      knownGoodPackageSource: knownGoodPackageSource)
    }

    /// Manual download/stage only. Verifies the signed envelope and stages into the non-apply
    /// staging directory; never changes the installed app and never requests an install.
    @discardableResult
    func stageDownloadedUpdate(envelopeData: Data,
                               transactionId: String? = nil,
                               downloader: UpdateDownloading = URLSessionUpdateDownloader(),
                               stagingFault: StagingFault = .none) throws -> UpdateTransactionRecord {
        try requireEngine().stageUpdate(envelopeData: envelopeData, transactionId: transactionId,
                                        downloader: downloader, stagingFault: stagingFault)
    }

    @discardableResult
    func authorizeInstall(transactionId: String, userConfirmed: Bool,
                          ttlSeconds: Double = 120) throws -> UpdateTransactionRecord {
        guard userConfirmed else { throw UpdateSecurityError.authorizationRequired }
        return try requireEngine().authorizeInstall(transactionId: transactionId, userConfirmed: true,
                                                    ttlSeconds: ttlSeconds)
    }

    @discardableResult
    func requestInstall(transactionId: String, userConfirmed: Bool, ttlSeconds: Double = 120,
                        leaseTimeoutSeconds: Double = 0) throws -> UpdateTransactionRecord {
        guard userConfirmed else { throw UpdateSecurityError.authorizationRequired }
        return try requireEngine().requestInstall(transactionId: transactionId, userConfirmed: true,
                                                  ttlSeconds: ttlSeconds,
                                                  leaseTimeoutSeconds: leaseTimeoutSeconds)
    }

    @discardableResult
    func cancel(transactionId: String? = nil, reason: String = "user cancelled") throws -> Int {
        try requireEngine().cancel(transactionId: transactionId, reason: reason)
    }

    @discardableResult
    func retryInstall(transactionId: String, userConfirmed: Bool) throws -> UpdateTransactionRecord {
        guard userConfirmed else { throw UpdateSecurityError.authorizationRequired }
        return try requireEngine().retryInstall(transactionId: transactionId, userConfirmed: true)
    }

    @discardableResult
    func rollback(transactionId: String, userConfirmed: Bool) throws -> UpdateTransactionRecord {
        guard userConfirmed else { throw UpdateSecurityError.authorizationRequired }
        return try requireEngine().rollback(transactionId: transactionId, userConfirmed: true)
    }
}

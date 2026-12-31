import Foundation

// Sparkle 2.9+ integration boundary for the macOS app.
//
// STATUS: linked/embedded against official Sparkle 2.11.2 when built by
// tests/build_host_app.sh (vendor/sparkle/2.11.2 is untracked local dependency input).
// The app links @rpath/Sparkle.framework/Versions/B/Sparkle; Info.plist pins the HTTPS signed
// appcast, Ed25519 public key, channel/architecture and disables Sparkle auto-check/download/install.

struct SparkleFeedConfiguration: Equatable {
    let feedURLString: String
    let publicEDKeyBase64: String
    let channel: UpdateChannel
    let architecture: String

    static let keyRotationPolicy = "Pinned public key(s) only; a rotation must ship a new app or a separately authenticated key-rotation record. SUSignedFeedFailureExpirationInterval=0 disables stale-feed grace; do not treat feed-supplied keys as trusted."

    func infoPlistValues() throws -> [String: Any] {
        guard let keyData = Data(base64Encoded: publicEDKeyBase64), keyData.count == 32,
              keyData.base64EncodedString() == publicEDKeyBase64 else {
            throw UpdateSecurityError.invalidField("SUPublicEDKey")
        }
        guard let components = URLComponents(string: feedURLString),
              components.scheme == "https", let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.path.hasSuffix(".xml"),
              components.path.contains("/\(channel.rawValue)/"),
              components.path.contains("/\(architecture)/"),
              ["arm64", "x86_64"].contains(architecture),
              let url = URL(string: feedURLString), url.absoluteString == feedURLString else {
            throw UpdateSecurityError.packageURLRejected
        }
        // Build one feed identity per local channel + architecture. A manifest that claims a
        // different channel/architecture is rejected by UpdateManifestVerifier even if present in
        // the appcast. Never infer the local channel from feed metadata.
        return [
            "SUFeedURL": feedURLString,
            "SUPublicEDKey": publicEDKeyBase64,
            "SUAllowsAutomaticUpdates": "NO",
            "SUAutomaticallyUpdate": "NO",
            "SUEnableAutomaticChecks": "NO",
            "SUVerifyUpdateBeforeExtraction": "YES",
            "SURequireFeedBundleIdentifier": "YES",
            "SURequireSignedFeed": "YES",
            "SUSignedFeedFailureExpirationInterval": 0,
            "SUAllowsInsecureUpdates": "NO",
        ]
    }

    /// The app's local trusted configuration is the only source of channel and architecture.
    static func productionPolicyDefaults(channel: UpdateChannel, trust: UpdateTrustedKeys) -> UpdatePolicy {
        UpdatePolicy(
            architecture: UpdatePolicy.hostArchitecture(),
            channel: channel,
            osVersion: UpdatePolicy.hostOSVersion(),
            allowedPackageHosts: ["download.huaidj.club"],
            trust: trust
        )
    }
}

#if canImport(Sparkle)
import Sparkle

/// Real Sparkle 2.11.2 manual update-information bridge. Compiled only when the app links
/// Sparkle.framework. It never calls installUpdate()/checkForUpdates(), never allows automatic
/// checks/downloads, and its custom user driver always dismisses any discovered update: only the
/// separately signed SecureUpdateEngine transaction may stage/install an app update.
@MainActor
final class SparkleProbeBridge: NSObject, SPUUpdaterDelegate {
    private let localChannel: UpdateChannel
    private let businessIdle: () -> Bool
    private let driver: SparkleManualUserDriver
    private var updater: SPUUpdater!
    private var started = false
    private var startupError: String?
    private var sawFoundItem: SUAppcastItem?
    private var sawNoUpdate = false
    private var sawError: String?
    var onOutcome: ((String) -> Void)?

    init(localChannel: UpdateChannel, businessIdle: @escaping () -> Bool) {
        self.localChannel = localChannel
        self.businessIdle = businessIdle
        self.driver = SparkleManualUserDriver()
        super.init()
        driver.onEvent = { [weak self] event in self?.handleDriverEvent(event) }
        let updater = SPUUpdater(hostBundle: Bundle.main, applicationBundle: Bundle.main,
                                 userDriver: driver, delegate: self)
        self.updater = updater
        do {
            try updater.start()
            started = true
            // The Info.plist build policy also disables these; enforce at runtime before any check.
            updater.automaticallyChecksForUpdates = false
            updater.automaticallyDownloadsUpdates = false
        } catch {
            startupError = "\(error)"
        }
    }

    var isOperational: Bool { started && startupError == nil }
    var startupDiagnostics: String { startupError ?? "none" }

    /// Probe-only path. Returns false without contacting Sparkle when business work is active,
    /// updater startup failed, or a check session is already running.
    @discardableResult
    func probeForUpdateInformationIfIdle() -> Bool {
        guard let startupError else {
            guard businessIdle(), !updater.sessionInProgress else { return false }
            sawFoundItem = nil
            sawNoUpdate = false
            sawError = nil
            updater.automaticallyChecksForUpdates = false
            updater.automaticallyDownloadsUpdates = false
            updater.checkForUpdateInformation()
            return true
        }
        onOutcome?("Sparkle 未能启动（fail-closed）：\(startupError)")
        return false
    }

    private func handleDriverEvent(_ event: SparkleManualUserDriver.Event) {
        switch event {
        case .permission:
            onOutcome?("Sparkle 已拒绝自动检查权限请求。")
        case .userInitiated:
            break
        case .found(let item):
            sawFoundItem = item
            onOutcome?("Sparkle 发现版本 \(item.displayVersionString)（build \(item.versionString)）；仅信息检查，不下载、不安装。需要更新请导入签名清单走安全门禁。")
        case .releaseNotes, .releaseNotesFailed, .downloadStarted, .downloadBlocked, .readyBlocked, .installingBlocked, .installedBlocked:
            onOutcome?("Sparkle 仅允许版本信息检查；下载/安装动作已拒绝（fail-closed）。")
        case .notFound(let message):
            sawNoUpdate = true
            onOutcome?("Sparkle 未发现可用更新：\(message)")
        case .error(let message):
            sawError = message
            onOutcome?("Sparkle 检查失败（不会自动回退或安装）：\(message)")
        }
    }

    // MARK: SPUUpdaterDelegate (manual information checks only)

    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        localChannel == .preview ? ["preview"] : []
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        sawFoundItem = item
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
        sawNoUpdate = true
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        if let error {
            sawError = "\(error)"
        }
        // Only a version-information query is permitted. Anything else stops immediately.
        if updateCheck != .updateInformation {
            onOutcome?("Sparkle 非信息检查被拒绝（fail-closed）。")
            return
        }
        if let item = sawFoundItem {
            onOutcome?("Sparkle 信息检查完成：发现 \(item.displayVersionString)（\(item.versionString)）；未下载、未安装。")
        } else if let sawError {
            onOutcome?("Sparkle 信息检查失败：\(sawError)；未下载、未安装。")
        } else if sawNoUpdate || error != nil {
            onOutcome?("Sparkle 信息检查完成：当前没有可用更新；未下载、未安装。")
        }
    }
}

/// Custom Sparkle user driver that cannot install. Any accidental download/install callback is
/// cancelled/dismissed immediately and reported as a fail-closed event.
@MainActor
final class SparkleManualUserDriver: NSObject, SPUUserDriver {
    enum Event {
        case permission
        case userInitiated
        case found(SUAppcastItem)
        case releaseNotes
        case releaseNotesFailed
        case downloadStarted
        case downloadBlocked
        case readyBlocked
        case installingBlocked
        case installedBlocked
        case notFound(String)
        case error(String)
    }
    var onEvent: ((Event) -> Void)?

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        onEvent?(.permission)
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: false, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        onEvent?(.userInitiated)
    }

    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
                         reply: @escaping (SPUUserUpdateChoice) -> Void) {
        onEvent?(.found(appcastItem))
        // Always dismiss: Sparkle is never permitted to download or install. A user who wants the
        // update must import the signed security envelope through the manual update gate.
        reply(.dismiss)
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {
        onEvent?(.releaseNotes)
    }

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {
        onEvent?(.releaseNotesFailed)
    }

    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        onEvent?(.notFound(error.localizedDescription))
        acknowledgement()
    }

    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        onEvent?(.error(error.localizedDescription))
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        onEvent?(.downloadBlocked)
        cancellation()
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        onEvent?(.downloadBlocked)
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        onEvent?(.downloadBlocked)
    }

    func showDownloadDidStartExtractingUpdate() {
        onEvent?(.downloadBlocked)
    }

    func showExtractionReceivedProgress(_ progress: Double) {
        onEvent?(.downloadBlocked)
    }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        onEvent?(.readyBlocked)
        reply(.dismiss)
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool,
                              retryTerminatingApplication: @escaping () -> Void) {
        onEvent?(.installingBlocked)
        // Never retry termination or install.
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        onEvent?(.installedBlocked)
        acknowledgement()
    }

    func dismissUpdateInstallation() {
        // Nothing was ever downloaded or installed.
    }
}
#else
// Sparkle is not available in the offline toolchain. No stub class is provided on purpose:
// code paths that need Sparkle must fail closed rather than pretend to use it.
enum SparkleRuntimeAvailability {
    static let isLinked = false
    static let status = "NOT_RUN: Sparkle.framework is not linked in this offline worktree; no real Sparkle compile/run was performed."
}
#endif

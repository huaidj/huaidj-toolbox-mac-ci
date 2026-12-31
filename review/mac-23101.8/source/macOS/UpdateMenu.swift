import SwiftUI
import AppKit

extension StudioState {
    var updateBusy: Bool {
        busy || downloads.loading || convert.reading || check.reading || convert.child != nil ||
            check.child != nil || disk.refreshing ||
            // Cross-process lease directory: install/rollback or another instance's business work.
            !UpdateGatePaths.coordinator().activeLeases().isEmpty
    }

    // MARK: Secure manual update gate

    private func refreshSecureUpdateSnapshot() {
        secureUpdateSnapshot = try? updateSecurityGate.currentSnapshot()
    }

    private func describeSecureUpdateState(_ state: PersistedUpdateState?) -> String {
        guard let state else { return "尚未初始化安全更新状态。" }
        guard let tx = state.transaction else {
            return "当前版本 \(state.installedVersion)（\(state.installedBuild)）；没有待安装更新。"
        }
        switch tx.phase {
        case .awaitingAuthorization:
            return "已验签并隔离暂存 \(tx.version)（\(tx.build)），sequence \(tx.sequence)；尚未授权，不会安装。"
        case .awaitingLease:
            return "更新 \(tx.version) 等待业务任务释放：\(tx.lastError ?? "busy")。未取得独占 lease 前不会安装。"
        case .installing, .awaitingHealth:
            return "正在安装并执行运行时健康检查：\(tx.version)。"
        case .healthy:
            return "已安装并确认健康：\(tx.version)（\(tx.build)）。重启应用后生效。"
        case .failed, .rollbackPending:
            return "更新 \(tx.version) 未通过：" + (tx.lastError ?? "未知错误") +
                "。已记录坏包；不会自动重试或自动回滚，请选择更高版本的新签名前向修复包，或确认回滚到已验证 known-good。"
        case .rollingBack, .rolledBack:
            return "回滚状态：\(tx.phase.rawValue)；仅恢复已验证 known-good。"
        case .cancelled:
            return "更新已取消；取消 epoch 已持久化，不会自动应用。"
        default:
            return "更新 \(tx.version) 状态：\(tx.phase.rawValue)。"
        }
    }

    /// Startup recovery entry point wired from the main window. It only reconstructs/persists
    /// state and reports pending actions; it never applies or rolls back without explicit user
    /// confirmation.
    func prepareSecureUpdatesOnLaunch() {
        guard updateSecurityGate.isInstallCapable else {
            secureUpdateMessage = updateSecurityGate.statusText
            return
        }
        do {
            let prepared = try updateSecurityGate.prepareOnLaunch()
            secureUpdateSnapshot = prepared.state
            secureUpdateReport = prepared.report
            if let report = prepared.report, report.finalPhase == .rollbackPending {
                secureUpdateMessage = "上次更新未通过健康确认，已进入等待确认回滚；不会自动应用。" +
                    (report.deferredReason.map { "（\($0)）" } ?? "")
            } else {
                secureUpdateMessage = describeSecureUpdateState(prepared.state)
            }
        } catch {
            refreshSecureUpdateSnapshot()
            secureUpdateMessage = "启动恢复检查：\(error)"
        }
    }

    /// Real Sparkle 2.11.2 manual information check. It never calls Sparkle's installer and is
    /// refused while any business or update lease is active. The signed update gate above remains
    /// the only authority allowed to stage and install.
    func sparkleManualUpdateCheck() {
        guard updateSecurityGate.isInstallCapable else {
            secureUpdateMessage = updateSecurityGate.statusText
            return
        }
        guard !updateBusy, !openingWebsite, !secureUpdateBusy,
              !updateSecurityGate.hasActiveGateLeases() else {
            secureUpdateMessage = "当前有转换、质检、格式化或其他更新占用，已暂停检查。"
            return
        }
        #if canImport(Sparkle)
        let channel: UpdateChannel = includePreview ? .preview : .stable
        if sparkleBridge == nil || sparkleBridgeChannel != channel {
            sparkleBridge = SparkleProbeBridge(localChannel: channel, businessIdle: { [weak self] in
                guard let self else { return false }
                return !self.updateBusy && !self.updateSecurityGate.hasActiveGateLeases()
            })
            sparkleBridgeChannel = channel
        }
        guard let bridge = sparkleBridge else { return }
        bridge.onOutcome = { [weak self] text in self?.secureUpdateMessage = text }
        if !bridge.probeForUpdateInformationIfIdle() {
            secureUpdateMessage = "Sparkle 手动检查未开始：任务忙碌或已有检查进行中。"
        } else {
            secureUpdateMessage = "正在通过 Sparkle 2.11.2 手动检查版本信息（不会下载或自动安装）。"
        }
        #else
        secureUpdateMessage = "此构建未链接 Sparkle.framework，真实更新信息检查为 NOT_RUN；安全门禁保持手动且 fail-closed。"
        #endif
    }

    /// Stages a user-selected, locally downloaded signed envelope + package into quarantine.
    /// This never applies the update and never acquires the install overlay.
    func stageSecureUpdateFromFiles(envelopeURL: URL, packageURL: URL) {
        guard !secureUpdateBusy else { return }
        secureUpdateBusy = true
        defer { secureUpdateBusy = false; refreshSecureUpdateSnapshot() }
        do {
            let envelope = try Self.readBoundedRegularFile(envelopeURL, maxBytes: 2 * 1024 * 1024)
            let tx = try updateSecurityGate.stageLocalUpdate(envelopeData: envelope, packageFileURL: packageURL)
            refreshSecureUpdateSnapshot()
            secureUpdateMessage = "已验签并暂存 \(tx.version)（sequence \(tx.sequence)）到隔离目录；尚未安装。"
        } catch {
            refreshSecureUpdateSnapshot()
            secureUpdateMessage = "暂存被拒绝：\(error)"
        }
    }

    private static func readBoundedRegularFile(_ url: URL, maxBytes: Int) throws -> Data {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        guard (attrs[.type] as? FileAttributeType) == .typeRegular,
              let size = (attrs[.size] as? NSNumber)?.intValue, size >= 0, size <= maxBytes else {
            throw UpdateSecurityError.invalidField("envelope file")
        }
        return try Data(contentsOf: url)
    }

    /// Opens explicit file pickers for a signed envelope and its already-downloaded package.
    func pickAndStageSecureUpdate() {
        guard updateSecurityGate.isInstallCapable, !secureUpdateBusy else {
            secureUpdateMessage = updateSecurityGate.statusText
            return
        }
        let envelopePanel = NSOpenPanel()
        envelopePanel.title = "选择已签名的更新清单（JSON）"
        envelopePanel.canChooseDirectories = false
        envelopePanel.allowsMultipleSelection = false
        envelopePanel.allowedContentTypes = [.json]
        guard envelopePanel.runModal() == .OK, let envelopeURL = envelopePanel.url else { return }
        let packagePanel = NSOpenPanel()
        packagePanel.title = "选择与清单匹配的更新包（ZIP）"
        packagePanel.canChooseDirectories = false
        packagePanel.allowsMultipleSelection = false
        packagePanel.allowedContentTypes = [.zip]
        guard packagePanel.runModal() == .OK, let packageURL = packagePanel.url else { return }
        stageSecureUpdateFromFiles(envelopeURL: envelopeURL, packageURL: packageURL)
    }

    /// Installs only after an explicit per-install user confirmation. Any active business lease
    /// (including other processes) makes this fail closed before the overlay can be acquired.
    func installStagedSecureUpdate(userConfirmed: Bool) {
        guard userConfirmed else {
            secureUpdateMessage = "安装需要用户逐次确认；未授权。"
            return
        }
        guard !secureUpdateBusy else { return }
        secureUpdateBusy = true
        defer { secureUpdateBusy = false; refreshSecureUpdateSnapshot() }
        guard !openingWebsite, !updateBusy else {
            refreshSecureUpdateSnapshot()
            secureUpdateMessage = "当前有转换、质检、格式化、其他更新或跨进程 lease 占用，已禁止应用。"
            return
        }
        guard let tx = secureUpdateSnapshot?.transaction else {
            secureUpdateMessage = "没有已暂存的更新。"
            return
        }
        do {
            _ = try updateSecurityGate.requestInstall(transactionId: tx.transactionId,
                                                      userConfirmed: true)
            refreshSecureUpdateSnapshot()
            secureUpdateMessage = describeSecureUpdateState(secureUpdateSnapshot)
        } catch {
            refreshSecureUpdateSnapshot()
            secureUpdateMessage = "安装未完成：\(error)。" + describeSecureUpdateState(secureUpdateSnapshot)
        }
    }

    func cancelSecureUpdate() {
        guard !secureUpdateBusy else { return }
        secureUpdateBusy = true
        defer { secureUpdateBusy = false; refreshSecureUpdateSnapshot() }
        do {
            let txid = secureUpdateSnapshot?.transaction?.transactionId
            let epoch = try updateSecurityGate.cancel(transactionId: txid, reason: "user cancelled in app")
            refreshSecureUpdateSnapshot()
            secureUpdateMessage = "已取消（epoch \(epoch)）；后续不会自动应用。"
        } catch {
            refreshSecureUpdateSnapshot()
            secureUpdateMessage = "无法取消：\(error)。越过提交点的更新不可撤销，也不会半应用回滚。"
        }
    }

    /// Rollback requires a separate explicit confirmation and only restores the verified
    /// known-good package; migration-incompatible updates stay blocked for manual handling.
    func rollbackSecureUpdate(userConfirmed: Bool) {
        guard userConfirmed else {
            secureUpdateMessage = "回滚需要用户明确确认。"
            return
        }
        guard !secureUpdateBusy else { return }
        secureUpdateBusy = true
        defer { secureUpdateBusy = false; refreshSecureUpdateSnapshot() }
        guard !openingWebsite, !updateBusy else {
            refreshSecureUpdateSnapshot()
            secureUpdateMessage = "当前任务占用中，已暂缓回滚；不会自动重试。"
            return
        }
        guard let tx = secureUpdateSnapshot?.transaction else {
            secureUpdateMessage = "没有可回滚的事务。"
            return
        }
        do {
            _ = try updateSecurityGate.rollback(transactionId: tx.transactionId, userConfirmed: true)
            refreshSecureUpdateSnapshot()
            secureUpdateMessage = describeSecureUpdateState(secureUpdateSnapshot)
        } catch {
            refreshSecureUpdateSnapshot()
            secureUpdateMessage = "回滚未完成：\(error)。" + describeSecureUpdateState(secureUpdateSnapshot)
        }
    }

    func openOfficialSite(resolve: () async -> URL = OfficialSite.landing,
                          open: (URL) -> Bool = { NSWorkspace.shared.open($0) }) async {
        guard !openingWebsite, !updateBusy else { return }
        openingWebsite = true
        defer { openingWebsite = false }
        let target = await resolve()
        guard !updateBusy, !Task.isCancelled, target.scheme == "https", target.host == "huaidj.club",
              target.user == nil, target.password == nil, target.port == nil else { return }
        if !open(target) { updateStatus = .unavailable }
    }

    // Only the manual action may open the browser. Scheduled checks stay silent.
    func showVersionNotes(language: String = Locale.preferredLanguages.first ?? "zh",
                          resolve: (String) async -> URL? = ToolboxNotes.resolve,
                          open: (URL) -> Bool = { NSWorkspace.shared.open($0) }) async {
        guard !openingWebsite, !updateBusy, !Task.isCancelled else { return }
        openingWebsite = true
        notesUnavailable = false
        defer { openingWebsite = false }
        let target = await resolve(language)
        guard !Task.isCancelled, !updateBusy else { return }
        guard let target, ToolboxNotes.accepts(target, language: language), open(target) else {
            notesUnavailable = true
            return
        }
    }

    func manualUpdateCheck() async {
        guard !openingWebsite, !updateBusy, !Task.isCancelled else { return }
        await showVersionNotes()
        guard !updateBusy, !Task.isCancelled, updateStatus != .deferred else { return }
        await checkUpdates()
    }

    func checkUpdates() async {
        guard updateStatus != .checking, !Task.isCancelled else { return }
        let channel = includePreview
        repeat {
            await updater.check(preview: channel, busy: { self.updateBusy }) {
                self.updateStatus = $0
            }
            guard updateStatus == .deferred else { return }
            do { try await Task.sleep(nanoseconds: 5_000_000_000) }
            catch { return }
        } while !Task.isCancelled && channel == includePreview && updateStatus == .deferred
    }

    func watchUpdates() async {
        while !Task.isCancelled {
            if automaticUpdates { await checkUpdates() }
            let seconds: UInt64
            switch updateStatus {
            case .deferred, .checking: seconds = 5
            case .unavailable: seconds = 3600
            default: seconds = 86400
            }
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) }
            catch { return }
        }
    }
}

struct UpdateMenu: View {
    @ObservedObject var ui: StudioState
    @ObservedObject var convert: QueueModel
    @ObservedObject var check: QueueModel
    @ObservedObject var disk: DiskModel
    @State private var confirmInstall = false
    @State private var confirmRollback = false

    private var menuTitle: String {
        if case .available(let offer) = ui.updateStatus { return "发现新版 " + offer.version.tag }
        return "软件更新"
    }

    var body: some View {
        Menu(menuTitle) {
            Text("当前版本  " + (ReleaseCheck.current?.description ?? "构建信息不完整"))
            Toggle("启动时和每天自动检查版本信息（不自动下载或安装）", isOn: $ui.automaticUpdates).disabled(ui.updateStatus == .checking)
            Toggle("包括预览版", isOn: $ui.includePreview).disabled(ui.updateStatus == .checking)
            Button("检查更新并查看版本说明…") { Task { await ui.manualUpdateCheck() } }
                .disabled(ui.updateBusy || ui.openingWebsite)
                .help("在浏览器打开版本历史和可用下载。后台检查不会打开浏览器。")
            Divider()
            Text(ui.updateSecurityGate.statusText)
                .font(.caption)
            Button("通过 Sparkle 手动检查版本信息…") { ui.sparkleManualUpdateCheck() }
                .disabled(!ui.updateSecurityGate.isInstallCapable || ui.updateBusy ||
                          ui.openingWebsite || ui.secureUpdateBusy)
                .help("只查询签名 appcast 的版本信息，不下载、不安装；当前任务占用时拒绝。")
            Button("导入签名清单并隔离暂存…") { ui.pickAndStageSecureUpdate() }
                .disabled(!ui.updateSecurityGate.isInstallCapable || ui.secureUpdateBusy)
                .help("校验 Ed25519 签名、包长度与 SHA-256 后写入隔离目录，不安装。")
            if let tx = ui.secureUpdateSnapshot?.transaction {
                Text("安全更新事务：\(tx.version) (\(tx.build))  sequence \(tx.sequence)  [\(tx.phase.rawValue)]")
                    .font(.caption)
                let rollbackPhase = tx.phase == .failed || tx.phase == .rollbackPending || tx.phase == .rollingBack
                if tx.phase == .awaitingAuthorization || tx.phase == .awaitingLease || rollbackPhase {
                    Button(rollbackPhase ? "确认回滚到已验证版本…" : "确认手动安装暂存更新…") {
                        if rollbackPhase {
                            confirmRollback = true
                        } else {
                            confirmInstall = true
                        }
                    }
                    .disabled(ui.secureUpdateBusy)
                }
                if !tx.phase.isPastCommitPoint {
                    Button("取消安全更新") { ui.cancelSecureUpdate() }
                        .disabled(ui.secureUpdateBusy)
                }
            }
            if !ui.secureUpdateMessage.isEmpty {
                Text(ui.secureUpdateMessage).font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            switch ui.updateStatus {
            case .idle: Text("更新检查已就绪")
            case .checking: Text("正在检查新版本…")
            case .deferred: Text("任务结束后自动检查")
            case .current: Text("未发现适用的新版本")
            case .unavailable: Text("暂时无法检查更新，可前往官网查看。")
            case .available(let offer):
                Text("发现新版 " + offer.version.tag)
                Text("请查看版本说明，下载以官网实际发布为准。")
            }
            Divider()
            Button(ui.openingWebsite ? "正在打开官网…" : "前往坏 DJ 官网…") {
                Task { await ui.openOfficialSite() }
            }.disabled(ui.updateBusy || ui.openingWebsite)
        }
        .alert("确认手动安装这个已验签更新？", isPresented: $confirmInstall) {
            Button("取消", role: .cancel) {}
            Button("确认安装") { ui.installStagedSecureUpdate(userConfirmed: true) }
        } message: {
            Text("安装需要独占 lease；若正在转换、质检、格式化或有其他任务占用，将拒绝安装。安装失败只会进入待确认回滚/前向修复，不会自动重试。")
        }
        .alert("确认回滚到已验证的 known-good 版本？", isPresented: $confirmRollback) {
            Button("取消", role: .cancel) {}
            Button("确认回滚", role: .destructive) { ui.rollbackSecureUpdate(userConfirmed: true) }
        } message: {
            Text("只会恢复已校验的 known-good 包。若迁移不兼容或没有 known-good 包，回滚会被阻断并保持 fail-closed。")
        }
    }
}

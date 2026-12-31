import SwiftUI
import AppKit

extension StudioState {
    var updateBusy: Bool {
        busy || downloads.loading || convert.reading || check.reading || convert.child != nil ||
            check.child != nil || disk.refreshing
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

    private var menuTitle: String {
        if case .available(let offer) = ui.updateStatus { return "发现新版 " + offer.version.tag }
        return "软件更新"
    }

    var body: some View {
        Menu(menuTitle) {
            Text("当前版本  " + (ReleaseCheck.current?.description ?? "构建信息不完整"))
            Toggle("启动时和每天自动检查", isOn: $ui.automaticUpdates).disabled(ui.updateStatus == .checking)
            Toggle("包括预览版", isOn: $ui.includePreview).disabled(ui.updateStatus == .checking)
            Button("检查更新并查看版本说明…") { Task { await ui.manualUpdateCheck() } }
                .disabled(ui.updateBusy || ui.openingWebsite)
                .help("在浏览器打开版本历史和可用下载。后台检查不会打开浏览器。")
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
    }
}

import SwiftUI
import AppKit

extension StudioState {
    var updateBusy: Bool {
        busy || convert.reading || check.reading || convert.child != nil ||
            check.child != nil || disk.ticket != nil
    }

    func checkUpdates(manual: Bool = true) async {
        guard updateStatus != .checking, !Task.isCancelled else { return }
        let channel = includePreview
        repeat {
            await updater.check(preview: channel, manual: manual, busy: { self.updateBusy }) {
                self.updateStatus = $0
            }
            guard updateStatus == .deferred else { return }
            do { try await Task.sleep(nanoseconds: 5_000_000_000) }
            catch { return }
        } while !Task.isCancelled && channel == includePreview && updateStatus == .deferred
    }

    func watchUpdates() async {
        while !Task.isCancelled {
            guard automaticUpdates else { return }
            await checkUpdates(manual: false)
            let deadline: Date
            switch updateStatus {
            case .limited(let date): deadline = date
            case .offline, .unavailable: deadline = updater.retryFailureAfter ?? Date().addingTimeInterval(3600)
            case .current, .available: deadline = (updater.lastSuccess ?? Date()).addingTimeInterval(86400)
            default: deadline = Date().addingTimeInterval(5)
            }
            // Re-evaluate if a manual request changes the deadline during sleep.
            let seconds = UInt64(max(1, min(300, deadline.timeIntervalSinceNow.rounded(.up))))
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
            Text("当前版本  " + ReleaseCheck.current.tag)
            Toggle("启动时和每天自动检查", isOn: $ui.automaticUpdates).disabled(ui.updateStatus == .checking)
            Toggle("包括预览版", isOn: $ui.includePreview).disabled(ui.updateStatus == .checking)
            Button("检查更新…") { Task { await ui.checkUpdates() } }
                .disabled(ui.updateStatus == .checking || ui.updateStatus == .deferred)
            Divider()
            switch ui.updateStatus {
            case .idle: Text("更新检查已就绪")
            case .checking: Text("正在检查 GitHub 发布页…")
            case .deferred: Text("任务结束后自动检查")
            case .current: Text("未发现适用的新版本")
            case .offline: Text("网络未连接，无法确认新版本。")
            case .limited(let until):
                Text("GitHub 请求受限，最早可于 " + until.formatted(date: .abbreviated, time: .standard) + " 重试。")
            case .unavailable: Text("检查失败，无法确认新版本。请稍后重试。")
            case .available(let offer):
                Text("发现新版 " + offer.version.tag)
                Text(offer.asset)
                Text("未配置可信更新签名，请手动核对并下载。")
                Button("打开 GitHub 发布页…") {
                    guard !ui.updateBusy, ui.updateStatus == .available(offer) else { return }
                    NSWorkspace.shared.open(offer.page)
                }.disabled(ui.updateBusy)
            }
            if let checked = ui.updater.lastSuccess {
                Text("上次成功检查 " + checked.formatted(date: .abbreviated, time: .standard))
                Text(ui.updater.expired ? "缓存已过期，仅供参考" : "缓存未过期（24 小时内）")
                switch ui.updateStatus {
                case .offline, .unavailable, .limited:
                    if let offer = ui.updater.cachedOffer(preview: ui.includePreview) {
                        Text("上次记录的可用版本 " + offer.version.tag)
                    }
                default: EmptyView()
                }
            } else { Text("尚无成功检查记录") }
        }
    }
}

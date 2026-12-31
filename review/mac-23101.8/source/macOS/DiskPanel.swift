import AppKit
import SwiftUI
import JavaScriptCore

struct LocalRule:Decodable{let filesystem:String;let compatible:Bool;let reasons:[String]}
enum MediaRules {
    static func context()->JSContext?{
        guard let u=Bundle.main.url(forResource:"USBPolicy",withExtension:"js"),
              let text=try? String(contentsOf:u,encoding:.utf8),let js=JSContext() else{return nil}
        js.evaluateScript(text);return js.exception==nil ? js:nil
    }
    static let players:[String]={
        guard let c=context(),let items=c.objectForKeyedSubscript("mediaModels")?.call(withArguments:[])?.toArray() as? [String] else{return []}
        return items
    }()
    static func options(_ selected:Set<String>,_ size:String,_ linked:Int,_ version:String,_ software:String)->[LocalRule]?{
        let models=selected.sorted()
        guard !models.isEmpty,let c=context() else{return nil}
        var q:[String:Any]=["models":models]
        if linked>0{q["largestFileBytes"]=linked}
        else if !size.isEmpty{
            guard let n=Double(size),n.isFinite,n>0,n<=Double(Int32.max) else{return nil}
            q["largestFileBytes"]=Int((n*1048576).rounded(.up))
        }
        if !version.isEmpty{
            guard models.count==1 else{return nil}
            q["firmware"]=[models[0]:version]
        }
        if !software.isEmpty{q["rekordbox"]=software}
        guard let data=try? JSONSerialization.data(withJSONObject:q),let text=String(data:data,encoding:.utf8),
              let result=c.objectForKeyedSubscript("mediaAdvice")?.call(withArguments:[text])?.toString(),
              c.exception==nil,let raw=result.data(using:.utf8) else{return nil}
        return try? JSONDecoder().decode([LocalRule].self,from:raw)
    }
}

struct FormatPreview: Identifiable {
    let id = UUID()
    let disk: USBDevice, volume: USBDevice.Volume, formats: [String]
    let deadline = ContinuousClock.now.advanced(by: .seconds(120))
    func matches(_ input: String, _ backedUp: Bool, _ format: String) -> Bool {
        backedUp && input == volume.identifier && formats.contains(format)
            && ContinuousClock.now < deadline
    }
}

@MainActor final class DiskModel: ObservableObject {
    @Published private(set) var inventory = USBInventory.Snapshot()
    @Published private(set) var refreshing = false
    @Published private(set) var hasScanned = false
    @Published var selected = Set<String>()
    @Published var advanced = false
    @Published var firmware = ""
    @Published var software = ""
    @Published var size = ""
    @Published var linked = 0
    @Published var status = ""
    @Published private(set) var chosen: USBDevice?
    @Published private(set) var operating = false
    @Published var preview: FormatPreview?
    @Published private(set) var feedback = ""
    private var pendingPermit: FormatPermit?
    private let journal: FormatJournal
    private var unresolved = Set<UInt64>()
    var busy: Bool { operating || preview != nil }
    var available: Bool { !refreshing && hasScanned && !inventory.partial && !operating }
    var formats: [String] {
        guard let disk = chosen, let volume = disk.target, !unresolved.contains(disk.registry),
              !journal.blocked, let largest = VolumePolicy.fileBytes(linked,size),
              Int64(largest) < volume.size else { return [] }
        var result = VolumePolicy.choices(bytes:disk.bytes,largest:largest)
        if !selected.isEmpty {
            let rules = options ?? []
            result.removeAll { format in !rules.contains(where: { $0.compatible && $0.filesystem.lowercased() == format.lowercased() }) }
        }
        return result
    }
    var guidance: String {
        if !feedback.isEmpty { return feedback }
        if inventory.partial { return "设备信息不完整，请重新连接后刷新。" }
        guard !inventory.devices.isEmpty else { return "" }
        guard let disk = chosen else { return "请选择要操作的 U 盘。" }
        if !disk.canEject { return "无法核实可弹出设备，操作已停用。" }
        if unresolved.contains(disk.registry) || journal.blocked { return "上次格式化结果未确认。已锁定格式化，请先核实设备，勿重试。" }
        if disk.target == nil { return "快速格式化仅支持可移动 U 盘上的单个可写 FAT32 或 exFAT 数据分区。" }
        if let largest=VolumePolicy.fileBytes(linked,size), largest >= VolumePolicy.fileLimit {
            return formats.isEmpty ? "单个文件达到 4 GiB，FAT32 不可用。请核对容量和机型是否支持 exFAT。" : "单个文件达到 4 GiB，须使用 exFAT。请先核对机型支持。"
        }
        if formats.isEmpty { return "没有符合当前条件的格式，请检查机型和文件大小。" }
        if disk.bytes > VolumePolicy.fatLimit { return "设备超过 2 TB，仅提供 exFAT。格式化只清空所选分区。" }
        return "安全弹出会卸载这台设备上的所有分区。"
    }
    func choose(_ disk: USBDevice) {
        guard available, !busy, inventory.devices.contains(disk) else { return }
        chosen = disk
        feedback = ""
    }
    func requestFormat() {
        guard available, !busy, let disk = chosen, inventory.devices.contains(disk),
              let volume = disk.target, !formats.isEmpty else { return }
        preview = FormatPreview(disk: disk, volume: volume, formats: formats)
    }
    func confirm(_ plan: FormatPreview, input: String, backedUp: Bool, format: String) {
        guard preview?.id == plan.id else { return }
        preview = nil
        guard plan.matches(input, backedUp, format), formats.contains(format), chosen == plan.disk else {
            feedback = "确认已失效，未执行格式化。"; return
        }
        submit(.format(format), permit:FormatPermit(plan.disk,format,deadline:plan.deadline))
    }
    func eject() { submit(.eject) }
    private let leaseCoordinator = UpdateGatePaths.coordinator()
    private var operationLease: UpdateLease?
    private func submit(_ action: USBAction, permit: FormatPermit? = nil) {
        guard available, !busy, let disk = chosen, disk.canEject, inventory.devices.contains(disk) else { return }
        // Formatting/ejecting must not race an install/rollback overlay (in this or another process).
        // The lease stays held until the detached media worker has finished and refresh was kicked off.
        guard let lease = try? leaseCoordinator.acquireBusinessLease(role: .diskOperation, note: action == .eject ? "usb eject" : "usb format") else {
            preview = nil
            feedback = "后台更新或回滚正在进行，暂不能格式化或弹出。请稍后再试。"
            return
        }
        operationLease = lease
        pendingPermit = permit
        operating = true
        feedback = action == .eject ? "正在安全弹出，请勿拔盘…" : "正在快速格式化，请勿拔盘…"
        Task {
            defer {
                self.operationLease?.release(); self.operationLease = nil
            }
            let record = journal
            let outcome = await Task.detached(priority: .userInitiated) { action.perform(disk,permit:permit,journal:record) }.value
            switch outcome {
            case .changed: feedback = "设备已变化或无法核实，未执行操作。请重新选择。"
            case .inUse: feedback = "系统未能卸载宗卷，未格式化。请检查是否有文件正在使用。"
            case .detached: feedback = "卸载后未能核实目标或确认已过期，未格式化。请检查设备。"
            case .preparationFailed: feedback = "未能保存操作记录，没有开始格式化。请检查本机可用空间和写入权限。"
            case .locked: feedback = "无法核实操作记录，格式化已锁定。请先检查上次操作，勿重试。"
            case .uncertain:
                if action == .eject { feedback = "未确认弹出，请勿拔盘。关闭占用文件的程序并检查设备状态。" }
                else { unresolved.insert(disk.registry); feedback = "格式化结果未确认，请勿重复操作或拔盘。请先检查文件和权限。" }
            case .done:
                feedback = action == .eject ? "已安全弹出 \(disk.title)。" : "已完成快速格式化，卷名为 HUAIDJ。"
            }
            pendingPermit = nil
            chosen = nil
            operating = false
            refresh()
        }
    }
    private var events: USBEvents?
    private var revision = 0
    private var worker: Task<Void, Never>?
    private let scan: @Sendable () throws -> USBInventory.Snapshot

    init(journal: FormatJournal = .local, scan: @escaping @Sendable () throws -> USBInventory.Snapshot = { try USBInventory.scan() }) {
        self.journal = journal
        self.scan = scan
    }
    var options: [LocalRule]? { MediaRules.options(selected, size, linked, firmware, software) }
    var message: String {
        if !hasScanned || refreshing { return "正在查找 U 盘…" }
        if inventory.partial { return "无法完整读取设备信息" }
        return inventory.devices.isEmpty ? "未检测到 U 盘" : "已连接的 U 盘"
    }
    func enter() {
        if events == nil { events = USBEvents() }
        refresh()
    }
    func leave() {
        pendingPermit?.invalidate()
        guard !operating else { return }
        preview = nil
        chosen = nil
        feedback = ""
        events = nil
        revision &+= 1
        worker?.cancel()
        worker = nil
        refreshing = false
        hasScanned = false
        inventory = .init()
    }
    func unmounted(_ path: String?) {
        if let path, pendingPermit?.expectsUnmount(path) == true { return }
        refresh()
    }
    func refresh() {
        pendingPermit?.invalidate()
        guard !operating else { return }
        if preview != nil { preview = nil; feedback = "设备信息已变化，请重新选择并确认。" }
        chosen = nil
        revision &+= 1
        guard worker == nil else { return }
        refreshing = true
        worker = Task {
            // Coalesce bursts of mount and unmount events. Discard stale scans after a change.
            while !Task.isCancelled {
                let stamp = revision
                do { try await Task.sleep(nanoseconds: 160_000_000) } catch { return }
                guard stamp == revision else { continue }
                let read = scan
                let next = await Task.detached(priority: .utility) {
                    (try? read()) ?? USBInventory.Snapshot(partial: true)
                }.value
                guard !Task.isCancelled else { return }
                guard stamp == revision else { continue }
                inventory = next
                hasScanned = true
                refreshing = false
                worker = nil
                return
            }
        }
    }
    func select(_ name: String) {
        let key = name.lowercased()
        guard MediaRules.players.contains(key) else { return }
        selected = [key]
        firmware = ""
        status = ""
    }
}

struct DiskPanel: View {
    @ObservedObject var state: StudioState
    @ObservedObject var disk: DiskModel
    @Environment(\.colorScheme) var scheme
    @State private var picking = false
    var skin: Skin { Skin(scheme) }
    var exports: [Item] { state.convert.items.filter { $0.state == "成功" && $0.bytes > 0 } }

    func useAudio() {
        let ids = ["Cdj2000Nxs2":"cdj-2000nxs2", "Cdj3000":"cdj-3000", "XdjRx2":"xdj-rx2"]
        let matches = exports.compactMap { ids[$0.player] }
        disk.selected = matches.count == exports.count ? Set(matches) : []
        disk.linked = exports.map { $0.bytes }.max() ?? 0
        disk.size = String(format:"≈ %.3f", Double(disk.linked)/1048576)
        disk.firmware = ""
        disk.software = ""
        disk.status = "已带入 \(exports.count) 首，最大文件 \(ByteCountFormatter.string(fromByteCount: Int64(disk.linked), countStyle: .file))。"
    }
    var devices: some View {
        GroupBox {
        VStack(alignment: .leading, spacing: 14) {
            if disk.inventory.devices.isEmpty {
                HStack(spacing: 16) {
                    if disk.inventory.partial { Image(systemName:"exclamationmark.triangle").foregroundStyle(skin.danger) }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(disk.message).font(.title3.bold())
                        if disk.hasScanned && !disk.refreshing {
                            Text(disk.inventory.partial ? "请检查连接后刷新。" : "接入后会自动显示。")
                                .foregroundColor(skin.dim)
                        }
                    }
                    Spacer()
                    if disk.hasScanned && !disk.inventory.partial && !disk.refreshing && !disk.busy && disk.feedback.isEmpty {
                        Weave(page:.usb,skin:skin)
                    }
                }
            } else {
                ForEach(disk.inventory.devices) { device in
                    Button { disk.choose(device) } label: {
                    HStack(spacing: 16) {
                        Image(systemName: disk.chosen == device ? "checkmark.circle.fill" : "circle")

                        VStack(alignment: .leading, spacing: 5) {
                            Text(device.title).font(.headline)
                            Text(device.detail).foregroundColor(skin.dim)
                        }
                        Spacer()
                    }.contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(!disk.available)
                }
                if disk.inventory.partial { Text(disk.message).foregroundColor(skin.danger) }
            }
        }.padding(8)
        }
    }
    var compatibility: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("演出设备").font(.title3.bold())
                Spacer()
                if !exports.isEmpty { Button("带入已导出音频", action: useAudio) }
                Button(disk.advanced ? "收起高级选项" : "高级选项") { disk.advanced.toggle() }
            }
            Button { picking.toggle() } label: {
                HStack {
                    Text(disk.selected.isEmpty ? "选择机器" : disk.selected.sorted().joined(separator:" / ").uppercased())
                    Spacer()
                    Image(systemName: "chevron.down").foregroundColor(skin.dim)
                }
                .frame(maxWidth: .infinity, minHeight: 28)
            }.buttonStyle(.bordered).controlSize(.large)
            .popover(isPresented: $picking) {
                MachinePicker(names: MediaRules.players.map { $0.uppercased() }) { name in
                    disk.select(name)
                    picking = false
                }
            }
            if disk.advanced {
                HStack {
                    TextField("最大单文件 MiB", text: Binding(get: { disk.size }, set: { disk.linked = 0; disk.size = $0; disk.status = "" }))
                    TextField("单机固件版本", text: $disk.firmware).disabled(disk.selected.count > 1)
                    TextField("rekordbox 版本", text: $disk.software)
                    Menu("添加机型") {
                        ForEach(MediaRules.players, id: \.self) { id in
                            Button(id.uppercased()) { disk.selected.insert(id); disk.firmware = "" }
                        }
                    }.frame(width: 130)
                }
            }
            if !disk.status.isEmpty { Text(disk.status).foregroundColor(skin.dim) }
            if !disk.selected.isEmpty {
                if let rules = disk.options {
                    Text("机型支持的文件系统").foregroundColor(skin.dim)
                    ForEach(rules, id: \.filesystem) { rule in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(rule.filesystem == "fat32" ? "FAT32" : "exFAT").bold().frame(width: 60, alignment: .leading)
                            Text(rule.compatible ? "符合所选条件" : rule.reasons.joined(separator: " "))
                                .foregroundColor(rule.compatible ? skin.mark : skin.danger)
                        }
                    }
                } else { Text("请核对高级选项中的文件大小和版本号。").foregroundColor(skin.danger) }
            }
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                SectionTitle(index:"03",title:"U 盘工具")
                Spacer()
                Button { disk.refresh() } label: { Label("刷新设备", systemImage: "arrow.clockwise") }
                    .disabled(disk.refreshing || disk.busy)
                Button("安全弹出") { disk.eject() }
                    .disabled(!disk.available || state.updateBusy || disk.chosen?.canEject != true)
                Button("格式化分区…") { disk.requestFormat() }
                    .disabled(!disk.available || state.updateBusy || disk.formats.isEmpty)
            }.padding(.horizontal,22).frame(height:56)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    Text("连接的设备").font(.title3.bold())
                    devices
                    Divider()
                    compatibility.disabled(disk.busy)
                }.frame(maxWidth: 960, alignment: .leading).padding(26)
            }
            Divider()
            HStack {
                if disk.operating { ProgressView().controlSize(.small) }
                Text(disk.guidance).foregroundColor(disk.feedback.isEmpty ? skin.dim : .primary)
                Spacer()
            }.padding(.horizontal, 22).frame(height: 68).background(skin.chrome)
        }.background(skin.base)
        .sheet(item: $disk.preview) { plan in FormatSheet(disk: disk, plan: plan) }
        .onAppear { disk.enter() }
        .onDisappear { disk.leave() }
        .onReceive(NotificationCenter.default.publisher(for: USBEvents.changed)) { _ in disk.refresh() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in disk.refresh() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { event in
            disk.unmounted((event.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)?.path)
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didRenameVolumeNotification)) { _ in disk.refresh() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in disk.leave() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in disk.enter() }
    }
}

private struct FormatSheet: View {
    @ObservedObject var disk: DiskModel
    let plan: FormatPreview
    @State private var input = ""
    @State private var backedUp = false
    @State private var choice: String
    init(disk: DiskModel, plan: FormatPreview) {
        self.disk = disk; self.plan = plan
        _choice = State(initialValue: plan.formats[0])
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("格式化所选分区", systemImage: "exclamationmark.triangle").font(.title2.bold())
            Text(plan.disk.title).font(.headline)
            Text(plan.disk.detail).monospacedDigit().foregroundStyle(.secondary)
            Divider()
            Text("只清空分区 \(plan.volume.identifier) 上的全部文件，无法撤销。不会重新分区或抹掉整盘。")
                .foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            Text("分区容量 \(ByteCountFormatter.string(fromByteCount: plan.volume.size, countStyle: .decimal)) · 新卷名 HUAIDJ")
            Text("设备容量 \(plan.disk.bytes) 字节 · \(plan.disk.scheme.hasPrefix("GUID") ? "GPT" : "MBR")").font(.caption)
            Text("宗卷 UUID  \(plan.volume.uuid)").font(.caption.monospaced())
            Picker("文件系统", selection: $choice) {
                ForEach(plan.formats, id: \.self) { name in Text(name).tag(name) }
            }.pickerStyle(.segmented)
            Text("FAT32 单个文件须小于 4 GiB。超过 2 TB 的设备仅提供 exFAT。").foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Divider()
            Toggle("我已核对分区和格式，已备份要保留的文件", isOn: $backedUp)
            Text("请输入 \(plan.volume.identifier) 确认，2 分钟内有效。")
            TextField("分区标识", text: $input).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") { disk.preview = nil }.keyboardShortcut(.cancelAction)
                Button("清空并格式化", role: .destructive) {
                    disk.confirm(plan, input: input, backedUp: backedUp, format: choice)
                }.disabled(!plan.matches(input, backedUp, choice))
            }
        }.padding(26).frame(width: 470)
        .onChange(of:choice) { _,_ in input=""; backedUp=false }
        .task(id:plan.id) {
            do { try await ContinuousClock().sleep(until:plan.deadline) } catch { return }
            if disk.preview?.id == plan.id { disk.preview=nil }
        }
    }
}

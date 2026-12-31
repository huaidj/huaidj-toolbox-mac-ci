import SwiftUI
import AppKit
import Foundation
import Combine
import UniformTypeIdentifiers

struct Skin {
    let dark:Bool
    init(_ s:ColorScheme){dark=s == .dark}
    private func tone(_ d:Int,_ l:Int)->Color{
        let n=dark ? d:l
        return Color(red:Double((n>>16)&255)/255,green:Double((n>>8)&255)/255,blue:Double(n&255)/255)
    }
    var base:Color{tone(0x141615,0xfafbf8)}
    var sub:Color{tone(0x191c1a,0xf1f3ee)}
    var chrome:Color{tone(0x202320,0xeaece7)}
    var line:Color{Color(nsColor:.separatorColor)}
    var dim:Color{Color(nsColor:.secondaryLabelColor)}
    var mark:Color{tone(0xc4ed78,0x3a6300)}
    var danger:Color{tone(0xffba91,0x8e360b)}
    var selected:Color{tone(0x293326,0xe1edcf)}
}
enum UIShape {
    // Content artwork only. System controls own their geometry and focus rings.
    static let artwork = RoundedRectangle(cornerRadius: 6, style: .continuous)
}
enum Page:Int,CaseIterable,Identifiable {
    case convert=1,check,usb
    var id:Int{rawValue}
    var name:String{switch self{case .convert:return "音频转换";case .check:return "音质检测";case .usb:return "U 盘工具"}}
}
@MainActor final class StudioState:ObservableObject {
    let convert: QueueModel
    let check: QueueModel

    init(history: OutputHistory? = nil) {
        let shared = history ?? OutputHistory.local()
        convert = QueueModel(false, history: shared)
        check = QueueModel(true, history: shared)
        downloadObservation = downloads.$loading.removeDuplicates().sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }
    #if QA
    let downloads=DownloadSource(cache:URL(fileURLWithPath:NSTemporaryDirectory()).appendingPathComponent("huai-weave-qa/cache.json"))
    #else
    let downloads=DownloadSource()
    #endif
    private var downloadObservation: AnyCancellable?
    private struct FinderArrival {
        let url: URL
        let file: QueueModel.FinderFile?
        let folder: TodayInventory.Folder?
        @MainActor init?(_ url: URL, queue: QueueModel) {
            self.url = url
            guard QueueModel.localFinderURL(url) else { return nil }
            if let original = queue.finderSnapshot(url) {
                file = original
                folder = nil
            } else if url.pathExtension.isEmpty, let root = try? TodayInventory.authorize(url.path) {
                file = nil
                folder = root
            } else { return nil }
        }
    }
    private var finderPending = [FinderArrival]()
    private func admitFinder(_ arrivals: [FinderArrival]) {
        var files = [URL]()
        var expected = [QueueModel.FinderFile]()
        var folders = [(URL, TodayInventory.Folder, DownloadSource)]()
        var skipped = 0
        for entry in arrivals {
            if let original = entry.file {
                files.append(entry.url)
                expected.append(original)
            } else if let folder = entry.folder {
                folders.append((entry.url, folder, downloads))
            } else { skipped += 1 }
        }
        if folders.count > 1 { downloads.note = "请一次选择一个下载目录。" }
        let folder = folders.count == 1 ? folders.first : nil
        if !files.isEmpty || folder != nil { current.add(files, expected: expected, finderFolder: folder) }
        if skipped > 0 { downloads.note = "已跳过变更或不可用的 Finder 项目 \(skipped) 项" }
    }
    func receiveFinder(_ url: URL) {
        guard url.isFileURL else { return }
        guard !busy || (current.importing && !current.halted && !disk.busy) else { return }
        guard let arrival = FinderArrival(url, queue: current) else {
            downloads.note = "无法核对 Finder 路径。请选择本机普通音频原件，避开文件链接和曲库目录。"
            return
        }
        if current.importing {
            finderPending.append(arrival)
            current.importFinished = { [weak self] stopped in
                guard let self else { return }
                let pending = self.finderPending
                self.finderPending.removeAll()
                guard !stopped, !self.busy else {
                    self.current.progress += " · 未载入 Finder 文件 \(pending.count) 项"
                    return
                }
                self.admitFinder(pending)
            }
            return
        }
        if page == .usb { go(.convert) }
        admitFinder([arrival])
    }
    let disk=DiskModel()
    let updater = UpdateCoordinator()
    /// Manual-only security gate constructed from Info.plist trust + install configuration.
    /// Missing trust/install configuration (including this review build) fails closed; automatic
    /// application is disabled unconditionally (see ManualUpdateSecurityGate).
    let updateSecurityGate = ManualUpdateSecurityGate.live()
    @Published var secureUpdateSnapshot: PersistedUpdateState?
    @Published var secureUpdateReport: UpdateRecoveryReport?
    @Published var secureUpdateMessage = ""
    @Published var secureUpdateBusy = false
    #if canImport(Sparkle)
    @MainActor var sparkleBridge: SparkleProbeBridge?
    var sparkleBridgeChannel: UpdateChannel?
    #endif
    @Published var openingWebsite = false
    @Published var notesUnavailable = false
    @Published var updateStatus = UpdateCoordinator.Status.idle
    @Published var automaticUpdates = UserDefaults.standard.object(forKey: "HuaiDJAutomaticUpdates") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(automaticUpdates, forKey: "HuaiDJAutomaticUpdates")
            if updateStatus == .deferred { updateStatus = .idle }
        }
    }
    @Published var includePreview = UserDefaults.standard.object(forKey: "HuaiDJPreviewUpdates") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(includePreview, forKey: "HuaiDJPreviewUpdates")
            updateStatus = .idle
        }
    }
    @Published var page:Page = .convert
    @Published var light=false
    @Published var focusSearch=false
    @Published var chooseMachine=false
    @Published var options=false
    var current:QueueModel {page == .check ? check:convert}
    var busy:Bool{convert.running || check.running || disk.busy}
    func go(_ target:Page){
        guard !busy else{return}
        if target != .usb{disk.leave()}
        chooseMachine=false;options=false;page=target
        if target == .check { check.receiveOutputs() }
    }
    func begin(){
        let q=current
        if q.running{q.stop();return}
        guard page != .usb,!q.items.isEmpty else{return}
        if page == .convert && !q.manual && q.device.isEmpty{chooseMachine=true;return}
        if !q.scan && q.executableCount==0,let last=q.items.last(where:{!$0.output.isEmpty}){
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:last.output)]);return
        }
        q.begin()
    }
}
struct MachinePicker:View {
    let names:[String]
    let select:(String)->Void
    @State private var search=""
    @FocusState private var focus:Bool
    var filtered:[String]{names.filter{search.isEmpty || $0.localizedCaseInsensitiveContains(search)}}
    var body:some View{
        VStack(alignment:.leading,spacing:12){
            Text("选择演出设备").font(.title3.bold())
            TextField("查找型号",text:$search).focused($focus).textFieldStyle(.roundedBorder)
              .onSubmit{if let name=filtered.first{select(name)}}
            ScrollView {
                VStack(spacing:0){
                    if filtered.isEmpty { Text(names.isEmpty ? "机型列表无法加载" : "未找到匹配的机型").foregroundStyle(.secondary).padding(.vertical,12) }
                    ForEach(filtered,id:\.self){name in
                        Button{select(name)}label:{
                            Text(name).frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,9).contentShape(Rectangle())
                        }.buttonStyle(.borderless)
                        Divider()
                    }
                }
            }.frame(height:252)
        }.padding(18).frame(width:342).onAppear{focus=true}
    }
}
struct Wave:View{
    let values:[Float],tint:Color
    var body:some View{
        Canvas{ctx,size in
            guard !values.isEmpty else{return}
            var path=Path();let n=max(1,Int(size.width/3))
            for i in 0..<n{
                let a=i*values.count/n,b=min(values.count,max(a+1,(i+1)*values.count/n))
                let h=max(1,CGFloat(values[a..<b].max() ?? 0)*size.height*0.48)
                let x=CGFloat(i)*size.width/CGFloat(n)
                path.move(to:CGPoint(x:x,y:size.height/2-h));path.addLine(to:CGPoint(x:x,y:size.height/2+h))
            }
            ctx.stroke(path,with:.color(tint),lineWidth:1.5)
        }.frame(height:62).accessibilityLabel("波形预览")
    }
}
struct Inspector:View{
    @ObservedObject var q:QueueModel
    @ObservedObject var state:StudioState
    let item:Item, skin:Skin
    @State private var expanded=false
    func entry(_ label:String,_ value:String)->some View{
        Group{if !value.isEmpty{
            HStack(alignment:.firstTextBaseline){Text(label).font(.callout).foregroundColor(skin.dim);Spacer(minLength:10)
                Text(value).monospacedDigit().lineLimit(2).multilineTextAlignment(.trailing).textSelection(.enabled).help(value)}
        }}
    }
    var body:some View{
        ScrollView{
            VStack(alignment:.leading,spacing:15){
                HStack{Text(q.scan ? "检测结果":"曲目详情").font(.headline);Spacer()
                    Button{q.detail=false}label:{Image(systemName:"xmark")}.buttonStyle(.borderless).help("收起详情").accessibilityLabel("收起详情")}
                if !q.scan {
                    if let image=q.artwork{
                        Image(nsImage:image).resizable().scaledToFit().frame(height:150).clipShape(UIShape.artwork).frame(maxWidth:.infinity)
                    }
                    Text(item.title).font(.title2.bold()).textSelection(.enabled)
                    Text(item.artist).foregroundColor(skin.dim)
                    if !q.peaks.isEmpty{Wave(values:q.peaks,tint:skin.mark)}
                    Divider()
                    entry("专辑",item.meta?.Album ?? "");entry("厂牌",item.meta?.Label ?? "")
                    entry("发行日期",item.meta?.ReleaseDate ?? "");entry("制作",item.meta?.Producer ?? "")
                    entry("源文件",item.url.lastPathComponent);entry("音频",item.codec+" · "+item.spec)
                    entry("时长",item.duration);Divider()
                    Text(item.output.isEmpty ? "输出建议":"输出结果").bold()
                    Text(q.advice(item)).textSelection(.enabled)
                    if !item.note.isEmpty && item.output.isEmpty{Text(item.note).foregroundColor(skin.danger)}
                    if let warning=item.meta?.Warning,!warning.isEmpty{
                        Text(warning).foregroundColor(skin.danger)
                    }
                    if !item.output.isEmpty {
                        Button("在访达中显示"){NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:item.output)])}
                    }
                }else{
                    Text(item.name).foregroundColor(skin.dim).lineLimit(3)
                    Text(item.brief?.title ?? item.state).font(.title3.bold())
                    if let b=item.brief{
                        if !b.next.isEmpty{Text(b.next)}
                        DisclosureGroup("高级详情",isExpanded:$expanded){
                            Text(b.advanced).textSelection(.enabled).foregroundColor(skin.dim).lineSpacing(4).frame(maxWidth:.infinity,alignment:.leading)
                        }
                    }else if !item.note.isEmpty{Text(item.note)}
                }
            }.padding(20).frame(maxWidth:.infinity,alignment:.topLeading)
        }.frame(width:284).background(skin.sub)
    }
}
struct PlaylistRow:View,Equatable{
    static func == (lhs: Self, rhs: Self) -> Bool {
        let a = lhs.item, b = rhs.item
        return lhs.selected == rhs.selected && lhs.held == rhs.held && lhs.scan == rhs.scan &&
            lhs.width == rhs.width && lhs.plan == rhs.plan && lhs.skin.dark == rhs.skin.dark &&
            a.id == b.id && a.url == b.url && a.alias == b.alias && a.meta == b.meta &&
            a.image === b.image && a.state == b.state && a.note == b.note && a.output == b.output &&
            a.brief?.title == b.brief?.title
    }
    let item:Item, skin:Skin, plan:String
    let scan:Bool,selected:Bool,held:Bool
    let width:CGFloat
    var label:String {held ? "需核对":item.state=="成功" ? "已完成":item.state=="等待" ? (scan ? "待检测":"待转换"):item.state}
    var body:some View{
        HStack(spacing:12){
            if let img=item.image{
                Image(nsImage:img).resizable().scaledToFill().frame(width:40,height:40).clipShape(UIShape.artwork)
            }else{Text(item.url.pathExtension.uppercased().prefix(4)).font(.system(size:10,weight:.medium,design:.monospaced)).foregroundStyle(skin.dim).frame(width:40,height:40).background(skin.chrome,in:UIShape.artwork)}
            VStack(alignment:.leading,spacing:4){
                Text(scan ? item.name:item.title).font(.system(size:14,weight:.medium)).lineLimit(1)
                Text(scan ? item.brief?.title ?? item.note:item.artist).font(.system(size:12)).lineLimit(1).foregroundColor(skin.dim)
            }.frame(maxWidth:.infinity,alignment:.leading)
            if !scan && width>510 {
                VStack(alignment:.leading,spacing:3){Text(item.codec).font(.system(size:12,design:.monospaced));Text(item.spec).font(.caption).foregroundColor(skin.dim)}.frame(width:106,alignment:.leading)
                if width>675{Text(item.duration).monospacedDigit().frame(width:52)}
            }
            if !scan{Text(plan == label ? "" : plan).font(.system(size:12)).lineLimit(1).frame(width:84)}
            Text(label).font(.system(size:12)).foregroundColor(item.state=="成功" || label=="未见异常" ? skin.mark:
                held || item.state=="失败" || item.state=="需复核" ? skin.danger:skin.dim).frame(width:76,alignment:.leading)
        }.padding(.horizontal,18).frame(height:62)
         .background(selected ? skin.selected:skin.base)
         .overlay(alignment:.leading){if selected{Rectangle().fill(skin.mark).frame(width:3)}}
         .overlay(alignment:.bottom){Rectangle().fill(skin.line).frame(height:0.5)}
         .contentShape(Rectangle()).help(item.url.path)
    }
}
struct AudioPanel:View {
    @State private var targeted = false
    @ObservedObject var state:StudioState
    @ObservedObject var q:QueueModel
    @Environment(\.colorScheme) var scheme
    @FocusState var searchFocus:Bool
    var skin:Skin{Skin(scheme)}
    var allDone:Bool{!q.scan && !q.items.isEmpty && q.executableCount==0 && q.items.contains{!$0.output.isEmpty}}
    var actionTitle:String{
        if q.running{return "停止"}
        if q.scan{return q.pendingChecks || q.items.isEmpty ? "开始检测":"重新检测"}
        if allDone{return "打开结果"}
        if !q.manual && q.device.isEmpty && !q.items.isEmpty{return "选择机器"}
        return q.executableCount>0 ? "转换 \(q.executableCount) 首":"开始转换"
    }
    var canStart:Bool{q.running || (!q.items.isEmpty && (q.scan || allDone || (!q.manual && q.device.isEmpty) || q.executableCount>0))}
    var profile:String{q.manual ? modeLabels[q.mode]:q.profiles.first{$0.id==q.device}?.label ?? "选择机器"}
    func top(_ narrow:Bool)->some View{
        HStack(spacing:13){
            Text("队列").font(.headline)
            Text(String(q.items.count)).monospacedDigit().foregroundColor(skin.dim)
            Spacer()
            if q.scan && q.hasRecentOutputs {
                Button("恢复最近成品") { q.receiveOutputs(restore: true) }
                    .help("追加最近一次成功转换的成品，不会自动检测")
            }
            Button{q.addFiles()}label:{Label("添加文件",systemImage:"square.and.arrow.down")}

            Button("移出"){q.clear(false)}.disabled(q.selected==nil)
            Menu{
                if !q.scan{
                    Button("修改输出名"){q.rename()}.disabled(q.selected==nil)
                }else{Button(q.review ? "显示全部":"只看需复核"){q.review.toggle();q.selected=q.visible.first?.id}}
                Button("清空队列"){q.clear(true)}
            }label:{Image(systemName:"ellipsis")}.menuStyle(.borderlessButton).fixedSize()
            Button{if narrow && q.detail && !q.forceDetail{q.forceDetail=true}else{q.detail.toggle();q.forceDetail=q.detail}}label:{Image(systemName:"sidebar.right")}.help("详情")
        }.buttonStyle(.borderless).disabled(q.running).padding(.horizontal,20).frame(height:58)
    }
    var empty:some View{
        VStack(spacing:15){
            if q.items.isEmpty{
                Weave(page:q.scan ? .check:.convert,skin:skin)
                Text(q.scan ? "把音频拖到这里":"把音乐拖到这里").font(.system(size:24,weight:.semibold))
                Text(q.scan ? "分段检查频谱、位深和文件完整性":"FLAC   ·   WAV   ·   AIFF   ·   MP3   ·   M4A").font(.system(size:12,design:.monospaced)).foregroundColor(skin.dim)
                HStack(spacing:12){
                    Button{q.addFiles()}label:{Label("添加文件",systemImage:"plus")}
                        .buttonStyle(.borderedProminent).controlSize(.large)
                    if q.scan && q.hasRecentOutputs {
                        Button("恢复最近成品") { q.receiveOutputs(restore: true) }.controlSize(.large)
                    }
                }.padding(.top,9).disabled(q.running)
            }else{Text("没有符合条件的曲目").foregroundColor(skin.dim)}
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    func row(_ item:Item,_ width:CGFloat)->some View{
        PlaylistRow(item:item,skin:skin,plan:q.plan(item),scan:q.scan,selected:item.id==q.selected,
            held:!q.scan && !q.device.isEmpty && !q.canRun(item) && item.state=="等待",width:width)
         .equatable().id(item.id).onTapGesture{q.selected=item.id;searchFocus=false}
         .accessibilityElement(children:.combine).accessibilityAddTraits(item.id==q.selected ? .isSelected : []).accessibilityAction{q.selected=item.id}
    }
    func playlist(_ width:CGFloat)->some View{
        let visible=q.visible
        return VStack(spacing:0){
            if !q.items.isEmpty{top(width<940);Divider()}
            if visible.isEmpty{empty}else{
                ScrollViewReader{proxy in
                    ScrollView(.vertical){
                        if visible.count<=48 {
                            VStack(spacing:0){ForEach(visible){item in row(item,width)}}
                        }else{
                            LazyVStack(spacing:0){ForEach(visible){item in row(item,width)}}
                        }
                    }.frame(maxWidth:.infinity,maxHeight:.infinity)
                     .focusable()
                     .onMoveCommand{direction in
                        if direction == .up || direction == .down {
                            let index=visible.firstIndex{$0.id==q.selected} ?? 0
                            let i=min(visible.count-1,max(0,index+(direction == .down ? 1 : -1)))
                            q.selected=visible[i].id;proxy.scrollTo(visible[i].id)
                        }
                     }
                }
            }
            if !q.items.isEmpty{
                Divider()
                HStack{
                    Text("共 \(q.items.count) 首")
                    if q.scan{Text("需复核 \(q.items.filter{$0.state=="需复核"}.count)")}
                    else{Text("待转换 \(q.executableCount)    ·    已完成 \(q.items.filter{$0.state=="成功"}.count)")}
                    Spacer();Text(q.progress).lineLimit(1).truncationMode(.middle).help(q.progress)
                }.font(.callout).monospacedDigit().foregroundColor(skin.dim).padding(.horizontal,18).frame(height:34)
            }
        }
        .contentShape(Rectangle())
        .overlay { if targeted && !q.running { RoundedRectangle(cornerRadius:12).stroke(skin.mark,lineWidth:2).padding(7).allowsHitTesting(false) } }
        .dropDestination(for:URL.self){urls,_ in
            guard !q.running else { return false }
            Task { @MainActor in _ = await state.downloads.receive(urls,q) }
            return true
        } isTargeted:{targeted=$0}
    }
    var bottom:some View{
        HStack(spacing:20){
            if q.scan{
                Text(q.items.isEmpty && q.hasRecentOutputs ? q.progress : "点击检测按钮后开始筛查，结果仅供参考。")
                    .foregroundColor(skin.dim).lineLimit(2)
                Spacer()
            }else{
                VStack(alignment:.leading,spacing:5){
                    Text("保存到  ·  重名自动编号").font(.caption).foregroundColor(skin.dim)
                    HStack{
                        Image(systemName:"folder")
                        Button(q.destination?.path ?? "选择文件夹"){if let url=q.destination{NSWorkspace.shared.open(url)}}.buttonStyle(.plain).lineLimit(1).truncationMode(.middle)
                        Spacer();Button("更改"){q.choose()}.buttonStyle(.borderless)
                    }
                }.disabled(q.running)
                Divider().frame(height:40)
                VStack(alignment:.leading,spacing:5){
                    Text("输出格式与设备").foregroundColor(skin.dim).font(.caption)
                    HStack{
                        Button{state.chooseMachine.toggle()}label:{HStack { Text(profile).lineLimit(1); Spacer(minLength: 2); Image(systemName:"chevron.down").font(.caption) }.frame(minHeight:22)}
                           .buttonStyle(.bordered).frame(maxWidth:156,alignment:.leading).popover(isPresented:$state.chooseMachine){
                              MachinePicker(names:q.profiles.map(\.label)){name in
                                if let id=q.profiles.first(where:{$0.label==name})?.id{q.manual=false;q.device=id};state.chooseMachine=false
                              }
                           }
                        Button{state.options.toggle()}label:{Image(systemName:"gearshape")}.buttonStyle(.bordered).help("高级选项").accessibilityLabel("高级选项")
                        .popover(isPresented:$state.options){
                            VStack(alignment:.leading,spacing:16){
                                Text("输出选项").font(.headline)
                                Toggle("手动指定格式",isOn:$q.manual)
                                if q.manual{
                                    Picker("格式",selection:$q.mode){ForEach(modes.indices,id:\.self){i in Text(modeLabels[i]).tag(i)}}
                                    Picker("采样率",selection:$q.rate){ForEach(rates,id:\.self){v in Text(v=="keep" ? "跟随源文件":v+" Hz").tag(v)}}
                                }
                                Toggle("保留子目录结构",isOn:$q.preserve)
                                if q.lastReport != nil {
                                    Button("查看报告") {
                                        guard !q.running, let file = q.lastReport else { return }
                                        NSWorkspace.shared.activateFileViewerSelecting([file])
                                    }
                                }
                            }.padding(18).frame(width:310)
                        }
                    }
                }.frame(width:236).disabled(q.running)
            }
            Button{state.begin()}label:{Text(actionTitle).frame(minWidth:104)}
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(!canStart)
        }.padding(.horizontal,22).frame(height:84).background(skin.chrome)
         .overlay(alignment:.topLeading){if q.running && q.batchSize>0{ProgressView(value:Double(q.complete),total:Double(q.batchSize)).progressViewStyle(.linear).tint(skin.mark)}}
    }
    var body:some View{
        VStack(spacing:0){
            SourceBar(source:state.downloads,q:q)
            Divider()
            GeometryReader{geo in
                let showDetail=q.detail && q.current != nil && (geo.size.width>=940 || q.forceDetail)
                HStack(spacing:0){
                    playlist(geo.size.width-(showDetail ? 285:0))
                    if showDetail,let item=q.current{Divider();Inspector(q:q,state:state,item:item,skin:skin).id(item.id)}
                }
            }
            Divider();bottom
        }.background(skin.base)
        .searchable(text:$q.filter,placement:.toolbarPrincipal,prompt:"查找曲目或艺人")
        .searchFocused($searchFocus)
        .onChange(of:state.focusSearch){ searchFocus=true}
        .onChange(of:q.filter){ if !q.visible.contains(where:{$0.id==q.selected}){q.selected=q.visible.first?.id}}
        .task(id:"\(q.selected?.uuidString ?? "")-\(q.running)"){await q.preview()}
        .onDeleteCommand{if !searchFocus && !q.running && !(NSApp.keyWindow?.firstResponder is NSTextView){q.clear(false)}}
    }
}

// Decorative print. No audio data or playback state is represented.
struct Weave: View {
    let page:Page
    let skin:Skin
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.controlActiveState) private var activity
    @AppStorage("PauseEmptyArt") private var paused = false

    var body: some View {
        PrintSurface(page:page,dark:skin.dark,moving:!reduced && !paused && activity == .key)
            .frame(width:page == .usb ? 214:296,height:page == .usb ? 76:118)
            .accessibilityHidden(true).allowsHitTesting(false)
    }
}

private struct PrintSurface:NSViewRepresentable {
    let page:Page
    let dark:Bool
    let moving:Bool
    func makeNSView(context:Context) -> PrintView {PrintView(frame:.zero)}
    func updateNSView(_ view:PrintView,context:Context) {
        view.set(page:page,dark:dark,moving:moving)
    }
    static func dismantleNSView(_ view:PrintView,coordinator:()) {view.detach()}
}

// Cached alpha planes; the compositor interpolates fractional transforms.
// No display timer, audio callbacks or per-frame SwiftUI layout.
final class PrintView:NSView {
    private var page:Page = .convert
    private var dark = false
    private var moving = false
    private var planes = [CALayer]()
    private var playing = false
    private var rate = 0
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        if let window {
            for name in [NSWindow.didChangeOcclusionStateNotification,NSWindow.didChangeScreenNotification,
                         NSWindow.didBecomeKeyNotification,NSWindow.didResignKeyNotification] {
                NotificationCenter.default.addObserver(self,selector:#selector(sync),name:name,object:window)
            }
        }
        sync()
    }
    func detach() {
        moving = false
        sync()
        NotificationCenter.default.removeObserver(self)
    }
    func set(page:Page,dark:Bool,moving:Bool) {
        self.moving = moving
        if self.page != page || self.dark != dark || planes.isEmpty {
            self.page = page; self.dark = dark
            wantsLayer = true
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            planes.forEach { $0.removeFromSuperlayer() }
            planes = (0..<3).map { index in
                let plane = CALayer()
                plane.contentsScale = 2
                plane.contents = render(index)
                plane.contentsGravity = .resize
                plane.minificationFilter = .linear
                plane.magnificationFilter = .linear
                layer?.addSublayer(plane)
                return plane
            }
            CATransaction.commit()
            needsLayout = true
            playing = false
        }
        sync()
    }
    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for plane in planes {
            plane.bounds = bounds
            plane.position = CGPoint(x:bounds.midX,y:bounds.midY)
        }
        CATransaction.commit()
    }
    @objc private func sync() {
        let active = moving && window?.isKeyWindow == true && window?.occlusionState.contains(.visible) == true
        let hz = min(120,max(1,window?.screen?.maximumFramesPerSecond ?? 60))
        guard active != playing || rate != hz else {return}
        rate = hz
        playing = active
        for (i,plane) in planes.enumerated() {
            plane.removeAnimation(forKey:"drift")
            guard active else {continue}
            let drift = CAKeyframeAnimation(keyPath:"transform")
            drift.duration = 9
            drift.repeatCount = .infinity
            drift.calculationMode = .linear
            let maxRate = Float(hz)
            drift.preferredFrameRateRange = CAFrameRateRange(minimum:min(60,maxRate),maximum:maxRate,preferred:maxRate)
            drift.values = (0...120).map { step -> NSValue in
                let t = 2 * Double.pi * Double(step) / 120
                let z = Double(i-1)
                let x = (page == .usb ? 2.4 : 4.2)*sin(t + z*0.52)
                let y = (page == .usb ? 1.3 : 3.1)*z*sin(t)
                return NSValue(caTransform3D:CATransform3DMakeTranslation(x,y,0))
            }
            plane.add(drift,forKey:"drift")
        }
    }
    private func render(_ index:Int) -> CGImage? {
        let w = page == .usb ? 214 : 296, h = page == .usb ? 76 : 118
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:w*2,pixelsHigh:h*2,
            bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,
            bytesPerRow:0,bitsPerPixel:0) else {return nil}
        bitmap.size = NSSize(width:w,height:h)
        guard let context = NSGraphicsContext(bitmapImageRep:bitmap) else {return nil}
        NSGraphicsContext.saveGraphicsState()
        defer {NSGraphicsContext.restoreGraphicsState()}
        NSGraphicsContext.current = context
        let ink = dark ? NSColor(srgbRed:0.9,green:0.91,blue:0.86,alpha:1) : NSColor(srgbRed:0.16,green:0.19,blue:0.16,alpha:1)
        let accent = dark ? NSColor(srgbRed:0.77,green:0.93,blue:0.47,alpha:1) : NSColor(srgbRed:0.23,green:0.39,blue:0,alpha:1)
        let glyphs = Array(page == .check ? ".:+=#%" : page == .usb ? ".:/=+x" : ".:+=x#")
        let font = NSFont.monospacedSystemFont(ofSize:page == .usb ? 8:9,weight:.medium)
        let columns = page == .usb ? 36 : 51
        for i in 0..<columns {
            let u = Double(i)/Double(columns-1)
            let envelope = pow(max(0,sin(u * .pi)),0.65)
            for j in 0..<4 {
                let row = index*4+j
                let v = Double(row)/11 - 0.5
                var x = Double(w)/2 + (u-0.5)*268
                var y = Double(h)/2
                var shade:Double
                switch page {
                case .convert:
                    let phase = u * .pi * 2
                    x += 16*v
                    y += 52*v + 26*sin(phase+v*2.5-0.45)*(0.5+envelope*0.5)
                    shade = (0.52+0.48*cos(phase+v*3))*envelope
                case .check:
                    if i%9 == 8 {continue}
                    x += 13*v
                    y += (32+44*envelope)*v + 11*sin(u*2 * .pi + v*2)
                    shade = (0.52+0.48*cos((u+v*0.26)*5 * .pi))*envelope
                case .usb:
                    if i%9 == 8 {continue}
                    x = 109+(u-0.5)*182 + 20*v
                    y += 42*v - Double(i/9)*4 + 6
                    shade = (0.53+0.47*cos(u*4 * .pi+v*3))*envelope
                }
                let level = min(5,Int(1.1*envelope + shade*4.7))
                let spot = (row == 1 && i == columns-14) || (row == 10 && i == 11)
                let alpha = (0.16+0.66*envelope)*(0.55+shade*0.38)
                let color = spot ? accent.withAlphaComponent(0.82) : ink.withAlphaComponent(alpha)
                let glyph = spot ? "+" : String(glyphs[level])
                glyph.draw(at:NSPoint(x:x-2.7,y:Double(h)-y-5.5),withAttributes:[.font:font,.foregroundColor:color])
            }
        }
        return bitmap.cgImage
    }
}

struct SectionTitle: View {
    let index:String
    let title:String
    @Environment(\.colorScheme) var scheme
    var body: some View {
        HStack(spacing:12) {
            Text(index).font(.system(size:12,weight:.semibold,design:.monospaced))
                .foregroundStyle(Skin(scheme).mark).accessibilityHidden(true)
            Text(title).font(.system(size:17,weight:.semibold))
        }.fixedSize().accessibilityAddTraits(.isHeader)
    }
}

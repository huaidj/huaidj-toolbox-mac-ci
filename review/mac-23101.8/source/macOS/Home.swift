import Foundation
import SwiftUI
import AppKit

@MainActor final class AppDelegate:NSObject,NSApplicationDelegate{
    weak var ui:StudioState?
    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply{
        if let value=ui,value.busy{NSSound.beep();return .terminateCancel}
        return .terminateNow
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool{!(ui?.busy ?? false)}
}
private struct PageNavigation: View {
    @ObservedObject var state: StudioState

    var body: some View {
        Picker("功能", selection: Binding(get: { state.page }, set: { state.go($0) })) {
            ForEach(Page.allCases) { page in
                Text(page.name).tag(page).help(page.name)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.regular)
        .accessibilityLabel("功能")
        .disabled(state.busy)
        .fixedSize()
    }
}

struct Studio:View{
    @ObservedObject var state:StudioState
    @ObservedObject var a:QueueModel
    @ObservedObject var q:QueueModel
    @ObservedObject var media:DiskModel
    init(_ value:StudioState){state=value;a=value.convert;q=value.check;media=value.disk}
    var body:some View{
        Group{
            switch state.page{
            case .convert:AudioPanel(state:state,q:a)
            case .check:AudioPanel(state:state,q:q)
            case .usb:DiskPanel(state:state,disk:media)
            }
        }
        .navigationTitle(state.page.name)
        .toolbar(removing:.title)
        .toolbar{
            ToolbarItem(placement:.navigation){
                PageNavigation(state: state)
            }
            ToolbarItem(placement:.primaryAction){
                if case .available(_) = state.updateStatus, !state.updateBusy {
                    UpdateMenu(ui:state,convert:a,check:q,disk:media)
                }
                Button{state.light.toggle()}label:{Image(systemName:"circle.lefthalf.filled")}.help("切换日夜模式").accessibilityLabel("切换日夜模式")
            }
        }
        .frame(minWidth:844,minHeight:540).preferredColorScheme(state.light ? .light:.dark)
        .onOpenURL { state.receiveFinder($0) }
        .alert("暂时无法打开版本说明", isPresented: $state.notesUnavailable) {
            Button("前往官网") { Task { await state.openOfficialSite() } }
                .disabled(state.updateBusy || state.openingWebsite)
            Button("取消", role: .cancel) {}
        } message: {
            Text("请稍后重试，或前往坏 DJ 官网查看工具箱的发布状态。")
        }
        .background(WindowBinding(block:state.busy))
    }
}
struct WindowBinding:NSViewRepresentable{
    let block:Bool
    func makeNSView(context:Context)->NSView{NSView()}
    func updateNSView(_ view:NSView,context:Context){
        DispatchQueue.main.async{view.window?.standardWindowButton(.closeButton)?.isEnabled = !block}
    }
}
struct ToolboxCommands:Commands {
    @AppStorage("PauseEmptyArt") var pause = false
    @ObservedObject var ui:StudioState
    @ObservedObject var convert:QueueModel
    @ObservedObject var check:QueueModel
    @ObservedObject var disk:DiskModel
    var body:some Commands{
        CommandGroup(after: .appInfo) {
            UpdateMenu(ui:ui,convert:convert,check:check,disk:disk)
        }
        CommandGroup(replacing:.newItem){
            Button("添加文件…"){ui.current.addFiles()}.keyboardShortcut("o").disabled(ui.busy || ui.page == .usb)
            Button("选择下载文件夹…"){ui.downloads.choose(ui.current)}.keyboardShortcut("o",modifiers:[.command,.shift]).disabled(ui.busy || ui.page == .usb)
            Button("查找"){ui.focusSearch.toggle()}.keyboardShortcut("f").disabled(ui.page == .usb)
        }
        CommandMenu("坏DJ转换工具箱"){
            Button("坏DJ转换工具箱  ·  © 2026 坏DJ"){}.disabled(true)
            Button("音频转换"){ui.go(.convert)}.keyboardShortcut("1",modifiers:.option).disabled(ui.busy)
            Button("音质检测"){ui.go(.check)}.keyboardShortcut("2",modifiers:.option).disabled(ui.busy)
            Button("U 盘工具"){ui.go(.usb)}.keyboardShortcut("3",modifiers:.option).disabled(ui.busy)
            Divider()
            Button("修改输出名称…"){convert.rename()}.keyboardShortcut("r",modifiers:[.command,.shift]).disabled(ui.page != .convert || ui.busy || convert.selected==nil)
            Button(ui.current.running ? "停止":"开始"){ui.begin()}.keyboardShortcut(.return,modifiers:.command).disabled(ui.page == .usb || ui.current.items.isEmpty)
            Toggle("暂停空白页动效",isOn:$pause)
            Button("显示或收起详情"){ui.current.detail.toggle()}.keyboardShortcut("i").disabled(ui.page == .usb)
        }
    }
}
#if !QA
@main struct ToolboxApp:App{
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject var state:StudioState
    init(){
        // Headless health probe for the installed update gate: exit before constructing any UI /
        // StudioState, reading/writing user data, creating networks or opening windows.
        if UpdateHealthProbe.isRequested(){ exit(UpdateHealthProbe.run()) }
        _state=StateObject(wrappedValue:StudioState())
    }
    var body:some Scene{
        Window("音频转换",id:"studio"){
            Studio(state).onAppear{
                delegate.ui=state
                // Startup recovery for the manual update gate: rehydrates state and surfaces any
                // pending rollback/forward-repair decision. Never applies automatically.
                state.prepareSecureUpdatesOnLaunch()
            }
                .task(id: [state.automaticUpdates, state.includePreview]) { await state.watchUpdates() }
        }.defaultSize(width:1180,height:754).windowToolbarStyle(.unified)
         .commands{ToolboxCommands(ui:state,convert:state.convert,check:state.check,disk:state.disk)}
    }
}
#endif

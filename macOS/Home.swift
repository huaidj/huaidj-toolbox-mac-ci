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
struct Studio:View{
    @ObservedObject var state:StudioState
    @ObservedObject var a:QueueModel
    @ObservedObject var q:QueueModel
    @ObservedObject var media:DiskModel
    @Environment(\.colorScheme) var scheme
    init(_ value:StudioState){state=value;a=value.convert;q=value.check;media=value.disk}
    var body:some View{
        Group{
            switch state.page{
            case .convert:AudioPanel(state:state,q:a)
            case .check:AudioPanel(state:state,q:q)
            case .usb:DiskPanel(state:state,disk:media)
            }
        }
        .toolbar{
            ToolbarItem(placement:.navigation){
                HStack(spacing:6){
                    Skin(scheme).art("toolbox",23)
                    ForEach(Page.allCases){page in
                        Button{state.go(page)}label:{
                            Text(page.name).font(.system(size:13,weight:.medium)).padding(.horizontal,10).padding(.vertical,6)
                            .foregroundColor(page==state.page ? Skin(scheme).mark:.primary)
                            .background(page==state.page ? Skin(scheme).selected:Color.clear,in:RoundedRectangle(cornerRadius:6))
                        }.buttonStyle(.plain).disabled(state.busy)
                    }
                }
            }
            ToolbarItem(placement:.primaryAction){
                if case .available(_) = state.updateStatus, !state.updateBusy {
                    UpdateMenu(ui:state,convert:a,check:q,disk:media)
                }
                Button{state.light.toggle()}label:{Image(systemName:"circle.lefthalf.filled")}.help("切换日夜模式")
            }
        }
        .frame(minWidth:844,minHeight:540).preferredColorScheme(state.light ? .light:.dark)
        .onOpenURL{url in
            if url.isFileURL && !state.busy{
                if state.page == .usb{state.go(.convert)}
                state.current.add([url])
            }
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
    @ObservedObject var ui:StudioState
    @ObservedObject var convert:QueueModel
    @ObservedObject var check:QueueModel
    @ObservedObject var disk:DiskModel
    var body:some Commands{
        CommandGroup(after: .appInfo) {
            UpdateMenu(ui:ui,convert:convert,check:check,disk:disk)
        }
        CommandGroup(replacing:.newItem){
            Button("添加文件…"){ui.current.addPanel(false)}.keyboardShortcut("o").disabled(ui.busy || ui.page == .usb)
            Button("添加文件夹…"){ui.current.addPanel(true)}.keyboardShortcut("o",modifiers:[.command,.shift]).disabled(ui.busy || ui.page == .usb)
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
            Button("显示或收起详情"){ui.current.detail.toggle()}.keyboardShortcut("i").disabled(ui.page == .usb)
        }
    }
}
#if !QA
@main struct ToolboxApp:App{
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject var state=StudioState()
    var body:some Scene{
        Window("坏DJ转换工具箱",id:"studio"){
            Studio(state).onAppear{delegate.ui=state}
                .task(id: [state.automaticUpdates, state.includePreview]) { await state.watchUpdates() }
        }.defaultSize(width:1180,height:754).windowToolbarStyle(.unified)
         .commands{ToolboxCommands(ui:state,convert:state.convert,check:state.check,disk:state.disk)}
    }
}
#endif

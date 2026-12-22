import Foundation
import SwiftUI
import AppKit

struct MigrationSheet:View{
    @ObservedObject var q:QueueModel
    let item:Item
    @Environment(\.dismiss) var dismiss
    @State private var approved=false
    @State private var ticket=""
    @State private var saving=false
    @State private var status=""
    @State private var notes=""
    @State private var picture:NSImage?
    @State private var pictureName=""
    @State private var root:URL?
    func run(_ commit:Bool)async{
        guard !saving, let dest=root, !commit || (approved && !ticket.isEmpty) else{return}
        saving=true;defer{saving=false;approved=false}
        let key=ticket;ticket=""
        status=commit ? "正在核对原件并另存…":"正在读取附件…"
        do{
            let cmd=commit ? "--migration-commit":"--migration-preview"
            let (rc,data)=try await q.invoke("HuaiDJ",[cmd,item.url.path,dest.path],preview:true,line:commit ? "confirm "+key:nil)
            guard let result=try JSONSerialization.jsonObject(with:data) as? [String:Any] else{throw CocoaError(.fileReadCorruptFile)}
            guard rc==0 else{status=result["error"] as? String ?? "未能迁移。";picture=nil;notes="";return}
            if commit {
                guard result["state"] as? String=="已迁移" else{throw CocoaError(.fileReadCorruptFile)}
                status="已核实并另存 WAV 和 AIFF。原文件未改动。";return
            }
            guard let p=result["preview"] as? [String:Any],let image=result["image"] as? String,let jpeg=Data(base64Encoded:image),
                  let img=NSImage(data:jpeg),let t=result["ticket"] as? String else{throw CocoaError(.fileReadCorruptFile)}
            picture=img;pictureName=result["pictureName"] as? String ?? ""
            var rows=[item.title,item.artist]
            for (field,value) in ((p["notes"] as? [String:String]) ?? [:]).sorted(by:{$0.key<$1.key}){rows.append(field+"　"+value)}
            let old=p["existing"] as? [String:Any]
            let before=old?["ratings"] as? [[Any]] ?? []
            let after=p["importRatings"] as? [[Any]] ?? []
            for x in before+after where x.count==3{rows.append("评分 \(x[1]) / 255　播放 \(x[2]) 次")}
            let counts=(old?["count"] as? [Int] ?? [])+(p["importCount"] as? [Int] ?? [])
            for x in counts{rows.append("播放计数 \(x)")}
            notes=rows.joined(separator:"\n")+"\n\n另存至　"+(result["target"] as? String ?? "")
            ticket=t;status="仅确认后另存。WAV 附图，AIFF 内嵌照片。"
        }catch{status="无法核对，请检查本地文件和输出目录。";picture=nil;notes=""}
    }
    var body:some View{
        VStack(alignment:.leading,spacing:16){
            Text("核对旧附件").font(.title2.bold())
            Divider()
            HStack(alignment:.top,spacing:24){
                VStack{
                    if let image=picture{Image(nsImage:image).resizable().scaledToFit().frame(width:180,height:180);Text(pictureName).lineLimit(2)}
                }.frame(width:184)
                VStack(alignment:.leading,spacing:14){
                    Text(item.name).bold()
                    ScrollView{Text(notes).lineSpacing(5).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)}.frame(height:186)
                    Text(status).foregroundStyle(.secondary)
                    Toggle("已核对照片和资料，确认属于这首音频",isOn:$approved).disabled(saving || ticket.isEmpty)
                }
            }
            Divider()
            HStack{
                Button("输出位置"){q.choose();root=q.destination;Task{await run(false)}}.disabled(saving)
                Spacer()
                Button("重新核对"){Task{await run(false)}}.disabled(saving)
                Button("返回转换"){dismiss()}.keyboardShortcut(.cancelAction).disabled(saving)
                Button("确认迁移"){Task{await run(true)}}.buttonStyle(MainButton()).disabled(!approved || ticket.isEmpty || saving)
            }
        }.padding(22).frame(width:700).interactiveDismissDisabled(saving)
         .task{root=q.destination;await run(false)}
    }
}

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
        CommandGroup(replacing:.newItem){
            Button("添加文件…"){ui.current.addPanel(false)}.keyboardShortcut("o").disabled(ui.busy || ui.page == .usb)
            Button("添加文件夹…"){ui.current.addPanel(true)}.keyboardShortcut("o",modifiers:[.command,.shift]).disabled(ui.busy || ui.page == .usb)
            Button("查找"){ui.focusSearch.toggle()}.keyboardShortcut("f").disabled(ui.page == .usb || ui.review)
        }
        CommandMenu("工具箱"){
            Button("转换"){ui.go(.convert)}.keyboardShortcut("1",modifiers:.option).disabled(ui.busy)
            Button("音质检测"){ui.go(.check)}.keyboardShortcut("2",modifiers:.option).disabled(ui.busy)
            Button("U 盘管理"){ui.go(.usb)}.keyboardShortcut("3",modifiers:.option).disabled(ui.busy)
            Divider()
            Button("修改输出名称…"){convert.rename()}.keyboardShortcut("r",modifiers:[.command,.shift]).disabled(ui.page != .convert || ui.busy || convert.selected==nil)
            Button("核对旧附件…"){ui.review=true}.keyboardShortcut("m",modifiers:[.command,.shift]).disabled(ui.page != .convert || ui.busy || convert.current?.url.pathExtension.lowercased() != "wav")
            Button(ui.current.running ? "停止":"开始"){ui.begin()}.keyboardShortcut(.return,modifiers:.command).disabled(ui.page == .usb || ui.review || ui.current.items.isEmpty)
            Button("显示或收起详情"){ui.current.detail.toggle()}.keyboardShortcut("i").disabled(ui.page == .usb || ui.review)
        }
    }
}
#if !QA
@main struct ToolboxApp:App{
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject var state=StudioState()
    var body:some Scene{
        Window("坏DJ",id:"studio"){
            Studio(state).onAppear{delegate.ui=state}
        }.defaultSize(width:1180,height:754).windowToolbarStyle(.unified)
         .commands{ToolboxCommands(ui:state,convert:state.convert,check:state.check,disk:state.disk)}
    }
}
#endif

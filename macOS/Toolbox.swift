import SwiftUI
import AppKit
import Foundation
import UniformTypeIdentifiers

struct Skin {
    let dark:Bool
    init(_ s:ColorScheme){dark=s == .dark}
    private func tone(_ d:Int,_ l:Int)->Color{
        let n=dark ? d:l
        return Color(red:Double((n>>16)&255)/255,green:Double((n>>8)&255)/255,blue:Double(n&255)/255)
    }
    var base:Color{tone(0x151719,0xf3f1ea)}
    var sub:Color{tone(0x191b1e,0xf9f8f3)}
    var chrome:Color{tone(0x101214,0xedebe4)}
    var line:Color{tone(0x303338,0xcecdc4)}
    var dim:Color{tone(0xa2a8ae,0x585e59)}
    var mark:Color{tone(0xb6ff3b,0x3a6300)}
    var danger:Color{tone(0xffba91,0x8e360b)}
    var selected:Color{tone(0x282f29,0xe2ead5)}
    func art(_ name:String,_ size:CGFloat=16)->some View{
        let folder=dark ? "night":"day"
        let image=Bundle.main.url(forResource:name,withExtension:"png",subdirectory:"Art/"+folder).flatMap{NSImage(contentsOf:$0)}
        return Image(nsImage:image ?? NSImage(size:NSSize(width:1,height:1))).resizable().scaledToFit().frame(width:size,height:size)
    }
}
struct MainButton:ButtonStyle{
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration: Configuration)->some View {
        configuration.label.font(.system(size:14,weight:.semibold)).foregroundColor(Color(red:0.03,green:0.04,blue:0.03))
            .padding(.horizontal,22).frame(minWidth:138,minHeight:40)
            .background(Color(red:182/255,green:1,blue:59/255),in:RoundedRectangle(cornerRadius:7))
            .opacity(!enabled ? 0.42:configuration.isPressed ? 0.72:1)
    }
}
enum Page:Int,CaseIterable,Identifiable {
    case convert=1,check,usb
    var id:Int{rawValue}
    var name:String{switch self{case .convert:return "音频转换";case .check:return "音质检测";case .usb:return "U 盘工具"}}
}
@MainActor final class StudioState:ObservableObject {
    let convert=QueueModel(false),check=QueueModel(true)
    let disk=DiskModel()
    let updater = UpdateCoordinator()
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
            Text("选择机器").font(.headline)
            TextField("查找型号",text:$search).focused($focus).textFieldStyle(.roundedBorder)
              .onSubmit{if let name=filtered.first{select(name)}}
            ScrollView {
                VStack(spacing:0){
                    ForEach(filtered,id:\.self){name in
                        Button{select(name)}label:{
                            Text(name).frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,9).contentShape(Rectangle())
                        }.buttonStyle(.plain)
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
            HStack(alignment:.firstTextBaseline){Text(label).foregroundColor(skin.dim);Spacer(minLength:10)
                Text(value).lineLimit(2).multilineTextAlignment(.trailing).textSelection(.enabled).help(value)}
        }}
    }
    var body:some View{
        ScrollView{
            VStack(alignment:.leading,spacing:12){
                HStack{Text(q.scan ? "检测结果":"曲目详情").font(.headline);Spacer()
                    Button{q.detail=false}label:{Image(systemName:"xmark")}.buttonStyle(.plain).help("收起详情")}
                if !q.scan {
                    if let image=q.artwork{
                        Image(nsImage:image).resizable().scaledToFit().frame(height:150).clipShape(RoundedRectangle(cornerRadius:7)).frame(maxWidth:.infinity)
                    }
                    Text(item.title).font(.title3.bold()).multilineTextAlignment(.center).frame(maxWidth:.infinity)
                    Text(item.artist).foregroundColor(skin.dim).frame(maxWidth:.infinity)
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
struct PlaylistRow:View{
    let item:Item, skin:Skin, plan:String
    let scan:Bool,selected:Bool,held:Bool
    let width:CGFloat
    var label:String {held ? "需核对":item.state=="成功" ? "已完成":item.state=="等待" ? (scan ? "待检测":"待转换"):item.state}
    var body:some View{
        HStack(spacing:12){
            if let img=item.image{
                Image(nsImage:img).resizable().scaledToFill().frame(width:40,height:40).clipShape(RoundedRectangle(cornerRadius:4))
            }else{skin.art(scan ? "waveform":"queue",19).frame(width:40,height:40).background(skin.chrome,in:RoundedRectangle(cornerRadius:5))}
            VStack(alignment:.leading,spacing:4){
                Text(scan ? item.name:item.title).font(.system(size:14,weight:.medium)).lineLimit(1)
                Text(scan ? item.brief?.title ?? item.note:item.artist).font(.system(size:12)).lineLimit(1).foregroundColor(skin.dim)
            }.frame(maxWidth:.infinity,alignment:.leading)
            if !scan && width>510 {
                VStack(alignment:.leading,spacing:3){Text(item.codec);Text(item.spec).font(.caption).foregroundColor(skin.dim)}.frame(width:106,alignment:.leading)
                if width>675{Text(item.duration).monospacedDigit().frame(width:52)}
            }
            if !scan{Text(plan).font(.system(size:12)).lineLimit(1).frame(width:84)}
            Text(label).font(.system(size:12)).foregroundColor(item.state=="成功" || label=="未见异常" ? skin.mark:
                held || item.state=="失败" || item.state=="需复核" ? skin.danger:skin.dim).frame(width:76,alignment:.leading)
        }.padding(.horizontal,18).frame(height:66)
         .background(selected ? skin.selected:skin.base)
         .overlay(alignment:.leading){if selected{Rectangle().fill(skin.mark).frame(width:3)}}
         .overlay(alignment:.bottom){Rectangle().fill(skin.line).frame(height:0.5)}
         .contentShape(Rectangle()).help(item.url.path)
    }
}
struct AudioPanel:View {
    @ObservedObject var state:StudioState
    @ObservedObject var q:QueueModel
    @Environment(\.colorScheme) var scheme
    @FocusState var searchFocus:Bool
    var skin:Skin{Skin(scheme)}
    var allDone:Bool{!q.scan && !q.items.isEmpty && q.executableCount==0 && q.items.contains{!$0.output.isEmpty}}
    var actionTitle:String{
        if q.running{return "停止"}
        if q.scan{return q.items.contains{$0.brief != nil} ? "重新检测":"开始检测"}
        if allDone{return "打开结果"}
        if !q.manual && q.device.isEmpty && !q.items.isEmpty{return "选择机器"}
        return q.executableCount>0 ? "转换 \(q.executableCount) 首":"开始转换"
    }
    var canStart:Bool{q.running || (!q.items.isEmpty && (q.scan || allDone || (!q.manual && q.device.isEmpty) || q.executableCount>0))}
    var profile:String{q.manual ? modeLabels[q.mode]:q.profiles.first{$0.id==q.device}?.label ?? "选择机器"}
    func top(_ narrow:Bool)->some View{
        HStack(spacing:13){
            Text(q.scan ? "音质检测":"转换队列").font(.system(size:17,weight:.semibold))
            Text(String(q.items.count)).foregroundColor(skin.dim)
            Spacer()
            if q.scan{Button("带入转换队列"){q.add(state.convert.items.map(\.url))}.disabled(state.convert.items.isEmpty)}
            Button{q.addPanel(false)}label:{Label("添加文件",systemImage:"square.and.arrow.down")}
            Button{q.addPanel(true)}label:{Label("文件夹",systemImage:"folder")}
            Button("移出"){q.clear(false)}.disabled(q.selected==nil)
            Menu{
                if !q.scan{
                    Button("修改输出名"){q.rename()}.disabled(q.selected==nil)
                }else{Button(q.review ? "显示全部":"只看需复核"){q.review.toggle();q.selected=q.visible.first?.id}}
                Button("清空队列"){q.clear(true)}
            }label:{Image(systemName:"ellipsis")}.menuStyle(.borderlessButton).fixedSize()
            Button{if narrow && q.detail && !q.forceDetail{q.forceDetail=true}else{q.detail.toggle();q.forceDetail=q.detail}}label:{Image(systemName:"sidebar.right")}.help("详情")
        }.buttonStyle(.plain).disabled(q.running).padding(.horizontal,20).frame(height:58)
    }
    var empty:some View{
        VStack(spacing:15){
            if q.items.isEmpty{
                if q.scan{skin.art("waveform",54)}else{skin.art("sleeve",224).frame(height:150).padding(.vertical,6)}
                Text(q.scan ? "把音频拖到这里":"把音乐拖到这里").font(.system(size:21,weight:.semibold))
                Text(q.scan ? "分段检查频谱、位深和文件完整性":"FLAC   ·   WAV   ·   AIFF   ·   MP3   ·   M4A").foregroundColor(skin.dim)
                HStack(spacing:12){
                    Button("＋ 添加文件"){q.addPanel(false)}.buttonStyle(MainButton())
                    Button{q.addPanel(true)}label:{Label("添加文件夹",systemImage:"folder").padding(.horizontal,15).frame(height:38)}
                        .buttonStyle(.plain).background(skin.sub,in:RoundedRectangle(cornerRadius:7))
                }.padding(.top,9).disabled(q.running)
            }else{Text("没有符合条件的曲目").foregroundColor(skin.dim)}
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    func row(_ item:Item,_ width:CGFloat)->some View{
        PlaylistRow(item:item,skin:skin,plan:q.plan(item),scan:q.scan,selected:item.id==q.selected,
            held:!q.scan && !q.device.isEmpty && !q.canRun(item) && item.state=="等待",width:width)
         .id(item.id).onTapGesture{q.selected=item.id;searchFocus=false}
         .accessibilityElement(children:.combine).accessibilityAction{q.selected=item.id}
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
                }.font(.caption).foregroundColor(skin.dim).padding(.horizontal,16).frame(height:34)
            }
        }
        .dropDestination(for:URL.self){urls,_ in guard !q.running else{return false};q.add(urls);return true}
    }
    var bottom:some View{
        HStack(spacing:20){
            if q.scan{
                Text("检测用于筛查，无法证明音源真伪。").foregroundColor(skin.dim);Spacer()
            }else{
                VStack(alignment:.leading,spacing:5){
                    Text("输出位置  ·  重名自动编号").font(.caption).foregroundColor(skin.dim)
                    HStack{
                        Image(systemName:"folder")
                        Button(q.destination?.path ?? "选择文件夹"){if let url=q.destination{NSWorkspace.shared.open(url)}}.buttonStyle(.plain).lineLimit(1).truncationMode(.middle)
                        Spacer();Button("更改"){q.choose()}.buttonStyle(.plain)
                    }
                }.disabled(q.running)
                Divider().frame(height:40)
                VStack(alignment:.leading,spacing:5){
                    Text("输出方案").foregroundColor(skin.dim).font(.caption)
                    HStack{
                        Button{state.chooseMachine.toggle()}label:{Text(profile).lineLimit(1);Image(systemName:"chevron.down").font(.caption)}
                           .buttonStyle(.plain).frame(maxWidth:156,alignment:.leading).popover(isPresented:$state.chooseMachine){
                              MachinePicker(names:q.profiles.map(\.label)){name in
                                if let id=q.profiles.first(where:{$0.label==name})?.id{q.manual=false;q.device=id};state.chooseMachine=false
                              }
                           }
                        Button{state.options.toggle()}label:{Label("高级选项",systemImage:"gearshape")}.buttonStyle(.plain)
                        .popover(isPresented:$state.options){
                            VStack(alignment:.leading,spacing:16){
                                Toggle("手动指定格式",isOn:$q.manual)
                                if q.manual{
                                    Picker("格式",selection:$q.mode){ForEach(modes.indices,id:\.self){i in Text(modeLabels[i]).tag(i)}}
                                    Picker("采样率",selection:$q.rate){ForEach(rates,id:\.self){v in Text(v=="keep" ? "跟随源文件":v+" Hz").tag(v)}}
                                }
                                Toggle("保留子目录结构",isOn:$q.preserve)
                                if let file=q.lastReport{Button("查看报告"){NSWorkspace.shared.activateFileViewerSelecting([file])}}
                            }.padding(18).frame(width:310)
                        }
                    }
                }.frame(width:236).disabled(q.running)
            }
            Button(actionTitle){state.begin()}.buttonStyle(MainButton()).disabled(!canStart)
        }.padding(.horizontal,22).frame(height:80).background(skin.chrome)
         .overlay(alignment:.topLeading){if q.running && q.batchSize>0{ProgressView(value:Double(q.complete),total:Double(q.batchSize)).progressViewStyle(.linear).tint(skin.mark)}}
    }
    var body:some View{
        VStack(spacing:0){
            GeometryReader{geo in
                let showDetail=q.detail && q.current != nil && (geo.size.width>=940 || q.forceDetail)
                HStack(spacing:0){
                    playlist(geo.size.width-(showDetail ? 285:0))
                    if showDetail,let item=q.current{Divider();Inspector(q:q,state:state,item:item,skin:skin).id(item.id)}
                }
            }
            Divider();bottom
        }.background(skin.base)
        .toolbar{ToolbarItem(placement:.principal){
            TextField("查找曲目或艺人",text:$q.filter).textFieldStyle(.roundedBorder).frame(width:215).focused($searchFocus)
        }}
        .onChange(of:state.focusSearch){_ in searchFocus=true}
        .onChange(of:q.filter){_ in if !q.visible.contains(where:{$0.id==q.selected}){q.selected=q.visible.first?.id}}
        .task(id:"\(q.selected?.uuidString ?? "")-\(q.running)"){await q.preview()}
        .onDeleteCommand{if !searchFocus && !q.running && !(NSApp.keyWindow?.firstResponder is NSTextView){q.clear(false)}}
    }
}

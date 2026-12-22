import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct Item: Identifiable {
    let id = UUID()
    let url: URL
    let relative: String
    var alias = ""
    var state = "等待"
    var note = ""
    var output = ""
    var name:String { alias.isEmpty ? url.lastPathComponent : alias }
}

struct Profile: Decodable { let id: String; let label: String }
struct Catalog: Decodable { let devices: [Profile] }
let modes = ["Aiff24","Aiff16","Wav24","Wav16","Flac","Mp3","M4a"]
let modeLabels = ["AIFF 24 位","AIFF 16 位","WAV 24 位","WAV 16 位","FLAC","MP3 320 kbps","M4A 256 kbps"]
let rates = ["keep","44100","48000","88200","96000"]

@MainActor
final class QueueModel: ObservableObject {
    @Published var items = [Item]()
    @Published var selected:UUID?
    @Published var running = false
    @Published var progress = "等待添加文件"
    @Published var review = false
    @Published var device = "XdjRx2"
    @Published var manual = false
    @Published var mode = 0
    @Published var rate = "keep"
    @Published var preserve = true
    @Published var destination:URL?
    @Published var planned = ""
    let scan:Bool
    var halted = false
    var stdin:Pipe?
    var child: Process?
    var report:URL?
    var active = Set<UUID>()
    var current:Item? { items.first{ $0.id == selected } }
    var visible:[Item] { review ? items.filter{ ["需复核","无法判断"].contains($0.state) } : items }
    let profiles:[Profile]
    init(_ scan:Bool) {
        self.scan=scan
        let u=Bundle.main.resourceURL!.appendingPathComponent("devices.json")
        profiles=(try? JSONDecoder().decode(Catalog.self,from:Data(contentsOf:u)))?.devices ?? []
    }
    static func tool(_ name:String)->URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/"+name)
    }
    func addPanel(_ folders:Bool) {
        guard !running else {return}
        let p=NSOpenPanel();p.canChooseFiles = !folders;p.canChooseDirectories=folders;p.allowsMultipleSelection=true
        if p.runModal() == .OK { add(p.urls) }
    }
    func add(_ urls:[URL]) {
        guard !running else{return}
        let limit=scan ? 500 : 10000
        let exts=Set(["aiff","aif","wav","mp3","m4a","flac","aac","opus","ogg"]+(scan ? [] : ["wma"]))
        var seen=Set(items.map{$0.url.path})
        let original=items.count
        running=true;halted=false;review=false;progress="正在添加…"
        Task {
            var count=0,skipped=0
            func one(_ u:URL,_ relative:String) {
                let key=u.standardizedFileURL.path
                guard u.isFileURL,exts.contains(u.pathExtension.lowercased()),!seen.contains(key),
                  let v=try? u.resourceValues(forKeys:[.isSymbolicLinkKey,.isRegularFileKey,.volumeIsLocalKey]),
                  v.isSymbolicLink != true,v.isRegularFile == true,v.volumeIsLocal != false else{skipped+=1;return}
                seen.insert(key);items.append(Item(url:u.standardizedFileURL,relative:relative))
            }
            for u in urls {
                if items.count>=limit || halted {break}
                guard u.isFileURL else{skipped+=1;continue}
                let attr=try? u.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey,.volumeIsLocalKey])
                if attr?.isSymbolicLink == true || attr?.volumeIsLocal == false {skipped+=1;continue}
                if attr?.isDirectory == true {
                    guard let it=FileManager.default.enumerator(at:u,includingPropertiesForKeys:[.isRegularFileKey,.isDirectoryKey,.isSymbolicLinkKey],options:[.skipsHiddenFiles,.skipsPackageDescendants]) else{skipped+=1;continue}
                    while let f=it.nextObject() as? URL {
                        if items.count>=limit || halted {break}
                        count+=1
                        if count%64==0{await Task.yield()}
                        let v=try? f.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
                        if v?.isSymbolicLink == true {it.skipDescendants();continue}
                        if v?.isDirectory == true {continue}
                        let rel=f.deletingLastPathComponent().pathComponents.dropFirst(u.pathComponents.count).joined(separator:"/")
                        one(f,rel)
                    }
                } else {one(u,"");count+=1;if count%64==0{await Task.yield()}}
            }
            if selected==nil {selected=items.first?.id}
            progress="添加 \(items.count-original) 首 · 跳过 \(skipped) 项"+(items.count>=limit ? " · 已达到 \(limit) 首上限":"")
            running=false
        }
    }
    func choose(){
        let p=NSOpenPanel();p.canChooseFiles=false;p.canChooseDirectories=true;p.canCreateDirectories=true
        if p.runModal() == .OK { destination=p.url?.resolvingSymlinksInPath() }
    }
    func rename() {
        guard !running,let i=items.firstIndex(where:{$0.id==selected}), items[i].state != "成功" else{return}
        let a=NSAlert();a.messageText="改输出名";a.informativeText="不含扩展名，原文件不变。"
        let t=NSTextField(frame:NSRect(x:0,y:0,width:330,height:25))
        t.stringValue=items[i].alias.isEmpty ? items[i].url.deletingPathExtension().lastPathComponent : items[i].alias
        a.accessoryView=t;a.addButton(withTitle:"确定");a.addButton(withTitle:"取消");a.window.initialFirstResponder=t
        guard a.runModal() == .alertFirstButtonReturn else{return}
        let s=t.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !s.isEmpty,!s.hasSuffix("."),!s.contains("/"),!s.contains("\\"),!s.contains(":") else{progress="文件名不可用";return}
        items[i].alias=s
    }
    func clear(_ all:Bool){
        guard !running else{return}
        let id=selected
        if all {items.removeAll();review=false}else{items.removeAll{$0.id==id}}
        selected=visible.first?.id;progress="剩余 \(items.count) 首"
    }
    func stop(){halted=true;try? stdin?.fileHandleForWriting.close();progress="正在停止…"}
    func invoke(_ name:String,_ args:[String],preview:Bool=false) async throws -> (Int32,Data) {
        let proc=Process(),pipe=Pipe(),input=Pipe()
        proc.executableURL=Self.tool(name);proc.arguments=args;proc.standardOutput=pipe
        proc.standardError=FileHandle.nullDevice;proc.standardInput=input
        try proc.run()
        if !preview {child=proc;stdin=input}
        defer{if !preview{child=nil;stdin=nil}}
        let watchdog=Task {try? await Task.sleep(nanoseconds:1_020_000_000_000);if !Task.isCancelled && proc.isRunning {proc.terminate()}}
        defer{watchdog.cancel()}
        return await withCheckedContinuation{ cont in
            DispatchQueue.global(qos:.utility).async{
                let data=pipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit();cont.resume(returning:(proc.terminationStatus,data))
            }
        }
    }
    func preview() async {
        planned=""
        guard !scan,!manual,!running,let u=current?.url else{return}
        let id=device
        do{
            try await Task.sleep(nanoseconds:350_000_000);try Task.checkCancellation()
            let (_,data)=try await invoke("HuaiDJ",["--preview",u.path,id],preview:true)
            if !Task.isCancelled && !running && current?.url==u && device==id {planned=String(decoding:data,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)}
        }catch{}
    }
    func begin(retry:Bool=false){
        guard !running,!items.isEmpty else{return}
        if !scan && destination==nil{choose();if destination==nil{return}}
        let indexes=items.indices.filter{scan || (retry ? items[$0].state=="失败" : ["等待","取消"].contains(items[$0].state))}
        guard !indexes.isEmpty else{progress="没有待处理的文件";return}
        let previous=items
        let dir=destination
        running=true;halted=false;review=false;planned=""
        Task {
            var total=0,rows=[[String:Any]]()
            defer {running=false}
            for i in indexes {
                if halted{break}
                let item=items[i]
                items[i].state=scan ? "检测中":"转换中";progress="\(total+1) / \(indexes.count)   \(item.name)"
                do {
                    if scan {
                        let (rc,data)=try await invoke("tools/huaidj-check",["--inspect-gui",item.url.path])
                        if halted || rc==3{items[i]=item;break}
                        let vals=try JSONDecoder().decode([String].self,from:data)
                        guard rc==0,vals.count==5 else{throw CocoaError(.fileReadCorruptFile)}
                        items[i].state=vals[0];items[i].note=vals.dropFirst().joined(separator:"\n")
                    } else if let dir=dir {
                        let target=preserve && !item.relative.isEmpty ? dir.appendingPathComponent(item.relative) : dir
                        let args=manual ? ["--convert",item.url.path,target.path,modes[mode],rate] : ["--device",item.url.path,target.path,device]
                        let (_,data)=try await invoke("HuaiDJ",["--queued",item.alias]+args)
                        guard let result=try JSONSerialization.jsonObject(with:data)as? [String:Any],
                          let status=result["Status"] as? String else{throw CocoaError(.fileReadCorruptFile)}
                        rows.append(result);items[i].state=status;items[i].note=result["Message"] as? String ?? ""
                        items[i].output=result["OutputPath"] as? String ?? ""
                    }
                } catch {
                    items[i].state=scan ? "无法判断":"失败";items[i].note=error.localizedDescription
                    if !scan{rows.append(["SourcePath":item.url.path,"Status":"失败","Message":error.localizedDescription])}
                }
                total+=1
            }
            if scan && halted && previous.contains(where:{$0.state != "等待"}) {items=previous}
            progress=(halted ? "已停止":"已完成")+"   \(total) / \(indexes.count)"
            if scan {progress+="   需复核 \(items.filter{$0.state=="需复核"}.count)   无法判断 \(items.filter{$0.state=="无法判断"}.count)"}
            if !scan,let dir=dir,!rows.isEmpty {
                let url=dir.appendingPathComponent("HuaiDJ-\(UUID().uuidString).json")
                do {
                    let good=rows.filter{$0["Status"] as? String=="成功"}.count
                    let bad=rows.filter{$0["Status"] as? String=="失败"}.count
                    let json:[String:Any]=["schema":"huaidj.converter.report.4","items":rows,"attempted":rows.count,"success":good,"failed":bad,"cancelled":rows.count-good-bad,"utc":ISO8601DateFormatter().string(from:Date())]
                    try JSONSerialization.data(withJSONObject:json,options:.prettyPrinted).write(to:url,options:.withoutOverwriting)
                    report=url;progress+="   成功 \(good)   失败 \(bad)"
                } catch {progress+="   报告未保存"}
            }
        }
    }
}


struct Panel: View {
    @ObservedObject var q: QueueModel
    @Environment(\.colorScheme) var scheme
    private let lime=Color(red:182/255,green:1,blue:59/255)
    var body: some View {
        VStack(spacing:12) {
            HStack {
                Button("＋ 添加文件"){q.addPanel(false)}.keyboardShortcut("o").disabled(q.running)
                Button("添加文件夹"){q.addPanel(true)}.disabled(q.running)
                Spacer()
                Text("\(q.items.count) 首").foregroundStyle(.secondary)
                if q.scan {Toggle("只看需复核",isOn:$q.review).toggleStyle(.button).disabled(q.running)}
                else {Button("改名"){q.rename()}.keyboardShortcut(KeyEquivalent(Character(UnicodeScalar(NSF2FunctionKey)!)),modifiers:[]).disabled(q.running||q.selected==nil)}
                Button("移除"){q.clear(false)}.disabled(q.running||q.selected==nil)
                Button("清空"){q.clear(true)}.disabled(q.running||q.items.isEmpty)
            }
            HStack(spacing:14){
                VStack(alignment:.leading){
                    List(q.visible,selection:$q.selected){ item in
                        HStack{Text(item.name).lineLimit(1).truncationMode(.middle);Spacer()
                            Text(item.state).fontWeight(.medium)
                        }.padding(.vertical,4).tag(item.id).help(item.url.path)
                    }.overlay{
                        if q.visible.isEmpty{Text(q.items.isEmpty ? "将音频文件或文件夹拖到这里":"暂无复核项").font(.title3.weight(.medium)).foregroundStyle(.secondary)}
                    }
                    .dropDestination(for:URL.self){urls,_ in
                        guard !q.running else{return false};q.add(urls);return true
                    }
                    Text(q.current?.note.isEmpty == false ? q.current!.note :
                         q.scan ? "分段检查位深和频谱，检测结果不能证明音源真伪。":"原件保留。旧版未绑定的标签和附图不会自动带入。")
                        .font(.callout).textSelection(.enabled).frame(maxWidth:.infinity,minHeight:92,alignment:.leading)
                }
                if !q.scan{
                    VStack(alignment:.leading,spacing:15){
                        Picker("",selection:$q.manual){
                            Text("设备快选").tag(false);Text("手动格式").tag(true)
                        }.labelsHidden().pickerStyle(.segmented)
                        if q.manual{
                            Picker("格式",selection:$q.mode){ForEach(modes.indices,id:\.self){i in Text(modeLabels[i]).tag(i)}}
                            Picker("采样率",selection:$q.rate){ForEach(rates,id:\.self){r in Text(r=="keep" ? "保留原采样率":r+" Hz").tag(r)}}
                            Text("升采样不能恢复已损失的声音细节。").font(.caption).foregroundStyle(.secondary)
                        }else{
                            Picker("设备",selection:$q.device){ForEach(q.profiles,id:\.id){d in Text(d.label).tag(d.id)}}
                            Text(q.planned.isEmpty ? "按设备兼容性选择，不自动提升规格。":q.planned).font(.callout)
                        }
                        Divider()
                        Text("保存到").fontWeight(.semibold)
                        Text(q.destination?.path ?? "开始前选择输出目录").lineLimit(3).truncationMode(.middle)
                        HStack{Button("选择目录"){q.choose()};Button("打开目录"){if let d=q.destination{NSWorkspace.shared.open(d)}}.disabled(q.destination==nil)}
                        Toggle("保留子目录结构",isOn:$q.preserve)
                        Spacer()
                        if let r=q.report{Button("查看报告"){NSWorkspace.shared.activateFileViewerSelecting([r])}}
                        Text("同名自动编号。批次报告包含本地路径。").font(.caption).foregroundStyle(.secondary)
                    }.disabled(q.running).padding(15).frame(width:268).background(scheme == .dark ? Color.white.opacity(0.06):Color.white.opacity(0.65))
                }
            }
            Divider()
            HStack{
                Text(q.progress).lineLimit(1).truncationMode(.middle)
                Spacer()
                if !q.scan{Button("重试失败"){q.begin(retry:true)}.disabled(q.running || !q.items.contains(where:{$0.state=="失败"}))}
                Button("停止"){q.stop()}.disabled(!q.running).keyboardShortcut(.escape,modifiers:[])
                Button(q.scan ? "开始检测":"开始转换"){q.begin()}.buttonStyle(.plain).foregroundColor(.black)
                    .fontWeight(.semibold).padding(.vertical,10).padding(.horizontal,24).background(lime)
                    .disabled(q.running || q.items.isEmpty).opacity(q.running || q.items.isEmpty ? 0.5 : 1).keyboardShortcut(.return,modifiers:.command)
            }
        }.padding(18)
        .task(id:"\(q.device)-\(q.selected?.uuidString ?? "")-\(q.manual)-\(q.running)"){await q.preview()}
    }
}
struct Home: View {
    @StateObject private var convert=QueueModel(false)
    @StateObject private var inspect=QueueModel(true)
    @State private var scan=false
    @Environment(\.colorScheme) var theme
    var body: some View {
        VStack(spacing:0){
            HStack{
                Image(nsImage:NSApplication.shared.applicationIconImage).resizable().frame(width:38,height:38)
                Text("坏DJ工具箱").font(.title2.bold()).foregroundColor(.white)
                Spacer()
                ForEach([false,true],id:\.self){p in
                    Button(p ? "真实音质快速检测":"转换"){scan=p}.buttonStyle(.plain).bold()
                        .padding(.horizontal,18).padding(.vertical,9)
                        .foregroundColor(scan==p ? .black:.white)
                        .background(scan==p ? Color(red:182/255,green:1,blue:59/255):.clear)
                        .keyboardShortcut(p ? "2":"1",modifiers:.option)
                }
            }.padding(.horizontal,18).padding(.vertical,9).background(Color(red:8/255,green:10/255,blue:8/255))
            if scan{Panel(q:inspect)}else{Panel(q:convert)}
        }.frame(minWidth:885,minHeight:565)
        .background(theme == .dark ? Color(red:8/255,green:10/255,blue:8/255):Color(red:243/255,green:241/255,blue:234/255))
        .onOpenURL{url in if url.isFileURL{(scan ? inspect:convert).add([url])}}
    }
}
#if !QA
@main struct HuaiDJApp: App {
    var body:some Scene{
        Window("坏DJ工具箱",id:"main"){Home()}.defaultSize(width:1040,height:645)
    }
}
#endif

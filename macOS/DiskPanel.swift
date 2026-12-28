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
extension DiskTicket:Identifiable{var id:UUID{nonce}}
@MainActor final class DiskModel:ObservableObject{
    @Published var target:DiskTarget?
    @Published var candidates=[DiskTarget]()
    @Published var action:MediaAction = .eject
    @Published var selected=Set<String>()
    @Published var advanced=false
    @Published var firmware=""
    @Published var software=""
    @Published var size=""
    @Published var linked=0
    @Published var status=""
    @Published var busy=false
    @Published var ticket:DiskTicket?
    @Published var live=false
    private(set) var gate=DiskGate(TemporaryDisk())
    private var expiry:Task<Void,Never>?
    private var generation=0
    var mark:String{gate.port.origin.label}
    var options:[LocalRule]?{MediaRules.options(selected,size,linked,firmware,software)}
    var eligible:Bool{
        if action == .eject{return true}
        guard target?.djFAT32Allowed==true else{return false}
        if selected.isEmpty{
            if linked>0{return Int64(linked)<4_294_967_296}
            if size.isEmpty{return true}
            guard let mib=Double(size),mib.isFinite,mib>0 else{return false}
            return ceil(mib*1_048_576)<4_294_967_296
        }
        return options?.first(where:{$0.filesystem=="fat32"})?.compatible==true
    }
    func invalidate(){
        if busy{return}
        generation+=1;expiry?.cancel();ticket=nil;gate.revoke()
    }
    func leave(){
        if busy{return}
        invalidate();target=nil;candidates=[];action = .eject;status=""
        live=false;gate=DiskGate(TemporaryDisk())
    }
    func toggleSource(){
        if busy{return}
        if live{leave();return}
        invalidate();target=nil;candidates=[];status="";action = .eject
        #if !QA
        gate=DiskGate(MacUSB());live=true
        #endif
    }
    func unplug(){
        guard live,!busy else{return}
        invalidate();target=nil;candidates=[];status="设备列表已改变，请重新查找。"
    }
    func refresh()async{
        if busy{return}
        invalidate();target=nil;candidates=[];busy=true;status="正在核对…";defer{busy=false}
        let host=gate.port
        do{
            candidates=try await Task.detached(priority:.utility){try host.list()}.value
            status=candidates.isEmpty ? "没有符合条件的单分区 USB 设备。":"请核对名称、容量和设备标识。"
        }catch{status="无法核实设备。请检查连接或在磁盘工具中查看。"}
    }
    func preview()async{
        guard !busy,let t=target,eligible else{return}
        invalidate();busy=true;status="正在核对…";defer{busy=false}
        let current=gate,op=action
        do{
            let next=try await Task.detached(priority:.utility){try current.preview(t,op)}.value
            ticket=next;status="等待确认"
            expiry=Task{try? await Task.sleep(nanoseconds:105_000_000_000)
                if !Task.isCancelled && !busy && ticket?.nonce==next.nonce{invalidate();status="预览已过期，请重新检查。"}
            }
        }catch let issue as DiskFault{status=issue.rawValue}
        catch{status="无法确认设备，请重新选择。"}
    }
    func apply(_ shown:DiskTicket,_ done:Bool,_ backup:Bool,_ code:String)async{
        guard !busy,ticket?.nonce==shown.nonce,shown.device==target,shown.action==action,shown.origin==gate.port.origin,eligible else{return}
        expiry?.cancel();ticket=nil;busy=true;status="正在核对并执行，请保持连接。";defer{busy=false}
        let current=gate
        do{
            let outcome=try await Task.detached(priority:.utility){try current.execute(shown,finish:done,backup:backup,code:code)}.value
            switch outcome{
            case .removed:status="macOS 已确认设备离线，可以拔出。"
            case .formatted:status="已读回 FAT32 和目标分区。"
            case .simulatedEject:status="模拟弹出完成。真实设备未操作。"
            case .simulatedFormat:status="模拟盘 FAT32 格式化完成，已读回双份 FAT 和根目录。"
            }
        }catch let issue as DiskFault{status=issue.rawValue}
        catch{status=DiskFault.uncertain.rawValue}
        target=nil;candidates=[]
    }
}
struct Confirmation:View{
    @ObservedObject var disk:DiskModel
    let shown:DiskTicket
    @State var done=false
    var format:Bool{shown.action == .format}
    var body:some View{
        VStack(alignment:.leading,spacing:16){
            Text(shown.origin.label).foregroundColor(shown.origin == .physical ? .orange:.secondary).bold()
            Text(shown.heading).font(.title2.bold())
            Text(shown.device.description).textSelection(.enabled)
            if format{
                Text("仅此分区   ·   \(shown.device.length) 字节   ·   单分区 MBR / FAT32 / 非引导")
                Text(shown.origin == .physical ? "此分区内的文件和曲库将全部清除，无法撤销。新卷名为 HUAIDJ。":"仅重新建立临时镜像的 FAT32 文件系统。").foregroundColor(.orange)
            }else{
                Text(shown.origin == .physical ? "整台设备及其挂载卷都会推出。系统未确认离线前请勿拔盘。":"模拟整台设备移除，不会向系统发送弹出请求。")
            }
            if format{
                Text("请先备份并结束传输。点下方按钮，即确认已核对这块盘并同意清空此分区。").foregroundColor(.secondary)
            }else{
                Toggle("我已确认传输结束，相关文件已关闭",isOn:$done)
            }
            HStack{
                Spacer()
                Button("取消"){disk.invalidate();disk.status="已取消，没有执行操作。"}.keyboardShortcut(.cancelAction)
                Button(format ? "清空并格式化为 FAT32":shown.button){Task{
                    await disk.apply(shown,format || done,format,format ? shown.phrase:"")
                }}.buttonStyle(.borderedProminent)
                    .tint(format ? .orange:.accentColor).disabled((!format && !done) || disk.busy)
            }
        }.frame(width:440).padding(24).interactiveDismissDisabled()
    }
}
struct DiskPanel:View{
    @ObservedObject var state:StudioState
    @ObservedObject var disk:DiskModel
    @Environment(\.colorScheme) var scheme
    @State private var picking=false
    var skin:Skin{Skin(scheme)}
    var exports:[Item]{state.convert.items.filter{$0.state=="成功" && $0.bytes>0}}
    var actionTitle:String{
        if disk.busy{return "处理中…"}
        if disk.candidates.isEmpty{return disk.live ? "查找真实 U 盘":"创建模拟盘"}
        if disk.target==nil{return "请选择设备"}
        if disk.action == .format{return "开始格式化"}
        return disk.live ? "检查设备":"检查模拟盘"
    }
    func useAudio(){
        let exact=["Cdj2000Nxs2":"cdj-2000nxs2","Cdj3000":"cdj-3000","XdjRx2":"xdj-rx2"]
        let matches=exports.compactMap{exact[$0.player]}
        disk.selected=matches.count==exports.count ? Set(matches):[]
        disk.linked=exports.map{$0.bytes}.max() ?? 0
        disk.size=String(format:"≈ %.3f",Double(disk.linked)/1048576);disk.firmware="";disk.software=""
        disk.status="已带入 \(exports.count) 首，最大 \(disk.linked) 字节。请核对机型。"
    }
    var formatOptions:some View{
        VStack(alignment:.leading,spacing:14){
            if let t=disk.target{
                if t.size > DiskTarget.djFAT32MaxBytes{
                    Text("超过 2 TB：DJ 用途只建议 exFAT。此工具不自动切换或格式化，请先确认碟机和固件。").foregroundColor(skin.danger)
                    DisclosureGroup("支持 exFAT 的碟机（按品牌）"){
                        VStack(alignment:.leading,spacing:6){
                            Text("AlphaTheta / Pioneer DJ：CDJ-3000X、CDJ-3000、CDJ-1500X、XDJ-AZ、XDJ-AN、XDJ-XZ、XDJ-RX3、OPUS-QUAD、OMNIS-DUO")
                            Text("Denon DJ：SC5000 / SC5000M PRIME、SC6000 / SC6000M PRIME、PRIME 2、PRIME 4 / 4+、PRIME GO、SC LIVE 2 / 4")
                            Text("Numark：Mixstream Pro、Mixstream Pro+、Mixstream Pro Go")
                            Text("RANE：SYSTEM ONE")
                        }.textSelection(.enabled)
                    }
                }else if !t.mbr{
                    Text("DJ 兼容模式需要单分区 MBR + FAT32。当前磁盘不是 MBR，本工具不会重分区。").foregroundColor(skin.danger)
                }else{
                    Text("默认 FAT32 · 非引导数据盘 · 保留现有分区，不缩容。")
                }
            }
            HStack{Text("演出设备").font(.headline);Spacer()
                if !exports.isEmpty{Button("带入已导出音频"){useAudio()}}
                Button(disk.advanced ? "收起高级选项":"高级选项"){disk.advanced.toggle()}
            }
            Button{
                picking=true
            }label:{
                HStack{Spacer();Text(disk.selected.isEmpty ? "选择机型（可选）":disk.selected.sorted().joined(separator:" / ").uppercased());Image(systemName:"chevron.down");Spacer()}.padding(10)
            }.buttonStyle(.plain).background(skin.sub,in:RoundedRectangle(cornerRadius:6))
             .popover(isPresented:$picking){
                MachinePicker(names:MediaRules.players.map{$0.uppercased()}){model in
                    disk.selected=[model.lowercased()];disk.firmware="";disk.status="";picking=false
                }
             }
            if disk.advanced{
                HStack{
                    TextField("最大单文件 MiB",text:Binding(get:{disk.size},set:{disk.linked=0;disk.size=$0}))
                    TextField("单机固件版本",text:$disk.firmware)
                    TextField("导出软件版本",text:$disk.software)
                    Menu("添加机型"){
                        ForEach(MediaRules.players,id:\.self){id in
                            Button(id.uppercased()){disk.selected.insert(id)}
                        }
                    }.frame(width:130)
                }
            }
            if !disk.selected.isEmpty{
                if let opts=disk.options{
                    ForEach(opts.filter{disk.advanced || $0.filesystem=="fat32"},id:\.filesystem){o in
                        Text((o.filesystem=="fat32" ? "FAT32":"exFAT")+"   "+(o.compatible ? "满足所填条件":o.reasons.joined(separator:" "))).foregroundColor(o.compatible ? skin.mark:skin.danger)
                    }
                }else{Text("请检查机型和高级选项中的输入。").foregroundColor(skin.danger)}
            }
        }
    }
    var body:some View{
        VStack(spacing:0){
            HStack(spacing:16){
                Text(disk.live ? "真实 U 盘":"模拟盘演练").font(.title3.bold())
                Button(disk.live ? "切换到模拟盘":"切换到真实 U 盘"){disk.toggleSource()}
                Spacer()
                Picker("操作",selection:$disk.action){ForEach(MediaAction.allCases,id:\.self){a in Text(a.rawValue).tag(a)}}.labelsHidden().pickerStyle(.segmented).frame(width:240)
            }.padding(20).disabled(disk.busy)
            Divider()
            ScrollView{
                VStack(alignment:.leading,spacing:20){
                    HStack(spacing:16){
                        skin.art("release",30)
                        VStack(alignment:.leading,spacing:6){
                            Text(disk.target?.name ?? (disk.live ? "未选择真实设备":"未选择模拟盘")).font(.title3.bold())
                            Text(disk.target?.description ?? disk.mark).foregroundColor(skin.dim)
                        }
                        Spacer()
                        if !disk.candidates.isEmpty{Button("刷新设备"){Task{await disk.refresh()}}}
                    }.padding(20).background(skin.sub,in:RoundedRectangle(cornerRadius:8))
                    if disk.target==nil{
                        ForEach(disk.candidates){t in
                            HStack{Text(t.description);Spacer();Button("选择此盘"){disk.target=t;disk.status=""}}
                        }
                    }
                    if disk.action == .format{formatOptions}
                    Text(disk.status).font(.headline).textSelection(.enabled)
                }.frame(maxWidth:960,alignment:.leading).padding(26).disabled(disk.busy)
            }
            Divider()
            HStack{
                Text(disk.live ? "只在系统确认安全移除后拔盘。":disk.mark).foregroundColor(skin.dim)
                Spacer()
                Button(actionTitle){
                    if disk.candidates.isEmpty{Task{await disk.refresh()}}
                    else{Task{await disk.preview()}}
                }.buttonStyle(MainButton()).disabled(disk.busy || state.convert.reading || (!disk.candidates.isEmpty && (disk.target==nil || !disk.eligible)))
            }.padding(.horizontal,22).frame(height:80).background(skin.chrome)
        }.background(skin.base)
        .sheet(item:$disk.ticket){Confirmation(disk:disk,shown:$0)}
        .onChange(of:disk.action){_ in disk.invalidate();disk.status=""}
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.didUnmountNotification)){_ in disk.unplug()}
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.didMountNotification)){_ in disk.unplug()}
    }
}

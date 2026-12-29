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
    let live=false
    private(set) var gate=DiskGate(TemporaryDisk())
    var planned:USBPlan?{target.flatMap{USBPlan($0)}}
    var format:USBFormat{planned?.format ?? .fat}
    private var expiry:Task<Void,Never>?
    private var generation=0
    var mark:String{gate.port.origin.label}
    var options:[LocalRule]?{MediaRules.options(selected,size,linked,firmware,software)}
    var fileFits: Bool {
        guard let plan=planned else { return false }
        if linked > 0 { return Int64(linked) <= plan.usableFileBytes }
        if size.isEmpty { return true }
        guard let mib=Double(size),mib.isFinite,mib>0 else { return false }
        let bytes = (mib*1_048_576).rounded(.up)
        return bytes > 0 && bytes <= Double(plan.usableFileBytes)
    }
    var eligible:Bool{
        guard target?.allowed == true else{return false}
        if action == .eject{return true}
        guard fileFits else{return false}
        if !selected.isEmpty{return options?.first(where:{$0.filesystem==format.rawValue.lowercased()})?.compatible==true}
        return true
    }
    func invalidate(){
        if busy{return}
        generation+=1;expiry?.cancel();ticket=nil;gate.revoke()
    }
    func leave(){
        if busy{return}
        invalidate();target=nil;candidates=[];action = .eject;status=""
    }
    func cancel(){
        invalidate();status="已取消，没有执行操作。"
    }
    func unplug(){
        generation+=1;expiry?.cancel();ticket=nil;gate.revoke()
        target=nil;candidates=[];status="设备列表已改变，请重新查找。"
    }
    func refresh()async{
        if busy{return}
        invalidate();target=nil;candidates=[];busy=true;status="正在核对…";defer{busy=false}
        let host=gate.port,stamp=generation
        do{
            let found=try await Task.detached(priority:.utility){try host.list()}.value
            guard stamp==generation else{return}
            candidates=found.filter{$0.allowed}
            status=candidates.isEmpty ? "没有符合条件的单分区 USB 设备。":"请核对名称、容量和设备标识。"
        }catch{status="无法核实设备。请检查连接或在磁盘工具中查看。"}
    }
    func preview()async{
        guard !busy,ticket==nil,let t=target,eligible else{return}
        invalidate();busy=true;status="正在核对…";defer{busy=false}
        let current=gate,op=action,stamp=generation
        do{
            let next=try await Task.detached(priority:.utility){try current.preview(t,op)}.value
            guard stamp==generation,t==target,op==action,eligible else{current.revoke();return}
            ticket=next;status="等待确认"
            expiry=Task{try? await Task.sleep(nanoseconds:105_000_000_000)
                if !Task.isCancelled && !busy && ticket?.nonce==next.nonce{invalidate();status="预览已过期，请重新检查。"}
            }
        }catch let issue as DiskFault{status=issue.rawValue}
        catch{status="无法确认设备，请重新选择。"}
    }
    func apply(_ shown:DiskTicket)async{
        guard !busy,ticket==shown else{return}
        guard shown.device==target,shown.action==action,shown.origin==gate.port.origin,
              shown.plan==(action == .format ? planned:nil),eligible else{cancel();return}
        expiry?.cancel();ticket=nil;busy=true;status="正在核对并执行，请保持连接。";defer{busy=false}
        let current=gate
        do{
            let outcome=try await Task.detached(priority:.utility){try current.execute(shown,confirmed:true)}.value
            switch outcome{
            case .removed:status="macOS 已确认设备离线，可以拔出。"
            case .formatted:status="已读回 FAT32 和目标分区。"
            case .simulatedEject:status="模拟弹出完成。真实设备未操作。"
            case .simulatedFormat:status="模拟完成，已读回分区表和文件系统元数据。"
            }
        }catch let issue as DiskFault{status=issue.rawValue}
        catch{status=DiskFault.uncertain.rawValue}
        target=nil;candidates=[]
    }
}
struct Confirmation:View{
    @ObservedObject var disk:DiskModel
    let shown:DiskTicket
    var body:some View{
        VStack(alignment:.leading,spacing:16){
            Text(shown.origin.label).foregroundColor(.secondary).bold()
            Text(shown.heading).font(.title2.bold())
            Text(shown.device.name+" · "+shown.device.whole+" · "+shown.device.part).textSelection(.enabled)
            Text(String(shown.device.size)+" 字节 · 逻辑扇区 "+String(shown.device.logicalSector)+" 字节")
            if let plan=shown.plan{
                Text(plan.label).font(.headline)
                Text("本次仅模拟清盘，不会操作真实设备。实际格式化会抹除设备上的全部资料，无法撤销。").foregroundColor(.orange)
            }else{Text("确认传输已结束后模拟弹出。")}
            HStack{
                Spacer()
                Button("取消"){disk.cancel()}.keyboardShortcut(.cancelAction)
                Button(shown.button){Task{await disk.apply(shown)}}.buttonStyle(.borderedProminent)
                    .tint(shown.plan != nil ? .orange:.accentColor).disabled(disk.busy)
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
        if disk.action == .format{return "开始"}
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
            if let plan=disk.planned{
                Text("自动选择 · "+plan.label).font(.headline)
                Text("单盘容量不超过 2 TB 选 FAT32，超过选 exFAT。请先核对播放器兼容性。").foregroundColor(skin.dim)
            }
            HStack{Text("演出设备").font(.headline);Spacer()
                if !exports.isEmpty{Button("带入已导出音频"){useAudio()}}
                Button(disk.advanced ? "收起高级选项":"高级选项"){disk.advanced.toggle()}
            }
            Button{
                picking=true
            }label:{
                HStack{Spacer();Text(disk.selected.isEmpty ? "选择机器":disk.selected.sorted().joined(separator:" / ").uppercased());Image(systemName:"chevron.down");Spacer()}.padding(10)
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
            if disk.target != nil && !disk.fileFits {
                Text("请输入正数 MiB。单个文件必须能放入模拟盘，FAT32 还要求小于 4 GiB。").foregroundColor(skin.danger)
            }else if !disk.selected.isEmpty{
                if let opts=disk.options{
                    ForEach(opts.filter{disk.advanced || $0.filesystem==disk.format.rawValue.lowercased()},id:\.filesystem){o in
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
                            HStack{Text(t.description+" · "+String(t.logicalSector)+" B/扇区");Spacer();Button("选择此盘"){disk.invalidate();disk.target=t;disk.status=""}}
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

    }
}

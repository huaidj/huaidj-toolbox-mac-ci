import Foundation
import AppKit

enum Origin:Equatable {case image, physical, fixture
    var label:String{
        switch self{
        case .image:return "模拟盘 · 不影响真实 U 盘"
        case .physical:return "真实 U 盘"
        case .fixture:return "仅测试 · 模拟盘 · 不影响真实 U 盘"
        }
    }
}
enum MediaAction:String,CaseIterable{case eject="安全弹出",format="快速格式化"}
struct DiskTarget:Equatable,Identifiable{
    let whole,part,volume,name,filesystem:String
    let size,length,offset:Int64
    let registry:UInt64
    let writable:Bool
    var mbr:Bool = true
    static let djFAT32MaxBytes:Int64 = 2_000_000_000_000
    var djFAT32Allowed:Bool{writable && mbr && size>0 && size<=Self.djFAT32MaxBytes && length>=67108864}
    var id:String{whole+"-"+part+"-"+String(registry)+"-"+volume}
    var description:String{name+"   ·   "+part+"   ·   "+String(format:"%.1f GB",Double(size)/1e9)+"   ·   "+filesystem}
    func samePartition(_ other:Self)->Bool{
        whole==other.whole && part==other.part && mbr==other.mbr && registry==other.registry && size==other.size && length==other.length && offset==other.offset
    }
    static func mock(_ capacity:Int64=1_000_000_000_000)->Self{
        Self(whole:"image",part:"image-s1",volume:"temporary",name:"临时镜像",filesystem:"FAT32",size:capacity,
             length:capacity-2097152,offset:1048576,registry:42,writable:true)
    }
}
enum DiskFault:String,Error{
    case changed="设备信息有变化，请重新查找。"
    case busy="设备仍在使用或无法确认空闲。请结束传输再试。"
    case refused="系统未同意，请关闭占用文件再试。"
    case uncertain="结果未确认。请勿拔盘或重复操作，先在磁盘工具中检查。"
    case restricted="找不到符合条件的单分区 USB 设备。"
    case denied="本次确认已失效，请重新预览。"
    case image="模拟盘不可用，请检查本机 APFS 临时目录。"
}
struct DiskTicket{
    let device:DiskTarget
    let origin:Origin
    let action:MediaAction
    let created:TimeInterval
    let nonce=UUID()
    var code:String{String(nonce.uuidString.prefix(4))}
    var phrase:String{"清空 "+device.part+" "+code}
    var heading:String{
        if action == .eject{return origin == .physical ? "请求弹出整台 USB 设备？":"模拟弹出整台设备？"}
        return "清空「"+device.name+"」并格式化为 FAT32？"
    }
    var button:String{
        if origin == .physical{return action == .eject ? "请求弹出":"清空并格式化"}
        return action == .eject ? "模拟弹出":"模拟格式化"
    }
}
enum DiskOutcome:Equatable{case simulatedEject,simulatedFormat,removed,formatted}
protocol DiskHost:AnyObject{
    var origin:Origin{get}
    func list()throws->[DiskTarget]
    func current(_ target:DiskTarget)throws->DiskTarget
    func idle(_ target:DiskTarget)throws
    func unmount(_ target:DiskTarget)throws
    func change(_ target:DiskTarget,_ action:MediaAction)throws
    func verify(_ target:DiskTarget,_ action:MediaAction)throws->Bool
}
final class TemporaryDisk:DiskHost{
    let origin=Origin.image
    func list()throws->[DiskTarget]{[.mock()]}
    func current(_ target:DiskTarget)throws->DiskTarget{target}
    func idle(_ target:DiskTarget)throws{}
    func unmount(_ target:DiskTarget)throws{}
    func change(_ target:DiskTarget,_ action:MediaAction)throws{
        if action == .format{
            var free:Int64=0;var cluster:Int32=0
            guard exercise_fat32(target.size,0,&free,&cluster)==0 && cluster==32768 && free>0 else{throw DiskFault.image}
        }
    }
    func verify(_ target:DiskTarget,_ action:MediaAction)throws->Bool{true}
}
final class DiskGate{
    let port:DiskHost
    private var pending:DiskTicket?
    private let lock=NSLock()
    private var uncertain=Set<UInt64>()
    init(_ port:DiskHost){self.port=port}
    func revoke(){lock.lock();pending=nil;lock.unlock()}
    func preview(_ target:DiskTarget,_ action:MediaAction)throws->DiskTicket{
        guard lock.try() else{throw DiskFault.busy}
        defer{lock.unlock()}
        pending=nil
        guard !uncertain.contains(target.registry),target.registry>0,
              action == .eject || target.djFAT32Allowed,
              try port.current(target)==target else{throw DiskFault.changed}
        let t=DiskTicket(device:target,origin:port.origin,action:action,created:ProcessInfo.processInfo.systemUptime)
        pending=t;return t
    }
    func execute(_ ticket:DiskTicket,finish:Bool,backup:Bool,code:String)throws->DiskOutcome{
        guard lock.try() else{throw DiskFault.busy}
        defer{lock.unlock()}
        let previous=pending;pending=nil
        let t=ticket.device,op=ticket.action
        func fresh()->Bool{
            let age=ProcessInfo.processInfo.systemUptime-ticket.created
            return age>=0 && age<105
        }
        guard previous?.nonce==ticket.nonce,previous?.device==t,previous?.action==op,
              ticket.origin==port.origin,fresh(),finish,op != .format || (backup && code==ticket.phrase && t.djFAT32Allowed) else{throw DiskFault.denied}
        guard try port.current(t)==t else{throw DiskFault.changed}
        try port.idle(t)
        guard try port.current(t)==t,fresh() else{throw DiskFault.changed}
        do{try port.unmount(t)}catch{throw DiskFault.refused}
        guard try port.current(t)==t,fresh() else{throw DiskFault.changed}
        uncertain.insert(t.registry)
        do{try port.change(t,op)}catch DiskFault.refused{uncertain.remove(t.registry);throw DiskFault.refused}
        catch{throw DiskFault.uncertain}
        guard (try? port.verify(t,op)) == true else{throw DiskFault.uncertain}
        uncertain.remove(t.registry)
        if port.origin != .physical{return op == .eject ? .simulatedEject:.simulatedFormat}
        return op == .eject ? .removed:.formatted
    }
}
#if !QA
// Includes no device-writing CLI arguments, force-unmount, partition deletion, or privilege helpers.
final class MacUSB:DiskHost{
    let origin=Origin.physical
    private func run(_ args:[String],writing:Bool=false)throws->Data{
        let p=Process(),pipe=Pipe()
        p.executableURL=URL(fileURLWithPath:"/usr/sbin/diskutil");p.arguments=args
        p.standardInput=FileHandle.nullDevice;p.standardOutput=pipe;p.standardError=FileHandle.nullDevice
        try p.run()
        let timeout=DispatchWorkItem{if p.isRunning && !writing{p.terminate()}}
        if !writing{DispatchQueue.global().asyncAfter(deadline:.now()+20,execute:timeout)}
        defer{timeout.cancel()}
        let data=pipe.fileHandleForReading.readDataToEndOfFile();p.waitUntilExit()
        guard p.terminationStatus==0 else{throw writing ? DiskFault.uncertain:DiskFault.refused}
        return data
    }
    private func read(_ args:[String])throws->[String:Any]{
        let data=try run(args)
        guard let obj=try PropertyListSerialization.propertyList(from:data,options:[],format:nil) as? [String:Any] else{throw DiskFault.restricted}
        return obj
    }
    private func devices()throws->[[String:Any]]{
        let value=try read(["list","-plist","external","physical"])
        guard let all=value["AllDisksAndPartitions"] as? [[String:Any]] else{throw DiskFault.restricted}
        return all
    }
    private func stats(_ id:String)throws->[UInt64]{
        var token:UInt64=0,rd:UInt64=0,wr:UInt64=0
        guard id.withCString({io_snapshot($0,&token,&rd,&wr)})==1,token>0 else{throw DiskFault.busy}
        return [token,rd,wr]
    }
    private func parse(_ tree:[String:Any],mounted:Bool?)throws->DiskTarget{
        guard let whole=tree["DeviceIdentifier"] as? String,
              whole.range(of:"^disk[1-9][0-9]{0,4}$",options:.regularExpression) != nil,
              let partitions=tree["Partitions"] as? [[String:Any]],partitions.count==1,
              let part=partitions.first?["DeviceIdentifier"] as? String,part==whole+"s1",
              let scheme=tree["Content"] as? String,["FDisk_partition_scheme","GUID_partition_scheme"].contains(scheme) else{throw DiskFault.restricted}
        let disk=try read(["info","-plist",whole]),v=try read(["info","-plist",part])
        let n:(Any?)->Int64={($0 as? NSNumber)?.int64Value ?? -1}
        let size=n(disk["TotalSize"]),offset=n(v["PartitionMapPartitionOffset"] ?? v["PartitionMapPartitionOffsetInBytes"] ?? v["PartitionOffset"]),length=n(v["TotalSize"])
        let point=v["MountPoint"] as? String ?? ""
        let fs=v["FilesystemType"] as? String ?? ""
        guard disk["BusProtocol"] as? String=="USB",disk["Internal"] as? Bool==false,
              disk["Whole"] as? Bool==true,disk["VirtualOrPhysical"] as? String=="Physical",
              disk["DeviceIdentifier"] as? String==whole,v["DeviceIdentifier"] as? String==part,
              v["ParentWholeDisk"] as? String==whole,v["Whole"] as? Bool==false,
              v["Internal"] as? Bool==false,v["Encrypted"] as? Bool != true,
              v["OSCanBeInstalled"] as? Bool != true,["msdos","exfat"].contains(fs.lowercased()),
              let volume=v["VolumeUUID"] as? String,!volume.isEmpty,let name=v["VolumeName"] as? String,!name.isEmpty,
              !name.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains),
              size>0,offset>0,length>0,offset<size,length<=size-offset,
              mounted != true || (point.hasPrefix("/Volumes/") && !Bundle.main.bundlePath.hasPrefix(point+"/")),
              mounted != false || point.isEmpty else{throw DiskFault.restricted}
        let writable=disk["Writable"] as? Bool==true && v["Writable"] as? Bool==true && n(v["DeviceBlockSize"])==512 && offset>=1048576 && offset%4096==0
        return DiskTarget(whole:whole,part:part,volume:volume,name:name,filesystem:fs,size:size,length:length,offset:offset,
                          registry:try stats(whole)[0],writable:writable,mbr:scheme=="FDisk_partition_scheme")
    }
    func list()throws->[DiskTarget]{try devices().compactMap{try? parse($0,mounted:true)}}
    private func find(_ t:DiskTarget,_ mounted:Bool?)throws->DiskTarget{
        let item=try devices().filter{($0["DeviceIdentifier"] as? String)==t.whole}
        guard item.count==1 else{throw DiskFault.changed}
        return try parse(item[0],mounted:mounted)
    }
    func current(_ t:DiskTarget)throws->DiskTarget{try find(t,nil)}
    func idle(_ t:DiskTarget)throws{
        let a=try stats(t.whole)
        guard a[0]==t.registry else{throw DiskFault.changed}
        for _ in 1...3{
            Thread.sleep(forTimeInterval:0.85)
            guard try stats(t.whole)==a else{throw DiskFault.busy}
        }
    }
    func unmount(_ t:DiskTarget)throws{
        guard try find(t,true)==t else{throw DiskFault.changed}
        _=try run(["unmountDisk",t.whole])
    }
    func change(_ t:DiskTarget,_ action:MediaAction)throws{
        guard try find(t,false)==t else{throw DiskFault.changed}
        if action == .eject{_=try run(["eject",t.whole])}
        else{
            guard t.djFAT32Allowed else{throw DiskFault.refused}
            _=try run(["eraseVolume","FAT32","HUAIDJ",t.part],writing:true)
        }
    }
    func verify(_ t:DiskTarget,_ action:MediaAction)throws->Bool{
        if action == .eject{
            for _ in 0..<10 {
                Thread.sleep(forTimeInterval:0.35)
                let disks=try devices()
                if !disks.contains(where:{($0["DeviceIdentifier"]as? String)==t.whole}) &&
                    !FileManager.default.fileExists(atPath:"/dev/"+t.whole) && !FileManager.default.fileExists(atPath:"/dev/"+t.part){return true}
            }
            return false
        }
        let changed=try find(t,true)
        let info=try read(["info","-plist",t.part])
        return t.samePartition(changed) && changed.filesystem=="msdos" && changed.name=="HUAIDJ" &&
            (info["FilesystemName"] as? String ?? "").uppercased().contains("FAT32")
    }
}
#endif

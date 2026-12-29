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
    var writable:Bool
    var logicalSector:Int64=0
    var attachment:UInt64=0
    var externalUSB:Bool?=nil
    var systemDisk:Bool?=nil
    var singleData:Bool?=nil
    var allowed:Bool{
        guard writable,externalUSB==true,systemDisk==false,singleData==true,
              registry>0,attachment>0,!whole.isEmpty,!part.isEmpty,!volume.isEmpty,!name.isEmpty,
              ["FAT32","exFAT","msdos","exfat"].contains(filesystem),
              USBPlan(self) != nil,offset>=1_048_576,offset<size,
              length>=67108864,length<=size-offset else{return false}
        return offset%logicalSector==0 && length%logicalSector==0
    }
    var id:String{whole+"-"+part+"-"+String(registry)+"-"+volume}
    var description:String{name+"   ·   "+part+"   ·   "+String(format:"%.1f GB",Double(size)/1e9)+"   ·   "+filesystem}
    func samePartition(_ other:Self)->Bool{
        whole==other.whole && part==other.part && registry==other.registry && size==other.size && length==other.length && offset==other.offset
    }
    static func mock(_ capacity:Int64=1_000_000_000_000)->Self{
        simulated(capacity,512,42)
    }
    static func simulated(_ capacity:Int64,_ sector:Int64,_ token:UInt64)->Self{
        let id="image-"+String(token)
        return Self(whole:id,part:id+"-s1",volume:"temporary-"+id,name:"临时镜像 "+String(token),filesystem:capacity>2_199_023_255_552 ? "exFAT":"FAT32",size:capacity,
             length:capacity-2097152,offset:1048576,registry:token,writable:true,logicalSector:sector,attachment:1,externalUSB:true,systemDisk:false,singleData:true)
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
struct DiskTicket:Equatable{
    let device:DiskTarget
    let origin:Origin
    let action:MediaAction
    let created:TimeInterval
    let nonce=UUID()
    let plan:USBPlan?
    let epoch:UInt64
    var heading:String{action == .eject ? "模拟弹出整台设备？" : "模拟清空「"+device.name+"」？"}
    var button:String{action == .eject ? "模拟弹出":"确认模拟清空并格式化"}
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
    private(set) var image:VirtualLayout?
    private var appliedTo:DiskTarget?
    private(set) var writes=0
    private var targets:[DiskTarget]=[.mock(),.simulated(2_000_000_000_000,512,43),
        .simulated(2_199_023_255_552,512,44),.simulated(3_000_000_000_000,512,45),
        .simulated(3_000_000_000_000,4096,46)]
    func list()throws->[DiskTarget]{targets}
    func current(_ target:DiskTarget)throws->DiskTarget{
        guard let actual=targets.first(where:{$0.registry==target.registry}) else{throw DiskFault.changed}
        return actual
    }
    func idle(_ target:DiskTarget)throws{}
    func unmount(_ target:DiskTarget)throws{}
    func change(_ target:DiskTarget,_ action:MediaAction)throws{
        guard try current(target)==target,target.allowed,let p=USBPlan(target) else{throw DiskFault.changed}
        if action == .format{image=try VirtualLayout(p);appliedTo=target;writes+=1}
    }
    func verify(_ target:DiskTarget,_ action:MediaAction)throws->Bool{
        guard try current(target)==target,let p=USBPlan(target) else{return false}
        if action == .eject{return true}
        guard appliedTo==target else{return false}
        return image == (try VirtualLayout(p))
    }
    #if QA
    func simulateReconnect(){for i in targets.indices{targets[i].attachment+=1}}
    func injectDamage(_ lba:Int64){image?.corrupt(lba)}
    #endif
}
final class DiskGate{
    let port:DiskHost
    private var pending:DiskTicket?
    private let lock=NSLock()
    private var uncertain=Set<UInt64>()
    init(_ port:DiskHost){self.port=port}
    private let epochLock=NSLock()
    private var epoch:UInt64=0
    private func stamp()->UInt64{epochLock.lock();defer{epochLock.unlock()};return epoch}
    func revoke(){epochLock.lock();epoch &+= 1;epochLock.unlock()}
    func preview(_ target:DiskTarget,_ action:MediaAction)throws->DiskTicket{
        guard lock.try() else{throw DiskFault.busy}
        defer{lock.unlock()}
        pending=nil
        let now=stamp()
        guard port.origin != .physical,target.allowed,!uncertain.contains(target.registry),
              try port.current(target)==target,stamp()==now else{throw DiskFault.changed}
        let t=DiskTicket(device:target,origin:port.origin,action:action,created:ProcessInfo.processInfo.systemUptime,
                         plan:action == .format ? USBPlan(target):nil,epoch:now)
        pending=t;return t
    }
    func execute(_ ticket:DiskTicket,confirmed:Bool)throws->DiskOutcome{
        guard lock.try() else{throw DiskFault.busy}
        defer{lock.unlock()}
        guard pending==ticket else{throw DiskFault.denied}
        pending=nil
        let t=ticket.device,op=ticket.action
        func fresh()->Bool{
            let age=ProcessInfo.processInfo.systemUptime-ticket.created
            return stamp()==ticket.epoch && age>=0 && age<105
        }
        guard confirmed,ticket.origin==port.origin,port.origin != .physical,
              t.allowed,ticket.plan==(op == .format ? USBPlan(t):nil),fresh() else{throw DiskFault.denied}
        guard try port.current(t)==t else{throw DiskFault.changed}
        try port.idle(t)
        guard try port.current(t)==t,fresh() else{throw DiskFault.changed}
        do{try port.unmount(t)}catch{throw DiskFault.refused}
        guard try port.current(t)==t,fresh() else{throw DiskFault.changed}
        uncertain.insert(t.registry)
        guard fresh() else{uncertain.remove(t.registry);throw DiskFault.changed}
        do{try port.change(t,op)}catch DiskFault.refused{uncertain.remove(t.registry);throw DiskFault.refused}
        catch{throw DiskFault.uncertain}
        guard (try? port.verify(t,op)) == true,fresh() else{throw DiskFault.uncertain}
        uncertain.remove(t.registry)
        if port.origin != .physical{return op == .eject ? .simulatedEject:.simulatedFormat}
        return op == .eject ? .removed:.formatted
    }
}
#if !QA && !SIMULATED_USB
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
                          registry:try stats(whole)[0],writable:writable)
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
            guard t.writable else{throw DiskFault.refused}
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

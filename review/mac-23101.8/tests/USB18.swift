import Foundation
import Darwin
func qaLog(_ message:String) {}
@main struct USB18 {
    typealias Record=USBInventory.Record
    static let limit:Int64=2_000_000_000_000
    static let oldID="BDE288F0-A197-4074-ABF5-6D5DF85CABAB", newID="E994EEE4-D646-467C-9772-0513C38EB5CB"
    static func volume(_ bytes:Int64, _ state:Int, _ fs:String="FAT32") -> Record {
        let name = state==2 ? fs : "exFAT"
        return ["DeviceIdentifier":"disk777777s1","ParentWholeDisk":"disk777777","Whole":false,"Internal":false,
            "OSInternalMedia":false,"Bootable":false,"SystemImage":false,"RAIDMaster":false,"RAIDSlice":false,
            "BusProtocol":"USB","VolumeUUID":state==2 ? newID:oldID,"FilesystemType":name=="exFAT" ? "exfat":"msdos",
            "FilesystemName":name,"VolumeName":state==2 ? "HUAIDJ":"QA","PartitionMapPartition":true,
            "WritableVolume":true,"WritableMedia":true,"MountPoint":state==1 ? "":"/Volumes/P01_TEST",
            "TotalSize":bytes-1_048_576,"PartitionMapPartitionOffset":1_048_576]
    }
    static func snapshot(_ bytes:Int64,_ sector:Int64, _ state:Int=0, _ fs:String="FAT32", _ fault:String="") throws -> USBInventory.Snapshot {
        var d:Record=["DeviceIdentifier":"disk777777","Whole":true,"Internal":false,"VirtualOrPhysical":"Physical",
            "BusProtocol":"USB","MediaName":"Fixture","TotalSize":bytes,"DeviceBlockSize":sector,"Content":"GUID_partition_scheme",
            "Ejectable":true,"WritableMedia":true,"RemovableMedia":true,"OSInternalMedia":false,"Bootable":false,
            "SystemImage":false,"RAIDMaster":false,"RAIDSlice":false]
        var v=volume(bytes,state,fs)
        if ["Internal","OSInternalMedia","Bootable","SystemImage","RAIDMaster"].contains(fault){d[fault]=true}
        if ["WritableMedia","Ejectable","RemovableMedia"].contains(fault){d[fault]=false}
        if fault=="systemMount"{v["MountPoint"]="/"}
        if fault=="wrongParent"{v["ParentWholeDisk"]="disk1"}
        if fault=="readOnly"{v["WritableVolume"]=false}
        if fault=="encrypted"{v["Encrypted"]=true}
        if fault=="missingUUID"{v.removeValue(forKey:"VolumeUUID")}
        if fault=="unaligned"{v["PartitionMapPartitionOffset"]=7}
        let partition:Record=["DeviceIdentifier":"disk777777s1","Content":"Microsoft Basic Data"]
        if state == 1 && fault == "rename" { v["VolumeName"] = "CHANGED" }
        if state == 1 && fault == "reformat" {
            v["FilesystemType"] = "msdos"
            v["FilesystemName"] = "FAT32"
        }
        var partitions = [partition]
        var second = v
        if fault == "multi" {
            let half = (bytes - 1_048_576) / (sector * 2) * sector
            v["TotalSize"] = half
            second["DeviceIdentifier"] = "disk777777s2"
            second["VolumeUUID"] = newID
            second["VolumeName"] = "SECOND"
            second["MountPoint"] = "/Volumes/P01_SECOND"
            second["PartitionMapPartitionOffset"] = 1_048_576 + half
            second["TotalSize"] = bytes - 1_048_576 - half
            partitions.append(["DeviceIdentifier":"disk777777s2","Content":"Microsoft Basic Data"])
        }
        let list:Record=["AllDisksAndPartitions":[["DeviceIdentifier":"disk777777","Partitions":partitions] as Record]]
        return try USBInventory.decode(list, identify:{ _ in 91 }) { name in
            switch name {
            case "disk777777": return d
            case "disk777777s1": return v
            case "disk777777s2" where fault == "multi": return second
            default: throw USBInventory.Failure.invalid
            }
        }
    }
    @MainActor static func main() async throws {
        guard Bundle.main.bundleIdentifier=="club.huaidj.qa.p01.usb18",let path=ProcessInfo.processInfo.environment["P01_SYNTHETIC_ROOT"],
              path.hasPrefix("/private/tmp/P01USB18."),path.hasSuffix("/isolated"),FileManager.default.currentDirectoryPath==path+"/Work" else {exit(64)}
        let work=URL(fileURLWithPath:path+"/Work",isDirectory:true)
        var total=0
        func check(_ ok:Bool,_ label:String) {
            guard ok else {print("FAIL",label);exit(1)}
            total+=1;print("PASS",label)
        }
        for dx:Int64 in [-1,0,1] {
            check(VolumePolicy.choices(bytes:limit+dx).first==(dx>0 ? "exFAT":"FAT32"),"exact threshold \(dx)")
        }
        check(VolumePolicy.choices(bytes:limit,largest:4_294_967_295).first=="FAT32","4 GiB minus one")
        check(VolumePolicy.choices(bytes:limit,largest:4_294_967_296)==["exFAT"],"4 GiB warning")
        check(VolumePolicy.fileBytes(0,"4096")==4_294_967_296 && VolumePolicy.fileBytes(0,"nan")==nil,"MiB input")
        for fault in ["Internal","OSInternalMedia","Bootable","SystemImage","RAIDMaster","RemovableMedia","WritableMedia","Ejectable","encrypted","systemMount","readOnly","wrongParent","missingUUID","unaligned","multi"] {
            let bad=try snapshot(limit,512,0,"FAT32",fault)
            if fault == "multi" {
                let volumes = bad.devices.first?.volumes ?? []
                check(!bad.partial && bad.devices.count == 1 && volumes.count == 2 &&
                      volumes.allSatisfy { $0.eligible } && Set(volumes.map(\.identifier)).count == 2 &&
                      Set(volumes.map(\.uuid)).count == 2 && bad.devices[0].target == nil, "complete multi-partition veto")
            } else { check(bad.partial || bad.devices.first?.target==nil,"rejected "+fault) }
        }
        for sector:Int64 in [512,4096] {
            for dx:Int64 in [-sector,0,sector] {
                let bytes=limit+dx
                let initial=try snapshot(bytes,sector)
                let disk=initial.devices[0]
                let fs=dx>0 ? "exFAT":"FAT32"
                let model=DiskModel(journal:FormatJournal(pending:work.appendingPathComponent("unused")),scan:{initial})
                model.refresh()
                for _ in 0..<200 where model.refreshing { try await Task.sleep(nanoseconds:10_000_000) }
                model.choose(disk)
                check(model.formats.first==fs && (dx<=0 || !model.formats.contains("FAT32")),"UI \(sector) \(bytes)")
                model.requestFormat()
                guard let plan=model.preview else { exit(4) }
                check(!plan.matches("bad",true,fs) && !plan.matches(plan.volume.identifier,false,fs) && plan.matches(plan.volume.identifier,true,fs),"backup and id")
                model.preview=nil
                model.confirm(plan,input:plan.volume.identifier,backedUp:true,format:fs)
                check(!model.operating,"cancel consumes preview")
                model.requestFormat(); model.refresh()
                check(model.preview==nil && model.chosen==nil,"change revokes")
                model.leave()
                let action=USBAction.format(fs)
                let args=try action.arguments(disk){ _ in volume(bytes,0) }
                check(args==["eraseVolume",fs,"HUAIDJ",oldID],"volume scope")
                if dx>0 {
                    let bad=try? USBAction.format("FAT32").arguments(disk){ _ in volume(bytes,0) }
                    check(bad==nil,"parent limit enforced over smaller partition")
                }
                print("POLICY",sector,bytes,fs)
            }
        }
        let testDisk = try snapshot(limit,512).devices[0]
        let lock = FormatJournal(pending: work.appendingPathComponent("prepare"))
        let failed = lock.reserve(testDisk,"FAT32") { fd,_ in
            _ = write(fd, "x", 1)
            return false
        }
        check(failed == nil && !lock.blocked, "failed persistence removes own file")
        let replaced = lock.reserve(testDisk,"FAT32") { _,_ in
            try? FileManager.default.removeItem(at: lock.pending)
            try? Data("other".utf8).write(to: lock.pending, options: .withoutOverwriting)
            return false
        }
        check(replaced == nil && lock.blocked && (try? Data(contentsOf:lock.pending)) == Data("other".utf8), "foreign reservation retained")
        var stopped = false
        do {
            try USBAction.awaitExit(DispatchSemaphore(value: 0), timeout: .milliseconds(2)) { stopped = true }
            exit(68)
        } catch { check(stopped, "bounded timeout") }
        for fault in ["prepareFailed","cancel","sleep","lastVeto","rename","reformat","lateName","lateType","timeout","expired","noPermit","busy","unplug","replug","resize","uuid","mounted","wrongReadback","unknown","error","throw","success"] {
            let start=try snapshot(limit,512)
            let d=start.devices[0]
            let permit=FormatPermit(d,"FAT32",deadline:ContinuousClock.now.advanced(by:.seconds(fault=="expired" ? -1:120)))
            if fault=="cancel" {permit.invalidate()}
            var journal=FormatJournal(pending:work.appendingPathComponent(fault))
            journal.simulateShortWrite = fault == "prepareFailed"
            var runs=0, stage=0
            let action=USBAction.format("FAT32")
            let outcome=action.perform(d,permit:fault=="noPermit" ? nil:permit,journal:journal,scan:{
                if stage==1 && fault=="unplug" {return .init()}
                if stage==2 && fault=="unknown" { throw USBInventory.Failure.invalid }
                let n=(stage==1 && fault=="resize") ? limit-512:limit
                return try snapshot(n,512,(stage==1 && fault=="mounted") ? 0:stage,fault=="wrongReadback" ? "exFAT":"FAT32",fault)
            },identity:{_ in
                if fault == "lastVeto", journal.blocked { permit.invalidate() }
                return fault=="replug" && stage>0 ? 92:91
            },lookup:{_ in
                var fields=volume(limit,stage)
                if fault=="uuid" && stage==1 {fields["VolumeUUID"]=newID}
                if stage == 1 && fault == "lateName" { fields["VolumeName"]="CHANGED" }
                if stage == 1 && fault == "lateType" { fields["FilesystemType"]="msdos" }
                return fields
            },execute:{args in
                if args==["unmount",oldID] {
                    stage = 1
                    guard permit.expectsUnmount("/Volumes/P01_TEST"), !permit.expectsUnmount("/Volumes/other") else { exit(69) }
                    if fault == "sleep" { permit.invalidate() }
                    return fault != "busy"
                }
                guard stage==1,args==["eraseVolume","FAT32","HUAIDJ",oldID] else {exit(66)}
                stage=2;runs+=1
                if fault == "timeout" {
                    try USBAction.awaitExit(DispatchSemaphore(value: 0), timeout: .milliseconds(2)) {}
                }
                if fault=="throw" {throw USBInventory.Failure.unavailable}
                return fault != "error"
            },pause:{})
            let changed=["timeout","wrongReadback","unknown","error","throw","success"].contains(fault)
            check(runs==(changed ? 1:0),"write count "+fault)
            if fault == "prepareFailed" {
                check(stage == 1 && outcome == .preparationFailed && !journal.blocked, "preparation failed without persistent lock")
            } else if changed && fault != "success" {
                let fresh=FormatPermit(d,"FAT32",deadline:ContinuousClock.now.advanced(by:.seconds(120)))
                let again=action.perform(d,permit:fresh,journal:journal,scan:{start},identity:{_ in 91},lookup:{_ in volume(limit,0)},execute:{_ in exit(67)})
                check(outcome == .uncertain && journal.blocked && again == .locked,"persistent block "+fault)
            } else if fault=="success" {
                check(outcome == .done && !journal.blocked && !permit.take(d,"FAT32"),"readback and no replay")
            } else { check(outcome != .done && !journal.blocked,"veto "+fault) }
        }
        print("TOTAL",total)
    }
}

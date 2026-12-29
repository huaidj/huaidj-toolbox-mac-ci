import Foundation
@MainActor func b04Test(_ work:URL) async throws {
    let tb:Int64=2_000_000_000_000, ti:Int64=2_199_023_255_552
    let tests:[(Int64,Int64,USBFormat,PartitionMap)]=[
        (96*1048576,512,.fat,.mbr),(512*1048576,4096,.fat,.mbr),
        (tb-512,512,.fat,.mbr),(tb,512,.fat,.mbr),(tb+512,512,.ex,.mbr),
        (ti,512,.ex,.mbr),(ti+512,512,.ex,.gpt),(tb,4096,.fat,.mbr),
        (tb+4096,4096,.ex,.mbr),(ti,4096,.ex,.mbr),(3_000_000_000_000,4096,.ex,.mbr),
        (ti*8,4096,.ex,.mbr),(ti*8+4096,4096,.ex,.gpt)]
    precondition(USBPlan.choose(tb-1) == .fat && USBPlan.choose(tb) == .fat && USBPlan.choose(tb+1) == .ex)
    precondition(USBPlan(.mock(tb+1))==nil)
    var layouts=[[String:Any]](),matrix=[[String:Any]]()
    for (bytes,b,format,table) in tests {
        let t=DiskTarget.simulated(bytes,b,42)
        guard t.allowed,let plan=USBPlan(t) else{throw DiskFault.image}
        precondition(plan.format==format && plan.table==table)
        let image=try VirtualLayout(plan)
        let row:[String:Any]=["bytes":bytes,"sector":b,"format":format.rawValue,"map":table.rawValue,"start":plan.start,"length":plan.length]
        matrix.append(row)
        var full=row
        full["blocks"]=Dictionary(uniqueKeysWithValues:image.blocks.map{(String($0.key),$0.value.base64EncodedString())})
        layouts.append(full)
    }
    let one=TemporaryDisk(),gate=DiskGate(one)
    let ok=try gate.preview(.mock(),.format)
    let forged=DiskTicket(device:ok.device,origin:ok.origin,action:ok.action,created:ok.created,
                          plan:USBPlan(.mock(ti)),epoch:ok.epoch)
    precondition((try? gate.execute(forged,confirmed:true))==nil && one.writes==0)
    let refusedTicket=try gate.preview(.mock(),.format)
    precondition((try? gate.execute(refusedTicket,confirmed:false))==nil)
    precondition((try? gate.execute(refusedTicket,confirmed:true))==nil && one.writes==0)
    let eject=try gate.preview(.mock(),.eject)
    let outcome=try gate.execute(eject,confirmed:true)
    precondition(outcome == .simulatedEject && one.writes==0)
    let d=DiskModel()
    guard !d.live,let port=d.gate.port as? TemporaryDisk else{throw DiskFault.denied}
    var refused=[String]()
    for key in ["system","unknown","readonly","internal","unknownUSB","multi","unknownMap","unknownSector","unknownGeneration","unaligned"]{
        var t=DiskTarget.mock()
        switch key{
        case "system": t.systemDisk=true
        case "unknown": t.systemDisk=nil
        case "readonly": t.writable=false
        case "internal": t.externalUSB=false
        case "unknownUSB": t.externalUSB=nil
        case "multi": t.singleData=false
        case "unknownMap": t.singleData=nil
        case "unknownSector": t.logicalSector=0
        case "unknownGeneration": t.attachment=0
        default:t = .mock(tb+1)
        }
        precondition(!t.allowed && (try? d.gate.preview(t,.format))==nil)
        refused.append(key)
    }
    d.action = .format
    await d.refresh()
    let targets=d.candidates
    precondition(targets.count==5)
    for testDisk in targets.suffix(2) {
        d.target=testDisk
        d.size="4194304"
        await d.preview();precondition(d.ticket==nil && !d.eligible)
        d.size=""
        guard let available=d.planned?.usableFileBytes else{throw DiskFault.denied}
        d.linked=Int(available);precondition(d.eligible)
        d.linked+=1;precondition(!d.eligible)
        d.selected=["cdj-3000"];d.firmware="1.20";d.software="6.6.2"
        await d.preview();precondition(d.ticket==nil && !d.eligible)
        d.selected=[];d.firmware="";d.software="";d.linked=0
    }
    print("USB CAPACITY PASS")
    d.target=targets[1];d.linked=4_294_967_296
    await d.preview();precondition(d.ticket==nil)
    d.target=targets[2];d.selected=["xdj-rx2"]
    await d.preview();precondition(d.ticket==nil)
    d.selected=["cdj-3000"];d.firmware="1.20";d.software="6.6.2"
    await d.preview()
    guard let cancelled=d.ticket else{throw DiskFault.denied}
    precondition(cancelled.plan?.format == .ex && port.writes==0)
    await d.preview();precondition(d.ticket==cancelled)
    d.cancel();await d.apply(cancelled)
    precondition(port.writes==0 && d.ticket==nil)
    d.selected=[];d.linked=0
    await d.preview()
    guard let stale=d.ticket else{throw DiskFault.denied}
    d.target=targets[1];await d.apply(stale)
    precondition(port.writes==0 && d.ticket==nil)
    await d.preview()
    guard let gone=d.ticket else{throw DiskFault.denied}
    d.unplug();await d.apply(gone)
    precondition(port.writes==0 && d.ticket==nil)
    await d.refresh();d.target=d.candidates[2];await d.preview()
    guard let changed=d.ticket else{throw DiskFault.denied}
    port.simulateReconnect()
    await d.apply(changed)
    precondition(port.writes==0 && d.ticket==nil)
    await d.refresh()
    for (i,t) in d.candidates.enumerated(){
        d.target=t;await d.preview()
        guard let ticket=d.ticket,let p=ticket.plan else{throw DiskFault.denied}
        precondition(port.writes==i && ticket.device.attachment==2)
        await d.apply(ticket);await d.apply(ticket)
        let valid=try port.verify(t,.format)
        precondition(port.writes==i+1 && valid && d.status.contains("已读回"))
        port.injectDamage(p.start)
        let broken=try port.verify(t,.format)
        precondition(!broken)
    }
    precondition(port.writes==5)
    let report:[String:Any]=["layouts":matrix,"rejected":refused,"simulatedFormats":port.writes,
        "noWrites":["forged","negativeConfirmation","eject","cancel","changedTarget","unplug","replug","duplicate","FAT32 oversize","exFAT incompatible"],
        "corruptRejected":5,"physicalCalls":0]
    for (filename,content) in [("b04-usb",report as Any),("b04-layouts",layouts as Any)]{
        let data=try JSONSerialization.data(withJSONObject:content,options:[.prettyPrinted,.sortedKeys])
        try data.write(to:work.appendingPathComponent("report/"+filename+".json"))
    }
    print("B04 PASS",matrix.count,refused.count,port.writes)
}

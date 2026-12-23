import Foundation
import AppKit
import SwiftUI
final class MockUSB:DiskHost{
    let origin=Origin.fixture
    var fault=""
    var opens=0,requests=0,reads=0
    func list()throws->[DiskTarget]{[.mock()]}
    func current(_ t:DiskTarget)throws->DiskTarget{reads+=1;return fault=="swap" && reads>=4 ? .mock(1099511627776):t}
    func idle(_ t:DiskTarget)throws{if fault=="busy"{throw DiskFault.busy}}
    func unmount(_ t:DiskTarget)throws{opens+=1;if fault=="lock"{throw DiskFault.refused}}
    func change(_ t:DiskTarget,_ a:MediaAction)throws{requests+=1;if fault=="veto"{throw DiskFault.refused}}
    func verify(_ t:DiskTarget,_ a:MediaAction)throws->Bool{fault != "unknown"}
}
@MainActor func checkMedia(_ work:URL)throws{
    let models=MediaRules.players
    precondition(models.count==13)
    let small=MediaRules.options(["xdj-rx2"],"",0,"","")
    let big=MediaRules.options(["xdj-rx2"],"",4294967296,"","")
    precondition(small?.first?.compatible==true && big?.first?.compatible==false)
    var notes=[String]()
    for op in MediaAction.allCases{
        for fault in ["cancel","busy","lock","wrong","swap","veto","unknown","success"]{
            let mock=MockUSB();mock.fault=fault
            let gate=DiskGate(mock)
            let ticket=try gate.preview(.mock(),op)
            precondition(ticket.origin == .fixture && ticket.origin.label.contains("仅测试") && mock.requests==0)
            if fault=="cancel"{gate.revoke()}
            var state="denied"
            do{
                let result=try gate.execute(ticket,finish:fault != "wrong",backup:true,code:ticket.phrase)
                state="done"
                precondition(result == (op == .format ? .simulatedFormat:.simulatedEject))
            }catch is DiskFault{}
            precondition((state=="done")==(fault=="success"))
            let before=mock.requests
            _=try? gate.execute(ticket,finish:true,backup:true,code:ticket.phrase)
            precondition(mock.requests==before && before==(["success","unknown","veto"].contains(fault) ? 1:0))
            notes.append(op.rawValue+" "+fault+" "+state)
        }
    }
    for size:Int64 in [1_000_000_000_000,1_099_511_627_776] {
        var bytes:Int64=0
        var block:Int32=0
        let rc=exercise_fat32(size,0,&bytes,&block)
        print("Sparse",size,rc,bytes,block)
        precondition(rc==0 && block==32768 && bytes>0)
        notes.append("FAT32 \(size) bytes · free \(bytes) · cluster \(block)")
    }
    for (f,expected) in [(Int32(1),Int32(13)),(2,15),(3,16)]{
        var bytes:Int64=0;var block:Int32=0
        let actual=exercise_fat32(96*1048576,f,&bytes,&block)
        precondition(actual==expected && bytes==0 && block==0,"failure injection \(f) got \(actual), expected \(expected)")
        notes.append("fault \(f) stopped with \(actual)")
    }
    try (notes.joined(separator:"\n")+"\n3 injected IO failures; physical device calls 0\n").write(to:work.appendingPathComponent("report/usb.txt"),atomically:true,encoding:.utf8)
    print("USB PASS: simulations only")
}
@MainActor func snapshots(_ work:URL,_ model:StudioState)throws {
    _=NSApplication.shared
    for page in Page.allCases{
        model.go(page)
        let view=NSHostingView(rootView:Studio(model).frame(width:1180,height:712).environment(\.colorScheme,.dark))
        view.frame=NSRect(x:0,y:0,width:1180,height:712)
        view.layoutSubtreeIfNeeded()
        guard let rep=view.bitmapImageRepForCachingDisplay(in:view.bounds)else{throw CocoaError(.fileWriteUnknown)}
        view.cacheDisplay(in:view.bounds,to:rep)
        guard let blob=rep.representation(using:.png,properties:[:])else{throw CocoaError(.fileWriteUnknown)}
        try blob.write(to:work.appendingPathComponent("report/page-\(page.rawValue).png"))
    }
}

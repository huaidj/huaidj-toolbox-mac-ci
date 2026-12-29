import Foundation
import AppKit
#if QA
import Darwin
func qaLog(_ s:String){
    FileHandle.standardError.write(Data(("[QA] "+s+"\n").utf8))
}
#endif
@main struct QueueTest {
    @MainActor static func waitIdle(_ q: QueueModel) async throws {
        for _ in 0..<3000 {
            if !q.running{return}
            try await Task.sleep(nanoseconds:20_000_000)
        }
        q.stop()
        throw CocoaError(.executableRuntimeMismatch)
    }
    @MainActor static func main() async throws {
        #if QA
        DispatchQueue.global().asyncAfter(deadline:.now()+150){
            qaLog("QueueTest watchdog fired")
            exit(86)
        }
        qaLog("QueueTest entered")
        #endif
        let work=URL(fileURLWithPath:CommandLine.arguments[1]).resolvingSymlinksInPath()
        let files=["pad24.wav","fullband.wav","peak.wav"].map{ work.appendingPathComponent("samples/"+$0) }
        _=NSApplication.shared
        #if SIMULATED_USB
        let probe = StudioState()
        let offline = UpdateCoordinator { Data("[]".utf8) }
        func verifyDeferred() async {
            await offline.check(preview:true, busy:{probe.updateBusy}, publish:{_ in})
            precondition(offline.status == .deferred)
        }
        probe.convert.running=true; await verifyDeferred(); probe.convert.running=false
        probe.check.running=true; await verifyDeferred(); probe.check.running=false
        probe.convert.beginRead(); probe.convert.beginRead(); await verifyDeferred()
        probe.convert.endRead(); await verifyDeferred(); probe.convert.endRead()
        probe.check.beginRead(); await verifyDeferred(); probe.check.endRead()
        probe.convert.child=Process(); await verifyDeferred(); probe.convert.child=nil
        probe.disk.busy=true; await verifyDeferred(); probe.disk.busy=false
        probe.disk.action = .format; probe.disk.target = .mock(); await probe.disk.preview()
        precondition(probe.disk.ticket != nil)
        await verifyDeferred()
        probe.disk.cancel()
        await offline.check(preview:true, busy:{probe.updateBusy}, publish:{_ in})
        precondition(offline.status == .current)
        print("UPDATE QUEUE PASS")
        #endif
        let state=StudioState()
        let a=state.convert,b=state.check
        precondition(a.profiles.count==7)
        a.destination=work.appendingPathComponent("queue")
        try FileManager.default.createDirectory(at:a.destination!,withIntermediateDirectories:true)
        a.add(files+files)
        #if QA
        qaLog("added convert queue")
        #endif
        b.add(files)
        #if QA
        qaLog("added check queue")
        #endif
        try await waitIdle(a);try await waitIdle(b)
        #if QA
        qaLog("metadata scan idle")
        #endif
        precondition(a.items.count==3 && b.items.count==3)
        precondition(a.device.isEmpty && a.executableCount==0)
        a.device="XdjRx2"
        print("Eligible",a.executableCount,a.items.map{$0.meta?.Title ?? $0.note})
        precondition(a.executableCount==3)
        a.items[0].alias="changed"
        await a.preview()
        #if QA
        qaLog("preview returned")
        #endif
        print("plan",a.planned)
        a.begin();b.begin()
        #if QA
        qaLog("convert/check begin")
        #endif
        for _ in 0..<100 {
            a.begin();b.begin();a.clear(true);b.clear(true)
        }
        try await waitIdle(a);try await waitIdle(b)
        #if QA
        qaLog("convert/check idle")
        #endif
        print("conversion",a.items.map{ $0.state+" "+$0.note })
        print("inspection",b.items.map{$0.state})
        precondition(a.items.count==3&&a.items.allSatisfy{$0.state=="成功"})
        precondition(a.report != nil && a.items[0].output.hasSuffix("changed.aiff"))
        precondition(b.items.map{$0.state}==["需复核","未见异常","需复核"])
        b.review=true
        precondition(b.visible.count==2)
        let snapshot=b.items.map{$0.note}
        b.begin()
        try await Task.sleep(nanoseconds:10_000_000)
        b.stop();try await waitIdle(b)
        #if QA
        qaLog("check cancelled")
        #endif
        precondition(snapshot==b.items.map{$0.note})
        let saved=a.items.map{$0.output}
        a.begin();try await waitIdle(a)
        #if QA
        qaLog("re-convert idle")
        #endif
        precondition(a.items.map{$0.output}==saved)
        precondition(a.items.allSatisfy{$0.bytes>0})
        try await b03Preview(work)
        try await b04Test(work)
        try checkMedia(work)
        #if QA
        qaLog("checkMedia done")
        #endif
        try snapshots(work,state)
        #if QA
        qaLog("snapshots done")
        #endif
        precondition(a.items.map{$0.output}==saved && b.items.count==3)
        print("QUEUE PASS: duplicate add, parallel, guard, cancellation, report, rename, review")
    }
}

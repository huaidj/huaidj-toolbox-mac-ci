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
    @MainActor static func verifyReentry(_ files:[URL],_ work:URL) async throws {
        let c=QueueModel(false),q=QueueModel(true)
        c.destination=work.appendingPathComponent("queue-collisions")
        try FileManager.default.createDirectory(at:c.destination!,withIntermediateDirectories:true)
        c.device="XdjRx2"
        c.add(Array(files.prefix(2)));q.add(Array(files.prefix(2)))
        try await waitIdle(c);try await waitIdle(q)
        c.items[0].alias="same";c.items[1].alias="same"
        for _ in 0..<5 {
            c.begin();q.begin()
            c.add([files[2],files[2]]);q.add([files[2],files[2]])
            c.stop();c.stop();q.stop();q.stop()
            try await waitIdle(c);try await waitIdle(q)
            precondition(c.items.map{$0.url}==files && q.items.map{$0.url}==files)
            precondition(c.pendingInfo.isEmpty && q.pendingInfo.isEmpty)
        }
        c.begin();q.begin()
        try await waitIdle(c);try await waitIdle(q)
        precondition(c.items.allSatisfy{$0.state=="成功"})
        precondition(Set(c.items.map{$0.output}).count==3)
        precondition(c.items[0].output.hasSuffix("/same.aiff"))
        precondition(c.items[1].output.hasSuffix("/same (2).aiff"))
        precondition(q.items.map{$0.state}==["需复核","未见异常","需复核"])
        precondition(c.highWater<=4 && q.highWater<=3)
        print("QUEUE REENTRY PASS",c.highWater,q.highWater)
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
        let state=StudioState()
        let a=state.convert,b=state.check
        precondition(a.profiles.count==7)
        a.destination=work.appendingPathComponent("queue")
        try FileManager.default.createDirectory(at:a.destination!,withIntermediateDirectories:true)
        a.add(Array(files.prefix(1)))
        for _ in 0..<25 { a.add(files+files) }
        #if QA
        qaLog("added convert queue")
        #endif
        b.add(Array(files.prefix(1)))
        for _ in 0..<25 { b.add(files) }
        #if QA
        qaLog("added check queue")
        #endif
        try await waitIdle(a);try await waitIdle(b)
        #if QA
        qaLog("metadata scan idle")
        #endif
        precondition(a.items.map{$0.url}==files && b.items.map{$0.url}==files)
        precondition(a.pendingInfo.isEmpty && b.pendingInfo.isEmpty)
        precondition(a.launched["--track"]==3 && a.highWater<=4)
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
        precondition(b.launched["--inspect-gui"]==3 && b.highWater<=3)
        let firstCount=b.launched["--inspect-gui"] ?? 0
        b.begin()
        try await waitIdle(b)
        precondition(b.launched["--inspect-gui"]==firstCount+files.count)
        precondition(snapshot==b.items.map{$0.note})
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
        try await verifyReentry(files,work)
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

import Foundation
import AppKit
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
        let work=URL(fileURLWithPath:CommandLine.arguments[1]).resolvingSymlinksInPath()
        let files=["pad24.wav","fullband.wav","peak.wav"].map{ work.appendingPathComponent("samples/"+$0) }
        _=NSApplication.shared
        let state=StudioState()
        let a=state.convert,b=state.check
        precondition(a.profiles.count==7)
        a.destination=work.appendingPathComponent("queue")
        try FileManager.default.createDirectory(at:a.destination!,withIntermediateDirectories:true)
        a.add(files+files)
        b.add(files)
        try await waitIdle(a);try await waitIdle(b)
        precondition(a.items.count==3 && b.items.count==3)
        precondition(a.device.isEmpty && a.executableCount==0)
        a.device="XdjRx2"
        print("Eligible",a.executableCount,a.items.map{$0.meta?.Title ?? $0.note})
        precondition(a.executableCount==3)
        a.items[0].alias="changed"
        await a.preview()
        print("plan",a.planned)
        a.begin();b.begin()
        for _ in 0..<100 {
            a.begin();b.begin();a.clear(true);b.clear(true)
        }
        try await waitIdle(a);try await waitIdle(b)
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
        precondition(snapshot==b.items.map{$0.note})
        let saved=a.items.map{$0.output}
        a.begin();try await waitIdle(a)
        precondition(a.items.map{$0.output}==saved)
        precondition(a.items.allSatisfy{$0.bytes>0})
        try checkMedia(work)
        try snapshots(work,state)
        precondition(a.items.map{$0.output}==saved && b.items.count==3)
        print("QUEUE PASS: duplicate add, parallel, guard, cancellation, report, rename, review")
    }
}

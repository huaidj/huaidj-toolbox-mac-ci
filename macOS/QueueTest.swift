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
        // The drag/drop destination calls add() as well. Exercise nested imports, a
        // renamed protected folder, duplicate input and cancellation on synthetic files.
        let tree=work.appendingPathComponent("drag-import")
        let allowed=tree.appendingPathComponent("plain/nested")
        let refused=tree.appendingPathComponent("renamed-library")
        let fm=FileManager.default
        for dir in [allowed,refused] {try fm.createDirectory(at:dir,withIntermediateDirectories:true)}
        let accepted=allowed.appendingPathComponent("my rekordbox mix.wav")
        try fm.copyItem(at:files[0],to:accepted)
        try fm.copyItem(at:files[0],to:refused.appendingPathComponent("not-imported.wav"))
        try Data().write(to:refused.appendingPathComponent("master.db"))
        let imported=QueueModel(true)
        imported.add([tree,accepted])
        try await waitIdle(imported)
        precondition(imported.items.count==1)
        precondition(imported.items[0].url==accepted && imported.items[0].relative=="plain/nested")
        imported.clear(true)
        imported.add([tree])
        imported.stop()
        try await waitIdle(imported)
        precondition(imported.progress.hasPrefix("已停止"))
        print("IMPORT PASS: nested directory, duplicate, protected marker, stop")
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

// Build with -D QA in an isolated test bundle only. Does not launch the media helper.
import Foundation
import Darwin

func qaLog(_ message: String) {}

@main struct QCRegression {
    @MainActor static func main() async throws {
        guard Bundle.main.bundleIdentifier == "club.huaidj.qa.p01.qc231016",
              let path = ProcessInfo.processInfo.environment["P01_SYNTHETIC_ROOT"] else { exit(64) }
        let fm = FileManager.default
        let root = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
        guard root.lastPathComponent == "isolated" else { exit(64) }
        let input = root.appendingPathComponent("Sources/今天-有封面.wav")
        let manual = root.appendingPathComponent("Sources/历史-保留.wav")
        let temp = root.appendingPathComponent("Work/" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: temp) }
        let store = temp.appendingPathComponent("batch.json")
        let a = temp.appendingPathComponent("成品 1.wav")
        let b = temp.appendingPathComponent("成品 2.wav")
        try fm.copyItem(at: input, to: a)
        try fm.copyItem(at: input, to: b)
        let bytes = try Data(contentsOf: input).count
        func receipt(_ u: URL) -> ExportReceipt? {
            ExportReceipt.capture(path: u.path, bytes: bytes, source: input, target: temp)
        }
        guard let r1 = receipt(a), let r2 = receipt(b) else { exit(65) }
        precondition(receipt(input) == nil)
        let history = OutputHistory(storage: store)
        let first = StudioState(history: history)
        let old = Item(url: manual, relative: "")
        first.check.items = [old]
        first.check.selected = old.id
        first.check.items[0].state = "未见异常"
        history.record([r1,r1,r2])
        precondition(!history.saveFailed)
        first.go(.check)
        precondition(first.check.items.map(\.url) == [manual,a,b])
        precondition(first.check.items[0].id == old.id && first.check.items[0].state == "未见异常")
        precondition(first.check.pendingChecks && !first.check.running && first.check.activeWorkerCount == 0)
        first.check.selected = first.check.items[1].id
        first.check.clear(false)
        first.go(.convert)
        first.go(.check)
        precondition(first.check.items.map(\.url) == [manual,b])
        let next = StudioState(history: OutputHistory(storage: store))
        next.go(.check)
        precondition(next.check.items.map(\.url) == [b])
        next.check.receiveOutputs(restore: true)
        precondition(next.check.items.map(\.url) == [b,a])
        next.check.clear(true)
        let afterClear = StudioState(history: OutputHistory(storage: store))
        afterClear.go(.check)
        precondition(afterClear.check.items.isEmpty)
        try fm.removeItem(at: a)
        try fm.copyItem(at: input, to: a)
        precondition(!r1.matches)
        afterClear.check.receiveOutputs(restore: true)
        precondition(afterClear.check.items.map(\.url) == [b])
        try fm.removeItem(at: b)
        precondition(!r2.matches)
        try Data("{".utf8).write(to: store, options: .atomic)
        let broken = StudioState(history: OutputHistory(storage: store))
        broken.go(.check)
        precondition(broken.check.items.isEmpty)
        let queue = QueueModel(false)
        let export = temp.appendingPathComponent("export", isDirectory: true)
        try fm.createDirectory(at: export, withIntermediateDirectories: false)
        let bound = try OutputDirectory.bind(export)
        precondition(queue.approve(export) && !queue.hasActiveDestination)
        let binding = try OutputDirectory.Binding(bound)
        let reopened = try binding.reopen()
        precondition(reopened.matches)
        let invalid = try? await queue.checkedTarget(bound, relative: "empty/../unsafe")
        precondition(invalid == nil && !fm.fileExists(atPath: export.appendingPathComponent("empty").path))
        // Neither invalid media settings nor a missing helper may create folders.
        guard !fm.fileExists(atPath: QueueModel.tool("OrdinaryAudio").path) else { exit(73) }
        var low = Item(url: input, relative: "invalid/album")
        low.meta = AudioMeta(Title:"",Artist:"",Album:"",Label:"",Producer:"",ReleaseDate:"",Format:"WAV",
                             Warning:"",Channels:2,SampleRate:44100,Bits:16,seconds:1,thumbnail:nil,plans:[:])
        queue.manual = true
        queue.items = [low, Item(url: manual, relative: "missing/album")]
        queue.begin()
        for _ in 0..<2000 where queue.running { try await Task.sleep(nanoseconds: 2_000_000) }
        precondition(!queue.running && !queue.hasActiveDestination)
        precondition(queue.items.allSatisfy { $0.state == "失败" } && queue.items[0].note.contains("位深"))
        let empty = try fm.contentsOfDirectory(atPath: export.path)
        precondition(empty.isEmpty)
        print("PASS no idle handle and no directories on rejected conversion")
        let child = try await queue.checkedTarget(bound, relative: "ok")
        precondition(child.matches)
        let pathLink = export.appendingPathComponent("link")
        try fm.createSymbolicLink(at: pathLink, withDestinationURL: temp)
        let blocked0 = try? await queue.checkedTarget(bound, relative: "link")
        precondition(blocked0 == nil)
        let blocked1 = try? await queue.checkedTarget(bound, relative: "../outside")
        precondition(blocked1 == nil)
        for name in ["Master.DB-WAL", " .MASTER.DB-SHM. ", "RekordBox.XML", " Export.Pdb."] {
            let variant = export.appendingPathComponent(name)
            try Data().write(to: variant, options: .withoutOverwriting)
            let refusal = try? await queue.checkedTarget(bound, relative: "ok")
            precondition(refusal == nil)
            try fm.removeItem(at: variant)
        }
        let marker = child.url.appendingPathComponent("master.db")
        try Data().write(to: marker, options: .withoutOverwriting)
        let blocked2 = try? await queue.checkedTarget(bound, relative: "ok")
        precondition(blocked2 == nil)
        let report = try bound.writeReport(Data("{}".utf8))
        precondition(fm.fileExists(atPath: report.path))
        try fm.moveItem(at: export, to: temp.appendingPathComponent("old"))
        try fm.createDirectory(at: export, withIntermediateDirectories: false)
        precondition(!bound.matches && !child.matches && (try? binding.reopen()) == nil)
        precondition((try? bound.writeReport(Data("{}".utf8))) == nil)
        let contents = try fm.contentsOfDirectory(atPath: export.path)
        precondition(contents.isEmpty)
        print("PASS pinned output, protected child, link, traversal and report refusal")

        let sample = temp.appendingPathComponent("sample.wav")
        try fm.copyItem(at: input, to: sample)
        let source = Item(url: sample, relative: "")
        precondition(queue.sourceIsCurrent(source))
        let other = Item(url: a, relative: "")
        let inputs = ExportReceipt.Inputs([source, other])
        guard let actual = receipt(a) else { exit(70) }
        let alias = actual.path.replacingOccurrences(of: "/private/tmp/", with: "/tmp/")
        precondition(inputs.excludes(ExportReceipt(path: alias, identity: actual.identity)))
        precondition(inputs.excludes(ExportReceipt(path: "/unrelated.wav", identity: actual.identity)))
        try fm.removeItem(at: sample)
        try fm.createSymbolicLink(at: sample, withDestinationURL: input)
        precondition(!queue.sourceIsCurrent(source))
        try fm.removeItem(at: sample)
        try fm.copyItem(at: input, to: sample)
        precondition(!queue.sourceIsCurrent(source))
        let unknown = Data(#"{"Status":"失败","ErrorCode":"unknown_commit"}"#.utf8)
        do { _ = try QueueModel.decodeOutcome(2, unknown); exit(71) }
        catch is QueueModel.OutputUnconfirmed {}
        let cancelledUnknown = Data(#"{"Status":"取消","ErrorCode":"unknown_commit"}"#.utf8)
        var mixed = QueueModel.BatchOutcome()
        mixed.observe(0, Data(#"{"Status":"成功"}"#.utf8))
        precondition(mixed.canPublish(halted:false))
        mixed.observe(3, cancelledUnknown)
        do { _ = try QueueModel.decodeOutcome(3, cancelledUnknown); exit(74) }
        catch is QueueModel.OutputUnconfirmed {}
        precondition(!mixed.canPublish(halted:false))
        var lost = QueueModel.BatchOutcome()
        lost.observe(QueueModel.OutputUnconfirmed(cancelled: true))
        precondition(!lost.canPublish(halted:false))
        let failed = try QueueModel.decodeOutcome(2, Data(#"{"Status":"失败","ErrorCode":"invalid"}"#.utf8))
        precondition(failed.0 == "失败")
        queue.manual = true
        queue.items = [source]
        queue.items[0].state = "待核对"
        precondition(queue.executableCount == 0)
        print("PASS batch input identity, source replacement and unknown outcome")

        let finder = StudioState(history: OutputHistory(storage: nil))
        finder.go(.check)
        for file in [input, manual, sample, input] { finder.receiveFinder(file) }
        for _ in 0..<500 where finder.check.running { try await Task.sleep(nanoseconds: 2_000_000) }
        precondition(!finder.check.running && finder.check.items.count == 3)
        precondition(finder.check.items.map { $0.url.lastPathComponent } == [input,manual,sample].map { $0.lastPathComponent })
        finder.check.clear(true)
        finder.receiveFinder(input)
        finder.receiveFinder(sample)
        try fm.removeItem(at: sample)
        try fm.copyItem(at: input, to: sample)
        for _ in 0..<500 where finder.check.running { try await Task.sleep(nanoseconds: 2_000_000) }
        precondition(finder.check.items.count == 1 && finder.check.items[0].url.lastPathComponent == input.lastPathComponent)
        print("PASS Finder burst, arrival-time replacement veto and manual inspection")

        let downloads = temp.appendingPathComponent("load", isDirectory: true)
        try fm.createDirectory(at: downloads, withIntermediateDirectories: false)
        let track = downloads.appendingPathComponent("test.wav")
        try fm.copyItem(at: input, to: track)
        guard let absolute = realpath(downloads.path, nil) else { exit(72) }
        defer { free(absolute) }
        let folder = try TodayInventory.authorize(String(cString: absolute))
        weak var held: ConfirmedDownloadFolder.Lease?
        do {
            let lease = ConfirmedDownloadFolder.Lease(folder,nil)
            held = lease
            finder.check.add([track], root: downloads, access: lease)
        }
        for _ in 0..<500 where finder.check.running { try await Task.sleep(nanoseconds: 2_000_000) }
        precondition(held != nil && finder.check.items.last?.access === held)
        try fm.moveItem(at: downloads, to: temp.appendingPathComponent("moved"))
        precondition(held?.current == false)
        finder.check.clear(true)
        await Task.yield()
        precondition(held == nil)
        print("PASS retained lease and root replacement")
    }
}

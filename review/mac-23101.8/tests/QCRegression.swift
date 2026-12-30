// Build with -D QA in an isolated test bundle only. Does not launch the media helper.
import Foundation
import Darwin

func qaLog(_ message: String) {}

@main struct QCRegression {
    @MainActor static func main() throws {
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
        print("PASS native queue and persistence checks only")
    }
}

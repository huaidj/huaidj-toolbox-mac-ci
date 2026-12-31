// Build with -D QA in an isolated test bundle only. Does not launch the media helper.
import Foundation
import Darwin

func qaLog(_ message: String) {}

// QA assertions fail with a normal non-zero exit, never SIGTRAP/precondition crash dialogs.
// Same-name shadow of Swift's standard precondition; call-site semantics and exit code 133 stay unchanged.
func precondition(_ condition: @autoclosure () -> Bool, _ message: @autoclosure () -> String = "",
                  file: StaticString = #fileID, line: UInt = #line) {
    guard condition() else {
        let detail = message()
        FileHandle.standardError.write(Data("FAIL \(file):\(line)\(detail.isEmpty ? "" : " — \(detail)")\n".utf8))
        fflush(stdout)
        exit(133)
    }
}

@main struct QCRegression {
    @MainActor static func main() async {
        do {
            try await run()
        } catch {
            precondition(false, "uncaught error: \(error)")
        }
    }

    @MainActor static func run() async throws {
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
        let retained = OutputHistory(storage: nil)
        let queue = QueueModel(false, history: retained)
        guard let prior = receipt(a) else { exit(75) }
        let reportRoot = try OutputDirectory.bind(temp)
        let okRows: [[String:Any]] = [["Status":"成功", "OutputPath":a.path]]
        queue.complete = 1
        queue.batchSize = 1
        await queue.finishConversion(rows: okRows, outputs: [prior], batch: .init(), directory: reportRoot)
        guard let priorReport = queue.lastReport, let priorBatch = retained.recent()?.id else { exit(76) }
        let normal = try JSONSerialization.jsonObject(with: Data(contentsOf: priorReport)) as? [String:Any]
        precondition(normal?["batchCancelled"] as? Bool == false && queue.progress.hasPrefix("已完成"))

        let late = QueueModel(false, history: retained)
        late.running = true
        late.complete = 1
        late.batchSize = 1
        late.beforeReportSnapshot = { [weak late] in
            await Task.yield()
            late?.stop()
        }
        await late.finishConversion(rows: okRows, outputs: [prior], batch: .init(), directory: reportRoot)
        late.running = false
        guard let lateReport = late.lastReport else { exit(77) }
        let stopped = try JSONSerialization.jsonObject(with: Data(contentsOf: lateReport)) as? [String:Any]
        precondition(stopped?["batchCancelled"] as? Bool == true && late.progress.hasPrefix("已停止"))
        precondition(retained.recent()?.id == priorBatch)
        print("PASS final stop shared by JSON, progress and output history")

        let guarded = temp.appendingPathComponent("reports", isDirectory: true)
        try fm.createDirectory(at: guarded, withIntermediateDirectories: false)
        let guardedRoot = try OutputDirectory.bind(guarded)
        for scope in [guarded, temp] {
            let marker = scope.appendingPathComponent(" .MASTER.DB-Wal. ")
            let rejected = QueueModel(false, history: retained)
            rejected.running = true
            rejected.beforeReportSnapshot = { [weak rejected] in
                do { try Data().write(to: marker, options: .withoutOverwriting) }
                catch { exit(78) }
                rejected?.stop()
            }
            await rejected.finishConversion(rows: okRows, outputs: [prior], batch: .init(), directory: guardedRoot)
            rejected.running = false
            try fm.removeItem(at: marker)
            let remaining = try fm.contentsOfDirectory(atPath: guarded.path)
            precondition(remaining.isEmpty && rejected.lastReport == nil && rejected.report == nil)
            precondition(rejected.progress.hasPrefix("已停止") && rejected.progress.contains("报告未保存"))
            precondition(retained.recent()?.id == priorBatch)
        }
        print("PASS report blocked by late target or ancestor marker")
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
        precondition(queue.report == nil && queue.lastReport == nil)
        for _ in 0..<2000 where queue.running { try await Task.sleep(nanoseconds: 2_000_000) }
        precondition(!queue.running && !queue.hasActiveDestination)
        precondition(queue.items.allSatisfy { $0.state == "失败" } && queue.items[0].note.contains("位深"))
        let empty = try fm.contentsOfDirectory(atPath: export.path)
        precondition(empty.isEmpty && queue.report == nil && queue.lastReport == nil)
        precondition(queue.progress.contains("失败 2") && queue.progress.contains("未生成报告"))
        precondition(retained.recent()?.id == priorBatch && fm.fileExists(atPath: priorReport.path))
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
        let report = try bound.writeReport(Data("{}".utf8), validate: { bound.matches })
        precondition(fm.fileExists(atPath: report.path))
        try fm.moveItem(at: export, to: temp.appendingPathComponent("old"))
        try fm.createDirectory(at: export, withIntermediateDirectories: false)
        precondition(!bound.matches && !child.matches && (try? binding.reopen()) == nil)
        precondition((try? bound.writeReport(Data("{}".utf8), validate: { bound.matches })) == nil)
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

        let original = temp.appendingPathComponent("album", isDirectory: true)
        let alternate = temp.appendingPathComponent("other", isDirectory: true)
        let rawParent = temp.appendingPathComponent("via", isDirectory: true)
        let unsafeOut = rawParent.appendingPathComponent("unsafe-out", isDirectory: true)
        for folder in [original, alternate, rawParent] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        try fm.createDirectory(at: unsafeOut, withIntermediateDirectories: false)
        let real = original.appendingPathComponent("track.wav")
        try fm.copyItem(at: input, to: real)
        try fm.copyItem(at: input, to: alternate.appendingPathComponent("track.wav"))
        let link = rawParent.appendingPathComponent("alias")
        let through = link.appendingPathComponent("track.wav")
        try fm.createSymbolicLink(at: link, withDestinationURL: original)
        finder.check.clear(true)
        finder.receiveFinder(through)
        for _ in 0..<500 where finder.check.running { try await Task.sleep(nanoseconds: 2_000_000) }
        precondition(finder.check.items.count == 1 && finder.check.items.first?.sourceIdentity == ExportReceipt.Identity(real.path))
        finder.check.clear(true)
        let leaf = original.appendingPathComponent("leaf.wav")
        try fm.createSymbolicLink(at: leaf, withDestinationURL: real)
        @MainActor func admitted(_ url: URL) async -> Bool {
            guard let expected = finder.check.finderSnapshot(url) else { return false }
            return await finder.check.finderFile(url, expected: expected) != nil
        }
        let linkedLeaf = await admitted(link.appendingPathComponent("leaf.wav"))
        precondition(!linkedLeaf)
        let direct = await admitted(real)
        precondition(direct)
        if real.path.hasPrefix("/private/tmp/") {
            let systemAlias = URL(fileURLWithPath: String(real.path.dropFirst(8)))
            let mapped = await admitted(systemAlias)
            precondition(mapped)
        }
        let remote = URL(string: "file://nonlocal.invalid/fixture.wav")!
        precondition(!QueueModel.localFinderURL(remote))
        finder.check.running = true
        let oldNote = finder.downloads.note
        finder.receiveFinder(remote)
        finder.check.running = false
        precondition(finder.downloads.note == oldNote)
        let hidden = rawParent.appendingPathComponent("master.db")
        try Data().write(to: hidden, options: .withoutOverwriting)
        let directInRaw = rawParent.appendingPathComponent("direct.wav")
        try fm.copyItem(at: input, to: directInRaw)
        let strictItem = Item(url: directInRaw, relative: "")
        precondition(strictItem.sourceIdentity != nil)
        let strict = QueueModel(true, history: OutputHistory(storage: nil))
        let dropSource = finder.downloads
        let priorFolder = dropSource.folder
        do {
            try fm.setAttributes([.posixPermissions: 0o100], ofItemAtPath: rawParent.path)
            defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: rawParent.path) }
            guard (try? fm.contentsOfDirectory(atPath: rawParent.path)) == nil,
                  ExportReceipt.Identity(through.path) != nil else { exit(79) }
            let unavailable = await admitted(through)
            precondition(!unavailable)
            let unavailableCanonical = await admitted(directInRaw)
            precondition(!unavailableCanonical)
            precondition(!strict.acceptsSource(directInRaw) && !strict.acceptsSource(unsafeOut))
            strict.add([directInRaw])
            for _ in 0..<500 where strict.running { try await Task.sleep(nanoseconds: 2_000_000) }
            precondition(!strict.running && strict.items.isEmpty && strict.progress.contains("跳过 1 项"))
            precondition(!strict.approve(unsafeOut) && strict.destination == nil)
            var preflightRejected = false
            do {
                try await strict.preflight(strictItem, relative: "", manual: false, mode: 0, rate: "keep")
            } catch {
                preflightRejected = error.localizedDescription.contains("文件已更换或暂时不可用")
            }
            precondition(preflightRejected)
            precondition(!dropSource.select(unsafeOut, strict))
            precondition(dropSource.folder?.folder == priorFolder?.folder &&
                         dropSource.note == TodayInventory.Problem.invalid.localizedDescription)
            let unsafeDropRejected = await dropSource.receive([unsafeOut], strict)
            precondition(!unsafeDropRejected && dropSource.folder?.folder == priorFolder?.folder)
            let directDropRejected = await dropSource.receive([directInRaw], strict)
            precondition(!directDropRejected)
            precondition(!strict.running && strict.items.isEmpty && strict.destination == nil)
        }
        precondition(!strict.acceptsSource(directInRaw) && !strict.acceptsSource(unsafeOut))
        precondition(!strict.approve(unsafeOut) && strict.destination == nil)
        let marked = QueueModel(true, history: OutputHistory(storage: nil))
        marked.add([directInRaw])
        for _ in 0..<500 where marked.running { try await Task.sleep(nanoseconds: 2_000_000) }
        precondition(!marked.running && marked.items.isEmpty && marked.progress.contains("跳过 1 项"))
        precondition(!dropSource.select(unsafeOut, strict) && dropSource.folder?.folder == priorFolder?.folder)
        print("PASS non-Finder strict raw and physical ancestor veto for ordinary entries")
        try fm.removeItem(at: hidden)
        precondition(strict.acceptsSource(directInRaw) && strict.acceptsSource(unsafeOut))
        let manualOK = QueueModel(true, history: OutputHistory(storage: nil))
        manualOK.add([directInRaw])
        for _ in 0..<500 where manualOK.running { try await Task.sleep(nanoseconds: 2_000_000) }
        precondition(!manualOK.running && manualOK.items.map { $0.url.lastPathComponent } == ["direct.wav"])
        let dropped = QueueModel(true, history: OutputHistory(storage: nil))
        let droppedAccepted = await dropSource.receive([directInRaw], dropped)
        precondition(droppedAccepted)
        for _ in 0..<500 where dropped.running { try await Task.sleep(nanoseconds: 2_000_000) }
        precondition(!dropped.running && dropped.items.map { $0.url.lastPathComponent } == ["direct.wav"])
        precondition(dropped.progress == "添加 1 首 · 跳过 0 项" && dropSource.note.isEmpty)
        print("PASS ordinary manual add and drag/drop succeed after ancestor is readable and clean")
        // A mixed drop must account for prefiltered unsafe files in both the
        // queue progress and the download-source warning note. The strict
        // check inside add() still runs for the safe subset.
        let direct2InRaw = rawParent.appendingPathComponent("direct2.wav")
        try fm.copyItem(at: input, to: direct2InRaw)
        try Data().write(to: hidden, options: .withoutOverwriting)
        dropSource.note = ""
        let unsafeOnly = QueueModel(true, history: OutputHistory(storage: nil))
        let unsafeOnlyAccepted = await dropSource.receive([directInRaw], unsafeOnly)
        precondition(!unsafeOnlyAccepted &&
                     !unsafeOnly.running && unsafeOnly.items.isEmpty &&
                     unsafeOnly.progress == "等待添加文件" &&
                     dropSource.note == TodayInventory.Problem.invalid.localizedDescription)
        let mixedDrop = QueueModel(true, history: OutputHistory(storage: nil))
        let mixedAccepted = await dropSource.receive([sample, directInRaw, direct2InRaw], mixedDrop)
        precondition(mixedAccepted)
        for _ in 0..<500 where mixedDrop.running { try await Task.sleep(nanoseconds: 2_000_000) }
        precondition(!mixedDrop.running && mixedDrop.items.map { $0.url.lastPathComponent } == [sample.lastPathComponent])
        precondition(mixedDrop.progress == "添加 1 首 · 跳过 2 项")
        precondition(dropSource.note == "已跳过 2 项：" + TodayInventory.Problem.invalid.localizedDescription)
        // A valid dropped folder is accepted even when all dropped files are
        // unsafe: keep the acceptance, but report the skipped files as a
        // warning instead of the bare "no valid folder" error.
        let folderOnlyUnsafe = QueueModel(true, history: OutputHistory(storage: nil))
        let safeDropFolder = temp.appendingPathComponent("downloads", isDirectory: true)
        try fm.createDirectory(at: safeDropFolder, withIntermediateDirectories: false)
        guard let safeDropReal = realpath(safeDropFolder.path, nil) else { exit(80) }
        let safeDropURL = URL(fileURLWithPath: String(cString: safeDropReal), isDirectory: true)
        free(safeDropReal)
        let folderOnlyUnsafeAccepted = await dropSource.receive([safeDropURL, directInRaw], folderOnlyUnsafe)
        precondition(folderOnlyUnsafeAccepted)
        try await Task.sleep(nanoseconds: 250_000_000)
        precondition(!folderOnlyUnsafe.running && folderOnlyUnsafe.items.isEmpty &&
                     folderOnlyUnsafe.progress == "等待添加文件")
        precondition(dropSource.folder?.folder.path == safeDropURL.path)
        precondition(dropSource.note == "已跳过 1 项：" + TodayInventory.Problem.invalid.localizedDescription)
        try fm.removeItem(at: hidden)
        print("PASS mixed drag/drop counts prefiltered skips and warns in note")
        print("PASS valid download folder with only unsafe dropped files keeps folder and warns with skip count")
        print("PASS search-only raw ancestor veto, locality and ordinary file")
        for folder in [rawParent, original] {
            let mark = folder.appendingPathComponent(" .Master.DB ")
            try Data().write(to: mark, options: .withoutOverwriting)
            let marked = await admitted(through)
            precondition(!marked)
            try fm.removeItem(at: mark)
        }
        let forbidden = rawParent.appendingPathComponent("PIONEER")
        try fm.createSymbolicLink(at: forbidden, withDestinationURL: original)
        let unsafeName = await admitted(forbidden.appendingPathComponent("track.wav"))
        precondition(!unsafeName)
        finder.receiveFinder(input)
        finder.receiveFinder(through)
        try fm.removeItem(at: link)
        try fm.createSymbolicLink(at: link, withDestinationURL: alternate)
        for _ in 0..<500 where finder.check.running { try await Task.sleep(nanoseconds: 2_000_000) }
        precondition(finder.check.items.count == 1 && finder.check.items.first?.sourceIdentity == ExportReceipt.Identity(input.path))
        print("PASS Finder parent alias, leaf and marker vetoes, deferred retarget")

        // F-R6-3: a count-only refresh (appearance, scan change, day/time-zone
        // change, activation) that runs while a drop prefilter is in flight
        // must not invalidate the pending drop or silently discard it.
        let refreshSource = DownloadSource(cache: temp.appendingPathComponent("refresh-cache.json"))
        let refreshHome = temp.appendingPathComponent("refresh-home", isDirectory: true)
        let refreshFolder = refreshHome.appendingPathComponent("Downloads", isDirectory: true)
        try fm.createDirectory(at: refreshFolder, withIntermediateDirectories: true)
        let refreshQueue = QueueModel(true, history: OutputHistory(storage: nil))
        guard let refreshReal = realpath(refreshFolder.path, nil) else { exit(81) }
        let refreshCanonical = URL(fileURLWithPath: String(cString: refreshReal), isDirectory: true)
        free(refreshReal)
        precondition(refreshSource.select(refreshCanonical, refreshQueue))
        for _ in 0..<500 where refreshSource.loading { try await Task.sleep(nanoseconds: 2_000_000) }
        let refreshFile = refreshFolder.appendingPathComponent("today.wav")
        try fm.copyItem(at: input, to: refreshFile)
        refreshSource.beforeAdmissionForTest = { @MainActor in
            refreshSource.refresh()
        }
        let refreshAccepted = await refreshSource.receive([refreshFile], refreshQueue)
        precondition(refreshAccepted)
        for _ in 0..<500 where refreshQueue.running { try await Task.sleep(nanoseconds: 2_000_000) }
        precondition(refreshQueue.items.map(\.url.lastPathComponent) == ["today.wav"])
        refreshSource.beforeAdmissionForTest = nil
        refreshSource.cancel()
        print("PASS count-only refresh does not cancel an in-flight drop")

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

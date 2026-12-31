import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers

struct Recommendation:Decodable,Equatable {
    let action:String
    let note:String
}
struct AudioMeta:Decodable,Equatable {
    let Title,Artist,Album,Label,Producer,ReleaseDate,Format,Warning:String
    let Channels,SampleRate,Bits:Int
    let seconds:Double
    let thumbnail:Data?
    let plans:[String:Recommendation]
}
struct Artwork:Decodable {let Cover:Data?; let peaks:[Float]}
struct Item: Identifiable {
    let id = UUID()
    let url: URL
    let relative: String
    let sourceIdentity: ExportReceipt.Identity?
    let access: ConfirmedDownloadFolder.Lease?
    init(url: URL, relative: String, access: ConfirmedDownloadFolder.Lease? = nil) {
        self.url = url
        self.relative = relative
        self.access = access
        sourceIdentity = ExportReceipt.Identity(url.path)
    }
    var alias = ""
    var meta:AudioMeta?
    var image:NSImage?
    var brief:QualityBrief?
    var bytes=0
    var player=""
    var title:String{alias.isEmpty ? (meta?.Title ?? url.deletingPathExtension().lastPathComponent):alias}
    var artist:String{meta?.Artist.isEmpty == false ? meta!.Artist:"未知艺人"}
    var codec:String{meta?.Format ?? url.pathExtension.uppercased()}
    var spec:String{
        guard let m=meta, m.SampleRate>0 else{return ""}
        let hz=Double(m.SampleRate)/1000
        return hz.formatted(.number.precision(.fractionLength(0...3)))+" kHz"+(m.Bits>0 ? " · \(m.Bits) bit":"")
    }
    var duration:String{let n=Int(meta?.seconds ?? 0);return n>0 ? String(format:"%d:%02d",n/60,n%60):"—"}

    var state = "等待"
    var note = ""
    var output = ""
    var exportReceipt: ExportReceipt?
    var name:String { alias.isEmpty ? url.lastPathComponent : alias }
}

struct Profile: Decodable { let id: String; let label: String }
struct Catalog: Decodable { let devices: [Profile] }
let modes = ["Aiff24","Aiff16","Wav24","Wav16","Flac","Mp3","M4a"]
let modeLabels = ["AIFF 24 位","AIFF 16 位","WAV 24 位","WAV 16 位","FLAC","MP3 320 kbps","M4A 256 kbps"]
let rates = ["keep","44100","48000","88200","96000"]

private enum WorkLimits {
    static var metadata: Int {
        #if QA
        if let raw = ProcessInfo.processInfo.environment["SPEED_READERS"], let n = Int(raw), (1...4).contains(n) { return n }
        #endif
        let info = ProcessInfo.processInfo
        return info.activeProcessorCount <= 2 || info.physicalMemory < 8 * 1024 * 1024 * 1024 ? 1 :
            info.physicalMemory < 16 * 1024 * 1024 * 1024 ? 2 : 4
    }
    static var conversion: Int {
        #if QA
        if let raw = ProcessInfo.processInfo.environment["SPEED_CONVERTERS"], let n = Int(raw), (1...2).contains(n) { return n }
        #endif
        let info = ProcessInfo.processInfo
        return info.activeProcessorCount <= 2 || info.physicalMemory < 16 * 1024 * 1024 * 1024 ? 1 : 2
    }
}

@MainActor
final class QueueModel: ObservableObject {
    @Published var items = [Item]()
    @Published var selected:UUID?
    @Published var running = false
    private(set) var importing = false
    var importFinished: ((Bool) -> Void)?
    @Published var progress = "等待添加文件"
    @Published var review = false
    @Published var device = ""
    @Published var manual = false
    @Published var mode = 0
    @Published var rate = "keep"
    @Published var preserve = true
    @Published private(set) var destination: URL?
    private var outputRoot: OutputDirectory?
    private var defaultParent: OutputDirectory.Binding?
    private var selectedRoot: OutputDirectory.Binding?
    #if QA
    var hasActiveDestination: Bool { outputRoot != nil }
    #endif
    private var previewProcess: Process?
    @Published var planned = ""
    @Published var filter=""
    @Published var peaks=[Float]()
    @Published var artwork:NSImage?
    @Published var detail=true
    @Published var forceDetail=false
    @Published var complete=0
    @Published var batchSize=0
    @Published private(set) var activeReads = 0
    var reading: Bool { activeReads > 0 }
    private let leaseCoordinator = UpdateGatePaths.coordinator()
    private var operationLease: UpdateLease?
    private var readLease: UpdateLease?
    /// The exclusive install/rollback lease is shared across processes. Reads and running tasks
    /// (including stop/cancel cleanup until every worker has exited) hold a business lease so a
    /// concurrent updater can never apply an overlay while this process is busy.
    @discardableResult
    func beginRead() -> Bool {
        if activeReads == 0 {
            let role: UpdateLeaseRole = scan ? .qualityCheck : .conversion
            guard let lease = try? leaseCoordinator.acquireBusinessLease(role: role, note: "preview read") else { return false }
            readLease = lease
        }
        activeReads += 1
        return true
    }
    func endRead() {
        precondition(activeReads > 0)
        activeReads -= 1
        if activeReads == 0 { readLease?.release(); readLease = nil }
    }
    @Published var lastReport:URL?
    private var previewGeneration = 0
    var executableCount:Int{items.filter{["等待","失败","取消"].contains($0.state) && canRun($0)}.count}
    func canRun(_ t:Item)->Bool{
        if scan{return true}
        if manual{return true}
        guard !device.isEmpty,let a=t.meta?.plans[device]?.action else{return false}
        return ["keep","convert"].contains(a)
    }
    func plan(_ t:Item)->String{
        if !t.output.isEmpty{return URL(fileURLWithPath:t.output).pathExtension.uppercased()}
        if manual{return modeLabels[mode]}
        if device.isEmpty{return "自动"}
        if !canRun(t){return "需核对"}
        return t.meta?.plans[device]?.note.components(separatedBy:" · ").first ?? "—"
    }
    func advice(_ t:Item)->String{
        if t.state=="成功"{return t.note}
        if manual{return modeLabels[mode]+" · "+(rate=="keep" ? "跟随源采样率":rate+" Hz")}
        if device.isEmpty{return "选择机器后匹配输出规格。"}
        return t.meta?.plans[device]?.note ?? t.note
    }

    let scan:Bool
    private let history: OutputHistory?
    private var presentedBatch: UUID?
    var hasRecentOutputs: Bool { history?.recent() != nil }
    var pendingChecks: Bool { scan && items.contains { $0.state == "等待" } }
    var halted = false
    var stdin:Pipe?
    var child: Process?
    var report:URL?
    private struct OwnedWork { let process: Process; let input: Pipe }
    private var ownedWork = [UUID: OwnedWork]()
    var activeWorkerCount: Int { ownedWork.count }
    var metadataWorkerLimit: Int { WorkLimits.metadata }
    var conversionWorkerLimit: Int { scan ? 1 : WorkLimits.conversion }

    private func synchronizeHandles() {
        let work = ownedWork.values.first
        child = work?.process
        stdin = work?.input
    }

    private func runBounded(_ indices: [Int], limit: Int,
                            operation: @escaping @MainActor (Int) async -> Void) async {
        await withTaskGroup(of: Void.self) { group in
            let count = min(limit, indices.count)
            for i in indices.prefix(count) {
                group.addTask { @MainActor in
                    guard !self.halted else { return }
                    await operation(i)
                }
            }
            var cursor = count
            while await group.next() != nil {
                if !halted && cursor < indices.count {
                    let i = indices[cursor]; cursor += 1
                    group.addTask { @MainActor in
                        guard !self.halted else { return }
                        await operation(i)
                    }
                }
            }
        }
    }

    var current:Item? { items.first{ $0.id == selected } }
    var visible:[Item] {
        items.filter{ t in (!review || ["需复核","无法判断"].contains(t.state)) && (filter.isEmpty || (t.title+" "+t.artist+" "+t.name).localizedCaseInsensitiveContains(filter))}
    }
    let profiles:[Profile]
    init(_ scan:Bool, history: OutputHistory? = nil) {
        self.history = history
        self.scan=scan

        let u=Bundle.main.resourceURL!.appendingPathComponent("devices.json")
        profiles=(try? JSONDecoder().decode(Catalog.self,from:Data(contentsOf:u)))?.devices ?? []
        #if !QA
        if !scan {
            let music = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music", isDirectory: true)
            let proposed = music.appendingPathComponent("HuaiDJ Converted", isDirectory: true)
            if !approve(proposed), !FileManager.default.fileExists(atPath: proposed.path),
               let parent = try? OutputDirectory.bind(music), permitted(music) {
                defaultParent = try? OutputDirectory.Binding(parent)
                if defaultParent != nil { destination = proposed }
            }
        }
        #endif
    }
    static func tool(_ name:String)->URL {
        Bundle.main.bundleURL.resolvingSymlinksInPath().appendingPathComponent("Contents/Helpers/"+name)
    }
    func addFiles() {
        guard !running else {return}
        let p=NSOpenPanel();p.canChooseFiles=true;p.canChooseDirectories=false;p.allowsMultipleSelection=true
        if p.runModal() == .OK { add(p.urls) }
    }
    nonisolated private static let protectedExtensions:Set<String>=["db","edb","pdb","sqlite","sqlite3","csv"]
    nonisolated static let audioFileExtensions:Set<String>=["aiff","aif","wav","mp3","m4a","flac","aac","opus","ogg"]
    nonisolated private static let libraryMarkers:Set<String>=["master.db","master.db-wal","master.db-shm","rekordbox.xml","export.pdb"]
    nonisolated private static func isExistingAudioFile(_ url:URL)->Bool{
        guard Self.audioFileExtensions.contains(url.pathExtension.lowercased()) else{return false}
        var isDir:ObjCBool=false
        return FileManager.default.fileExists(atPath:url.path,isDirectory:&isDir) && !isDir.boolValue
    }
    nonisolated private func isExistingAudioFile(_ url:URL)->Bool{ Self.isExistingAudioFile(url) }
    // Boundary v2: directory components are strict; an existing ordinary audio file may contain
    // "rekordbox" in its own name (e.g. "my rekordbox mix.wav"). Links are resolved, not blanket
    // rejected; both spellings are checked so /tmp and symlinked music folders work.
    nonisolated private static func cleanComponents(_ url:URL,leafAudio:Bool)->Bool{
        let parts=url.pathComponents
        for (i,p) in parts.enumerated(){
            let k=p.lowercased().trimmingCharacters(in:CharacterSet(charactersIn:" ."))
            if k.isEmpty{continue}
            let leaf=i==parts.count-1
            if !(leaf && leafAudio){
                if k.contains("rekordbox"){return false}
                if ["pioneer","pioneer dj","pioneerdj","alphatheta"].contains(k){return false}
            }
            if Self.protectedExtensions.contains((k as NSString).pathExtension){return false}
        }
        return true
    }
    nonisolated private func cleanComponents(_ url:URL,leafAudio:Bool)->Bool{
        Self.cleanComponents(url,leafAudio:leafAudio)
    }
    // Name-only signature of a renamed library root: master.db / rekordbox.xml / export.pdb
    // (also -wal/-shm) in the item's folder or any ancestor. The databases are never opened.
    // Scoped to a single import. Recheck directory identity and modification time on every hit.
    private final class MarkerIndex {
        struct Entry {
            let inode: UInt64
            let device: Int32
            let stamp: timespec
            let changed: timespec
            let marked: Bool
            func matches(_ st: stat) -> Bool {
                inode == st.st_ino && device == st.st_dev &&
                    changed.tv_sec == st.st_ctimespec.tv_sec && changed.tv_nsec == st.st_ctimespec.tv_nsec &&
                    stamp.tv_sec == st.st_mtimespec.tv_sec && stamp.tv_nsec == st.st_mtimespec.tv_nsec
            }
        }
        var entries: [String:Entry] = [:]
    }
    // A case-sensitive volume may contain a padded or differently cased marker.
    // Keep that full check, including ancestors, on a serial background actor.
    // Identical directory revisions share one cache across the two workers.
    private struct MarkerProof {
        let entries: [String:MarkerIndex.Entry]
        var current: Bool {
            !entries.isEmpty && entries.allSatisfy { path, entry in
                var st = stat()
                return !entry.marked && stat(path, &st) == 0 && entry.matches(st)
            }
        }
    }
    private enum FinderCheck {
        case ordinary
        case alias(MarkerProof)
        var current: Bool {
            switch self {
            case .ordinary: return true
            case .alias(let proof): return proof.current
            }
        }
    }
    private actor MarkerChecks {
        private let index = MarkerIndex()
        func allow(_ owner: QueueModel, _ urls: [URL]) -> Bool {
            urls.allSatisfy { owner.permitted($0, index) }
        }
        func finder(_ owner: QueueModel, raw: URL, expected: FinderFile) -> FinderCheck? {
            guard owner.finderSnapshot(raw) == expected else { return nil }
            let physical = URL(fileURLWithPath: expected.path, isDirectory: false)
            // Only canonical files and the verified /tmp and /var system mappings
            // get the ordinary local path policy. Custom aliases must be provable.
            if ExportReceipt.canonical(raw.path) == nil {
                let fresh = MarkerIndex()
                guard !owner.libraryMarkerNear(raw, fresh, asProvided: true, strict: true),
                      !owner.libraryMarkerNear(physical, fresh, asProvided: true, strict: true),
                      owner.permitted(raw, fresh), owner.permitted(physical, fresh) else { return nil }
                return .alias(MarkerProof(entries: fresh.entries))
            }
            guard !owner.libraryMarkerNear(raw, index, asProvided: true, strict: true),
                  !owner.libraryMarkerNear(physical, index, asProvided: true, strict: true),
                  owner.permitted(raw, index), owner.permitted(physical, index) else { return nil }
            return .ordinary
        }
        // No prior cache may authorize a report. Preserve every checked directory
        // revision for a bounded recheck after the hop back to the main actor.
        func report(_ owner: QueueModel, _ url: URL) -> MarkerProof? {
            let fresh = MarkerIndex()
            let physical = url.resolvingSymlinksInPath()
            guard owner.cleanComponents(url, leafAudio: false),
                  owner.cleanComponents(physical, leafAudio: false),
                  !owner.libraryMarkerNear(url, fresh, asProvided: true, strict: true),
                  !owner.libraryMarkerNear(physical, fresh, asProvided: true, strict: true) else { return nil }
            return MarkerProof(entries: fresh.entries)
        }
    }
    private let markerChecks = MarkerChecks()
    nonisolated private static func libraryMarkerNear(_ url:URL, _ index:MarkerIndex, asProvided: Bool = false, strict: Bool = false)->Bool{
        let std = asProvided ? url : url.standardizedFileURL
        var isDir:ObjCBool=false
        let exists=FileManager.default.fileExists(atPath:std.path,isDirectory:&isDir)
        // Walk NSString paths: URL.deletingLastPathComponent() on macOS turns "/" into "/.."
        // and never equals its parent, which made the old URL-based walk loop forever.
        var cur=(exists && isDir.boolValue) ? std.path : (std.path as NSString).deletingLastPathComponent
        let fm=FileManager.default
        var steps=0
        while !cur.isEmpty && steps<1024{
            steps+=1
            var st = stat()
            let cacheable = stat(cur, &st) == 0
            if strict && (!cacheable || !QueueModel.localFinderURL(URL(fileURLWithPath: cur, isDirectory: true))) {
                return true
            }
            if cacheable, let entry = index.entries[cur], entry.matches(st) {
                if entry.marked { return true }
            } else if let names = try? fm.contentsOfDirectory(atPath:cur) {
                let marked = names.contains { Self.libraryMarkers.contains($0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " ."))) }
                if cacheable && (index.entries.count < 4096 || index.entries[cur] != nil) {
                    index.entries[cur] = .init(inode:st.st_ino, device:st.st_dev, stamp:st.st_mtimespec, changed:st.st_ctimespec, marked:marked)
                }
                if marked { return true }
            } else if strict { return true }
            let parent=(cur as NSString).deletingLastPathComponent
            if parent == cur || parent.isEmpty { return strict && cur != "/" }
            cur=parent
        }
        return strict
    }
    nonisolated private func libraryMarkerNear(_ url:URL, _ index:MarkerIndex, asProvided: Bool = false, strict: Bool = false)->Bool{
        Self.libraryMarkerNear(url,index,asProvided:asProvided,strict:strict)
    }
    nonisolated private static func permitted(_ u:URL, _ index:MarkerIndex)->Bool{
        guard u.isFileURL else{return false}
        #if QA
        qaLog("permit begin \(u.path)")
        #endif
        // standardizedFileURL only removes ./..; resolvingSymlinksInPath canonicalises an
        // ancestor alias (e.g. /tmp/lib-link/sub -> .../rekordbox/sub) before the name check.
        let raw=u.standardizedFileURL
        let resolved=u.resolvingSymlinksInPath().standardizedFileURL
        #if QA
        qaLog("permit resolved \(resolved.path)")
        #endif
        for url in [raw,resolved]{
            #if QA
            qaLog("permit name check \(url.path)")
            #endif
            if !Self.cleanComponents(url,leafAudio:Self.isExistingAudioFile(url)){return false}
        }
        #if QA
        qaLog("permit markers raw")
        #endif
        // Every entry (Finder, manual add, drag/drop, approve, preflight, report
        // and download loading) shares the strict raw + physical ancestor rule:
        // a marked, unreadable or non-local ancestor vetoes permission.
        if Self.libraryMarkerNear(raw, index, asProvided: true, strict: true)
            || Self.libraryMarkerNear(resolved, index, asProvided: true, strict: true) { return false }
        #if QA
        qaLog("permit allowed \(u.lastPathComponent)")
        #endif
        return true
    }
    nonisolated private func permitted(_ u:URL, _ index:MarkerIndex = MarkerIndex())->Bool{
        Self.permitted(u,index)
    }
    // Detached drops use only this pure, cancellation-aware snapshot helper:
    // no QueueModel actor state or reference crosses the task boundary.
    nonisolated static func acceptedSourcesPreview(_ urls:[URL]) -> [(url:URL, identity:ExportReceipt.Identity)] {
        let index = MarkerIndex()
        var accepted = [(url:URL, identity:ExportReceipt.Identity)]()
        accepted.reserveCapacity(urls.count)
        for url in urls {
            if Task.isCancelled { break }
            if url.isFileURL && permitted(url, index)
                && (try? url.resourceValues(forKeys:[.volumeIsLocalKey]).volumeIsLocal) == true,
               let identity = ExportReceipt.Identity(url.path) {
                accepted.append((url, identity))
            }
        }
        return accepted
    }
    func acceptsSource(_ url:URL) -> Bool {
        acceptedSources([url]).count == 1
    }
    // Drag/drop checks all dropped files with one shared, revision-checked
    // marker index. Actual queue admission still repeats the strict check.
    func acceptedSources(_ urls:[URL]) -> [URL] {
        let index = MarkerIndex()
        return urls.filter {
            $0.isFileURL && permitted($0, index)
                && (try? $0.resourceValues(forKeys:[.volumeIsLocalKey]).volumeIsLocal) == true
        }
    }
    struct FinderFile: Equatable {
        let path: String
        let identity: ExportReceipt.Identity
    }
    nonisolated static func localFinderURL(_ url: URL) -> Bool {
        guard url.isFileURL, ["", "localhost"].contains(url.host?.lowercased() ?? ""),
              !url.path.utf8.contains(0), !url.pathComponents.contains("..") else { return false }
        let fresh = URL(fileURLWithPath: url.path, isDirectory: url.hasDirectoryPath)
        return (try? fresh.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true
    }

    // Arrival binds metadata only. No directory listing runs on this path.
    nonisolated func finderSnapshot(_ raw: URL) -> FinderFile? {
        guard Self.audioFileExtensions.contains(raw.pathExtension.lowercased()),
              Self.localFinderURL(raw), cleanComponents(raw, leafAudio: true),
              let initial = ExportReceipt.Identity(raw.path) else { return nil }
        let physical = raw.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(raw.lastPathComponent, isDirectory: false).standardizedFileURL
        guard Self.localFinderURL(physical), cleanComponents(physical, leafAudio: true),
              let resolved = ExportReceipt.canonical(physical.path),
              let identity = ExportReceipt.Identity(resolved.path), identity == initial,
              ExportReceipt.Identity(raw.path) == identity else { return nil }
        return FinderFile(path: resolved.path, identity: identity)
    }

    func finderFile(_ raw: URL, expected: FinderFile) async -> FinderFile? {
        guard let check = await markerChecks.finder(self, raw: raw, expected: expected),
              !halted, !Task.isCancelled, finderSnapshot(raw) == expected, check.current else { return nil }
        return expected
    }

    func acceptsFinderFolder(_ url: URL, expected: TodayInventory.Folder) async -> Bool {
        guard Self.localFinderURL(url), (try? TodayInventory.authorize(url.path)) == expected,
              await markerChecks.allow(self, [url]), !halted, !Task.isCancelled,
              Self.localFinderURL(url), (try? TodayInventory.authorize(url.path)) == expected else { return false }
        return true
    }

    func add(_ urls:[URL], root:URL? = nil, access: ConfirmedDownloadFolder.Lease? = nil,
             expected: [FinderFile]? = nil,
             finderFolder: (URL, TodayInventory.Folder, DownloadSource)? = nil,
             preSkipped: Int = 0,
             expectedIdentities: [ExportReceipt.Identity]? = nil) {
        guard !running, expected == nil || expected?.count == urls.count,
              expectedIdentities == nil || expectedIdentities?.count == urls.count else { return }
        let baseURL = root?.resolvingSymlinksInPath().standardizedFileURL
        let limit=scan ? 500 : 10000
        let exts=Set(["aiff","aif","wav","mp3","m4a","flac","aac","opus","ogg"])
        var seen=Set(items.map{$0.url.path})
        let original=items.count;filter=""
        importing = true
        running=true;halted=false;review=false;progress="正在添加…"
        Task {
            if let (url, folder, downloads) = finderFolder {
                await downloads.admitFinderFolder(url, expected: folder, queue: self)
            }
            var count=0,skipped=max(0, preSkipped)
            let index = MarkerIndex()
            var pending = [Item]()
            @MainActor func publish() {
                guard !pending.isEmpty else { return }
                items.append(contentsOf: pending)
                pending.removeAll(keepingCapacity: true)
            }
            @MainActor func one(_ u:URL,_ relative:String, _ original: FinderFile?,
                                _ expectedIdentity: ExportReceipt.Identity? = nil) {
                let key=u.standardizedFileURL.path
                guard exts.contains(u.pathExtension.lowercased()),!seen.contains(key), original != nil || permitted(u, index),
                  let v=try? u.resourceValues(forKeys:[.isSymbolicLinkKey,.isRegularFileKey,.volumeIsLocalKey]),
                  v.isSymbolicLink != true,v.isRegularFile == true,v.volumeIsLocal != false else{skipped+=1;return}
                let row = Item(url: u.standardizedFileURL, relative: relative, access: access)
                guard row.sourceIdentity != nil, v.volumeIsLocal == true, access?.permits(u) != false,
                      ExportReceipt.canonical(row.url.path) != nil else { skipped += 1; return }
                if let expectedIdentity {
                    guard row.sourceIdentity == expectedIdentity else { skipped += 1; return }
                }
                if let original, row.url.path != original.path || row.sourceIdentity != original.identity {
                    skipped += 1
                    return
                }
                seen.insert(key)
                pending.append(row)
            }
            for (position, raw) in urls.enumerated() {
                if items.count+pending.count>=limit || halted || count>=50000 {break}
                count+=1
                if count%64==0 { publish(); await Task.yield(); if halted {break} }
                if let expected {
                    guard let file = await finderFile(raw, expected: expected[position]) else {
                        if halted || Task.isCancelled { break }
                        skipped += 1
                        continue
                    }
                    one(URL(fileURLWithPath: file.path, isDirectory: false), "", file)
                    continue
                }
                guard permitted(raw, index) else{skipped+=1;continue}
                let rawAttr=try? raw.resourceValues(forKeys:[.isSymbolicLinkKey,.volumeIsLocalKey])
                if rawAttr?.isSymbolicLink == true || rawAttr?.volumeIsLocal == false {skipped+=1;continue}
                // Enumerate the canonical target, never a symlinked ancestor alias.
                let u=raw.resolvingSymlinksInPath().standardizedFileURL
                let attr=try? u.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey,.volumeIsLocalKey])
                if attr?.isSymbolicLink == true || attr?.volumeIsLocal == false {skipped+=1;continue}
                guard attr?.isDirectory == false else { skipped += 1; continue }
                let rel = baseURL.flatMap { base -> String? in
                    guard u.path.hasPrefix(base.path + "/") else {return nil}
                    return u.deletingLastPathComponent().pathComponents.dropFirst(base.pathComponents.count).joined(separator:"/")
                }
                if root != nil && rel == nil { skipped += 1; continue }
                one(u,rel ?? "",expected?[position],expected == nil ? expectedIdentities?[position] : nil)
            }
            publish()
            if selected==nil {selected=items.first?.id}
            if !scan{
                let indices = items.indices.filter { $0 >= original && items[$0].meta == nil }
                var completed = 0
                await runBounded(indices, limit: WorkLimits.metadata) { i in
                    await self.readMetadata(i)
                    completed += 1
                    if !self.halted { self.progress="读取音频   \(completed) / \(indices.count)" }
                }
            }
            progress="添加 \(items.count-original) 首 · 跳过 \(skipped) 项"+(items.count>=limit ? " · 已达到 \(limit) 首上限":"")
            if expected != nil && skipped > 0 {
                progress += " · 请核对文件、目录权限及曲库路径"
            }
            importing = false
            running = false
            let notify = importFinished
            importFinished = nil
            notify?(halted)
        }
    }
    private func readMetadata(_ i: Int) async {
        guard !halted else { return }
        var row = items[i]
        do {
            let (rc, data) = try await invoke("OrdinaryAudio", ["--track", row.url.path], item: row)
            guard !halted else { return }
            if rc == 0 {
                let meta = try JSONDecoder().decode(AudioMeta.self, from: data)
                if i < 500, let source = meta.thumbnail { row.image = Self.thumb(source) }
                row.meta = AudioMeta(Title:meta.Title,Artist:meta.Artist,Album:meta.Album,Label:meta.Label,Producer:meta.Producer,ReleaseDate:meta.ReleaseDate,Format:meta.Format,Warning:meta.Warning,Channels:meta.Channels,SampleRate:meta.SampleRate,Bits:meta.Bits,seconds:meta.seconds,thumbnail:nil,plans:meta.plans)
                if row.state == "失败" { row.state = "等待"; row.note = "" }
            } else { row.note = "无法读取，请核对源文件。"; row.state = "失败" }
        } catch {
            guard !halted else { return }
            row.state = "失败"; row.note = "请检查本地读取权限。"
        }
        items[i] = row
    }
    private func safeDestination(_ directory: OutputDirectory) -> Bool {
        directory.matches && cleanComponents(directory.url, leafAudio: false)
            && directory.excludes(Self.libraryMarkers)
    }
    @discardableResult func approve(_ url: URL) -> Bool {
        guard !running, let root = try? OutputDirectory.bind(url), permitted(url), safeDestination(root) else { return false }
        guard let binding = try? OutputDirectory.Binding(root) else { return false }
        selectedRoot = binding
        defaultParent = nil
        destination = url
        return true
    }

    private func activeRoot() throws -> OutputDirectory {
        if let outputRoot {
            guard safeDestination(outputRoot) else { throw OutputDirectory.Failure.changed }
            return outputRoot
        }
        let root: OutputDirectory
        if let parentBinding = defaultParent {
            let parent = try parentBinding.reopen()
            guard permitted(parent.url), safeDestination(parent) else { throw OutputDirectory.Failure.changed }
            root = try parent.child("HuaiDJ Converted", createOnly: true)
            selectedRoot = try OutputDirectory.Binding(root)
            defaultParent = nil
        } else {
            guard let binding = selectedRoot else { throw OutputDirectory.Failure.changed }
            root = try binding.reopen()
        }
        guard safeDestination(root) else { throw OutputDirectory.Failure.changed }
        outputRoot = root
        return root
    }

    private func validateRelative(_ relative: String) throws {
        guard !relative.isEmpty else { return }
        for component in relative.split(separator: "/", omittingEmptySubsequences: false) {
            let name = String(component)
            guard !name.isEmpty, name != ".", name != "..", !name.utf8.contains(0),
                  cleanComponents(URL(fileURLWithPath: "/" + name, isDirectory: true), leafAudio: false)
            else { throw OutputDirectory.Failure.changed }
        }
    }
    func preflight(_ item: Item, relative: String, manual: Bool, mode: Int, rate: String) async throws {
        try Task.checkCancellation()
        guard await markerChecks.allow(self, [item.url]), identityMatches(item) else { throw OutputChanged() }
        guard !halted, !Task.isCancelled else { throw CancellationError() }
        try validateRelative(relative)
        if manual {
            guard modes.indices.contains(mode), rates.contains(rate) else { throw CocoaError(.fileReadUnsupportedScheme) }
            if let m = item.meta,
               (m.Bits > 0 && m.Bits < 24 && [0,2].contains(mode)) ||
               (m.SampleRate > 0 && (Int(rate) ?? 0) > m.SampleRate) {
                throw NSError(domain:"HuaiDJ",code:1,userInfo:[NSLocalizedDescriptionKey:"不能增加源位深或升采样。"])
            }
        }
        let worker = Self.tool("OrdinaryAudio")
        guard FileManager.default.isExecutableFile(atPath: worker.path),
              (try? worker.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true else {
            throw CocoaError(.fileReadNoSuchFile)
        }
    }
    func checkedTarget(_ root: OutputDirectory, relative: String) async throws -> OutputDirectory {
        try validateRelative(relative)
        var current = root
        guard await markerChecks.allow(self, [current.url]), safeDestination(current) else { throw OutputDirectory.Failure.changed }
        if !relative.isEmpty {
            for part in relative.split(separator: "/", omittingEmptySubsequences: false) {
                let name = String(part)
                guard !halted, !Task.isCancelled else { throw CancellationError() }
                guard !name.isEmpty, name != ".", name != "..", !name.utf8.contains(0),
                      cleanComponents(current.url.appendingPathComponent(name), leafAudio: false),
                      root.matches, safeDestination(current) else { throw OutputDirectory.Failure.changed }
                current = try current.child(name)
                guard await markerChecks.allow(self, [current.url]), safeDestination(current) else { throw OutputDirectory.Failure.changed }
            }
        }
        guard root.matches else { throw OutputDirectory.Failure.changed }
        return current
    }

    func choose(){
        let p=NSOpenPanel();p.canChooseFiles=false;p.canChooseDirectories=true;p.canCreateDirectories=true
        if p.runModal() == .OK, let u=p.url, !approve(u) { progress = "无法核实输出目录，请重新选择。" }
    }
    func rename() {
        guard !running,let i=items.firstIndex(where:{$0.id==selected}), items[i].state != "成功" else{return}
        let a=NSAlert();a.messageText="改输出名";a.informativeText="不含扩展名，原文件不变。"
        let t=NSTextField(frame:NSRect(x:0,y:0,width:330,height:25))
        t.stringValue=items[i].alias.isEmpty ? items[i].url.deletingPathExtension().lastPathComponent : items[i].alias
        a.accessoryView=t;a.addButton(withTitle:"确定");a.addButton(withTitle:"取消");a.window.initialFirstResponder=t
        guard a.runModal() == .alertFirstButtonReturn else{return}
        let s=t.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !s.isEmpty,!s.hasSuffix("."),!s.contains("/"),!s.contains("\\"),!s.contains(":") else{progress="文件名不可用";return}
        items[i].alias=s
    }
    // Append only. A tab change never starts a quality scan or clears manual rows.
    func receiveOutputs(restore: Bool = false) {
        guard scan, !running, let history, let batch = history.recent(),
              restore || presentedBatch != batch.id else { return }
        let originalPaths = Set(items.map { $0.url.standardizedFileURL.path })
        var identities = Set(items.compactMap { ExportReceipt.Identity($0.url.path) })
        let capacity = max(0, 500 - items.count)
        let index = MarkerIndex()
        var additions = [Item]()
        var skipped = 0
        var atLimit = false
        for file in batch.files {
            if originalPaths.contains(file.path) || (!restore && batch.removed.contains(file.path)) { continue }
            if additions.count >= capacity { atLimit = true; break }
            guard let url = ExportReceipt.canonical(file.path), permitted(url, index),
                  (try? url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true,
                  file.matches else { skipped += 1; continue }
            guard identities.insert(file.identity).inserted else { continue }
            var item = Item(url: url, relative: "")
            item.exportReceipt = file
            additions.append(item)
        }
        presentedBatch = batch.id
        if !additions.isEmpty {
            items.append(contentsOf: additions)
            if selected == nil { selected = additions.first?.id }
            filter = ""
            review = false
            if restore { history.restored(Set(additions.map { $0.url.path })) }
        }
        if restore || !additions.isEmpty || skipped > 0 || atLimit {
            progress = additions.isEmpty ? "没有可新增的成品" : "已添加 \(additions.count) 首成品，请点开始检测"
            if skipped > 0 { progress += " · \(skipped) 首已变更或不可用" }
            if atLimit { progress += " · 已达 500 首上限，移出后可恢复其余成品" }
            if history.saveFailed { progress += " · 最近记录未保存" }
        }
    }

    #if QA
    func sourceIsCurrent(_ item: Item) -> Bool {
        permitted(item.url) && identityMatches(item)
    }
    #endif
    private func identityMatches(_ item: Item) -> Bool {
        guard item.access?.permits(item.url) != false, let original = item.sourceIdentity,
              let url = ExportReceipt.canonical(item.url.path),
              (try? url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true,
              ExportReceipt.Identity(url.path) == original else { return false }
        guard let file = item.exportReceipt else { return true }
        return file.path == url.path && file.identity == original && file.matches
    }

    func clear(_ all:Bool){
        guard !running else{return}
        let id=selected
        if scan {
            let removed = items.filter { all || $0.id == id }.map { $0.exportReceipt?.path ?? $0.url.path }
            history?.suppress(Set(removed))
        }
        if all {items.removeAll();review=false}else{items.removeAll{$0.id==id}}
        resetPreview()
        selected=visible.first?.id;progress="剩余 \(items.count) 首"
        if scan && history?.saveFailed == true { progress += " · 移除记录未保存" }
    }
    func stop(){
        guard running, !halted else {return}
        halted=true
        for work in Array(ownedWork.values) {
            if work.process.arguments?.first == "--track", work.process.isRunning { work.process.terminate() }
            try? work.input.fileHandleForWriting.close()
        }
        progress="正在停止…"
    }
    private func invoke(_ name:String,_ args:[String], item:Item,
                        target:OutputDirectory? = nil, preview:Bool=false) async throws -> (Int32,Data) {
        #if QA
        qaLog("invoke start \(name) \(args.joined(separator: " "))")
        #endif
        // Only separately reviewed ordinary-audio workers may use this interface.
        let inputPath: String
        switch (name, args.first) {
        case ("OrdinaryAudio", "--track"), ("OrdinaryAudio", "--art"),
             ("OrdinaryInspection", "--inspect-gui"):
            guard args.count == 2 else { throw CocoaError(.fileReadUnsupportedScheme) }
            inputPath = args[1]
        case ("OrdinaryAudio", "--queued"):
            guard (args.count == 7 && args[2] == "--convert") ||
                  (args.count == 6 && args[2] == "--device") else { throw CocoaError(.fileReadUnsupportedScheme) }
            inputPath = args[3]
        default: throw CocoaError(.fileReadUnsupportedScheme)
        }
        guard inputPath.hasPrefix("/"), Self.audioFileExtensions.contains((inputPath as NSString).pathExtension.lowercased()),
              FileManager.default.isExecutableFile(atPath: Self.tool(name).path) else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let proc=Process(),pipe=Pipe(),input=Pipe()
        proc.environment=ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("DYLD_") && !$0.key.hasPrefix("LD_") && $0.key != "FFREPORT" }
        proc.executableURL=Self.tool(name);proc.arguments=args;proc.standardOutput=pipe
        proc.standardError=FileHandle.nullDevice;proc.standardInput=input
        try Task.checkCancellation()
        let paths = [item.url] + (target.map { [$0.url] } ?? [])
        guard await markerChecks.allow(self, paths), inputPath == item.url.path, identityMatches(item) else {
            throw OutputChanged()
        }
        try Task.checkCancellation()
        if preview {
            guard !running, previewProcess == nil, selected == item.id else { throw CancellationError() }
        } else if halted { throw CancellationError() }
        if args.first == "--queued" {
            guard let target, target.url.path == args[4], let root = outputRoot, safeDestination(root),
                  safeDestination(target) else { throw OutputDirectory.Failure.changed }
        }
        try proc.run()
        if preview { previewProcess = proc }
        let id = UUID()
        if !preview { ownedWork[id] = OwnedWork(process: proc, input: input); synchronizeHandles() }
        defer {
            if preview { if previewProcess === proc { previewProcess = nil } }
            else { ownedWork.removeValue(forKey: id); synchronizeHandles() }
        }
        let watchdog=Task {try? await Task.sleep(nanoseconds:1_020_000_000_000);if !Task.isCancelled && proc.isRunning {proc.terminate()}}
        defer{watchdog.cancel()}
        let result: (Int32,Data) = await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { cont in
                DispatchQueue.global(qos:.utility).async {
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    proc.waitUntilExit()
                    cont.resume(returning: (proc.terminationStatus, data))
                }
            }
        }, onCancel: {
            if preview {
                Task { @MainActor in
                    if self.previewProcess === proc { self.stopPreview() }
                }
            }
        })
        if let target {
            guard await markerChecks.allow(self, paths), identityMatches(item),
                  outputRoot?.matches == true, safeDestination(target) else {
                var outcome = BatchOutcome()
                outcome.observe(result.0, result.1)
                throw OutputUnconfirmed(cancelled: outcome.cancelled)
            }
        } else {
            guard await markerChecks.allow(self, paths), identityMatches(item) else { throw OutputChanged() }
        }
        #if QA
        qaLog("invoke end \(name) rc=\(result.0) bytes=\(result.1.count)")
        #endif
        return result
    }
    private func stopPreview() {
        guard let proc = previewProcess, proc.isRunning else { return }
        proc.terminate()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if self.previewProcess === proc, proc.isRunning, proc.processIdentifier > 0 {
                _ = Darwin.kill(proc.processIdentifier, SIGKILL)
            }
        }
    }
    private func resetPreview() {
        stopPreview()
        previewGeneration &+= 1
        planned="";peaks=[];artwork=nil
    }
    func preview() async {
        resetPreview()
        let request = previewGeneration
        guard !scan,!running,let item=current else{return}
        let id=item.id
        planned=advice(item)
        do{
            try await Task.sleep(nanoseconds:220_000_000);try Task.checkCancellation()
            guard request == previewGeneration, selected == id, !running else { return }
            while previewProcess != nil {
                try await Task.sleep(nanoseconds: 25_000_000)
                guard request == previewGeneration, selected == id, !running else { return }
            }
            guard beginRead() else { return }
            defer{endRead()}
            let (rc,result)=try await invoke("OrdinaryAudio",["--art",item.url.path],item:item,preview:true)
            guard rc==0,!Task.isCancelled,selected==id,request == previewGeneration,!running else{return}
            let art=try JSONDecoder().decode(Artwork.self,from:result)
            peaks=art.peaks
            if let data=art.Cover,let small=Self.thumb(data),let picture=NSImage(data:data) {
                artwork=picture
                if let i=items.firstIndex(where:{$0.id==id}){items[i].image=small}
            }
        }catch{}
    }
    // Decode locally, without asking AppKit to focus a drawing surface.
    static func thumb(_ data:Data)->NSImage? {
        guard !data.isEmpty, data.count <= 32 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache:false] as CFDictionary),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString:Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int,
              let h = info[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0, w <= 64_000_000 / h else { return nil }
        let options: [CFString:Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:true,
            kCGImageSourceThumbnailMaxPixelSize:144,
            kCGImageSourceShouldCacheImmediately:true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { return nil }
        let size = NSSize(width: CGFloat(image.width)/2, height: CGFloat(image.height)/2)
        return NSImage(cgImage:image, size:size)
    }
    struct OutputUnconfirmed: Error {
        var cancelled = false
    }
    struct BatchOutcome {
        private(set) var cancelled = false
        mutating func observe(_ code: Int32, _ data: Data) {
            let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String:Any]
            if code == 3 || payload?["Status"] as? String == "取消" { cancelled = true }
        }
        mutating func observe(_ error: Error) {
            if (error as? OutputUnconfirmed)?.cancelled == true { cancelled = true }
        }
        func canPublish(halted: Bool) -> Bool { !halted && !cancelled }
    }
    static func decodeOutcome(_ rc: Int32, _ data: Data) throws -> (String, [String:Any]) {
        guard let result = (try? JSONSerialization.jsonObject(with: data)) as? [String:Any],
              (result["ErrorCode"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != "unknown_commit",
              let status = result["Status"] as? String,
              ["成功":Int32(0),"失败":Int32(2),"取消":Int32(3)][status] == rc,
              status != "成功" || !(result["OutputPath"] as? String ?? "").isEmpty else { throw OutputUnconfirmed() }
        return (status, result)
    }
    private struct OutputChanged: LocalizedError {
        var errorDescription: String? { "文件已更换或暂时不可用，请核对后重新添加。" }
    }

    func begin(retry:Bool=false){
        guard !running,!items.isEmpty else{return}
        if !scan && destination==nil{choose();if destination==nil{return}}
        let onlyPending = pendingChecks
        let indexes = items.indices.filter { i in
            if scan { return !onlyPending || items[i].state == "等待" }
            return canRun(items[i]) && (retry ? items[i].state == "失败" : ["等待","取消","失败"].contains(items[i].state))
        }
        guard !indexes.isEmpty else{progress="没有待处理的文件";return}
        guard operationLease == nil,
              let lease = try? leaseCoordinator.acquireBusinessLease(role: scan ? .qualityCheck : .conversion, note: scan ? "quality check" : "conversion") else {
            progress="后台更新或回滚正在进行，请稍后再试。"
            return
        }
        operationLease = lease
        if !scan {
            report = nil
            lastReport = nil
        }
        complete=0;batchSize=indexes.count
        let previous=items
        let inputs = ExportReceipt.Inputs(scan ? [] : items)
        let manualMode=manual, outputMode=mode, outputRate=rate, outputDevice=device, keepFolders=preserve
        resetPreview()
        running=true;halted=false;review=false
        Task {
            var total=0,rowsByIndex=[Int:[String:Any]]()
            var outputsByIndex = [Int:ExportReceipt]()
            var batch = BatchOutcome()
            defer {
                outputRoot = nil
                // Keep the business lease until all workers have exited (including stop cleanup),
                // then clear busy state so an updater observes a fully idle process.
                self.operationLease?.release(); self.operationLease = nil
                self.running=false
            }
            await runBounded(indexes, limit: conversionWorkerLimit) { i in
                let item=self.items[i]
                var row = item
                row.state=self.scan ? "检测中":"转换中"
                self.items[i]=row
                do {
                    if self.scan {
                        guard self.identityMatches(item) else { throw OutputChanged() }
                        let (rc,data)=try await self.invoke("OrdinaryInspection",["--inspect-gui",item.url.path],item:item)
                        if self.halted || rc==3{self.items[i]=item;return}
                        guard self.identityMatches(item) else { throw OutputChanged() }
                        let vals=try JSONDecoder().decode([String].self,from:data)
                        guard rc==0,vals.count==5 else{throw CocoaError(.fileReadCorruptFile)}
                        let summary=QualityBrief.from(vals);row.brief=summary;row.state=summary.status;row.note=summary.title
                    } else {
                        let relative = keepFolders ? item.relative : ""
                        try await self.preflight(item, relative: relative, manual: manualMode, mode: outputMode, rate: outputRate)
                        guard !self.halted, !Task.isCancelled else { throw CancellationError() }
                        let dir = try self.activeRoot()
                        let folder = try await self.checkedTarget(dir, relative: relative)
                        let target = folder.url
                        let args=manualMode ? ["--convert",item.url.path,target.path,modes[outputMode],outputRate] : ["--device",item.url.path,target.path,outputDevice]
                        let (rc,data)=try await self.invoke("OrdinaryAudio",["--queued",item.alias]+args, item:item, target:folder)
                        batch.observe(rc, data)
                        let (status,result) = try Self.decodeOutcome(rc, data)
                        var record=result;record["SourcePath"]=item.url.path;rowsByIndex[i]=record
                        row.state=status;row.note=result["Message"] as? String ?? ""
                        row.output = status == "成功" ? (result["OutputPath"] as? String ?? "") : ""
                        row.bytes=result["ExportBytes"] as? Int ?? 0
                        row.player=manualMode ? "":outputDevice
                        if status == "成功" {
                            guard let receipt = ExportReceipt.capture(
                                path: row.output, bytes: row.bytes, source: item.url, target: target
                            ), !inputs.excludes(receipt) else {
                                row.output = ""; row.bytes = 0
                                throw OutputUnconfirmed()
                            }
                            outputsByIndex[i] = receipt
                        }
                    }
                } catch {
                    if error is CancellationError && self.halted { self.items[i] = item; return }
                    if self.scan { row.brief = nil }
                    batch.observe(error)
                    let uncertain = error is OutputUnconfirmed
                    row.state=self.scan ? "无法判断":uncertain ? "待核对":"失败"
                    row.note=uncertain ? "未能确认处理结果。请先核对输出目录，再决定是否重新加入。":error.localizedDescription
                    if !self.scan {
                        var record: [String:Any] = ["SourcePath":item.url.path,"Status":row.state,"Message":row.note]
                        if uncertain { record["ErrorCode"] = "unknown_commit" }
                        rowsByIndex[i]=record
                    }
                }
                self.items[i]=row
                total+=1;self.complete=total
                if !self.halted { self.progress="\(total) / \(indexes.count)   \(item.name)" }
            }
            if scan {
                if halted { items = previous }
                progress = (halted ? "已停止" : "已完成") + "   \(total) / \(indexes.count)"
                progress += "   需复核 \(items.filter{$0.state=="需复核"}.count)   无法判断 \(items.filter{$0.state=="无法判断"}.count)"
                return
            }
            await finishConversion(rows: indexes.compactMap { rowsByIndex[$0] },
                                   outputs: indexes.compactMap { outputsByIndex[$0] },
                                   batch: batch, directory: outputRoot)
        }
    }

    #if QA
    var beforeReportSnapshot: (@MainActor () async -> Void)?
    #endif
    func finishConversion(rows: [[String:Any]], outputs: [ExportReceipt],
                          batch: BatchOutcome, directory: OutputDirectory?) async {
        let good = rows.filter { $0["Status"] as? String == "成功" }.count
        let bad = rows.filter { $0["Status"] as? String == "失败" }.count
        let cancelled = rows.filter { $0["Status"] as? String == "取消" }.count
        let unconfirmed = rows.filter { $0["Status"] as? String == "待核对" }.count
        var data = Data()
        var proof: MarkerProof?
        if let directory, !rows.isEmpty {
            let json: [String:Any] = [
                "schema": "huaidj.converter.report.4",
                "items": rows, "attempted": rows.count, "success": good, "failed": bad,
                "cancelled": cancelled, "unconfirmed": unconfirmed,
                "utc": ISO8601DateFormatter().string(from: Date())
            ]
            // Encode all untrusted fields first. Reserve a constant-size suffix
            // for the final boolean so Stop remains effective during validation.
            if let body = try? JSONSerialization.data(withJSONObject: json, options: .prettyPrinted),
               body.last == 0x7d {
                data.reserveCapacity(body.count + 32)
                data.append(body.dropLast())
                #if QA
                await beforeReportSnapshot?()
                #endif
                proof = await markerChecks.report(self, directory.url)
            }
        }
        // No suspension from this point through report, UI and history publication.
        let stopped = !batch.canPublish(halted: halted || Task.isCancelled)
        progress = (stopped ? "已停止" : "已完成") + "   \(complete) / \(batchSize)"
        guard !rows.isEmpty else { return }
        progress += "   成功 \(good)   失败 \(bad)"
        if unconfirmed > 0 { progress += "   待核对 \(unconfirmed)" }
        guard let directory else {
            progress += " · 未启用输出目录，本批未生成报告"
            return
        }
        do {
            data.append(contentsOf: (stopped ? ",\"batchCancelled\":true}" : ",\"batchCancelled\":false}").utf8)
            guard let proof else { throw OutputDirectory.Failure.changed }
            let url = try directory.writeReport(data) { safeDestination(directory) && proof.current }
            report = url
            lastReport = url
        } catch { progress += "   报告未保存" }
        guard !stopped else { return }
        if outputs.count < good { progress += " · 部分成品未能核对，未送检" }
        if !outputs.isEmpty {
            history?.record(outputs)
            if history?.saveFailed == true { progress += " · 最近成品记录未保存" }
        }
    }
}

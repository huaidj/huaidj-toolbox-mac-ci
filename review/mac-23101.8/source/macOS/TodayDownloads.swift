import SwiftUI
import Darwin

// No media URLs or queue model cross this boundary. Only directory descriptors
// are opened. File metadata is obtained relative to the containing directory.
enum TodayInventory {
    struct Folder: Codable, Equatable, Sendable {
        let path: String
        let device: dev_t
        let inode: ino_t
    }
    struct Entry: Codable, Identifiable, Equatable, Sendable {
        let id: String
        let modified: Date?
    }
    struct Result: Sendable {
        var entries = [Entry]()
        var matches = [Entry]()
        var unknown = [Entry]()
        var skipped = 0
        var empty = true
        mutating func record(_ name: String, date: Date?, day: DateInterval) {
            empty = false
            let entry = Entry(id: name, modified: date)
            entries.append(entry)
            guard let date else { unknown.append(entry); return }
            if day.start <= date && date < day.end { matches.append(entry) }
        }
    }
    enum Problem: String, LocalizedError {
        case denied = "下载目录不可读。请重新选择文件夹。"
        case invalid = "未识别到安全的专用下载目录。"
        case changed = "目录已移动或更换，请刷新。"
        var errorDescription: String? { rawValue }
    }
    static func root(_ path: String) throws -> (Int32, Folder) {
        let parts = path.split(separator: "/")
        guard path.hasPrefix("/"), !path.utf8.contains(0), parts.count >= 2,
              !parts.contains(".."), !parts.contains("."),
              (path as NSString).pathExtension.isEmpty else { throw Problem.invalid }
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw errno == ELOOP ? Problem.invalid : Problem.denied }
        var info = stat(), home = stat()
        guard fstat(fd,&info) == 0, stat(NSHomeDirectory(),&home) == 0,
              info.st_ino != 2, info.st_ino != home.st_ino || info.st_dev != home.st_dev else {
            close(fd); throw Problem.invalid
        }
        return (fd, Folder(path: path, device: info.st_dev, inode: info.st_ino))
    }
    static func authorize(_ path: String) throws -> Folder {
        let (fd, folder) = try root(path)
        close(fd)
        return folder
    }
    static func scan(_ folder: Folder, now: Date = Date(), calendar: Calendar = .current, extensions: Set<String>) throws -> Result {
        let (fd, actual) = try root(folder.path)
        defer { close(fd) }
        guard actual == folder else { throw Problem.changed }
        guard let day = calendar.dateInterval(of: .day, for: now) else { throw Problem.invalid }
        var result = Result()
        var visited: Set<ino_t> = [folder.inode]
        func visit(_ parent: Int32, prefix: String, depth: Int) throws {
            var marker = stat()
            for name in ["master.db","master.db-wal","master.db-shm","rekordbox.xml","export.pdb"] {
                if fstatat(parent,name,&marker,AT_SYMLINK_NOFOLLOW) == 0 {result.skipped += 1; return}
            }
            let copy = dup(parent)
            guard copy >= 0 else { throw Problem.denied }
            guard let dir = fdopendir(copy) else { close(copy); throw Problem.denied }
            defer { closedir(dir) }
            while true {
                try Task.checkCancellation()
                errno = 0
                guard let item = readdir(dir) else {
                    if errno != 0 { throw Problem.denied }
                    break
                }
                let name = withUnsafeBytes(of: &item.pointee.d_name) {
                    String(validating: $0.prefix { $0 != 0 }, as: UTF8.self)
                }
                guard let name else { result.skipped += 1; continue }
                if name.hasPrefix(".") { continue }
                var info = stat()
                guard fstatat(parent,name,&info,AT_SYMLINK_NOFOLLOW) == 0,
                      info.st_dev == folder.device else { result.skipped += 1; continue }
                let kind = info.st_mode & S_IFMT
                if kind == S_IFDIR {
                    guard !["pioneer","pioneer dj","pioneerdj","alphatheta"].contains(name.lowercased()),
                          !name.lowercased().contains("rekordbox"),
                          !["app","bundle","photoslibrary","musiclibrary","logicx"].contains((name as NSString).pathExtension.lowercased()),
                          depth < 40, (name as NSString).pathExtension.isEmpty,
                          !visited.contains(info.st_ino) else { result.skipped += 1; continue }
                    let child = openat(parent,name,O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
                    guard child >= 0 else { result.skipped += 1; continue }
                    defer { close(child) }
                    var check = stat()
                    guard fstat(child,&check) == 0, check.st_dev == info.st_dev,
                          check.st_ino == info.st_ino else { result.skipped += 1; continue }
                    visited.insert(info.st_ino)
                    do { try visit(child,prefix: prefix + name + "/",depth: depth + 1) }
                    catch Problem.denied { result.skipped += 1 }
                } else if kind == S_IFREG && extensions.contains((name as NSString).pathExtension.lowercased()) {
                    let stamp = info.st_mtimespec
                    let date = stamp.tv_sec > 0 ? Date(timeIntervalSince1970: Double(stamp.tv_sec)) : nil
                    result.record(prefix + name,date: date,day: day)
                }
            }
        }
        try visit(fd,prefix: "",depth: 0)
        result.matches.sort { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
        result.unknown.sort { $0.id < $1.id }
        return result
    }
}

// Only exact, explicit fields in this client domain. No filesystem discovery,
// bookmarks, historical paths or opaque client stores. Some versions expose none.
enum NetEaseDownloadLocation {
    static let domain = "com.netease.163music"
    static let fields = ["downloadDirectory", "downloadDir", "downloadPath", "downloadFolder",
                         "DownloadDirectory", "DownloadDir", "DownloadPath", "DownloadFolder"]
    struct Source: Sendable {
        let field: String?
        let folder: TodayInventory.Folder
    }
    static func resolve(manual: TodayInventory.Folder?, automatic: () throws -> Source?) throws -> Source? {
        do {
            if let live = try automatic() { return live }
        } catch {
            if manual == nil { throw error }
        }
        guard let manual else { return nil }
        guard try TodayInventory.authorize(manual.path) == manual else { throw TodayInventory.Problem.changed }
        return Source(field: nil,folder: manual)
    }
    static func current() throws -> Source? {
        try locate { key in
            CFPreferencesCopyValue(key as CFString, domain as CFString,
                                   kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }
    }
    static func locate(home: String = NSHomeDirectory(), read: (String) -> Any?) throws -> Source? {
        var candidate: (String,String)?
        for key in fields {
            guard let raw = read(key) else { continue }
            guard let path = raw as? String, path.hasPrefix(home + "/"),
                  !path.contains("//"), !path.contains("\0") else { return nil }
            let components = path.dropFirst(home.count + 1).split(separator: "/").map { $0.lowercased() }
            let forbidden = ["library","applications","caches","cache","tmp","temp","缓存","安装"]
            guard components.count >= 2,
                  !components.contains(where: { forbidden.contains($0) || $0.hasPrefix(".") ||
                      $0.hasSuffix(".app") || $0.hasSuffix("cache") || $0.hasSuffix("缓存") }),
                  candidate == nil || candidate?.1 == path else { return nil }
            candidate = (key,path)
        }
        guard let (field,path) = candidate else { return nil }
        return Source(field: field, folder: try TodayInventory.authorize(path))
    }
}

struct ConfirmedDownloadFolder: Codable {
    let folder: TodayInventory.Folder
    let bookmark: Data?

    init(url: URL) throws {
        folder = try TodayInventory.authorize(url.path)
        // Non-sandboxed builds may lack app-scoped bookmark support.
        // Never request more access or persist a different directory.
        bookmark = try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                         includingResourceValuesForKeys: nil,relativeTo: nil)
    }

    static func restore(_ data: Data) throws -> Self? {
        if data.isEmpty { return nil }
        if let current = try? JSONDecoder().decode(Self.self,from:data) { return current }
        guard let old = try? JSONDecoder().decode(TodayInventory.Folder.self,from:data) else {
            throw TodayInventory.Problem.changed
        }
        return Self(folder:old,bookmark:nil)
    }

    private init(folder: TodayInventory.Folder, bookmark: Data?) {
        self.folder = folder
        self.bookmark = bookmark
    }

    // One shared lease per explicit load, retained by every admitted item.
    final class Lease {
        let root: TodayInventory.Folder
        private let scoped: URL?
        init(_ root: TodayInventory.Folder, _ scoped: URL?) { self.root = root; self.scoped = scoped }
        deinit { scoped?.stopAccessingSecurityScopedResource() }
        var current: Bool { (try? TodayInventory.authorize(root.path)) == root }
        func permits(_ url: URL) -> Bool {
            let base = URL(fileURLWithPath: root.path, isDirectory: true).standardizedFileURL.path
            return current && url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(base + "/")
        }
    }
    func acquire() throws -> Lease {
        var scoped: URL?
        if let bookmark {
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: bookmark,
                options: [.withSecurityScope, .withoutUI, .withoutMounting],
                relativeTo:nil,bookmarkDataIsStale:&stale), !stale,
                url.path == folder.path else { throw TodayInventory.Problem.changed }
            if url.startAccessingSecurityScopedResource() { scoped = url }
        }
        let lease = Lease(folder, scoped)
        guard lease.current else { throw TodayInventory.Problem.changed }
        return lease
    }
    func withAccess<T>(_ operation: (TodayInventory.Folder) throws -> T) throws -> T {
        let lease = try acquire()
        return try withExtendedLifetime(lease) { try operation(folder) }
    }
}

private struct DownloadIndex: Codable {
    let root: TodayInventory.Folder
    let entries: [TodayInventory.Entry]
    let skipped: Int
    func today(scan:Bool, now:Date = Date()) -> [URL] {
        guard let day = Calendar.current.dateInterval(of:.day,for:now) else {return []}
        return entries.compactMap { entry -> URL? in
            guard let date = entry.modified, date >= day.start, date < day.end else {return nil}
            let file = URL(fileURLWithPath:root.path).appendingPathComponent(entry.id).standardizedFileURL
            guard QueueModel.audioFileExtensions.contains(file.pathExtension.lowercased()) else {return nil}
            return file
        }
    }
}

// A cache is a hint for the count only. Never enqueue paths decoded from disk.
@MainActor final class DownloadSource: ObservableObject {
    @Published private(set) var folder: ConfirmedDownloadFolder?
    @Published var note = ""
    @Published private(set) var loading = false
    #if QA
    func setLoadingForTest(_ value: Bool) { loading = value }
    var beforeAdmissionForTest: (@MainActor () async -> Void)?
    #endif
    @Published private var counts: [Int] = []
    private var task: Task<Void,Never>?
    private var dropTask: Task<DropPrefilterSnapshot,Never>?
    private var dropGeneration = 0
    private let preferences: UserDefaults
    private let cache: URL
    private let key = "NetEaseConfirmedDownloadFolder.v1"
    init(preferences:UserDefaults = .standard, cache:URL? = nil) {
        self.preferences = preferences
        self.cache = cache ?? URL.cachesDirectory.appending(path:"club.huaidj.toolbox/downloads-v2.json")
        folder = try? ConfirmedDownloadFolder.restore(preferences.data(forKey:key) ?? Data())
    }
    func count(_ scan:Bool) -> Int? { counts.isEmpty ? nil : counts[scan ? 1 : 0] }
    func choose(_ q:QueueModel) {
        let panel = NSOpenPanel()
        panel.title = "选择下载文件夹"
        panel.message = "只建立本机索引，不会自动添加曲目。"
        panel.prompt = "设为下载目录"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.resolvesAliases = false
        if panel.runModal() == .OK, let url = panel.url { select(url,q) }
    }
    @discardableResult
    func select(_ url:URL,_ q:QueueModel) -> Bool {
        guard !q.running else {return false}
        invalidatePendingDrop()
        return selectNow(url,q)
    }
    @discardableResult
    private func selectNow(_ url:URL,_ q:QueueModel) -> Bool {
        do {
            guard q.acceptsSource(url),
                  (try? url.resourceValues(forKeys:[.isDirectoryKey]).isDirectory) == true
            else { throw TodayInventory.Problem.invalid }
            try commitFolder(ConfirmedDownloadFolder(url:url))
            return true
        } catch { note = error.localizedDescription; return false }
    }
    private func commitFolder(_ next: ConfirmedDownloadFolder) throws {
        preferences.set(try JSONEncoder().encode(next),forKey:key)
        folder = next
        counts = []
        startRefresh()
    }
    func admitFinderFolder(_ url: URL, expected: TodayInventory.Folder, queue: QueueModel) async {
        do {
            guard await queue.acceptsFinderFolder(url, expected: expected) else {
                if queue.halted || Task.isCancelled { return }
                throw TodayInventory.Problem.invalid
            }
            let next = try ConfirmedDownloadFolder(url: url)
            guard next.folder == expected else { throw TodayInventory.Problem.changed }
            try commitFolder(next)
        } catch { note = error.localizedDescription }
    }
    @discardableResult
    func receive(_ urls:[URL],_ q:QueueModel) async -> Bool {
        guard !q.running else {return false}
        invalidatePendingDrop()
        let generation = dropGeneration
        note = ""
        let snapshot = urls
        let job = Task.detached(priority:.userInitiated) {
            DropPrefilterSnapshot.make(snapshot)
        }
        dropTask = job
        let prefilter = await withTaskCancellationHandler(
            operation: { await job.value },
            onCancel: { job.cancel() }
        )
        if generation == dropGeneration { dropTask = nil }
        guard generation == dropGeneration, !Task.isCancelled, prefilter.completed else {return false}
        #if QA
        if let hook = beforeAdmissionForTest { await hook() }
        #endif
        // A newer drop, cancel(), select(), a running queue or caller
        // cancellation invalidates this snapshot before any UI/queue mutation.
        guard generation == dropGeneration, !Task.isCancelled, !q.running else {return false}
        let folders = prefilter.folders
        let files = prefilter.files
        // Unsafe drops were filtered off-main. selectNow() and add() repeat
        // their strict checks on the MainActor so raced changes are refused.
        let safeFiles = prefilter.safeFiles
        let prefiltered = files.count - safeFiles.count
        var accepted = false
        if folders.count == 1 {
            accepted = selectNow(folders[0],q)
        } else if folders.count > 1 { note = "请一次选择一个下载目录。" }
        if !safeFiles.isEmpty {
            q.add(safeFiles, preSkipped: prefiltered, expectedIdentities: prefilter.safeIdentities)
            accepted = true
        }
        if folders.count <= 1 && prefiltered > 0 {
            let invalid = TodayInventory.Problem.invalid.localizedDescription
            note = accepted ? "已跳过 \(prefiltered) 项：\(invalid)" : invalid
        }
        return accepted
    }
    private func invalidatePendingDrop() {
        dropGeneration &+= 1
        dropTask?.cancel()
        dropTask = nil
    }
    private func cancelRefresh() { task?.cancel(); task = nil; loading = false }
    func cancel() {
        cancelRefresh()
        invalidatePendingDrop()
    }
    func refresh(into queue:QueueModel? = nil) {
        guard folder != nil, queue?.running != true else {return}
        // Only an explicit load into a queue supersedes a pending drop. A
        // count-only refresh (appear, scan change, day/time-zone change,
        // activation) must leave an in-flight drop prefilter untouched.
        if queue != nil { invalidatePendingDrop() }
        startRefresh(into:queue)
    }
    private func startRefresh(into queue:QueueModel? = nil) {
        guard let folder, queue?.running != true else {return}
        cancelRefresh()
        loading = queue != nil
        note = ""
        let cache = self.cache
        task = Task { [weak self] in
            if self?.counts.isEmpty == true && queue == nil {
                let cached = await Task.detached(priority:.utility) { () -> [Int] in
                    guard let data = try? Data(contentsOf:cache),
                          let old = try? JSONDecoder().decode(DownloadIndex.self,from:data),
                          old.root == folder.folder else {return []}
                    return [old.today(scan:false).count,old.today(scan:true).count]
                }.value
                guard !Task.isCancelled else {return}
                self?.counts = cached
            }
            let job = Task.detached(priority:.utility) {
                try folder.withAccess { root in
                    let previous = try? Data(contentsOf:cache)
                    let result = try TodayInventory.scan(root,extensions:QueueModel.audioFileExtensions)
                    let index = DownloadIndex(root:root,entries:result.entries,skipped:result.skipped)
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.sortedKeys]
                    let data = try encoder.encode(index)
                    try Task.checkCancellation()
                    var saved = true
                    if previous != data {
                        do {
                            try FileManager.default.createDirectory(at:cache.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                            try data.write(to:cache,options:.atomic)
                        } catch { saved = false }
                    }
                    return (index,index.today(scan:false),index.today(scan:true),saved)
                }
            }
            do {
                let (index,audio,checks,saved) = try await withTaskCancellationHandler(operation:{try await job.value},onCancel:{job.cancel()})
                guard let self, !Task.isCancelled else {return}
                self.loading = false
                self.counts = [audio.count,checks.count]
                if index.skipped > 0 {self.note = "已跳过 \(index.skipped) 项"}
                if !saved {self.note = "索引未保存，本次仍可载入"}
                guard let queue else {return}
                guard !queue.running else { self.note = "队列正在使用，请稍后重试。"; return }
                let existing = Set(queue.items.map { $0.url.path })
                let files = (queue.scan ? checks : audio).filter { !existing.contains($0.path) }
                guard !files.isEmpty else { self.note = "今天没有可新增的音频"; return }
                let lease = try folder.acquire()
                guard lease.root == index.root else { throw TodayInventory.Problem.changed }
                queue.add(files, root: URL(fileURLWithPath:index.root.path), access: lease)
            } catch {
                guard !Task.isCancelled else {return}
                self?.loading = false
                self?.counts = []
                self?.note = error.localizedDescription
            }
        }
    }
}

// Value-only drop snapshot: URL is Sendable and no model/actor reference is
// captured by the detached job. A partial snapshot is never admitted.
private struct DropPrefilterSnapshot: Sendable {
    let folders: [URL]
    let files: [URL]
    let safeFiles: [URL]
    let safeIdentities: [ExportReceipt.Identity]
    let completed: Bool
    static func make(_ urls:[URL]) -> DropPrefilterSnapshot {
        var folders = [URL]()
        var files = [URL]()
        for url in urls {
            if Task.isCancelled {
                return DropPrefilterSnapshot(folders:[],files:[],safeFiles:[],safeIdentities:[],completed:false)
            }
            if (try? url.resourceValues(forKeys:[.isDirectoryKey]).isDirectory) == true {
                folders.append(url)
            } else {
                files.append(url)
            }
        }
        let accepted = QueueModel.acceptedSourcesPreview(files)
        guard !Task.isCancelled else {
            return DropPrefilterSnapshot(folders:[],files:[],safeFiles:[],safeIdentities:[],completed:false)
        }
        return DropPrefilterSnapshot(folders:folders,files:files,
                                     safeFiles:accepted.map(\.url),
                                     safeIdentities:accepted.map(\.identity),
                                     completed:true)
    }
}

struct SourceBar:View {
    @ObservedObject var source: DownloadSource
    @ObservedObject var q: QueueModel
    var body: some View {
        HStack(spacing:14) {
            SectionTitle(index:q.scan ? "02":"01", title:q.scan ? "音质检测":"音频转换")
            Spacer(minLength:8)
            Text(source.note).foregroundStyle(.secondary).lineLimit(1).help(source.note)
            Button {source.choose(q)} label: {
                Text(source.folder.map { ($0.folder.path as NSString).lastPathComponent } ?? "选择下载文件夹")
                    .lineLimit(1).truncationMode(.middle).frame(maxWidth:160,alignment:.trailing)
                Image(systemName:"chevron.down").font(.caption)
            }.buttonStyle(.borderless)
             .help(source.folder.map { $0.folder.path + " · 点击更改下载目录" } ?? "仅建立索引，不会添加曲目")
            Button(source.loading ? "正在核对…" : "载入今日下载" + (source.count(q.scan).map { " · \($0)" } ?? "")) {
                source.refresh(into:q)
            }.disabled(source.folder == nil || source.loading)
             .help("按本机当天的文件修改时间筛选，跳过队列中已有的文件")
        }.disabled(q.running).padding(.horizontal,22).frame(height:56)
         .onAppear {source.refresh()}
         .onDisappear {source.cancel()}
         .onChange(of:q.scan) {source.refresh()}
         .onReceive(NotificationCenter.default.publisher(for:.NSCalendarDayChanged)) { _ in source.refresh() }
         .onReceive(NotificationCenter.default.publisher(for:.NSSystemTimeZoneDidChange)) { _ in source.refresh() }
         .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
             if !source.loading && !q.running {source.refresh()}
         }
    }
}

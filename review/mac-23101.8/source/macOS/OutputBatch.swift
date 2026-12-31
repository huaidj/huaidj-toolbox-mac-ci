import Foundation
import Darwin

// Record a receipt at helper completion, not when the user later visits the QC tab.
struct ExportReceipt: Codable, Equatable {
    let path: String
    let identity: Identity
    struct Identity: Codable, Hashable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: Int64
        let modified: Int, modifiedNS: Int
        let changed: Int, changedNS: Int
        let born: Int, bornNS: Int

        init?(_ path: String) {
            var s = stat()
            guard lstat(path, &s) == 0, (s.st_mode & S_IFMT) == S_IFREG,
                  s.st_nlink == 1, s.st_size > 0 else { return nil }
            device = s.st_dev
            inode = s.st_ino
            size = s.st_size
            modified = s.st_mtimespec.tv_sec
            modifiedNS = s.st_mtimespec.tv_nsec
            changed = s.st_ctimespec.tv_sec
            changedNS = s.st_ctimespec.tv_nsec
            born = s.st_birthtimespec.tv_sec
            bornNS = s.st_birthtimespec.tv_nsec
        }
    }

    struct FileKey: Hashable {
        let device: dev_t
        let inode: ino_t
        init(_ stamp: Identity) { device = stamp.device; inode = stamp.inode }
    }
    struct Inputs {
        private let paths: Set<String>
        private let files: Set<FileKey>
        private static func normalized(_ path: String) -> String {
            if path.hasPrefix("/tmp/") || path.hasPrefix("/var/") { return "/private" + path }
            return path
        }
        init(_ items: [Item]) {
            paths = Set(items.map { Self.normalized($0.url.path) })
            files = Set(items.compactMap { $0.sourceIdentity.map(FileKey.init) })
        }
        func excludes(_ receipt: ExportReceipt) -> Bool {
            paths.contains(Self.normalized(receipt.path)) || files.contains(FileKey(receipt.identity))
        }
    }

    static func canonical(_ path: String) -> URL? {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        let u = URL(fileURLWithPath: path, isDirectory: false)
        // Foundation shortens /private/tmp and /private/var when standardizing.
        // Preserve the exact helper path while rejecting arbitrary symlink aliases.
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        let physical = String(cString: resolved)
        let systemAlias = (path.hasPrefix("/tmp/") || path.hasPrefix("/var/"))
            && physical == "/private" + path
        guard physical == path || systemAlias,
              ["aiff","aif","wav","flac","mp3","m4a","aac","opus","ogg"].contains(u.pathExtension.lowercased())
        else { return nil }
        return u
    }

    static func capture(path: String, bytes: Int, source: URL, target: URL) -> ExportReceipt? {
        guard bytes > 0, let url = canonical(path),
              url.deletingLastPathComponent().standardizedFileURL.path == target.resolvingSymlinksInPath().standardizedFileURL.path,
              source.resolvingSymlinksInPath().standardizedFileURL.path != path,
              let stamp = Identity(path), stamp.size == Int64(bytes)
        else { return nil }
        var input = stat()
        guard lstat(source.path, &input) == 0, input.st_dev != stamp.device || input.st_ino != stamp.inode else { return nil }
        return ExportReceipt(path: path, identity: stamp)
    }

    var matches: Bool {
        Self.canonical(path) != nil && Identity(path) == identity
    }
}

// Single local snapshot. A batch with no confirmed output cannot displace it.
@MainActor final class OutputHistory {
    struct Batch: Codable {
        let id: UUID
        let files: [ExportReceipt]
        var removed: Set<String>
    }

    private let storage: URL?
    private var loaded = false
    private var current: Batch?
    private(set) var saveFailed = false

    init(storage: URL?) { self.storage = storage }

    static func local() -> OutputHistory {
        #if QA
        return OutputHistory(storage: nil)
        #else
        guard let id = Bundle.main.bundleIdentifier else { return OutputHistory(storage: nil) }
        return OutputHistory(storage: URL.applicationSupportDirectory
            .appendingPathComponent(id, isDirectory: true)
            .appendingPathComponent("recent-outputs-v1.json"))
        #endif
    }

    func recent() -> Batch? {
        if !loaded {
            loaded = true
            if let storage,
               let attrs = try? storage.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
               attrs.isRegularFile == true, attrs.isSymbolicLink == false,
               let size = attrs.fileSize, size <= 32 * 1024 * 1024,
               let data = try? Data(contentsOf: storage),
               let batch = try? JSONDecoder().decode(Batch.self, from: data),
               (1...10000).contains(batch.files.count),
               Set(batch.files.map(\.path)).count == batch.files.count,
               batch.removed.isSubset(of: Set(batch.files.map(\.path))) {
                current = batch
            }
        }
        return current
    }

    func record(_ files: [ExportReceipt]) {
        var paths = Set<String>()
        let unique = files.filter { paths.insert($0.path).inserted }
        guard !unique.isEmpty else { return }
        loaded = true
        current = Batch(id: UUID(), files: unique, removed: [])
        save()
    }

    func suppress(_ paths: Set<String>) {
        guard var batch = recent() else { return }
        let previous = batch.removed
        batch.removed.formUnion(paths.intersection(Set(batch.files.map(\.path))))
        guard batch.removed != previous else { return }
        current = batch
        save()
    }

    func restored(_ paths: Set<String>) {
        guard var batch = recent(), !batch.removed.isDisjoint(with: paths) else { return }
        batch.removed.subtract(paths)
        current = batch
        save()
    }

    private func save() {
        guard let storage, let current else { return }
        do {
            try FileManager.default.createDirectory(at: storage.deletingLastPathComponent(),
                withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let data = try JSONEncoder().encode(current)
            guard data.count <= 32 * 1024 * 1024 else { throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: storage, options: .atomic)
            saveFailed = false
        } catch {
            saveFailed = true
        }
    }
}

// Pin a directory only during active work. Each path lookup independently
// checks that the directory still names this descriptor, including its ancestors.
final class OutputDirectory {
    let url: URL
    private let fd: Int32
    private static let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC
    private static func physical(_ url: URL) -> String {
        let path = url.path
        return path.hasPrefix("/tmp/") || path.hasPrefix("/var/") ? "/private" + path : path
    }
    private init(_ url: URL, fd: Int32) { self.url = url; self.fd = fd }
    deinit { close(fd) }
    static func bind(_ url: URL) throws -> OutputDirectory {
        guard url.isFileURL, !url.path.utf8.contains(0) else { throw Failure.changed }
        let fd = open(physical(url), flags)
        guard fd >= 0 else { throw Failure.changed }
        let directory = OutputDirectory(url, fd: fd)
        guard directory.matches else { throw Failure.changed }
        return directory
    }
    // An idle selection owns no descriptor. Birth time and volume identity
    // distinguish reuse of the same path after replacement or reattachment.
    struct Binding: Equatable {
        let url: URL
        let device: dev_t
        let inode: ino_t
        let born: Int, bornNS: Int
        let volume: String?

        init(_ directory: OutputDirectory) throws {
            var st = stat()
            guard directory.matches, fstat(directory.fd, &st) == 0 else { throw Failure.changed }
            url = directory.url
            device = st.st_dev
            inode = st.st_ino
            born = st.st_birthtimespec.tv_sec
            bornNS = st.st_birthtimespec.tv_nsec
            let fresh = URL(fileURLWithPath: directory.url.path, isDirectory: true)
            volume = try fresh.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
        }
        func reopen() throws -> OutputDirectory {
            let directory = try OutputDirectory.bind(url)
            guard try Binding(directory) == self else { throw Failure.changed }
            return directory
        }
    }
    enum Failure: LocalizedError {
        case changed
        var errorDescription: String? { "输出目录已变更或不可用，请重新选择安全的本地文件夹。" }
    }
    var matches: Bool {
        let other = open(Self.physical(url), Self.flags)
        guard other >= 0 else { return false }
        defer { close(other) }
        var a = stat(), b = stat(), volume = statfs()
        return fstat(fd, &a) == 0 && fstat(other, &b) == 0 && a.st_dev == b.st_dev && a.st_ino == b.st_ino
            && fstatfs(fd, &volume) == 0 && (volume.f_flags & UInt32(MNT_LOCAL)) != 0
    }
    func excludes(_ markers: Set<String>) -> Bool {
        markers.allSatisfy { name in
            var st = stat()
            return fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT
        }
    }
    func child(_ name: String, createOnly: Bool = false) throws -> OutputDirectory {
        guard !name.isEmpty, ![".",".."].contains(name), !name.contains("/"), !name.utf8.contains(0),
              matches else { throw Failure.changed }
        if mkdirat(fd, name, 0o700) != 0 && (errno != EEXIST || createOnly) { throw Failure.changed }
        let next = openat(fd, name, Self.flags)
        guard next >= 0 else { throw Failure.changed }
        let child = OutputDirectory(url.appendingPathComponent(name, isDirectory: true), fd: next)
        var a = stat(), b = stat()
        guard fstat(fd, &a) == 0, fstat(next, &b) == 0, a.st_dev == b.st_dev,
              matches, child.matches else { throw Failure.changed }
        return child
    }
    func writeReport(_ data: Data, validate: () -> Bool) throws -> URL {
        let name = "HuaiDJ-\(UUID().uuidString).json"
        guard matches, validate() else { throw Failure.changed }
        let file = openat(fd, name, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw Failure.changed }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        guard matches else { throw Failure.changed }
        try handle.write(contentsOf: data)
        try handle.close()
        guard matches else { throw Failure.changed }
        return url.appendingPathComponent(name)
    }
}

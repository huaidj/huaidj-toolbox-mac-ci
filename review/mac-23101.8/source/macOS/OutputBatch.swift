import Foundation
import Darwin

// Record a receipt at helper completion, not when the user later visits the QC tab.
struct ExportReceipt: Codable, Equatable {
    let path: String
    let identity: Identity
    struct Identity: Codable, Hashable {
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

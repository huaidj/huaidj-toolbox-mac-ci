import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Manual handoff only. No trusted distribution key is provisioned.
struct ToolboxVersion: Comparable {
    let numbers: [Int]
    let preview: Int?
    let tag: String

    init?(_ tag: String) {
        guard tag.first == "v", tag.utf8.count <= 48 else { return nil }
        let parts = tag.dropFirst().components(separatedBy: "-preview.")
        func number(_ s: String) -> Int? {
            guard let n = Int(s), n >= 0, n <= 999999, String(n) == s else { return nil }
            return n
        }
        let base = parts[0].components(separatedBy: ".")
        let values = base.compactMap(number)
        guard base.count == 3, values.count == 3 else { return nil }
        if parts.count == 2, let p = number(parts[1]), p > 0 {
            preview = p
        } else if parts.count == 1 {
            preview = nil
        } else { return nil }
        numbers = values
        self.tag = tag
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.numbers != rhs.numbers { return lhs.numbers.lexicographicallyPrecedes(rhs.numbers) }
        return (lhs.preview ?? Int.max) < (rhs.preview ?? Int.max)
    }
}

struct ToolboxRelease: Decodable {
    struct Asset: Decodable {
        let name: String
        let state: String
        let size: Int
        let browser_download_url: String
    }
    let tag_name: String
    let prerelease: Bool
    let draft: Bool
    let assets: [Asset]
}

struct ManualUpdate: Equatable {
    let version: ToolboxVersion
    let asset: String
    // No URLs supplied by a remote release are ever opened.
    var page: URL { URL(string: "https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/tag/" + version.tag)! }
}

enum ReleaseCheck {
    static let current = ToolboxVersion("v2.3.1-preview.1")!
    #if arch(arm64)
    static let arch = "arm64"
    #elseif arch(x86_64)
    static let arch = "x86_64"
    #else
    static let arch = "unsupported"
    #endif

    static func select(_ data: Data, preview: Bool, architecture: String = arch,
                       installed: ToolboxVersion = current) throws -> ManualUpdate? {
        guard data.count <= 4_194_304, ["arm64","x86_64"].contains(architecture) else {
            throw URLError(.badServerResponse)
        }
        let rows = try JSONDecoder().decode([ToolboxRelease].self, from: data)
        var choices = [ManualUpdate]()
        for row in rows {
            guard !row.draft, !row.prerelease || preview,
                  let version = ToolboxVersion(row.tag_name), version > installed,
                  row.prerelease == (version.preview != nil) else { continue }
            let cpu = architecture == "arm64" ? "Apple-Silicon" : "Intel"
            let name = "HuaiDJ-Toolbox-\(version.tag.dropFirst())-Mac-\(cpu).zip"
            let matches = row.assets.filter { $0.name == name }
            guard matches.count == 1, let file = matches.first, file.size > 0, file.state == "uploaded",
                  file.browser_download_url == "https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/download/\(version.tag)/\(name)" else { continue }
            choices.append(ManualUpdate(version: version, asset: name))
        }
        guard let result = choices.max(by: { $0.version < $1.version }) else { return nil }
        guard choices.filter({ $0.version == result.version }).count == 1 else { throw URLError(.badServerResponse) }
        return result
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func fetch() async throws -> Data {
        let url = URL(string:"https://api.github.com/repos/huaidj/huaidj-toolbox-mac-ci/releases?per_page=30")!
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.setValue("HuaiDJ-Toolbox-UpdateCheck", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data,response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == url else {
            throw URLError(.badServerResponse)
        }
        return data
    }
}

@MainActor final class UpdateCoordinator {
    enum Status: Equatable {
        case idle, checking, deferred, current, unavailable, available(ManualUpdate)
    }
    private(set) var status = Status.idle
    private let fetch: () async throws -> Data
    private var checking = false
    init(fetch: @escaping () async throws -> Data = ReleaseCheck.fetch) { self.fetch = fetch }

    func check(preview: Bool, busy: () -> Bool, publish: (Status) -> Void) async {
        guard !checking else { return }
        func send(_ value: Status) { status = value; publish(value) }
        if busy() { send(.deferred); return }
        checking = true
        defer { checking = false }
        send(.checking)
        do {
            let choice = try ReleaseCheck.select(try await fetch(), preview: preview)
            if Task.isCancelled { send(.idle); return }
            if busy() { send(.deferred); return }
            send(choice.map(Status.available) ?? .current)
        } catch { send(Task.isCancelled ? .idle : .unavailable) }
    }
}

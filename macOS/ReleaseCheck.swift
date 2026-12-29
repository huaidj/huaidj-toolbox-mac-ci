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

struct ToolboxRelease: Codable {
    struct Asset: Codable {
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

    static func fetch(_ etag: String?) async throws -> ReleaseResponse {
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
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data,response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.url == url else {
            throw URLError(.badServerResponse)
        }
        return ReleaseResponse(code: http.statusCode, data: data,
            etag: http.value(forHTTPHeaderField: "ETag"),
            remaining: http.value(forHTTPHeaderField: "X-RateLimit-Remaining"),
            reset: http.value(forHTTPHeaderField: "X-RateLimit-Reset"),
            retry: http.value(forHTTPHeaderField: "Retry-After"))
    }
}

struct ReleaseResponse {
    let code: Int
    var data = Data()
    var etag: String?
    var remaining: String?
    var reset: String?
    var retry: String?

    // GitHub secondary limits can return 403 with quota still remaining.
    var limited: Bool {
        code == 429 || (code == 403 && (remaining == "0" || retry != nil ||
            String(decoding: data.prefix(4096), as: UTF8.self).lowercased().contains("rate limit")))
    }

    func retryDate(now: Date, failures: Int) -> Date {
        var deadlines = [Date]()
        if remaining == "0", let reset, let epoch = Int(reset) {
            deadlines.append(Date(timeIntervalSince1970: Double(epoch) + 1))
        }
        if let retry {
            if let seconds = Int(retry), seconds >= 0 {
                deadlines.append(now.addingTimeInterval(Double(seconds)))
            } else {
                let format = DateFormatter()
                format.locale = Locale(identifier: "en_US_POSIX")
                format.timeZone = TimeZone(secondsFromGMT: 0)
                format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
                if let date = format.date(from: retry) { deadlines.append(date) }
            }
        }
        if let deadline = deadlines.max(), deadline > now { return deadline }
        return now.addingTimeInterval(Double(60 << min(6, failures)))
    }
}

@MainActor final class UpdateCoordinator {
    enum Status: Equatable {
        case idle, checking, deferred, current, offline, limited(Date), unavailable, available(ManualUpdate)
    }
    private struct Cache: Codable {
        var list: Data?
        var etag: String?
        var checked: Date?
        var retry: Date?
        var failures = 0
    }
    private static let key = "HuaiDJ.publicReleases.v1"
    private let store: UserDefaults?
    private let fetch: (String?) async throws -> ReleaseResponse
    private let clock: () -> Date
    private var cache: Cache
    private(set) var retryFailureAfter: Date?
    private var lastFailure: Status?
    private var flight: Task<Status?,Never>?
    private(set) var status = Status.idle
    var lastSuccess: Date? { cache.checked }
    var expired: Bool {
        guard cache.list != nil, let checked = cache.checked else { return true }
        return !(0..<86400).contains(clock().timeIntervalSince(checked))
    }

    init(store: UserDefaults?, clock: @escaping () -> Date = Date.init,
         fetch: @escaping (String?) async throws -> ReleaseResponse = ReleaseCheck.fetch) {
        self.store = store
        self.fetch = fetch
        self.clock = clock
        cache = store?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Cache.self, from: $0) } ?? Cache()
    }

    convenience init() { self.init(store: .standard) }
    convenience init(fetch: @escaping () async throws -> Data) {
        self.init(store: nil, fetch: { _ in ReleaseResponse(code: 200, data: try await fetch()) })
    }

    func cachedOffer(preview: Bool) -> ManualUpdate? {
        guard let list = cache.list else { return nil }
        return try? ReleaseCheck.select(list, preview: preview)
    }

    private func refresh() async -> Status? {
        defer { flight = nil }
        do {
            let response = try await fetch(cache.etag)
            let now = clock()
            var next = cache
            if response.limited {
                next.retry = response.retryDate(now: now, failures: cache.failures)
                next.failures = min(6, cache.failures + 1)
            } else {
                switch response.code {
                case 200:
                    guard response.data.count <= 4_194_304 else { return .unavailable }
                    let releases = try JSONDecoder().decode([ToolboxRelease].self, from: response.data)
                    next.list = try JSONEncoder().encode(releases)
                    next.etag = response.etag
                case 304:
                    guard cache.etag != nil, cache.list != nil else { return .unavailable }
                    next.etag = response.etag ?? cache.etag
                default: return .unavailable
                }
                guard let list = next.list else { return .unavailable }
                for channel in [false,true] { _ = try ReleaseCheck.select(list, preview: channel) }
                next.checked = now
                // A successful response can consume the final request in a window.
                next.retry = response.remaining == "0" ? response.retryDate(now: now, failures: 0) : nil
                next.failures = 0
            }
            store?.set(try JSONEncoder().encode(next), forKey: Self.key)
            cache = next
            return response.limited ? next.retry.map(Status.limited) : nil
        } catch let e as URLError where [.notConnectedToInternet,.networkConnectionLost].contains(e.code) {
            return .offline
        } catch { return .unavailable }
    }

    func check(preview: Bool, manual: Bool = true, busy: () -> Bool, publish: (Status) -> Void) async {
        func send(_ value: Status) { status = value; publish(value) }
        if busy() { send(.deferred); return }
        if let until = cache.retry, until > clock() {
            if manual || expired || cache.failures > 0 { send(.limited(until)); return }
            send(cachedOffer(preview: preview).map(Status.available) ?? .current)
            return
        }
        if !manual, let after = retryFailureAfter, after > clock(), let lastFailure { send(lastFailure); return }
        if manual || expired || lastFailure != nil || cache.failures > 0 || flight != nil {
            send(.checking)
            let task = flight ?? Task { await self.refresh() }
            flight = task
            let failure = await task.value
            guard !Task.isCancelled else { send(.idle); return }
            if busy() { send(.deferred); return }
            if failure == .offline || failure == .unavailable {
                lastFailure = failure
                retryFailureAfter = clock().addingTimeInterval(3600)
            } else {
                lastFailure = nil
                retryFailureAfter = nil
            }
            if let failure { send(failure); return }
        }
        send(cachedOffer(preview: preview).map(Status.available) ?? .current)
    }
}

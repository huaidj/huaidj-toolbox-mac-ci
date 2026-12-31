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
}

struct InstalledRelease {
    let version: ToolboxVersion
    let build: String
    var description: String { "\(version.tag)（构建 \(build)）" }
    var isPreview: Bool { version.preview != nil }

    init?(_ info: [String:Any]?) {
        guard let info, let tag = info["HuaiDJReleaseTag"] as? String, let version = ToolboxVersion(tag),
              info["CFBundleShortVersionString"] as? String == version.numbers.map(String.init).joined(separator: "."),
              let build = info["CFBundleVersion"] as? String, build.utf8.count <= 24,
              build.range(of: #"\A[1-9][0-9]*(?:\.(?:0|[1-9][0-9]*)){0,2}\z"#, options: .regularExpression) != nil else { return nil }
        self.version = version
        self.build = build
    }
}

enum ReleaseCheck {
    static let current = InstalledRelease(Bundle.main.infoDictionary)
    #if arch(arm64)
    static let arch = "arm64"
    #elseif arch(x86_64)
    static let arch = "x86_64"
    #else
    static let arch = "unsupported"
    #endif

    static func select(_ data: Data, preview: Bool, architecture: String = arch,
                       installed: ToolboxVersion) throws -> ManualUpdate? {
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

    fileprivate final class NoRedirect: NSObject, URLSessionTaskDelegate {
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
    private let installed: InstalledRelease?
    init(installed: InstalledRelease? = ReleaseCheck.current,
         fetch: @escaping () async throws -> Data = ReleaseCheck.fetch) {
        self.installed = installed
        self.fetch = fetch
    }

    func check(preview: Bool, busy: () -> Bool, publish: (Status) -> Void) async {
        guard !checking else { return }
        func send(_ value: Status) { status = value; publish(value) }
        guard let installed else { send(.unavailable); return }
        if busy() { send(.deferred); return }
        checking = true
        defer { checking = false }
        send(.checking)
        do {
            let choice = try ReleaseCheck.select(try await fetch(), preview: preview && installed.isPreview, installed: installed.version)
            if Task.isCancelled { send(.idle); return }
            if busy() { send(.deferred); return }
            send(choice.map(Status.available) ?? .current)
        } catch { send(Task.isCancelled ? .idle : .unavailable) }
    }
}

// Same-origin navigation only. Release metadata can never provide a browser target.
enum OfficialSite {
    static let home = URL(string: "https://huaidj.club/")!
    static let fallback = home.appendingPathComponent("portfolio/p03-4402fb61/zh/projects/toolbox/index.html")
    static func page(homepage: String) -> URL {
        // P03 uses a versioned public directory. Follow only an exact toolbox route
        // or the dedicated download page once it is linked by the official homepage.
        let pattern = #"<a\s[^>]*?\bhref\s*=\s*["'](?:https://huaidj\.club)?(/(?:download/?|portfolio/p[0-9]{2,4}-[a-f0-9]{8}/zh/projects/toolbox/(?:index\.html)?))["']"#
        guard let links = try? NSRegularExpression(pattern: pattern) else { return fallback }
        var project: URL?
        for m in links.matches(in: homepage, range: NSRange(homepage.startIndex..., in: homepage)) {
            guard let range = Range(m.range(at: 1), in: homepage),
                  let target = URL(string: "https://huaidj.club" + homepage[range]) else { continue }
            if target.path == "/download" { return target }
            if project == nil { project = target }
        }
        return project ?? fallback
    }

    static func landing() async -> URL {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 4
        let session = URLSession(configuration: config, delegate: ReleaseCheck.NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (stream, response) = try await session.bytes(from: home)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == home,
                  http.mimeType == "text/html", http.expectedContentLength <= 524288 else { return fallback }
            var data = Data()
            for try await byte in stream {
                guard data.count < 524288 else { return fallback }
                data.append(byte)
            }
            return page(homepage: String(decoding: data, as: UTF8.self))
        } catch { return fallback }
    }
}

// Human changelog only. Release assets, manifests and response HTML never supply an open URL.
enum ToolboxNotes {
    static func route(language: String) -> URL {
        let base = URL(string: "https://huaidj.club/updates/toolbox/")!
        let lang = language.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first
        return lang == "en" ? base.appendingPathComponent("en", isDirectory: true) : base
    }

    static func accepts(_ target: URL, language: String) -> Bool {
        let route = Self.route(language: language).absoluteString
        return target.absoluteString == route || target.absoluteString == String(route.dropLast())
    }

    static func isNotesPage(_ data: Data) -> Bool {
        guard data.count <= 524288, let html = String(data: data, encoding: .utf8) else { return false }
        let marker = #"<meta\s+name=["']huaidj-product["']\s+content=["']toolbox["']\s*/?>"#
        if html.range(of: marker, options: [.regularExpression, .caseInsensitive]) != nil { return true }
        // Also accept P03's two documented build anchors in the initial static release.
        return ["v23101-5", "v23101-6"].allSatisfy { id in
            html.contains("id=\"\(id)\"") || html.contains("id='\(id)'")
        }
    }

    // Allow one same-path trailing slash canonicalization. All other redirects are denied.
    static func resolve(_ language: String) async -> URL? {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 5
        let session = URLSession(configuration: config, delegate: ReleaseCheck.NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var url = route(language: language)
        do {
            for hop in 0...1 {
                try Task.checkCancellation()
                let (stream, response) = try await session.bytes(from: url)
                guard let http = response as? HTTPURLResponse, http.url == url else { return nil }
                if hop == 0, [301,302,307,308].contains(http.statusCode),
                   let raw = http.value(forHTTPHeaderField: "Location"),
                   let next = URL(string: raw, relativeTo: url)?.absoluteURL,
                   accepts(next, language: language), next != url {
                    url = next
                    continue
                }
                guard http.statusCode == 200, http.mimeType == "text/html",
                      http.expectedContentLength <= 524288 else { return nil }
                var data = Data()
                for try await byte in stream {
                    guard data.count < 524288 else { return nil }
                    data.append(byte)
                }
                return isNotesPage(data) ? url : nil
            }
        } catch { return nil }
        return nil
    }
}

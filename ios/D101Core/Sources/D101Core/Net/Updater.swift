import Foundation
import Combine

public struct ReleaseFile: Codable, Equatable, Sendable {
    public let name: String
    public let size: Int64
    public let sha256: String
    public let url: String
}

public struct Release: Codable, Equatable, Identifiable, Sendable {
    public var id: String { version }
    public let version: String
    public let notes: String
    public let files: [ReleaseFile]

    public func file(suffix: String) -> ReleaseFile? {
        files.first { $0.name.hasSuffix(suffix) }
    }
}

public struct UpdateState: Codable, Equatable, Sendable {
    public var checkedAt: Int64
    public var found: Release?
    public var skipped: String

    public init(checkedAt: Int64 = 0, found: Release? = nil, skipped: String = "") {
        self.checkedAt = checkedAt; self.found = found; self.skipped = skipped
    }

    enum CodingKeys: String, CodingKey { case checkedAt, found, skipped }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        checkedAt = try c.decodeIfPresent(Int64.self, forKey: .checkedAt) ?? 0
        found = try c.decodeIfPresent(Release.self, forKey: .found)
        skipped = try c.decodeIfPresent(String.self, forKey: .skipped) ?? ""
    }
}

public enum Updater {
    public static let latestApi = "https://api.github.com/repos/KiRenk0/D101/releases/latest"
    public static let pageUrl = "https://github.com/KiRenk0/D101/releases/latest"
    public static let offlineMessage = "连不上 GitHub。可以稍后再试，或点“打开下载页”用浏览器下载"
    private static let dayMs: Int64 = 86_400_000

    private static let versionRx = Rx.make("v?([0-9]{1,6})\\.([0-9]{1,6})(?:\\.([0-9]{1,6}))?")
    private static let safeNameRx = Rx.make("[A-Za-z0-9][A-Za-z0-9._-]*")
    private static let digestRx = Rx.make("sha256:([0-9a-fA-F]{64})")
    private static let linkRx = Rx.make("\\[([^\\]\\n]*)\\]\\([^)\\n]*\\)")
    private static let markRx = Rx.make("\\A(?:#{1,6} +|> ?)")
    private static let bulletRx = Rx.make("\\A[-*] +")

    private static func parts(_ v: String) -> [Int]? {
        guard let m = Rx.firstMatch(versionRx, v), Rx.range(m, in: v) == (v.startIndex..<v.endIndex) else { return nil }
        let p1 = Rx.group(m, 1, in: v).flatMap(Int.init) ?? 0
        let p2 = Rx.group(m, 2, in: v).flatMap(Int.init) ?? 0
        let p3 = Rx.group(m, 3, in: v).flatMap { $0.isEmpty ? 0 : Int($0) } ?? 0
        return [p1, p2, p3]
    }

    public static func newer(_ a: String, _ b: String) -> Bool {
        guard let x = parts(a), let y = parts(b) else { return false }
        for i in 0..<3 where x[i] != y[i] { return x[i] > y[i] }
        return false
    }

    public static func plainNotes(_ body: String) -> String {
        var lines = body.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        if let at = lines.firstIndex(of: "## 更新内容") {
            lines = Array(lines[(at + 1)...].prefix(while: { !$0.hasPrefix("## ") }))
        }
        var text = ""
        var blank = false
        for l in lines {
            if l.hasPrefix("|") { continue }
            var s = Rx.replace(markRx, in: l, with: "")
            s = Rx.replace(bulletRx, in: s, with: "• ")
            s = Rx.replace(linkRx, in: s, with: "$1")
            s = s.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if s.isEmpty {
                blank = !text.isEmpty
                continue
            }
            if !text.isEmpty { text.append(blank ? "\n\n" : "\n") }
            text.append(s)
            blank = false
        }
        return text.count > 2000 ? String(text.prefix(2000)) + "…" : text
    }

    public static func parse(_ text: String) throws -> Release {
        guard let d = try? JsonValue.parse(text), case .object = d else {
            throw CocError("GitHub 返回的内容不完整，请稍后再试")
        }
        let tag = d["tag_name"]?.stringValue ?? ""
        guard let v = parts(tag) else {
            throw CocError("读不出最新的版本号，请到下载页查看")
        }
        var files: [ReleaseFile] = []
        for a in d["assets"]?.arrayValue ?? [] {
            guard case .object = a else { continue }
            let name = a["name"]?.stringValue ?? ""
            let url = a["browser_download_url"]?.stringValue ?? ""
            if !Rx.matches(safeNameRx, name) || !url.hasPrefix("https://") { continue }
            let size: Int64
            if case .number(let n) = a["size"] { size = Int64(n) } else { size = 0 }
            let rawDigest = a["digest"]?.stringValue ?? ""
            let sha: String
            if let m = Rx.firstMatch(digestRx, rawDigest), Rx.range(m, in: rawDigest) == (rawDigest.startIndex..<rawDigest.endIndex),
               let hex = Rx.group(m, 1, in: rawDigest) {
                sha = hex.lowercased()
            } else {
                sha = ""
            }
            files.append(ReleaseFile(name: name, size: size, sha256: sha, url: url))
        }
        let notes = plainNotes(d["body"]?.stringValue ?? "")
        return Release(version: v.map(String.init).joined(separator: "."), notes: notes, files: files)
    }

    public static func isDue(_ state: UpdateState, nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> Bool {
        let diff = nowMs - state.checkedAt
        return diff < 0 || diff >= dayMs
    }

    public static func checkLatest() async throws -> Release {
        guard let url = URL(string: latestApi) else { throw CocError(offlineMessage) }
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.setValue("D101", forHTTPHeaderField: "User-Agent")
        let data: Data
        let resp: URLResponse
        do {
            (data, resp) = try await NoRedirectSession.shared.data(for: req)
        } catch {
            throw CocError(offlineMessage)
        }
        guard let http = resp as? HTTPURLResponse else { throw CocError(offlineMessage) }
        switch http.statusCode {
        case 200:
            guard let text = String(data: data, encoding: .utf8) else {
                throw CocError("GitHub 返回的内容不完整，请稍后再试")
            }
            return try parse(text)
        case 403, 429:
            throw CocError("GitHub 暂时限制了查询次数，请过一小时再试，或点“打开下载页”")
        case 404:
            throw CocError("没有找到已发布的版本，请到下载页查看")
        default:
            throw CocError("GitHub 拒绝了请求（\(http.statusCode)），请稍后再试")
        }
    }
}

/// 管理自动检查更新状态、24 小时节流与忽略版本的跨平台状态机。
@MainActor
public final class UpdateChecker: ObservableObject {
    public let version: String
    private let store: Store
    private let fetch: @Sendable () async throws -> Release
    private let now: () -> Int64
    private static let dayMs: Int64 = 86_400_000

    @Published public private(set) var state: UpdateState

    public init(
        store: Store,
        version: String,
        fetch: @escaping @Sendable () async throws -> Release = { try await Updater.checkLatest() },
        now: @escaping () -> Int64 = { Store.nowMs() }
    ) {
        self.store = store
        self.version = version
        self.fetch = fetch
        self.now = now
        self.state = store.setting("update", as: UpdateState.self) ?? UpdateState()
    }

    public var newest: Release? {
        guard let found = state.found, Updater.newer(found.version, version) else { return nil }
        return found
    }

    public var notice: Release? {
        guard let r = newest, r.version != state.skipped else { return nil }
        return r
    }

    public var isDue: Bool {
        let diff = now() - state.checkedAt
        return diff < 0 || diff >= Self.dayMs
    }

    private func save(_ next: UpdateState) {
        state = next
        store.setSetting("update", next)
    }

    public func skip(_ release: Release) {
        var next = state
        next.skipped = release.version
        save(next)
    }

    @discardableResult
    public func check() async throws -> Release? {
        let rel = try await fetch()
        var next = state
        next.checkedAt = now()
        next.found = rel
        save(next)
        return newest
    }

    /// 静默检查更新：关闭自动检查时直接返回 nil；24 小时内命中缓存不重复请求，但仍返回未忽略的新版本供弹窗提示。
    @discardableResult
    public func checkQuietly(autoUpdate: Bool) async -> Release? {
        guard autoUpdate else { return nil }
        if isDue {
            _ = try? await check()
        }
        return notice
    }
}

/// 不跟随重定向的共享会话（避免将 API 密钥或请求头泄漏至第三方域名）。
public final class NoRedirectSession: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    public static let instance = NoRedirectSession()
    public static let shared: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 300
        cfg.timeoutIntervalForResource = 600
        return URLSession(configuration: cfg, delegate: instance, delegateQueue: nil)
    }()

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

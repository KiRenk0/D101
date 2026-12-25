import Foundation

public enum LoreLogic: String, Codable, Equatable, Sendable {
    case any, all, notAny, notAll
}

public struct LoreEntry: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var keys: [String]
    public var secondary: [String]
    public var logic: LoreLogic
    public var content: String
    public var constant: Bool
    public var enabled: Bool
    public var order: Double
    public var caseSensitive: Bool

    public init(
        id: String, title: String = "", keys: [String] = [], secondary: [String] = [],
        logic: LoreLogic = .any, content: String = "", constant: Bool = false,
        enabled: Bool = true, order: Double = 100.0, caseSensitive: Bool = false
    ) {
        self.id = id; self.title = title; self.keys = keys; self.secondary = secondary
        self.logic = logic; self.content = content; self.constant = constant
        self.enabled = enabled; self.order = order; self.caseSensitive = caseSensitive
    }

    enum CodingKeys: String, CodingKey {
        case id, title, keys, secondary, logic, content, constant, enabled, order, caseSensitive
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        keys = try c.decodeIfPresent([String].self, forKey: .keys) ?? []
        secondary = try c.decodeIfPresent([String].self, forKey: .secondary) ?? []
        logic = try c.decodeIfPresent(LoreLogic.self, forKey: .logic) ?? .any
        content = try c.decodeIfPresent(String.self, forKey: .content) ?? ""
        constant = try c.decodeIfPresent(Bool.self, forKey: .constant) ?? false
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        order = try c.decodeIfPresent(Double.self, forKey: .order) ?? 100.0
        caseSensitive = try c.decodeIfPresent(Bool.self, forKey: .caseSensitive) ?? false
    }
}

public enum Lorebook {
    private static let logicCodes: [LoreLogic] = [.any, .notAll, .notAny, .all]
    private static let regexKeyRx = Rx.make("/(.{1,200})/([a-z]*)", options: [.dotMatchesLineSeparators])
    private static let slowLock = NSLock()
    private static var slowKeys = Set<String>()

    private static func entries(_ v: JsonValue) -> [JsonValue] {
        guard let e = v.first("entries") else { return [] }
        switch e {
        case .array(let a): return a
        case .object(let o):
            return o.sorted { a, b in
                let ka = UInt32(a.key).map(UInt64.init) ?? UInt64.max
                let kb = UInt32(b.key).map(UInt64.init) ?? UInt64.max
                return ka != kb ? ka < kb : a.key < b.key
            }.map(\.value)
        default: return []
        }
    }

    public static func isLorebook(_ v: JsonValue) -> Bool {
        let all = entries(v)
        return !all.isEmpty && all.allSatisfy {
            if case .object(let o) = $0 { return o["content"] != nil }
            return false
        }
    }

    private static func words(_ e: JsonValue?) -> [String] {
        guard let e else { return [] }
        let raw: [String]
        if let arr = e.arrayValue {
            raw = arr.map(\.asString)
        } else if let s = e.stringValue {
            raw = s.split(whereSeparator: { $0 == "," || $0 == "，" }).map(String.init)
        } else {
            raw = []
        }
        return raw.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    public static func parse(_ v: JsonValue) throws -> [LoreEntry] {
        guard isLorebook(v) else { throw CocError("JSON 不是可识别的世界书") }
        return entries(v).enumerated().map { i, e in
            let keys = words(e.first("key", "keys"))
            let logicRaw = e.first("selectiveLogic") ?? e.first("extensions")?.first("selectiveLogic")
            let logicVal = logicRaw?.looseDouble ?? 0.0
            let logicIdx = Int(logicVal)
            let logic: LoreLogic = (logicVal.truncatingRemainder(dividingBy: 1.0) == 0.0 && logicCodes.indices.contains(logicIdx)) ? logicCodes[logicIdx] : .any
            let selective: Bool? = (e.first("selective")?.boolValue)
            let rawTitle = [e.first("comment"), e.first("name")].first(where: { $0?.truthy == true })??.asString
            let title = String((rawTitle ?? keys.first ?? "词条 \(i + 1)").prefix(100))
            let enabled: Bool
            if let o = e.objectValue, o["enabled"] != nil {
                enabled = e.first("enabled")?.truthy ?? false
            } else {
                enabled = !(e.first("disable")?.truthy ?? false)
            }
            return LoreEntry(
                id: CocChars.newId(),
                title: title,
                keys: keys,
                secondary: selective == false ? [] : words(e.first("keysecondary", "secondary_keys")),
                logic: logic,
                content: e.first("content")?.asString ?? "",
                constant: e.first("constant")?.truthy ?? false,
                enabled: enabled,
                order: e.first("order", "insertion_order")?.looseDouble ?? 100.0,
                caseSensitive: e.first("caseSensitive", "case_sensitive")?.truthy ?? false
            )
        }
    }

    private static func regexHit(_ key: String, pattern: String, flags: String, text: String) -> Bool {
        slowLock.lock()
        let isSlow = slowKeys.contains(key)
        slowLock.unlock()
        if isSlow { return false }

        var opts: NSRegularExpression.Options = []
        if flags.contains("i") { opts.insert(.caseInsensitive) }
        if flags.contains("m") { opts.insert(.anchorsMatchLines) }
        if flags.contains("s") { opts.insert(.dotMatchesLineSeparators) }
        guard let rx = try? NSRegularExpression(pattern: pattern, options: opts) else { return false }

        let sem = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var hit = false }
        let box = Box()
        DispatchQueue.global(qos: .userInitiated).async {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            box.hit = rx.firstMatch(in: text, options: [], range: range) != nil
            sem.signal()
        }
        if sem.wait(timeout: .now() + 0.3) == .timedOut {
            slowLock.lock()
            slowKeys.insert(key)
            slowLock.unlock()
            return false
        }
        return box.hit
    }

    private static func hit(_ key: String, _ text: String, _ caseSensitive: Bool) -> Bool {
        if let m = Rx.firstMatch(regexKeyRx, key), Rx.range(m, in: key) == (key.startIndex..<key.endIndex),
           let pat = Rx.group(m, 1, in: key), let flags = Rx.group(m, 2, in: key) {
            return regexHit(key, pattern: pat, flags: flags, text: text)
        }
        if caseSensitive { return text.contains(key) }
        return text.range(of: key, options: .caseInsensitive) != nil
    }

    public static func trigger(_ entries: [LoreEntry], text: String) -> [LoreEntry] {
        entries.filter { e in
            if !e.enabled || e.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
            if e.constant { return true }
            if !e.keys.contains(where: { hit($0, text, e.caseSensitive) }) { return false }
            if e.secondary.isEmpty { return true }
            let n = e.secondary.filter { hit($0, text, e.caseSensitive) }.count
            switch e.logic {
            case .any: return n > 0
            case .all: return n == e.secondary.count
            case .notAny: return n == 0
            case .notAll: return n < e.secondary.count
            }
        }.sorted { $0.order > $1.order }
    }
}

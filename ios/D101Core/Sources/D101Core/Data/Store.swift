import Foundation

public struct CampaignDraft: Equatable, Sendable {
    public var facts: [String]
    public var relations: [String]
    public var openClues: [String]
    public init(facts: [String] = [], relations: [String] = [], openClues: [String] = []) {
        self.facts = facts; self.relations = relations; self.openClues = openClues
    }
}

/// 一局的结局回访。
public struct CampaignEnding: Codable, Equatable, Sendable {
    /// 出自哪个故事，同一局再次保存时替换
    public var game: String
    public var title: String
    public var text: String

    public init(game: String, title: String, text: String) {
        self.game = game; self.title = title; self.text = text
    }
}

public struct Campaign: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var facts: [String]
    public var relations: [String]
    public var openClues: [String]
    public var characterIds: [String]
    public var createdAt: Int64
    public var updatedAt: Int64
    public var system: RuleSystem
    /// 共同回忆，各自注明当时谁在场
    public var memories: [Memory]?
    /// 还会带来影响的选择，只给 KP 看
    public var consequences: [Consequence]?
    public var standings: [Standing]?
    /// 区域路线图、据点和还没做完的长期的事
    public var places: [RegionPlace]?
    public var routes: [RegionRoute]?
    public var bases: [HomeBase]?
    public var projects: [Project]?
    /// 故事里的时间走到了哪里
    public var time: CampaignTime?
    /// 每一局的结局回访
    public var endings: [CampaignEnding]?

    public init(
        id: String, title: String = "", facts: [String] = [], relations: [String] = [],
        openClues: [String] = [], characterIds: [String] = [],
        createdAt: Int64 = 0, updatedAt: Int64 = 0, system: RuleSystem = .coc7,
        memories: [Memory]? = nil, consequences: [Consequence]? = nil, standings: [Standing]? = nil, endings: [CampaignEnding]? = nil
    ) {
        self.id = id; self.title = title; self.facts = facts; self.relations = relations
        self.openClues = openClues; self.characterIds = characterIds
        self.createdAt = createdAt; self.updatedAt = updatedAt; self.system = system
        self.memories = memories; self.consequences = consequences; self.standings = standings; self.endings = endings
    }

    enum CodingKeys: String, CodingKey {
        case id, title, facts, relations, openClues, characterIds, createdAt, updatedAt, system
        case memories, consequences, standings, places, routes, bases, projects, time, endings
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        facts = try c.decodeIfPresent([String].self, forKey: .facts) ?? []
        relations = try c.decodeIfPresent([String].self, forKey: .relations) ?? []
        openClues = try c.decodeIfPresent([String].self, forKey: .openClues) ?? []
        characterIds = try c.decodeIfPresent([String].self, forKey: .characterIds) ?? []
        createdAt = try c.decodeIfPresent(Int64.self, forKey: .createdAt) ?? 0
        updatedAt = try c.decodeIfPresent(Int64.self, forKey: .updatedAt) ?? 0
        system = try c.decodeIfPresent(RuleSystem.self, forKey: .system) ?? .coc7
        memories = try c.decodeIfPresent([Memory].self, forKey: .memories)
        consequences = try c.decodeIfPresent([Consequence].self, forKey: .consequences)
        standings = try c.decodeIfPresent([Standing].self, forKey: .standings)
        places = try c.decodeIfPresent([RegionPlace].self, forKey: .places)
        routes = try c.decodeIfPresent([RegionRoute].self, forKey: .routes)
        bases = try c.decodeIfPresent([HomeBase].self, forKey: .bases)
        projects = try c.decodeIfPresent([Project].self, forKey: .projects)
        time = try c.decodeIfPresent(CampaignTime.self, forKey: .time)
        endings = try c.decodeIfPresent([CampaignEnding].self, forKey: .endings)
    }

    /// 主持人和所有同伴都知道的部分。回忆、后果和口碑各有知情范围，不写在这里。
    public func toContext() -> String {
        let ends = endings ?? []
        if facts.isEmpty && relations.isEmpty && openClues.isEmpty && ends.isEmpty { return "" }
        var parts = ["# 战役延续（《\(title)》）"]
        if !facts.isEmpty { parts.append("## 已知事实\n" + facts.map { "- \($0)" }.joined(separator: "\n")) }
        if !relations.isEmpty { parts.append("## 人物关系\n" + relations.map { "- \($0)" }.joined(separator: "\n")) }
        if !openClues.isEmpty { parts.append("## 遗留线索\n" + openClues.map { "- \($0)" }.joined(separator: "\n")) }
        if !ends.isEmpty { parts.append("## 之前几局的结局\n" + ends.suffix(3).map { "《\($0.title)》\n\($0.text)" }.joined(separator: "\n\n")) }
        return parts.joined(separator: "\n\n")
    }

    public static func parseDraft(_ raw: String) -> CampaignDraft {
        var facts: [String] = []
        var relations: [String] = []
        var clues: [String] = []
        var section = 0
        for rawLine in raw.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if line.hasPrefix("#") {
                if line.contains("事实") { section = 1 }
                else if line.contains("关系") { section = 2 }
                else if line.contains("线索") { section = 3 }
                continue
            }
            var item = line
            if item.hasPrefix("- ") || item.hasPrefix("* ") || item.hasPrefix("• ") {
                item = String(item.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !item.isEmpty, section > 0 else { continue }
            switch section {
            case 1: if !facts.contains(item) { facts.append(item) }
            case 2: if !relations.contains(item) { relations.append(item) }
            case 3: if !clues.contains(item) { clues.append(item) }
            default: break
            }
        }
        return CampaignDraft(facts: facts, relations: relations, openClues: clues)
    }
}

public struct Game: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var seats: [Seat]
    public var moduleId: String?
    public var bookIds: [String]
    public var models: [String: String]
    public var house: String
    public var createdAt: Int64
    public var updatedAt: Int64
    public var system: RuleSystem
    public var campaignId: String?
    /// 放到桌上的随机表和牌堆
    public var tableIds: [String]?
    /// 安全边界：不出现的内容、只能淡化处理的内容
    public var lines: String?
    public var veils: String?
    /// 开桌约定里的节奏；没有特别约定时为空
    public var pace: Pace?
    /// 每次开桌，每名加入者最多请求几次行动灵感；为空时用 defaultGuestIdeas，0 为不开放
    public var guestIdeas: Int?
    public static let defaultGuestIdeas = 10
    /// 由别的存档分支出来时，原来那个故事的标记，见 GameState.story
    public var story: String?

    public var limits: String { Desk.limits(lines ?? "", veils ?? "") }

    public init(
        id: String, title: String = "", seats: [Seat] = [], moduleId: String? = nil,
        bookIds: [String] = [], models: [String: String] = [:], house: String = "",
        createdAt: Int64 = 0, updatedAt: Int64 = 0, system: RuleSystem = .coc7,
        campaignId: String? = nil, tableIds: [String]? = nil, lines: String? = nil, veils: String? = nil, pace: Pace? = nil,
        guestIdeas: Int? = nil, story: String? = nil
    ) {
        self.id = id; self.title = title; self.seats = seats; self.moduleId = moduleId
        self.bookIds = bookIds; self.models = models; self.house = house
        self.createdAt = createdAt; self.updatedAt = updatedAt; self.system = system
        self.campaignId = campaignId
        self.tableIds = tableIds; self.lines = lines; self.veils = veils; self.pace = pace
        self.guestIdeas = guestIdeas; self.story = story
    }

    enum CodingKeys: String, CodingKey {
        case id, title, seats, moduleId, bookIds, models, house, createdAt, updatedAt, system, campaignId, tableIds, lines, veils, pace, guestIdeas, story
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        seats = try c.decodeIfPresent([Seat].self, forKey: .seats) ?? []
        moduleId = try c.decodeIfPresent(String.self, forKey: .moduleId)
        bookIds = try c.decodeIfPresent([String].self, forKey: .bookIds) ?? []
        models = try c.decodeIfPresent([String: String].self, forKey: .models) ?? [:]
        house = try c.decodeIfPresent(String.self, forKey: .house) ?? ""
        createdAt = try c.decodeIfPresent(Int64.self, forKey: .createdAt) ?? 0
        updatedAt = try c.decodeIfPresent(Int64.self, forKey: .updatedAt) ?? 0
        system = try c.decodeIfPresent(RuleSystem.self, forKey: .system) ?? .coc7
        campaignId = try c.decodeIfPresent(String.self, forKey: .campaignId)
        tableIds = try c.decodeIfPresent([String].self, forKey: .tableIds)
        lines = try c.decodeIfPresent(String.self, forKey: .lines)
        veils = try c.decodeIfPresent(String.self, forKey: .veils)
        pace = try c.decodeIfPresent(Pace.self, forKey: .pace)
        guestIdeas = try c.decodeIfPresent(Int.self, forKey: .guestIdeas)
        story = try c.decodeIfPresent(String.self, forKey: .story)
    }
}

public struct WorldNotes: Codable, Equatable, Sendable {
    public var npcs: [String: String]
    public var places: [String: String]

    public init(npcs: [String: String] = [:], places: [String: String] = [:]) {
        self.npcs = npcs; self.places = places
    }

    enum CodingKeys: String, CodingKey { case npcs, places }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        npcs = try c.decodeIfPresent([String: String].self, forKey: .npcs) ?? [:]
        places = try c.decodeIfPresent([String: String].self, forKey: .places) ?? [:]
    }
}

public struct Stamped<T> {
    public let value: T
    public let updated: Int64
}

/// 本地 SQLite 数据库（docs / events / settings 三张表，与 Windows/Android 完全兼容）。
public final class Store {
    private static let kindChar = "character"
    private static let kindBook = "book"
    private static let kindGame = "game"
    private static let kindProfile = "profile"
    private static let kindCampaign = "campaign"
    private static let kindTable = "table"

    private let db: SqliteDb
    private let lock = NSRecursiveLock()
    private var depth = 0
    public var onChange: (() -> Void)?

    public init(db: SqliteDb) throws {
        self.db = db
        try db.exec("CREATE TABLE IF NOT EXISTS docs (kind TEXT NOT NULL, id TEXT NOT NULL, updated INTEGER NOT NULL, json TEXT NOT NULL, UNIQUE (kind, id))")
        try db.exec("CREATE TABLE IF NOT EXISTS events (game TEXT NOT NULL, seq INTEGER NOT NULL, json TEXT NOT NULL, PRIMARY KEY (game, seq)) WITHOUT ROWID")
        try db.exec("CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, json TEXT NOT NULL)")
    }

    public func close() {
        lock.lock(); defer { lock.unlock() }
        db.close()
    }

    public static func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    public func transaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        if depth > 0 { return try body() }
        try db.exec("BEGIN IMMEDIATE")
        depth += 1
        defer { depth -= 1 }
        do {
            let res = try body()
            try db.exec("COMMIT")
            return res
        } catch {
            _ = try? db.exec("ROLLBACK")
            throw error
        }
    }

    private func put(_ kind: String, id: String, json: String, updated: Int64) throws {
        try transaction {
            if try db.exec("UPDATE docs SET updated = ?, json = ? WHERE kind = ? AND id = ?", updated, json, kind, id) == 0 {
                try db.exec("INSERT INTO docs (kind, id, updated, json) VALUES (?, ?, ?, ?)", kind, id, updated, json)
            }
        }
        onChange?()
    }

    private func all<T: Decodable>(_ kind: String, order: String) throws -> [Stamped<T>] {
        lock.lock(); defer { lock.unlock() }
        let rows = try db.query("SELECT json, updated FROM docs WHERE kind = ? ORDER BY \(order)", kind) {
            ($0.string(0), $0.long(1))
        }
        return try rows.map { Stamped(value: try JsonCodec.decode(T.self, from: $0.0), updated: $0.1) }
    }

    private func one<T: Decodable>(_ kind: String, id: String) throws -> T? {
        lock.lock(); defer { lock.unlock() }
        let rows = try db.query("SELECT json FROM docs WHERE kind = ? AND id = ?", kind, id) { $0.string(0) }
        guard let raw = rows.first else { return nil }
        return try JsonCodec.decode(T.self, from: raw)
    }

    private func deleteDoc(_ kind: String, id: String) throws {
        lock.lock()
        _ = try db.exec("DELETE FROM docs WHERE kind = ? AND id = ?", kind, id)
        lock.unlock()
        onChange?()
    }

    public var hasContent: Bool {
        lock.lock(); defer { lock.unlock() }
        let c = (try? db.query("SELECT COUNT(*) FROM docs WHERE kind IN (?, ?, ?, ?)", Self.kindChar, Self.kindBook, Self.kindGame, Self.kindCampaign) { $0.long(0) })?.first ?? 0
        return c > 0
    }

    // MARK: - 角色卡
    public func characters() -> [Character] { ((try? all(Self.kindChar, order: "updated DESC")) ?? []).map(\.value) }
    public func characterRows() -> [Stamped<Character>] { (try? all(Self.kindChar, order: "updated DESC")) ?? [] }
    public func character(_ id: String) -> Character? { (try? one(Self.kindChar, id: id)) ?? nil }
    public func save(_ c: Character, updated: Int64 = nowMs()) throws {
        try put(Self.kindChar, id: c.id, json: try JsonCodec.encodeString(c), updated: updated)
    }
    public func deleteCharacter(_ id: String) throws { try deleteDoc(Self.kindChar, id: id) }

    // MARK: - 资料书
    public func books() -> [Book] { ((try? all(Self.kindBook, order: "updated DESC")) ?? []).map(\.value) }
    public func book(_ id: String) -> Book? { (try? one(Self.kindBook, id: id)) ?? nil }
    public func save(_ b: Book) throws {
        try put(Self.kindBook, id: b.id, json: try JsonCodec.encodeString(b), updated: b.createdAt == 0 ? Self.nowMs() : b.createdAt)
    }
    public func deleteBook(_ id: String) throws {
        if let g = games().first(where: { $0.moduleId == id || $0.bookIds.contains(id) }) {
            throw CocError("存档“\(g.title)”正在使用这份资料，请先删除该存档")
        }
        try deleteDoc(Self.kindBook, id: id)
    }

    // MARK: - 战役
    public func campaigns() -> [Campaign] { ((try? all(Self.kindCampaign, order: "updated DESC")) ?? []).map(\.value) }
    public func campaign(_ id: String) -> Campaign? { (try? one(Self.kindCampaign, id: id)) ?? nil }
    public func save(_ c: Campaign, updated: Int64 = nowMs()) throws {
        var copy = c
        copy.updatedAt = updated
        if copy.createdAt == 0 { copy.createdAt = updated }
        try put(Self.kindCampaign, id: copy.id, json: try JsonCodec.encodeString(copy), updated: updated)
    }
    public func deleteCampaign(_ id: String) throws { try deleteDoc(Self.kindCampaign, id: id) }

    // MARK: - 随机表与牌堆
    public func tables() -> [RandomTable] { ((try? all(Self.kindTable, order: "rowid DESC")) ?? []).map(\.value) }
    public func table(_ id: String) -> RandomTable? { (try? one(Self.kindTable, id: id)) ?? nil }
    public func save(_ t: RandomTable) throws {
        try put(Self.kindTable, id: t.id, json: try JsonCodec.encodeString(t), updated: Self.nowMs())
    }
    public func deleteTable(_ id: String) throws { try deleteDoc(Self.kindTable, id: id) }

    /// 随程序附带的牌堆和随机表。
    public func installTables() throws {
        try transaction {
            for var t in try RandomTable.samples() {
                t.createdAt = Self.nowMs()
                try save(t)
            }
        }
    }

    // MARK: - 存档
    public func games() -> [Game] { ((try? all(Self.kindGame, order: "updated DESC")) ?? []).map(\.value) }
    public func game(_ id: String) -> Game? { (try? one(Self.kindGame, id: id)) ?? nil }
    public func save(_ g: Game, updated: Int64 = nowMs()) throws {
        var copy = g
        copy.updatedAt = updated
        if copy.createdAt == 0 { copy.createdAt = updated }
        try put(Self.kindGame, id: copy.id, json: try JsonCodec.encodeString(copy), updated: updated)
    }
    public func deleteGame(_ id: String) throws {
        try transaction {
            _ = try db.exec("DELETE FROM events WHERE game = ?", id)
            _ = try db.exec("DELETE FROM settings WHERE key IN (?, ?, ?, ?)", "room:\(id)", "unsent:\(id)", "usage:\(id)", "notes:\(id)")
            _ = try db.exec("DELETE FROM settings WHERE key = ?", "world:\(id)")
            _ = try db.exec("DELETE FROM docs WHERE kind = ? AND id = ?", Self.kindGame, id)
        }
        onChange?()
    }

    // MARK: - 事件
    public func log(_ gameId: String) -> [GameEvent] {
        lock.lock(); defer { lock.unlock() }
        let rows = (try? db.query("SELECT json FROM events WHERE game = ? ORDER BY seq", gameId) { $0.string(0) }) ?? []
        return rows.compactMap { try? JsonCodec.decode(GameEvent.self, from: $0) }
    }

    public func append(_ gameId: String, items: [GameEvent], by: String) throws -> [GameEvent] {
        guard !items.isEmpty else { return [] }
        let now = Self.nowMs()
        return try transaction {
            var last = Int((try db.query("SELECT COALESCE(MAX(seq), 0) FROM events WHERE game = ?", gameId) { $0.long(0) }).first ?? 0)
            var out: [GameEvent] = []
            for e in items {
                let stamped = GameLog.stamp(lastSeq: last, body: e, by: by, ts: now)
                last = stamped.seq
                let raw = try JsonCodec.encodeString(stamped)
                _ = try db.exec("INSERT INTO events (game, seq, json) VALUES (?, ?, ?)", gameId, stamped.seq, raw)
                out.append(stamped)
            }
            _ = try db.exec("UPDATE docs SET updated = ? WHERE kind = ? AND id = ?", now, Self.kindGame, gameId)
            return out
        }
    }

    public func addRaw(_ gameId: String, _ items: [GameEvent]) throws {
        guard !items.isEmpty else { return }
        try transaction {
            for e in items {
                let raw = try JsonCodec.encodeString(e)
                _ = try db.exec("INSERT OR IGNORE INTO events (game, seq, json) VALUES (?, ?, ?)", gameId, e.seq, raw)
            }
        }
    }

    // MARK: - LLM 接口
    public func profiles() -> [LlmProfile] { ((try? all(Self.kindProfile, order: "rowid ASC")) ?? []).map(\.value) }
    public func profile(_ id: String) -> LlmProfile? { (try? one(Self.kindProfile, id: id)) ?? nil }
    public func save(_ p: LlmProfile) throws {
        try put(Self.kindProfile, id: p.id, json: try JsonCodec.encodeString(p), updated: Self.nowMs())
    }
    public func deleteProfile(_ id: String) throws { try deleteDoc(Self.kindProfile, id: id) }

    // MARK: - 设置
    public func setting<T: Decodable>(_ key: String, as type: T.Type = T.self) -> T? {
        lock.lock(); defer { lock.unlock() }
        guard let raw = (try? db.query("SELECT json FROM settings WHERE key = ?", key) { $0.string(0) })?.first else { return nil }
        return try? JsonCodec.decode(type, from: raw)
    }

    public func setSetting<T: Encodable>(_ key: String, _ value: T?) {
        lock.lock(); defer { lock.unlock() }
        if let value, let raw = try? JsonCodec.encodeString(value) {
            if ((try? db.exec("UPDATE settings SET json = ? WHERE key = ?", raw, key)) ?? 0) == 0 {
                _ = try? db.exec("INSERT INTO settings (key, json) VALUES (?, ?)", key, raw)
            }
        } else {
            _ = try? db.exec("DELETE FROM settings WHERE key = ?", key)
        }
    }

    // MARK: - 导入示例
    public func loadSamples(_ system: RuleSystem = .coc7) throws {
        let set = try SampleSet.load(system)
        try transaction {
            for c in set.characters where character(c.id) == nil { try save(c) }
            if book(set.module.id) == nil { try save(set.module) }
            for m in set.extraModules where book(m.id) == nil { try save(m) }
        }
    }

    public func loadSampleRuleBook() throws -> Book {
        let b = try RulePack.sample()
        if book(b.id) == nil { try save(b) }
        return b
    }
}

import Foundation

public enum BookRole: String, Codable, CaseIterable, Equatable, Sendable {
    case module
    case story
    case rules
}

public enum BookKind: String, Codable, CaseIterable, Equatable, Sendable {
    case text
    case lorebook
}

public struct IndexItem: Codable, Equatable, Sendable {
    public var name: String
    public var note: String

    public init(name: String, note: String = "") {
        self.name = name
        self.note = note
    }

    enum CodingKeys: String, CodingKey { case name, note }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
    }
}

public struct ModuleIndex: Codable, Equatable, Sendable {
    public var scenes: [IndexItem]
    public var npcs: [IndexItem]
    public var clues: [IndexItem]

    public init(scenes: [IndexItem] = [], npcs: [IndexItem] = [], clues: [IndexItem] = []) {
        self.scenes = scenes; self.npcs = npcs; self.clues = clues
    }

    enum CodingKeys: String, CodingKey { case scenes, npcs, clues }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        scenes = try c.decodeIfPresent([IndexItem].self, forKey: .scenes) ?? []
        npcs = try c.decodeIfPresent([IndexItem].self, forKey: .npcs) ?? []
        clues = try c.decodeIfPresent([IndexItem].self, forKey: .clues) ?? []
    }

    public var groups: [(String, [IndexItem])] {
        [("场景", scenes), ("人物", npcs), ("线索", clues)].filter { !$0.1.isEmpty }
    }
}

public struct Book: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var role: BookRole
    public var kind: BookKind
    public var title: String
    public var text: String
    public var entries: [LoreEntry]
    public var index: ModuleIndex?
    public var createdAt: Int64
    public var system: RuleSystem?
    public var sheet: RuleSheet?

    public init(
        id: String, role: BookRole = .module, kind: BookKind = .text, title: String = "",
        text: String = "", entries: [LoreEntry] = [], index: ModuleIndex? = nil,
        createdAt: Int64 = 0, system: RuleSystem? = nil, sheet: RuleSheet? = nil
    ) {
        self.id = id; self.role = role; self.kind = kind; self.title = title; self.text = text
        self.entries = entries; self.index = index; self.createdAt = createdAt
        self.system = system; self.sheet = sheet
    }

    enum CodingKeys: String, CodingKey {
        case id, role, kind, title, text, entries, index, createdAt, system, sheet
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        role = try c.decodeIfPresent(BookRole.self, forKey: .role) ?? .module
        kind = try c.decodeIfPresent(BookKind.self, forKey: .kind) ?? .text
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        entries = try c.decodeIfPresent([LoreEntry].self, forKey: .entries) ?? []
        index = try c.decodeIfPresent(ModuleIndex.self, forKey: .index)
        createdAt = try c.decodeIfPresent(Int64.self, forKey: .createdAt) ?? 0
        system = try c.decodeIfPresent(RuleSystem.self, forKey: .system)
        sheet = try c.decodeIfPresent(RuleSheet.self, forKey: .sheet)
    }
}

public struct RuleText: Sendable {
    public let book: Book
    public let outline: String
}

public final class Library {
    public let module: Book?
    /// 放到桌上的随机表和牌堆
    public let tables: [RandomTable]
    private let storyBooks: [Book]
    private let ruleBooks: [Book]
    private let lore: [Book]

    private lazy var moduleIndex: Bm25? = module.flatMap { $0.text.isEmpty ? nil : Bm25(Retrieval.splitChunks($0.text)) }
    private lazy var stories: [(Book, Bm25)] = storyBooks.map { ($0, Bm25(Retrieval.splitChunks($0.text))) }
    private lazy var ruleParts: [(Book, [Chunk])] = ruleBooks.map { ($0, Self.ruleChunks($0)) }
    private lazy var ruleIndex: [(Book, Bm25)] = ruleParts.map { ($0.0, Bm25($0.1)) }
    public private(set) lazy var rules: [RuleText] = ruleParts.map { book, chunks in
        var seen = Set<String>()
        let headings = chunks.map(\.heading).filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(300)
        return RuleText(book: book, outline: headings.joined(separator: "、"))
    }

    public init(module: Book?, books: [Book], tables: [RandomTable] = []) {
        self.module = module
        self.tables = tables
        self.storyBooks = books.filter { $0.role != .rules && $0.kind == .text }
        self.ruleBooks = books.filter { $0.role == .rules }
        let loreSources = books.filter { $0.role != .rules } + (module.map { [$0] } ?? [])
        self.lore = loreSources.filter { !$0.entries.isEmpty }
    }

    public var check: RuleSheet? {
        ruleBooks.compactMap { b in b.sheet.flatMap { $0.dice.isEmpty ? nil : $0 } }.first
    }

    public var hasLore: Bool { !lore.isEmpty || !storyBooks.isEmpty }

    public func searchModule(_ query: String, limit: Int = 4) -> String {
        moduleIndex?.search(query, limit: limit)
            .map { "【\($0.chunk.heading.isEmpty ? "模组" : $0.chunk.heading)】\n\($0.chunk.text)" }
            .joined(separator: "\n\n") ?? ""
    }

    public func searchRules(_ query: String, limit: Int = 4) -> String {
        search(ruleIndex, query: query, limit: limit).joined(separator: "\n\n")
    }

    public func searchLore(_ query: String, limit: Int = 4) -> String {
        let entries = lore.flatMap { Lorebook.trigger($0.entries, text: query) }.map { "【\($0.title)】\n\($0.content)" }
        return (entries + search(stories, query: query, limit: limit)).joined(separator: "\n\n")
    }

    private func search(_ all: [(Book, Bm25)], query: String, limit: Int) -> [String] {
        all.flatMap { book, idx in idx.search(query, limit: limit).map { (book, $0) } }
            .sorted { $0.1.score > $1.1.score }
            .prefix(limit)
            .map { book, hit in
                let h = hit.chunk.heading.isEmpty ? "" : "·\(hit.chunk.heading)"
                return "【\(book.title)\(h)】\n\(hit.chunk.text)"
            }
    }

    public static func ruleChunks(_ b: Book) -> [Chunk] {
        if b.kind == .text { return Retrieval.splitChunks(b.text) }
        return b.entries.filter(\.enabled).enumerated().map { Chunk(id: $0.offset, heading: $0.element.title, text: $0.element.content) }
    }
}

public struct SampleSet: Codable, Equatable, Sendable {
    public let characters: [Character]
    public let module: Book
    public let extraModules: [Book]

    enum CodingKeys: String, CodingKey { case characters, module, extraModules }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        characters = try c.decode([Character].self, forKey: .characters)
        module = try c.decode(Book.self, forKey: .module)
        extraModules = try c.decodeIfPresent([Book].self, forKey: .extraModules) ?? []
    }

    public static func load(_ system: RuleSystem = .coc7) throws -> SampleSet {
        switch system {
        case .coc7:
            return try JsonCodec.decode(SampleSet.self, from: GameData.text("samples.json"))
        case .custom:
            throw CocError("通用规则没有示例")
        default:
            let map = try JsonCodec.decode([String: SampleSet].self, from: GameData.text("samples-rpg.json"))
            guard let set = map[system.rawValue] else { throw CocError("没有该规则的示例") }
            return set
        }
    }
}

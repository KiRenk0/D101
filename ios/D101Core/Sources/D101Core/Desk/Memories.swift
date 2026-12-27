import Foundation

/// 承诺、恩情、恩怨、共同的玩笑、同伴自己的心事，以及玩家知道的目标和传闻。
public enum MemoryKind: String, Codable, CaseIterable, Equatable, Sendable {
    case promise, favor, grudge, joke, quest, goal, rumor
}

/// 一条共同回忆。在场的人按角色卡编号记，换一局也认得出来。
public struct Memory: Codable, Equatable, Sendable, Identifiable, Carried {
    public var id: String
    public var kind: MemoryKind
    public var text: String
    /// 当时在场的角色卡编号
    public var who: [String]
    /// 在场者的名字，只用来显示
    public var names: [String]
    /// 目标的期限，用故事里的时间写
    public var due: String?
    /// 期限在第几个小时到；没有按时间计时为空
    public var dueAt: Int?
    /// 已经兑现、了结或办完
    public var closed: Bool
    /// 出自哪个故事的哪一条记录
    public var game: String?
    public var eventId: String?

    public init(
        id: String, kind: MemoryKind, text: String, who: [String] = [], names: [String] = [],
        due: String? = nil, dueAt: Int? = nil, closed: Bool = false, game: String? = nil, eventId: String? = nil
    ) {
        self.id = id; self.kind = kind; self.text = text; self.who = who; self.names = names
        self.due = due; self.dueAt = dueAt; self.closed = closed; self.game = game; self.eventId = eventId
    }

    enum CodingKeys: String, CodingKey { case id, kind, text, who, names, due, dueAt, closed, game, eventId }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(MemoryKind.self, forKey: .kind)
        text = try c.decode(String.self, forKey: .text)
        who = try c.decodeIfPresent([String].self, forKey: .who) ?? []
        names = try c.decodeIfPresent([String].self, forKey: .names) ?? []
        due = try c.decodeIfPresent(String.self, forKey: .due)
        dueAt = try c.decodeIfPresent(Int.self, forKey: .dueAt)
        closed = try c.decodeIfPresent(Bool.self, forKey: .closed) ?? false
        game = try c.decodeIfPresent(String.self, forKey: .game)
        eventId = try c.decodeIfPresent(String.self, forKey: .eventId)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind, forKey: .kind)
        try c.encode(text, forKey: .text)
        try c.encode(who, forKey: .who)
        try c.encode(names, forKey: .names)
        try c.encodeIfPresent(due, forKey: .due)
        try c.encodeIfPresent(dueAt, forKey: .dueAt)
        if closed { try c.encode(true, forKey: .closed) }
        try c.encodeIfPresent(game, forKey: .game)
        try c.encodeIfPresent(eventId, forKey: .eventId)
    }
}

/// 新增、修改或删除一条回忆。只有在场的人看得到。
public struct MemoryBody: Codable, Equatable, Sendable {
    public var memory: Memory
    public var removed: Bool

    public init(memory: Memory, removed: Bool = false) {
        self.memory = memory; self.removed = removed
    }

    enum CodingKeys: String, CodingKey { case memory, removed }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        memory = try c.decode(Memory.self, forKey: .memory)
        removed = try c.decodeIfPresent(Bool.self, forKey: .removed) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(memory, forKey: .memory)
        if removed { try c.encode(true, forKey: .removed) }
    }
}

/// 角色的立场，主要给 AI 扮演的同伴用。只有本人和 KP 看得到。
public struct Persona: Codable, Equatable, Sendable {
    public static let max = 300

    /// 在意的事
    public var cares: String
    /// 不会退让的底线
    public var line: String
    /// 说话习惯
    public var voice: String
    /// 自己的心事，可以发展成个人委托
    public var want: String

    public init(cares: String = "", line: String = "", voice: String = "", want: String = "") {
        self.cares = cares; self.line = line; self.voice = voice; self.want = want
    }

    enum CodingKeys: String, CodingKey { case cares, line, voice, want }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cares = try c.decodeIfPresent(String.self, forKey: .cares) ?? ""
        line = try c.decodeIfPresent(String.self, forKey: .line) ?? ""
        voice = try c.decodeIfPresent(String.self, forKey: .voice) ?? ""
        want = try c.decodeIfPresent(String.self, forKey: .want) ?? ""
    }

    public var isEmpty: Bool { cares.isEmpty && line.isEmpty && voice.isEmpty && want.isEmpty }
    var valid: Bool { [cares, line, voice, want].allSatisfy { $0.count <= Persona.max } }

    public func describe() -> String {
        let parts: [(String, String)] = [("在意", cares), ("底线", line), ("说话习惯", voice), ("心事", want)]
        return parts.compactMap { label, text -> String? in
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : "\(label)：\(t)"
        }.joined(separator: "；")
    }
}

public enum Memories {
    public static let maxText = 200
    public static let maxDue = 40
    public static let maxCount = 200

    public static func name(_ k: MemoryKind) -> String {
        switch k {
        case .promise: return "承诺"
        case .favor: return "恩情"
        case .grudge: return "恩怨"
        case .joke: return "玩笑"
        case .quest: return "心事"
        case .goal: return "目标"
        case .rumor: return "传闻"
        }
    }

    /// 已经过了期限还没办完
    public static func late(_ m: Memory, _ hours: Int) -> Bool { !m.closed && (m.dueAt.map { hours > $0 } ?? false) }

    /// 属于玩家的记事，而不是往事
    public static func journal(_ k: MemoryKind) -> Bool { k == .goal || k == .rumor }

    public static func line(_ m: Memory) -> String {
        let due = m.due.flatMap { $0.isEmpty || m.closed ? nil : "（期限：\($0)）" } ?? ""
        return "[\(name(m.kind))\(m.closed ? "，已了结" : "")] \(m.text)\(due)"
    }

    private static func idOf(_ e: GameEvent) -> String? {
        if case .memory(let b) = e.kind { return b.memory.id }
        return nil
    }

    /// 当时在场、现在也在这一局的座位；一个都没有时只有 KP 看得到。
    static func seenBy(_ s: GameState, _ m: Memory) -> Visibility {
        let seats = s.seats.filter { seat in seat.character.map { m.who.contains($0.id) } ?? false }.map(\.id)
        return seats.isEmpty ? .kp : .seats(seats)
    }

    /// 写进记录时的样子，可见范围就是在场的人。
    public static func stamp(_ s: GameState, _ m: Memory) -> GameEvent {
        .memory(MemoryBody(memory: m), vis: seenBy(s, m))
    }

    /// 战役里带来、还没写进这一局的回忆，以及换了座位的人应当重新看到的回忆。在这一局里删掉过的不会再出现。
    public static func recall(_ s: GameState, _ campaign: Campaign?) -> [GameEvent] {
        // 随剧情撤回的不算，下次再补上
        let fresh = Ledger.missing(campaign?.memories, s, idOf: idOf).map { stamp(s, $0) }
        let again = s.memories.compactMap { p -> GameEvent? in
            let next = stamp(s, p.value)
            return next.vis.list.contains { !p.vis.list.contains($0) } ? next : nil
        }
        return fresh + again
    }

    /// 结团时存回战役，见 Ledger.merge。
    public static func merge(_ old: [Memory]?, _ s: GameState) -> [Memory] {
        Ledger.merge(old, s.memories.map(\.value), s, idOf: idOf)
    }
}

extension Visibility {
    /// 列出的座位；公开和仅 KP 时为空
    var list: [String] {
        if case .seats(let ids) = self { return ids }
        return []
    }
}

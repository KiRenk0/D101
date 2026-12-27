import Foundation

/// 随战役带到下一局的条目。game 为它出自哪个故事，同一存档的各个分支相同。
public protocol Carried {
    var id: String { get }
    var game: String? { get }
}

public enum ConsequenceWhen: String, Codable, CaseIterable, Equatable, Sendable {
    case later, scene, nextGame, day
}

/// 一件事之后会带来什么。只有 KP 看得到。
public struct Consequence: Codable, Equatable, Sendable, Identifiable, Carried {
    public var id: String
    /// 玩家做了什么
    public var cause: String
    /// 之后会怎样
    public var effect: String
    /// 谁知道这件事
    public var knows: String
    public var when: ConsequenceWhen
    /// when 为 scene 时的地点
    public var at: String?
    /// when 为 day 时，到第几天
    public var day: Int?
    public var done: Bool
    public var game: String?

    public init(
        id: String, cause: String, effect: String, knows: String = "",
        when: ConsequenceWhen = .later, at: String? = nil, day: Int? = nil, done: Bool = false, game: String? = nil
    ) {
        self.id = id; self.cause = cause; self.effect = effect; self.knows = knows
        self.when = when; self.at = at; self.day = day; self.done = done; self.game = game
    }

    enum CodingKeys: String, CodingKey { case id, cause, effect, knows, when, at, day, done, game }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        cause = try c.decode(String.self, forKey: .cause)
        effect = try c.decode(String.self, forKey: .effect)
        knows = try c.decodeIfPresent(String.self, forKey: .knows) ?? ""
        when = try c.decodeIfPresent(ConsequenceWhen.self, forKey: .when) ?? .later
        at = try c.decodeIfPresent(String.self, forKey: .at)
        day = try c.decodeIfPresent(Int.self, forKey: .day)
        done = try c.decodeIfPresent(Bool.self, forKey: .done) ?? false
        game = try c.decodeIfPresent(String.self, forKey: .game)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(cause, forKey: .cause)
        try c.encode(effect, forKey: .effect)
        try c.encode(knows, forKey: .knows)
        if when != .later { try c.encode(when, forKey: .when) }
        try c.encodeIfPresent(at, forKey: .at)
        try c.encodeIfPresent(day, forKey: .day)
        if done { try c.encode(true, forKey: .done) }
        try c.encodeIfPresent(game, forKey: .game)
    }
}

/// 后果的一处变化。可见范围由 stamped 强制为仅 KP。
public struct ConsequenceBody: Codable, Equatable, Sendable {
    public var item: Consequence
    public var removed: Bool

    public init(item: Consequence, removed: Bool = false) {
        self.item = item; self.removed = removed
    }

    enum CodingKeys: String, CodingKey { case item, removed }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        item = try c.decode(Consequence.self, forKey: .item)
        removed = try c.decodeIfPresent(Bool.self, forKey: .removed) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(item, forKey: .item)
        if removed { try c.encode(true, forKey: .removed) }
    }
}

/// 某个人物或势力对主角们的态度，-3 到 3。
public struct Standing: Codable, Equatable, Sendable, Identifiable, Carried {
    public var id: String
    public var name: String
    public var level: Int
    public var place: String
    /// 最近几次改变的原因
    public var reasons: [String]
    /// 玩家看得出来
    public var shown: Bool
    public var game: String?

    public init(id: String, name: String, level: Int, place: String = "", reasons: [String] = [], shown: Bool = false, game: String? = nil) {
        self.id = id; self.name = name; self.level = level; self.place = place
        self.reasons = reasons; self.shown = shown; self.game = game
    }

    enum CodingKeys: String, CodingKey { case id, name, level, place, reasons, shown, game }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        level = try c.decode(Int.self, forKey: .level)
        place = try c.decodeIfPresent(String.self, forKey: .place) ?? ""
        reasons = try c.decodeIfPresent([String].self, forKey: .reasons) ?? []
        shown = try c.decodeIfPresent(Bool.self, forKey: .shown) ?? false
        game = try c.decodeIfPresent(String.self, forKey: .game)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(level, forKey: .level)
        try c.encode(place, forKey: .place)
        try c.encode(reasons, forKey: .reasons)
        if shown { try c.encode(true, forKey: .shown) }
        try c.encodeIfPresent(game, forKey: .game)
    }
}

public struct StandingBody: Codable, Equatable, Sendable {
    public var item: Standing
    public var removed: Bool
    public var note: String

    public init(item: Standing, removed: Bool = false, note: String = "") {
        self.item = item; self.removed = removed; self.note = note
    }

    enum CodingKeys: String, CodingKey { case item, removed, note }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        item = try c.decode(Standing.self, forKey: .item)
        removed = try c.decodeIfPresent(Bool.self, forKey: .removed) ?? false
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(item, forKey: .item)
        if removed { try c.encode(true, forKey: .removed) }
        try c.encode(note, forKey: .note)
    }
}

/// 后果、口碑，以及它们和共同回忆怎样在各局之间延续。
public enum Ledger {
    public static let maxCount = 100
    public static let keepReasons = 5
    private static let levels = ["势不两立", "敌视", "戒备", "中立", "友善", "信赖", "生死之交"]

    public static func attitude(_ level: Int) -> String { levels[max(-3, min(3, level)) + 3] }

    /// 眼下就可以兑现的后果。
    public static func due(_ s: GameState, _ c: Consequence) -> Bool {
        if c.done { return false }
        switch c.when {
        case .later: return false
        case .scene:
            guard let now = s.sceneNow?.title, !now.isEmpty, let at = c.at, !at.isEmpty else { return false }
            return now.contains(at) || at.contains(now)
        case .nextGame: return c.game != s.story
        case .day: return c.day.map { Journey.day(s.hours) >= $0 } ?? false
        }
    }

    /// 战役里有、这一局还没有的。同一故事的另一条分支写进去的不算，免得两条分支互相影响。
    static func missing<T: Carried>(_ campaign: [T]?, _ s: GameState, idOf: (GameEvent) -> String?) -> [T] {
        let known = Set(s.events.compactMap { idOf($0) })
        let story = s.story
        return (campaign ?? []).filter { !known.contains($0.id) && ($0.game == nil || $0.game != story) }
    }

    /// 存回战役：以战役原有的为底，改过的替换，删掉的去掉。
    /// 同一故事的另一条分支留下的也去掉，所以战役以最后保存的那条分支为准。
    /// - Parameters:
    ///   - now: 这一局现在有的
    ///   - idOf: 事件涉及的条目编号；不相干的事件为空
    static func merge<T: Carried>(_ old: [T]?, _ now: [T], _ s: GameState, idOf: (GameEvent) -> String?) -> [T] {
        var here = now
        let seen = Set(s.events.compactMap { idOf($0) })
        let story = s.story
        var kept: [T] = []
        for x in old ?? [] {
            if let i = here.firstIndex(where: { $0.id == x.id }) {
                kept.append(here.remove(at: i))
            } else if !seen.contains(x.id) && (x.game == nil || x.game != story) {
                // 这一局见过却不在了，是被删掉的
                kept.append(x)
            }
        }
        return kept + here
    }

    static func idOf(_ e: GameEvent) -> String? {
        switch e.kind {
        case .consequence(let b): return b.item.id
        case .standing(let b): return b.item.id
        case .place(let b): return b.item.id
        case .route(let b): return b.item.id
        case .base(let b): return b.item.id
        case .downtime(let b): return b.item?.id
        default: return nil
        }
    }

    /// 战役里的后果、口碑、路线图、据点、长期的事和时间写进这一局时的样子。已经兑现和做完的不用再带。
    public static func recall(_ s: GameState, _ c: Campaign?) -> [GameEvent] {
        let consequences = missing(c?.consequences, s, idOf: idOf).filter { !$0.done }.map { GameEvent.consequence(ConsequenceBody(item: $0)) }
        let standings = missing(c?.standings, s, idOf: idOf).map { GameEvent.standing(StandingBody(item: $0), vis: $0.shown ? .public : .kp) }
        let places = missing(c?.places, s, idOf: idOf).map { GameEvent.place(PlaceBody(item: $0), vis: $0.hidden ? .kp : .public) }
        let routes = missing(c?.routes, s, idOf: idOf).map { GameEvent.route(RouteBody(item: $0), vis: $0.hidden ? .kp : .public) }
        let bases = missing(c?.bases, s, idOf: idOf).map { GameEvent.base(BaseBody(item: $0)) }
        let projects = missing(c?.projects, s, idOf: idOf).compactMap { p -> GameEvent? in
            guard !p.finished, let seat = s.seats.first(where: { $0.character?.id == p.who }) else { return nil }
            return GameEvent.downtime(DowntimeBody(seatId: seat.id, until: s.spent[seat.id] ?? 0, item: p))
        }
        var out: [GameEvent] = consequences
        for part in [standings, places, routes, bases, projects, recallTime(s, c?.time)] { out += part }
        return out
    }

    /// 接着上一局的时间，只接一次；这一局已经过去的部分加在后面。之前的日子已经用过，不能在这一局再拿来休整。
    private static func recallTime(_ s: GameState, _ time: CampaignTime?) -> [GameEvent] {
        guard let time, time.hours > 0, time.game != s.story else { return [] }
        let done = s.events.contains { e in
            if case .time(let b) = e.kind { return b.continued }
            return false
        }
        if done { return [] }
        let now = time.hours + s.hours
        var out: [GameEvent] = [.time(TimeBody(hours: now, continued: true, note: "现在是\(Journey.clock(now))"))]
        for seat in s.seats where seat.character != nil {
            out.append(.downtime(DowntimeBody(seatId: seat.id, until: time.hours + (s.spent[seat.id] ?? 0))))
        }
        return out
    }

    /// 结团时把这一局的回忆、后果、口碑和行程存回战役。
    public static func save(_ c: Campaign, _ s: GameState) -> Campaign {
        func some<T>(_ list: [T]) -> [T]? { list.isEmpty ? nil : list }
        var next = c
        next.memories = some(Memories.merge(c.memories, s))
        next.consequences = some(merge(c.consequences, s.consequences.map(\.value), s, idOf: idOf))
        next.standings = some(merge(c.standings, s.standings.map(\.value), s, idOf: idOf))
        next.places = some(merge(c.places, s.places.map(\.value), s, idOf: idOf))
        next.routes = some(merge(c.routes, s.routes.map(\.value), s, idOf: idOf))
        next.bases = some(merge(c.bases, s.bases.map(\.value), s, idOf: idOf))
        next.projects = some(merge(c.projects, s.projects, s, idOf: idOf))
        if s.hours > 0 { next.time = CampaignTime(hours: s.hours, game: s.story) }
        return next
    }

    public static func line(_ x: Standing) -> String {
        let place = x.place.isEmpty ? "" : "（\(x.place)）"
        let why = x.reasons.isEmpty ? "" : "，因为\(x.reasons.joined(separator: "；"))"
        return "\(x.name)\(place)：\(attitude(x.level))\(why)"
    }

    public static func line(_ x: Consequence) -> String {
        let knows = x.knows.isEmpty ? "" : "（知情：\(x.knows)）"
        let when: String
        switch x.when {
        case .later: when = ""
        case .scene: when = "（到\(x.at ?? "")时）"
        case .nextGame: when = "（下一局）"
        case .day: when = "（第 \(x.day ?? 0) 天）"
        }
        return "\(x.cause) → \(x.effect)\(knows)\(when)"
    }
}

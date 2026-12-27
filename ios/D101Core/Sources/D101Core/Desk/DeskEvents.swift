import Foundation

/// 进度钟：共 size 格，已填 filled 格。
public struct GameClock: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var size: Int
    public var filled: Int
    /// 战斗每过一轮自动推进几格
    public var eachRound: Int
    /// 每换一次场景自动推进几格，用于没人去管的事
    public var eachScene: Int
    /// 故事里每过一天自动推进几格
    public var eachDay: Int

    public init(id: String, title: String, size: Int, filled: Int, eachRound: Int = 0, eachScene: Int = 0, eachDay: Int = 0) {
        self.id = id; self.title = title; self.size = size; self.filled = filled
        self.eachRound = eachRound; self.eachScene = eachScene; self.eachDay = eachDay
    }

    enum CodingKeys: String, CodingKey { case id, title, size, filled, eachRound, eachScene, eachDay }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        size = try c.decode(Int.self, forKey: .size)
        filled = try c.decode(Int.self, forKey: .filled)
        eachRound = try c.decodeIfPresent(Int.self, forKey: .eachRound) ?? 0
        eachScene = try c.decodeIfPresent(Int.self, forKey: .eachScene) ?? 0
        eachDay = try c.decodeIfPresent(Int.self, forKey: .eachDay) ?? 0
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(size, forKey: .size)
        try c.encode(filled, forKey: .filled)
        try c.encode(eachRound, forKey: .eachRound)
        if eachScene != 0 { try c.encode(eachScene, forKey: .eachScene) }
        if eachDay != 0 { try c.encode(eachDay, forKey: .eachDay) }
    }

    public var full: Bool { filled >= size }

    public func adding(_ by: Int) -> GameClock {
        var next = self
        next.filled = max(0, min(size, filled + by))
        return next
    }
}

/// 进度钟的最新样子。只给 KP 的用可见范围区分。
public struct ClockBody: Codable, Equatable, Sendable {
    public var clock: GameClock
    public var removed: Bool
    public var note: String

    public init(clock: GameClock, removed: Bool = false, note: String = "") {
        self.clock = clock; self.removed = removed; self.note = note
    }

    enum CodingKeys: String, CodingKey { case clock, removed, note }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        clock = try c.decode(GameClock.self, forKey: .clock)
        removed = try c.decodeIfPresent(Bool.self, forKey: .removed) ?? false
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
    }
}

/// 从随机表或牌堆抽出的结果。
public struct DrawBody: Codable, Equatable, Sendable {
    public var tableId: String
    public var title: String
    /// 为空表示只洗牌
    public var text: String
    /// 随机表的骰子；牌堆没有
    public var roll: DiceResult?
    /// 牌堆还剩几张
    public var left: Int?
    /// 这次抽之前洗过牌
    public var shuffled: Bool

    public init(tableId: String, title: String, text: String = "", roll: DiceResult? = nil, left: Int? = nil, shuffled: Bool = false) {
        self.tableId = tableId; self.title = title; self.text = text; self.roll = roll; self.left = left; self.shuffled = shuffled
    }

    enum CodingKeys: String, CodingKey { case tableId, title, text, roll, left, shuffled }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tableId = try c.decode(String.self, forKey: .tableId)
        title = try c.decode(String.self, forKey: .title)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        roll = try c.decodeIfPresent(DiceResult.self, forKey: .roll)
        left = try c.decodeIfPresent(Int.self, forKey: .left)
        shuffled = try c.decodeIfPresent(Bool.self, forKey: .shuffled) ?? false
    }
}

public enum PinKind: String, Codable, CaseIterable, Equatable, Sendable {
    case clue, handout, person, place, note

    /// 线索和手书的内容从原处取
    public var linked: Bool { self == .clue || self == .handout }
}

/// 钉在线索墙上的一张卡。线索和手书只记编号，内容从原处取。
public struct WallPin: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var kind: PinKind
    public var title: String
    public var x: Int
    public var y: Int
    /// 线索或手书的编号
    public var ref: String?
    public var text: String

    public init(id: String, kind: PinKind, title: String, x: Int, y: Int, ref: String? = nil, text: String = "") {
        self.id = id; self.kind = kind; self.title = title; self.x = x; self.y = y; self.ref = ref; self.text = text
    }

    enum CodingKeys: String, CodingKey { case id, kind, title, x, y, ref, text }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(PinKind.self, forKey: .kind)
        title = try c.decode(String.self, forKey: .title)
        x = try c.decode(Int.self, forKey: .x)
        y = try c.decode(Int.self, forKey: .y)
        ref = try c.decodeIfPresent(String.self, forKey: .ref)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
    }
}

/// 两张卡之间的连线。text 为玩家写的推理。
public struct WallLink: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var from: String
    public var to: String
    public var text: String

    public init(id: String, from: String, to: String, text: String = "") {
        self.id = id; self.from = from; self.to = to; self.text = text
    }

    enum CodingKeys: String, CodingKey { case id, from, to, text }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        from = try c.decode(String.self, forKey: .from)
        to = try c.decode(String.self, forKey: .to)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
    }

    public func touches(_ pin: String) -> Bool { from == pin || to == pin }
}

/// 线索墙的一处变化。
public struct WallBody: Codable, Equatable, Sendable {
    public var pin: WallPin?
    public var link: WallLink?
    /// 拿掉的卡或连线的编号；拿掉卡时，连着它的线一并消失
    public var removed: String?

    public init(pin: WallPin? = nil, link: WallLink? = nil, removed: String? = nil) {
        self.pin = pin; self.link = link; self.removed = removed
    }
}

/// 安全牌。不记是谁按的：发起者一律写成 Desk.anyone。
public enum SafetyKind: String, Codable, CaseIterable, Equatable, Sendable {
    case pause, resume, skip, soften
}

/// 投票的开始与结束。每个人投了什么只在房主的内存里，这里只有总数。
public struct VoteBody: Codable, Equatable, Sendable {
    public var voteId: String
    public var title: String
    public var options: [String]
    /// 各选项的票数；为空表示还在投
    public var counts: [Int]?
    public var cancelled: Bool

    public init(voteId: String, title: String, options: [String], counts: [Int]? = nil, cancelled: Bool = false) {
        self.voteId = voteId; self.title = title; self.options = options; self.counts = counts; self.cancelled = cancelled
    }

    enum CodingKeys: String, CodingKey { case voteId, title, options, counts, cancelled }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        voteId = try c.decode(String.self, forKey: .voteId)
        title = try c.decode(String.self, forKey: .title)
        options = try c.decode([String].self, forKey: .options)
        counts = try c.decodeIfPresent([Int].self, forKey: .counts)
        cancelled = try c.decodeIfPresent(Bool.self, forKey: .cancelled) ?? false
    }

    public var open: Bool { counts == nil && !cancelled }
}

/// 桌上一件东西的最新样子，连同谁能看到、谁放的。
public struct Posted<T: Equatable & Sendable>: Equatable, Sendable {
    public var value: T
    public var vis: Visibility
    public var by: String

    public init(_ value: T, vis: Visibility, by: String) {
        self.value = value; self.vis = vis; self.by = by
    }
}

/// 桌面工具的共用计算。
public enum Desk {
    /// 安全牌事件的发起者，不对应任何座位
    public static let anyone = "table"
    public static let maxPins = 200
    public static let wallWidth = 4000
    public static let wallHeight = 3000

    /// 不影响剧情的事件：撤回时保留，“换个说法”时跳过。
    public static func aside(_ e: GameEvent) -> Bool {
        switch e.kind {
        case .wall, .vote, .safety, .houseRule, .memory: return true
        default: return false
        }
    }

    /// 上次洗牌之后抽出的牌。
    public static func drawn(_ live: [GameEvent], _ tableId: String) -> [String] {
        var out: [String] = []
        for e in live {
            guard case .draw(let d) = e.kind, d.tableId == tableId else { continue }
            if d.shuffled { out.removeAll() }
            if !d.text.isEmpty { out.append(d.text) }
        }
        return out
    }

    /// 两者都能看到的范围；没有共同的玩家时为空。
    public static func meet(_ a: Visibility, _ b: Visibility) -> Visibility? {
        switch (a, b) {
        case (.public, _): return b
        case (_, .public): return a
        case (.seats(let x), .seats(let y)):
            let both = x.filter { y.contains($0) }
            return both.isEmpty ? nil : .seats(both)
        default: return .kp
        }
    }

    /// 撤回 from 及之后的事件时要保留的：线索墙、投票和安全牌。线索被撤回后，钉着它的卡不再保留。
    public static func kept(_ live: [GameEvent], from: Int) -> [GameEvent] {
        var sources = Set<String>()
        for e in live where e.seq < from {
            if case .clue(let c) = e.kind { sources.insert(c.clueId) }
            if case .handout(let h) = e.kind { sources.insert(h.handoutId) }
        }
        return live.filter { e in
            guard e.seq >= from, aside(e) else { return false }
            if case .wall(let w) = e.kind, let ref = w.pin?.ref { return sources.contains(ref) }
            // 回忆随剧情撤回，但真人删掉的不能因此又冒出来
            if case .memory(let m) = e.kind { return m.removed }
            return true
        }
    }

    public static func name(_ k: SafetyKind) -> String {
        switch k {
        case .pause: return "暂停"
        case .resume: return "继续"
        case .skip: return "跳过"
        case .soften: return "淡化"
        }
    }

    /// 写给模型的说明。只要求换方向，不提是谁。
    public static func forKp(_ k: SafetyKind) -> String {
        switch k {
        case .pause: return "有人需要暂停，先停下来"
        case .resume: return "可以继续了。不要提起或追问刚才为什么暂停"
        case .skip: return "跳过当前这段内容：立刻换到之后的场景，不再描述它，也不要提起或追问原因"
        case .soften: return "淡化当前这段内容：一两句话带过，不写细节，之后也照此处理，不要提起或追问原因"
        }
    }

    public static func text(_ v: VoteBody) -> String {
        if v.cancelled { return "投票“\(v.title)”已取消" }
        guard let counts = v.counts else { return "开始投票“\(v.title)”：\(v.options.joined(separator: "、"))" }
        let parts = v.options.enumerated().map { i, o in "\(o) \(counts.indices.contains(i) ? counts[i] : 0) 票" }
        return "投票“\(v.title)”结果：\(parts.joined(separator: "、"))"
    }

    public static func text(_ d: DrawBody) -> String {
        if d.text.isEmpty { return "“\(d.title)”重新洗牌" }
        let roll = d.roll.map { "（\($0.expr) = \($0.total)）" } ?? ""
        return "\(d.title)：\(d.text)\(roll)\(d.shuffled ? "（抽完后重新洗牌）" : "")"
    }

    /// 墙上的推理。结果只含这个视角看得见的。
    public static func notes(_ s: GameState) -> String? {
        func title(_ id: String) -> String { s.pins.first { $0.value.id == id }?.value.title ?? "" }
        let notes = s.pins.map(\.value).filter { $0.kind == .note && !$0.text.isEmpty }.map { p in
            p.title.isEmpty ? "- \(p.text)" : "- \(p.title)：\(p.text)"
        }
        let links = s.links.map(\.value).filter { !$0.text.isEmpty }.map { "- \(title($0.from)) — \(title($0.to))：\($0.text)" }
        let all = (notes + links).suffix(20)
        return all.isEmpty ? nil : all.joined(separator: "\n")
    }

    /// 本局的安全边界，写进主持人和 AI 队友的提示词。
    public static func limits(_ lines: String, _ veils: String) -> String {
        let marks = CharacterSet(charactersIn: "\n、，,;；")
        func one(_ s: String) -> String {
            s.components(separatedBy: marks).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "、")
        }
        let l = one(lines)
        let v = one(veils)
        if l.isEmpty && v.isEmpty { return "" }
        var out = "# 安全边界\n这是玩家事先约定的，优先于模组和其他要求，不要在故事里提起这些约定。"
        if !l.isEmpty { out += "\n- 绝不出现，也不要暗示：\(l)" }
        if !v.isEmpty { out += "\n- 只能淡化处理，一笔带过、不写细节：\(v)" }
        return out
    }
}

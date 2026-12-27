import Foundation

/// 主持人对一个打算的说明，等玩家决定。
public struct RulingBody: Codable, Equatable, Sendable, Identifiable {
    public var rulingId: String
    public var seatId: String
    /// 玩家想达到什么
    public var goal: String
    /// 检定的说明；空表示不用掷骰，只有代价
    public var check: String
    /// 角色能预见的代价
    public var risk: String

    public var id: String { rulingId }

    public init(rulingId: String, seatId: String, goal: String, check: String = "", risk: String = "") {
        self.rulingId = rulingId; self.seatId = seatId; self.goal = goal; self.check = check; self.risk = risk
    }

    enum CodingKeys: String, CodingKey { case rulingId, seatId, goal, check, risk }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rulingId = try c.decode(String.self, forKey: .rulingId)
        seatId = try c.decode(String.self, forKey: .seatId)
        goal = try c.decode(String.self, forKey: .goal)
        check = try c.decodeIfPresent(String.self, forKey: .check) ?? ""
        risk = try c.decodeIfPresent(String.self, forKey: .risk) ?? ""
    }
}

/// 同一次裁定里只有 KP 知道的部分，可见范围由 stamped 强制。
public struct RulingNoteBody: Codable, Equatable, Sendable {
    public var rulingId: String
    /// 照做时交给 request_check 的参数；空表示不用掷骰
    public var roll: [String: JsonValue]?
    /// 失败时会怎样
    public var fail: String

    public init(rulingId: String, roll: [String: JsonValue]? = nil, fail: String = "") {
        self.rulingId = rulingId; self.roll = roll; self.fail = fail
    }

    enum CodingKeys: String, CodingKey { case rulingId, roll, fail }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rulingId = try c.decode(String.self, forKey: .rulingId)
        roll = try c.decodeIfPresent([String: JsonValue].self, forKey: .roll)
        fail = try c.decodeIfPresent(String.self, forKey: .fail) ?? ""
    }
}

/// 照做、找人帮忙、不做了。
public enum RulingChoice: String, Codable, CaseIterable, Equatable, Sendable {
    case `do`, help, drop
}

/// 玩家的决定。改口不用单独回答，重新写一条行动就算。
public struct RulingAnswerBody: Codable, Equatable, Sendable {
    public var rulingId: String
    public var seatId: String
    public var choice: RulingChoice
    /// 想请谁帮忙，座位编号
    public var helper: String?

    public init(rulingId: String, seatId: String, choice: RulingChoice, helper: String? = nil) {
        self.rulingId = rulingId; self.seatId = seatId; self.choice = choice; self.helper = helper
    }
}

/// 本桌的一条规矩，所有人可见。撤回剧情时保留。
public struct HouseRuleBody: Codable, Equatable, Sendable, Identifiable {
    public var ruleId: String
    public var text: String
    public var removed: Bool

    public var id: String { ruleId }

    public init(ruleId: String, text: String, removed: Bool = false) {
        self.ruleId = ruleId; self.text = text; self.removed = removed
    }

    enum CodingKeys: String, CodingKey { case ruleId, text, removed }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ruleId = try c.decode(String.self, forKey: .ruleId)
        text = try c.decode(String.self, forKey: .text)
        removed = try c.decodeIfPresent(Bool.self, forKey: .removed) ?? false
    }

    /// 没有删掉时不写 removed，与另外两端一致。
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(ruleId, forKey: .ruleId)
        try c.encode(text, forKey: .text)
        if removed { try c.encode(true, forKey: .removed) }
    }
}

/// 正在等玩家决定的裁定，连同它在日志里的序号。
public struct PendingRuling: Equatable, Sendable, Identifiable {
    public let seq: Int
    public let body: RulingBody

    public var id: String { body.rulingId }

    public init(seq: Int, body: RulingBody) {
        self.seq = seq; self.body = body
    }
}

public enum Rulings {
    public static func text(_ b: RulingAnswerBody, who: (String) -> String) -> String {
        switch b.choice {
        case .`do`: return "决定照做"
        case .help: return "想请\(who(b.helper ?? ""))帮忙"
        case .drop: return "决定不这样做"
        }
    }
}

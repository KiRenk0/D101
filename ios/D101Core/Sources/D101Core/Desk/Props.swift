import Foundation

/// 物件挡不挡路。move 挡路但看得过去，sight 两样都挡。
public enum PropBlock: String, Codable, CaseIterable, Equatable, Sendable {
    /// 不挡。不直接叫 none，免得和空值混淆
    case clear = "none"
    case move, sight
}

/// 地图上的棋子其实是一件东西，如推车、柜子、油灯。
public struct MapProp: Codable, Equatable, Sendable {
    public var block: PropBlock
    /// 现在的样子，如 翻倒、打开、已损坏
    public var state: String

    public init(block: PropBlock = .clear, state: String = "") {
        self.block = block; self.state = state
    }

    enum CodingKeys: String, CodingKey { case block, state }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        block = try c.decodeIfPresent(PropBlock.self, forKey: .block) ?? .clear
        state = try c.decodeIfPresent(String.self, forKey: .state) ?? ""
    }
}

/// 没有地图时记下的物件，属于某个场景。
public struct SceneProp: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// 所在场景的标题
    public var place: String
    public var state: String

    public init(id: String, name: String, place: String, state: String) {
        self.id = id; self.name = name; self.place = place; self.state = state
    }

    /// 名字和现在的样子
    public var line: String { state.isEmpty ? name : "\(name)：\(state)" }
}

public struct PropBody: Codable, Equatable, Sendable {
    public var prop: SceneProp
    public var removed: Bool

    public init(prop: SceneProp, removed: Bool = false) {
        self.prop = prop; self.removed = removed
    }

    enum CodingKeys: String, CodingKey { case prop, removed }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        prop = try c.decode(SceneProp.self, forKey: .prop)
        removed = try c.decodeIfPresent(Bool.self, forKey: .removed) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(prop, forKey: .prop)
        if removed { try c.encode(true, forKey: .removed) }
    }

    public var text: String { removed ? "\(prop.name)没有了" : prop.line }
}

/// 帮忙、引开注意、掩护。
public enum BoostKind: String, Codable, CaseIterable, Equatable, Sendable {
    case help, distract, cover
}

/// 有人帮了 seatId 一把，用在接下来的一次检定（掩护则是接下来的一次攻击）上。
public struct BoostBody: Codable, Equatable, Sendable, Identifiable {
    public var seatId: String
    /// 出手帮忙的座位
    public var from: String
    public var kind: BoostKind
    public var how: String
    /// 已经用掉
    public var used: Bool

    public init(seatId: String, from: String, kind: BoostKind, how: String, used: Bool = false) {
        self.seatId = seatId; self.from = from; self.kind = kind; self.how = how; self.used = used
    }

    enum CodingKeys: String, CodingKey { case seatId, from, kind, how, used }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seatId = try c.decode(String.self, forKey: .seatId)
        from = try c.decode(String.self, forKey: .from)
        kind = try c.decode(BoostKind.self, forKey: .kind)
        how = try c.decodeIfPresent(String.self, forKey: .how) ?? ""
        used = try c.decodeIfPresent(Bool.self, forKey: .used) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(seatId, forKey: .seatId)
        try c.encode(from, forKey: .from)
        try c.encode(kind, forKey: .kind)
        try c.encode(how, forKey: .how)
        if used { try c.encode(true, forKey: .used) }
    }

    /// 掩护和其他配合用在不同的地方，可以同时有
    public var id: String { BoostBody.key(seatId, cover: kind == .cover) }
    static func key(_ seatId: String, cover: Bool) -> String { cover ? "\(seatId)/cover" : seatId }

    public static func name(_ k: BoostKind) -> String {
        switch k {
        case .help: return "帮忙"
        case .distract: return "引开注意"
        case .cover: return "掩护"
        }
    }

    /// 各规则怎样算。通用规则没有统一算法，由主持人决定。
    public static func effect(_ s: RuleSystem, _ k: BoostKind) -> String {
        let cover = k == .cover
        switch s {
        case .coc7: return cover ? "对其射击时给射手 1 颗惩罚骰" : "下一次检定奖励骰 +1"
        case .dnd5e: return cover ? "下一次受到攻击时护甲等级 +2" : "下一次检定有优势"
        case .cpred: return cover ? "攻击者要先打穿掩体或换个位置" : "下一次检定 +1"
        case .custom: return "请酌情给加值"
        }
    }

    public func text(_ s: RuleSystem, who: (String) -> String) -> String {
        if used { return "\(who(seatId))用上了\(who(from))的\(BoostBody.name(kind))" }
        return "\(who(from))为\(who(seatId))\(BoostBody.name(kind))：\(how)（\(BoostBody.effect(s, kind))）"
    }
}

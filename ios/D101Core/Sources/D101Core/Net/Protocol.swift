import Foundation

public let roomProtocolVersion = 14

/// 轮到大家说话时，各人的表态：说完了、这轮让过、还要补充。
public enum Stance: String, Codable, CaseIterable, Equatable, Sendable {
    case done, pass, more
}

public struct CheckExtra: Codable, Equatable, Sendable {
    public var advantage: Int
    public var luck: Int
    public var dice: String?
    public var low: Bool

    public init(advantage: Int = 0, luck: Int = 0, dice: String? = nil, low: Bool = false) {
        self.advantage = advantage; self.luck = luck; self.dice = dice; self.low = low
    }

    enum CodingKeys: String, CodingKey { case advantage, luck, dice, low }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        advantage = try c.decodeIfPresent(Int.self, forKey: .advantage) ?? 0
        luck = try c.decodeIfPresent(Int.self, forKey: .luck) ?? 0
        dice = try c.decodeIfPresent(String.self, forKey: .dice)
        low = try c.decodeIfPresent(Bool.self, forKey: .low) ?? false
    }
}

public enum GateKind: String, Codable, Equatable, Sendable {
    case roll, luck
}

public struct GateInfo: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let seatId: String
    public let kind: GateKind
    public let text: String
    public let cost: Int?

    public init(id: String, seatId: String, kind: GateKind, text: String, cost: Int? = nil) {
        self.id = id; self.seatId = seatId; self.kind = kind; self.text = text; self.cost = cost
    }
}

public struct SeatCard: Codable, Equatable, Sendable {
    public let name: String
    public let occupation: String
}

public struct OpenSeat: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let character: SeatCard?
}

public struct Draft: Codable, Equatable, Sendable {
    public let seatId: String
    public let text: String
    public let isPrivate: Bool
    /// 只有这些座位能看到；空表示公开
    public let to: [String]?

    public init(seatId: String, text: String, isPrivate: Bool = false, to: [String]? = nil) {
        self.seatId = seatId; self.text = text; self.isPrivate = isPrivate; self.to = to
    }

    enum CodingKeys: String, CodingKey {
        case seatId, text, to
        case isPrivate = "private"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seatId = try c.decode(String.self, forKey: .seatId)
        text = try c.decode(String.self, forKey: .text)
        isPrivate = try c.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
        to = try c.decodeIfPresent([String].self, forKey: .to)
    }
}

/// 整理自己的物品。含义同 move_item 动作，但不能凭空增加物品或改动名称和数量。
public struct ItemMsg: Codable, Equatable, Sendable {
    public static let allowed: Set<String> = ["use", "drop", "give", "stash", "take", "equip", "unequip", "store", "edit"]

    public var action: String
    /// 物品编号或名称
    public var item: String
    public var count: Int?
    /// 转交对象的座位编号
    public var to: String?
    /// 放进哪个容器；空表示取出来
    public var container: String?
    public var secret: Bool
    /// edit 时的新内容，只取分类、说明、重量和容器设置
    public var detail: BagItem?

    public init(action: String, item: String, count: Int? = nil, to: String? = nil, container: String? = nil, secret: Bool = false, detail: BagItem? = nil) {
        self.action = action; self.item = item; self.count = count; self.to = to
        self.container = container; self.secret = secret; self.detail = detail
    }

    enum CodingKeys: String, CodingKey { case action, item, count, to, container, secret, detail }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        action = try c.decode(String.self, forKey: .action)
        item = try c.decode(String.self, forKey: .item)
        count = try c.decodeIfPresent(Int.self, forKey: .count)
        to = try c.decodeIfPresent(String.self, forKey: .to)
        container = try c.decodeIfPresent(String.self, forKey: .container)
        secret = try c.decodeIfPresent(Bool.self, forKey: .secret) ?? false
        detail = try c.decodeIfPresent(BagItem.self, forKey: .detail)
    }

    /// 换成 move_item 动作的参数。
    func toArgs(seatId: String) -> [String: JsonValue] {
        var args: [String: JsonValue] = ["character": .string(seatId), "action": .string(action), "item": .string(item), "secret": .bool(secret)]
        if let count { args["count"] = .number(Double(count)) }
        if let to { args["to"] = .string(to) }
        if let container { args["container"] = .string(container) }
        if let d = detail {
            args["name"] = .string(d.name)
            args["count"] = .number(Double(d.count))
            args["kind"] = .string(d.kind.rawValue)
            args["note"] = .string(d.note ?? "")
            args["weight"] = d.weight.map { .number($0) } ?? .string("")
            args["capacity"] = d.capacity.map { .number($0) } ?? .string("")
            args["is_container"] = .bool(d.container)
        }
        return args
    }
}

/// 改动线索墙，含义同 wall 动作。只能动自己看得见的卡。
public struct WallMsg: Codable, Equatable, Sendable {
    public var action: String
    public var id: String?
    public var kind: PinKind?
    /// 线索或手书的编号
    public var ref: String?
    public var title: String?
    public var text: String?
    public var x: Int?
    public var y: Int?
    public var from: String?
    public var to: String?
    public var secret: Bool

    public init(
        action: String, id: String? = nil, kind: PinKind? = nil, ref: String? = nil, title: String? = nil, text: String? = nil,
        x: Int? = nil, y: Int? = nil, from: String? = nil, to: String? = nil, secret: Bool = false
    ) {
        self.action = action; self.id = id; self.kind = kind; self.ref = ref; self.title = title; self.text = text
        self.x = x; self.y = y; self.from = from; self.to = to; self.secret = secret
    }

    enum CodingKeys: String, CodingKey { case action, id, kind, ref, title, text, x, y, from, to, secret }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        action = try c.decode(String.self, forKey: .action)
        id = try c.decodeIfPresent(String.self, forKey: .id)
        kind = try c.decodeIfPresent(PinKind.self, forKey: .kind)
        ref = try c.decodeIfPresent(String.self, forKey: .ref)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        text = try c.decodeIfPresent(String.self, forKey: .text)
        x = try c.decodeIfPresent(Int.self, forKey: .x)
        y = try c.decodeIfPresent(Int.self, forKey: .y)
        from = try c.decodeIfPresent(String.self, forKey: .from)
        to = try c.decodeIfPresent(String.self, forKey: .to)
        secret = try c.decodeIfPresent(Bool.self, forKey: .secret) ?? false
    }

    /// 换成 wall 动作的参数。
    func toArgs(seatId: String) -> [String: JsonValue] {
        var args: [String: JsonValue] = ["seat": .string(seatId), "action": .string(action), "secret": .bool(secret)]
        let texts: [(String, String?)] = [("id", id), ("kind", kind?.rawValue), ("ref", ref), ("title", title), ("text", text), ("from", from), ("to", to)]
        for (key, value) in texts {
            if let value { args[key] = .string(value) }
        }
        if let x { args["x"] = .number(Double(x)) }
        if let y { args["y"] = .number(Double(y)) }
        return args
    }
}

/// 正在进行的投票已有几人投过，共几人。
public struct Ballots: Codable, Equatable, Sendable {
    public let voteId: String
    public let count: Int
    public let total: Int

    public init(voteId: String, count: Int, total: Int) {
        self.voteId = voteId; self.count = count; self.total = total
    }
}

/// 核对共同回忆，含义同 remember 动作。只能动自己看得见的。
public struct MemoryMsg: Codable, Equatable, Sendable {
    public var action: String
    public var id: String?
    public var kind: MemoryKind?
    public var text: String?
    /// 当时在场的座位
    public var present: [String]?
    public var due: String?
    /// 从现在起几天之内
    public var dueDays: Int?

    public init(action: String, id: String? = nil, kind: MemoryKind? = nil, text: String? = nil, present: [String]? = nil, due: String? = nil, dueDays: Int? = nil) {
        self.action = action; self.id = id; self.kind = kind; self.text = text; self.present = present
        self.due = due; self.dueDays = dueDays
    }

    /// 换成 remember 动作的参数。
    func toArgs(seatId: String) -> [String: JsonValue] {
        var args: [String: JsonValue] = ["seat": .string(seatId), "action": .string(action)]
        if let id { args["id"] = .string(id) }
        if let kind { args["kind"] = .string(kind.rawValue) }
        if let text { args["text"] = .string(text) }
        if let due { args["due"] = .string(due) }
        if let dueDays { args["due_days"] = .number(Double(dueDays)) }
        if let present { args["present"] = .array(present.map { JsonValue.string($0) }) }
        return args
    }
}

/// 在据点存取自己的物品。
public struct BaseMsg: Codable, Equatable, Sendable {
    /// store 或 take
    public var action: String
    /// 据点编号
    public var base: String
    /// 物品编号或名称
    public var item: String
    public var count: Int?

    public init(action: String, base: String, item: String, count: Int? = nil) {
        self.action = action; self.base = base; self.item = item; self.count = count
    }

    /// 换成 base 动作的参数。
    func toArgs(seatId: String) -> [String: JsonValue] {
        var args: [String: JsonValue] = ["character": .string(seatId), "action": .string(action), "name": .string(base), "item": .string(item)]
        if let count { args["count"] = .number(Double(count)) }
        return args
    }
}

/// 加入者的行动灵感，只发给本人。
public struct IdeasInfo: Codable, Equatable, Sendable {
    public var items: [String]
    public var pondering: Bool
    /// 这次开桌还能请求几次，0 表示不能用
    public var left: Int

    public init(items: [String] = [], pondering: Bool = false, left: Int = 0) {
        self.items = items; self.pondering = pondering; self.left = left
    }
}

public enum GuestMsg: Codable, Equatable, Sendable {
    case join(v: Int, code: String, name: String, token: String?, lastSeq: Int)
    case seat(seatId: String, character: Character?)
    /// to 不为空时只说给这些座位听
    case say(channel: Channel, text: String, secret: Bool, to: [String]? = nil)
    case check(skill: String, extra: CheckExtra?)
    case roll(expr: String)
    case push(checkId: String, how: String)
    case gate(id: String, ok: Bool)
    case advance
    case spectate
    /// 表态；空表示收回
    case ready(Stance?)
    /// 喊“等等”，或收回
    case hold(on: Bool)
    /// 请主持人问问某人。不显示是谁提的
    case invite(seatId: String)
    /// 回答主持人的裁定；helper 是想请谁帮忙，座位编号
    case ruling(rulingId: String, choice: RulingChoice, helper: String?)
    /// 请房主代为想几条行动灵感；off 为不用想了
    case ponder(off: Bool)
    /// 把只有自己这边知道的一条内容告诉大家
    case share(eventId: String)
    case memory(MemoryMsg)
    /// 休整时找一名 AI 同伴聊天
    case talk(seatId: String, text: String)
    case base(BaseMsg)
    case item(ItemMsg)
    /// 移动自己的棋子，由房主检查路线和移动力
    case token(to: String)
    /// 在地图上指一下某个格子
    case point(at: String)
    case wall(WallMsg)
    /// 按安全牌。旁观者也可以；房主不记录是谁
    case safety(SafetyKind)
    /// 投票，结束前可以改投
    case ballot(voteId: String, option: Int)

    private enum Keys: String, CodingKey {
        case t, v, code, name, token, lastSeq, seatId, character, channel, text, secret, skill, extra, expr, checkId, how, id, ok, `as`, on, rulingId, choice, helper, off, eventId, to, at, kind, voteId, option
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let t = try c.decode(String.self, forKey: .t)
        switch t {
        case "join":
            self = .join(
                v: try c.decode(Int.self, forKey: .v),
                code: try c.decode(String.self, forKey: .code),
                name: try c.decode(String.self, forKey: .name),
                token: try c.decodeIfPresent(String.self, forKey: .token),
                lastSeq: try c.decodeIfPresent(Int.self, forKey: .lastSeq) ?? 0
            )
        case "seat":
            self = .seat(seatId: try c.decode(String.self, forKey: .seatId), character: try c.decodeIfPresent(Character.self, forKey: .character))
        case "say":
            self = .say(channel: try c.decode(Channel.self, forKey: .channel), text: try c.decode(String.self, forKey: .text), secret: try c.decodeIfPresent(Bool.self, forKey: .secret) ?? false, to: try c.decodeIfPresent([String].self, forKey: .to))
        case "check":
            self = .check(skill: try c.decode(String.self, forKey: .skill), extra: try c.decodeIfPresent(CheckExtra.self, forKey: .extra))
        case "roll":
            self = .roll(expr: try c.decode(String.self, forKey: .expr))
        case "push":
            self = .push(checkId: try c.decode(String.self, forKey: .checkId), how: try c.decode(String.self, forKey: .how))
        case "gate":
            self = .gate(id: try c.decode(String.self, forKey: .id), ok: try c.decode(Bool.self, forKey: .ok))
        case "advance":
            self = .advance
        case "spectate":
            self = .spectate
        case "ready":
            self = .ready(try c.decodeIfPresent(Stance.self, forKey: .`as`))
        case "hold":
            self = .hold(on: try c.decode(Bool.self, forKey: .on))
        case "invite":
            self = .invite(seatId: try c.decode(String.self, forKey: .seatId))
        case "ruling":
            self = .ruling(
                rulingId: try c.decode(String.self, forKey: .rulingId),
                choice: try c.decode(RulingChoice.self, forKey: .choice),
                helper: try c.decodeIfPresent(String.self, forKey: .helper)
            )
        case "ponder":
            self = .ponder(off: try c.decodeIfPresent(Bool.self, forKey: .off) ?? false)
        case "share":
            self = .share(eventId: try c.decode(String.self, forKey: .eventId))
        case "memory":
            self = .memory(try MemoryMsg(from: decoder))
        case "talk":
            self = .talk(seatId: try c.decode(String.self, forKey: .seatId), text: try c.decode(String.self, forKey: .text))
        case "base":
            self = .base(try BaseMsg(from: decoder))
        case "item":
            self = .item(try ItemMsg(from: decoder))
        case "token":
            self = .token(to: try c.decode(String.self, forKey: .to))
        case "point":
            self = .point(at: try c.decode(String.self, forKey: .at))
        case "wall":
            self = .wall(try WallMsg(from: decoder))
        case "safety":
            self = .safety(try c.decode(SafetyKind.self, forKey: .kind))
        case "ballot":
            self = .ballot(voteId: try c.decode(String.self, forKey: .voteId), option: try c.decode(Int.self, forKey: .option))
        default:
            throw DecodingError.dataCorruptedError(forKey: .t, in: c, debugDescription: "未知的 GuestMsg 类型：\(t)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case .join(let v, let code, let name, let token, let lastSeq):
            try c.encode("join", forKey: .t); try c.encode(v, forKey: .v); try c.encode(code, forKey: .code)
            try c.encode(name, forKey: .name); try c.encodeIfPresent(token, forKey: .token); try c.encode(lastSeq, forKey: .lastSeq)
        case .seat(let seatId, let ch):
            try c.encode("seat", forKey: .t); try c.encode(seatId, forKey: .seatId); try c.encodeIfPresent(ch, forKey: .character)
        case .say(let ch, let text, let secret, let to):
            try c.encode("say", forKey: .t); try c.encode(ch, forKey: .channel); try c.encode(text, forKey: .text); try c.encode(secret, forKey: .secret)
            try c.encodeIfPresent(to, forKey: .to)
        case .check(let skill, let extra):
            try c.encode("check", forKey: .t); try c.encode(skill, forKey: .skill); try c.encodeIfPresent(extra, forKey: .extra)
        case .roll(let expr):
            try c.encode("roll", forKey: .t); try c.encode(expr, forKey: .expr)
        case .push(let cid, let how):
            try c.encode("push", forKey: .t); try c.encode(cid, forKey: .checkId); try c.encode(how, forKey: .how)
        case .gate(let id, let ok):
            try c.encode("gate", forKey: .t); try c.encode(id, forKey: .id); try c.encode(ok, forKey: .ok)
        case .advance:
            try c.encode("advance", forKey: .t)
        case .spectate:
            try c.encode("spectate", forKey: .t)
        case .ready(let stance):
            try c.encode("ready", forKey: .t); try c.encodeIfPresent(stance, forKey: .`as`)
        case .hold(let on):
            try c.encode("hold", forKey: .t); try c.encode(on, forKey: .on)
        case .invite(let seatId):
            try c.encode("invite", forKey: .t); try c.encode(seatId, forKey: .seatId)
        case .ruling(let rulingId, let choice, let helper):
            try c.encode("ruling", forKey: .t); try c.encode(rulingId, forKey: .rulingId)
            try c.encode(choice, forKey: .choice); try c.encodeIfPresent(helper, forKey: .helper)
        case .ponder(let off):
            try c.encode("ponder", forKey: .t); try c.encode(off, forKey: .off)
        case .share(let eventId):
            try c.encode("share", forKey: .t); try c.encode(eventId, forKey: .eventId)
        case .memory(let m):
            try c.encode("memory", forKey: .t)
            try m.encode(to: encoder)
        case .talk(let seatId, let text):
            try c.encode("talk", forKey: .t); try c.encode(seatId, forKey: .seatId); try c.encode(text, forKey: .text)
        case .base(let m):
            try c.encode("base", forKey: .t)
            try m.encode(to: encoder)
        case .item(let m):
            try c.encode("item", forKey: .t)
            try m.encode(to: encoder)
        case .token(let to):
            try c.encode("token", forKey: .t); try c.encode(to, forKey: .to)
        case .point(let at):
            try c.encode("point", forKey: .t); try c.encode(at, forKey: .at)
        case .wall(let m):
            try c.encode("wall", forKey: .t)
            try m.encode(to: encoder)
        case .safety(let k):
            try c.encode("safety", forKey: .t); try c.encode(k, forKey: .kind)
        case .ballot(let voteId, let option):
            try c.encode("ballot", forKey: .t); try c.encode(voteId, forKey: .voteId); try c.encode(option, forKey: .option)
        }
    }
}

public enum HostMsg: Codable, Equatable, Sendable {
    case wait
    case denied(reason: String)
    case lobby(title: String, seats: [OpenSeat], system: RuleSystem)
    case welcome(title: String, seatId: String, token: String, seats: [Seat], from: Int, events: [GameEvent], busy: Bool, system: RuleSystem, check: CheckExtra?, ready: [String: Stance])
    case events([GameEvent])
    case draft(Draft?)
    case busy(Bool)
    case gate(GateInfo)
    case gateDone(id: String)
    /// 各座位的表态；没有表态的不列出
    case ready([String: Stance])
    /// 谁喊了“等等”；空表示没有
    case held(seatId: String?)
    case ideas(IdeasInfo)
    /// 有人在地图上指了某个格子，只显示几秒
    case point(name: String, at: String)
    /// 现实时间的倒计时。发剩余秒数而不是时刻，各设备的钟不必一致。0 表示停止
    case timer(title: String, seconds: Int)
    case ballots(Ballots)
    case error(text: String)

    private enum Keys: String, CodingKey {
        case t, reason, title, seats, system, seatId, token, from, events, busy, check, ready, draft, gate, id, text, name, at, seconds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let t = try c.decode(String.self, forKey: .t)
        switch t {
        case "wait": self = .wait
        case "denied": self = .denied(reason: try c.decode(String.self, forKey: .reason))
        case "lobby":
            self = .lobby(
                title: try c.decode(String.self, forKey: .title),
                seats: try c.decode([OpenSeat].self, forKey: .seats),
                system: try c.decodeIfPresent(RuleSystem.self, forKey: .system) ?? .coc7
            )
        case "welcome":
            self = .welcome(
                title: try c.decode(String.self, forKey: .title),
                seatId: try c.decode(String.self, forKey: .seatId),
                token: try c.decode(String.self, forKey: .token),
                seats: try c.decode([Seat].self, forKey: .seats),
                from: try c.decode(Int.self, forKey: .from),
                events: try c.decode([GameEvent].self, forKey: .events),
                busy: try c.decodeIfPresent(Bool.self, forKey: .busy) ?? false,
                system: try c.decodeIfPresent(RuleSystem.self, forKey: .system) ?? .coc7,
                check: try c.decodeIfPresent(CheckExtra.self, forKey: .check),
                ready: try c.decodeIfPresent([String: Stance].self, forKey: .ready) ?? [:]
            )
        case "events": self = .events(try c.decode([GameEvent].self, forKey: .events))
        case "draft": self = .draft(try c.decodeIfPresent(Draft.self, forKey: .draft))
        case "busy": self = .busy(try c.decode(Bool.self, forKey: .busy))
        case "gate": self = .gate(try c.decode(GateInfo.self, forKey: .gate))
        case "gateDone": self = .gateDone(id: try c.decode(String.self, forKey: .id))
        case "ready": self = .ready(try c.decode([String: Stance].self, forKey: .ready))
        case "ideas": self = .ideas(try IdeasInfo(from: decoder))
        case "held": self = .held(seatId: try c.decodeIfPresent(String.self, forKey: .seatId))
        case "point": self = .point(name: try c.decode(String.self, forKey: .name), at: try c.decode(String.self, forKey: .at))
        case "timer": self = .timer(title: try c.decode(String.self, forKey: .title), seconds: try c.decode(Int.self, forKey: .seconds))
        case "ballots": self = .ballots(try Ballots(from: decoder))
        case "error": self = .error(text: try c.decode(String.self, forKey: .text))
        default:
            throw DecodingError.dataCorruptedError(forKey: .t, in: c, debugDescription: "未知的 HostMsg 类型：\(t)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case .wait: try c.encode("wait", forKey: .t)
        case .denied(let reason): try c.encode("denied", forKey: .t); try c.encode(reason, forKey: .reason)
        case .lobby(let title, let seats, let system):
            try c.encode("lobby", forKey: .t); try c.encode(title, forKey: .title); try c.encode(seats, forKey: .seats); try c.encode(system, forKey: .system)
        case .welcome(let title, let seatId, let token, let seats, let from, let events, let busy, let system, let check, let ready):
            try c.encode("welcome", forKey: .t); try c.encode(title, forKey: .title); try c.encode(seatId, forKey: .seatId)
            try c.encode(token, forKey: .token); try c.encode(seats, forKey: .seats); try c.encode(from, forKey: .from)
            try c.encode(events, forKey: .events); try c.encode(busy, forKey: .busy); try c.encode(system, forKey: .system)
            try c.encodeIfPresent(check, forKey: .check); try c.encode(ready, forKey: .ready)
        case .events(let list): try c.encode("events", forKey: .t); try c.encode(list, forKey: .events)
        case .draft(let d): try c.encode("draft", forKey: .t); try c.encodeIfPresent(d, forKey: .draft)
        case .busy(let b): try c.encode("busy", forKey: .t); try c.encode(b, forKey: .busy)
        case .gate(let g): try c.encode("gate", forKey: .t); try c.encode(g, forKey: .gate)
        case .gateDone(let id): try c.encode("gateDone", forKey: .t); try c.encode(id, forKey: .id)
        case .ready(let r): try c.encode("ready", forKey: .t); try c.encode(r, forKey: .ready)
        case .held(let seatId): try c.encode("held", forKey: .t); try c.encodeIfPresent(seatId, forKey: .seatId)
        case .ideas(let i):
            try c.encode("ideas", forKey: .t)
            try i.encode(to: encoder)
        case .point(let name, let at): try c.encode("point", forKey: .t); try c.encode(name, forKey: .name); try c.encode(at, forKey: .at)
        case .timer(let title, let seconds): try c.encode("timer", forKey: .t); try c.encode(title, forKey: .title); try c.encode(seconds, forKey: .seconds)
        case .ballots(let b):
            try c.encode("ballots", forKey: .t)
            try b.encode(to: encoder)
        case .error(let text): try c.encode("error", forKey: .t); try c.encode(text, forKey: .text)
        }
    }
}

public struct RoomLink: Equatable, Sendable {
    public let host: String
    public let port: Int
    public let code: String

    public init(host: String, port: Int, code: String) {
        self.host = host; self.port = port; self.code = code
    }

    public var urlString: String {
        var comps = URLComponents()
        comps.scheme = "aicoc"
        comps.host = "join"
        comps.queryItems = [
            URLQueryItem(name: "host", value: host),
            URLQueryItem(name: "port", value: String(port)),
            URLQueryItem(name: "code", value: code),
        ]
        return comps.string ?? "aicoc://join?host=\(host)&port=\(port)&code=\(code)"
    }

    private static let hostNameRx = Rx.make("[A-Za-z0-9_.-]+")

    public static func parse(_ s: String) -> RoomLink? {
        guard let comps = URLComponents(string: s.trimmingCharacters(in: .whitespacesAndNewlines)),
              comps.scheme?.lowercased() == "aicoc",
              comps.host?.lowercased() == "join" else { return nil }
        let items = comps.queryItems ?? []
        func val(_ k: String) -> String? { items.first(where: { $0.name == k })?.value }
        guard let host = val("host"), Rx.matches(hostNameRx, host),
              let portStr = val("port"), let port = Int(portStr), (1...65535).contains(port) else { return nil }
        return RoomLink(host: host, port: port, code: val("code") ?? "")
    }
}

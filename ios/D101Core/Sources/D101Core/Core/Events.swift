import Foundation

public enum Visibility: Codable, Equatable, Sendable {
    case `public`
    case kp
    case seats([String])

    public func canSee(_ viewer: String) -> Bool {
        if viewer == Seat.kp { return true }
        switch self {
        case .public: return true
        case .kp: return false
        case .seats(let list): return list.contains(viewer)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) {
            if s == "public" { self = .public; return }
            if s == "kp" { self = .kp; return }
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "未知的可见范围：\(s)")
        }
        if let obj = try? c.decode([String: [String]].self), let list = obj["seats"] {
            self = .seats(list)
            return
        }
        throw DecodingError.dataCorruptedError(in: c, debugDescription: "未知的可见范围")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .public: try c.encode("public")
        case .kp: try c.encode("kp")
        case .seats(let list): try c.encode(["seats": list])
        }
    }
}

public enum Control: String, Codable, Equatable, Sendable {
    case local, remote, ai
}

public enum Channel: String, Codable, Equatable, Sendable {
    case narration, npc, say, action, ooc
}

public struct Seat: Codable, Equatable, Identifiable, Sendable {
    public static let kp = "kp"
    public static let spectator = "spectator"

    public var id: String
    public var name: String
    public var control: Control
    public var character: Character?

    public init(id: String, name: String, control: Control = .local, character: Character? = nil) {
        self.id = id; self.name = name; self.control = control; self.character = character
    }

    enum CodingKeys: String, CodingKey { case id, name, control, character }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        control = try c.decodeIfPresent(Control.self, forKey: .control) ?? .local
        character = try c.decodeIfPresent(Character.self, forKey: .character)
    }

    public var displayName: String { character?.name ?? name }

    /// 队友只能看到公开信息；自己的卡完整保留。
    public func publicFor(_ viewer: String) -> Seat {
        guard id != viewer, var ch = character else { return self }
        ch.playerName = ""
        ch.residence = ""
        ch.birthplace = ""
        ch.skills = [:]
        ch.weapons = []
        ch.items = []
        ch.bag = nil
        ch.carryMax = nil
        ch.cash = ""
        ch.backstory = ""
        ch.settled = nil
        if let r = ch.rpg {
            ch.rpg = RpgSheet(origin: r.origin, level: r.level, armor: r.armor, headArmor: r.headArmor)
        }
        var copy = self
        copy.character = ch
        return copy
    }
}

public struct Combatant: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var dex: Int
    public var seatId: String?
    public var hp: Int?
    public var hpMax: Int?
    public var armor: Int?
    public var headArmor: Int?
    public var injury: String?
    public var conditions: [String]?
    public var conditionRounds: [String: Int]?

    public init(
        id: String, name: String, dex: Int, seatId: String? = nil,
        hp: Int? = nil, hpMax: Int? = nil, armor: Int? = nil, headArmor: Int? = nil,
        injury: String? = nil, conditions: [String]? = nil, conditionRounds: [String: Int]? = nil
    ) {
        self.id = id; self.name = name; self.dex = dex; self.seatId = seatId
        self.hp = hp; self.hpMax = hpMax; self.armor = armor; self.headArmor = headArmor
        self.injury = injury; self.conditions = conditions; self.conditionRounds = conditionRounds
    }

    public func publicFor(_ viewer: String) -> Combatant {
        if viewer == Seat.kp || seatId != nil { return self }
        if hp == nil && hpMax == nil && armor == nil && headArmor == nil { return self }
        let nextInjury = (hp != nil && hpMax != nil && hpMax! > 0) ? Rules.enemyInjury(hp: hp!, hpMax: hpMax!) : injury
        var c = self
        c.hp = nil; c.hpMax = nil; c.armor = nil; c.headArmor = nil; c.injury = nextInjury
        return c
    }
}

public struct Combat: Codable, Equatable, Sendable {
    public var round: Int
    public var turn: Int
    public var order: [Combatant]

    public init(round: Int, turn: Int, order: [Combatant]) {
        self.round = round; self.turn = turn; self.order = order
    }

    public func publicFor(_ viewer: String) -> Combat {
        viewer == Seat.kp ? self : Combat(round: round, turn: turn, order: order.map { $0.publicFor(viewer) })
    }
}

public struct Scene: Codable, Equatable, Sendable {
    public var title: String
    public var description: String
    public var time: String?

    public init(title: String, description: String, time: String? = nil) {
        self.title = title; self.description = description; self.time = time
    }
}

public struct Summary: Codable, Equatable, Sendable {
    public var upToSeq: Int
    public var text: String

    public init(upToSeq: Int, text: String) {
        self.upToSeq = upToSeq; self.text = text
    }
}

public struct StatusPatch: Codable, Equatable, Sendable {
    public var hp: Int?
    public var mp: Int?
    public var san: Int?
    public var luck: Int?
    public var majorWound: Bool?
    public var life: LifeState?
    public var sanity: Sanity?
    public var dayStartSan: Int?
    public var sanLostToday: Int?
    public var conditions: [String]?
    public var conditionRounds: [String: Int]?
    public var ammo: [String: Int]?
    public var skills: [String: Int]?
    public var ticked: [String]?
    public var items: [String]?
    public var rpg: RpgState?
    /// 空列表表示物品细节已清空，以 items 为准
    public var bag: [BagItem]?

    public init(
        hp: Int? = nil, mp: Int? = nil, san: Int? = nil, luck: Int? = nil,
        majorWound: Bool? = nil, life: LifeState? = nil, sanity: Sanity? = nil,
        dayStartSan: Int? = nil, sanLostToday: Int? = nil,
        conditions: [String]? = nil, conditionRounds: [String: Int]? = nil,
        ammo: [String: Int]? = nil, skills: [String: Int]? = nil, ticked: [String]? = nil,
        items: [String]? = nil, rpg: RpgState? = nil, bag: [BagItem]? = nil
    ) {
        self.hp = hp; self.mp = mp; self.san = san; self.luck = luck
        self.majorWound = majorWound; self.life = life; self.sanity = sanity
        self.dayStartSan = dayStartSan; self.sanLostToday = sanLostToday
        self.conditions = conditions; self.conditionRounds = conditionRounds
        self.ammo = ammo; self.skills = skills; self.ticked = ticked; self.items = items; self.rpg = rpg
        self.bag = bag
    }

    public func applyTo(_ s: Status) -> Status {
        let nextRounds: [String: Int]? = conditionRounds.map { $0.isEmpty ? nil : $0 } ?? s.conditionRounds
        let nextAmmo: [String: Int]? = ammo.map { $0.isEmpty ? nil : $0 } ?? s.ammo
        // 只有文字的旧事件：沿用原有细节，再按文字对齐
        let nextBag: [BagItem]?
        if let bag {
            nextBag = bag.isEmpty ? nil : bag
        } else if let old = s.bag, let items {
            nextBag = Backpack.write(Backpack.of(items, old)).bag
        } else {
            nextBag = s.bag
        }
        return Status(
            hp: hp ?? s.hp, mp: mp ?? s.mp, san: san ?? s.san, luck: luck ?? s.luck,
            majorWound: majorWound ?? s.majorWound, life: life ?? s.life, sanity: sanity ?? s.sanity,
            dayStartSan: dayStartSan ?? s.dayStartSan, sanLostToday: sanLostToday ?? s.sanLostToday,
            conditions: conditions ?? s.conditions, conditionRounds: nextRounds, ammo: nextAmmo,
            skills: skills ?? s.skills, ticked: ticked ?? s.ticked, items: items ?? s.items, rpg: rpg ?? s.rpg,
            bag: nextBag
        )
    }

    /// 写入新的物品清单。
    public func carrying(_ s: Status, _ list: [BagItem]) -> StatusPatch {
        let w = Backpack.write(list)
        var next = self
        next.items = w.items
        next.bag = w.bag ?? (s.bag == nil ? nil : [])
        return next
    }
}

public struct EventMeta: Equatable, Sendable {
    public var id: String
    public var seq: Int
    public var ts: Int64
    public var by: String
    public var vis: Visibility

    public init(id: String = "", seq: Int = 0, ts: Int64 = 0, by: String = Seat.kp, vis: Visibility = .public) {
        self.id = id; self.seq = seq; self.ts = ts; self.by = by; self.vis = vis
    }
}

public struct MessageBody: Codable, Equatable, Sendable {
    public var channel: Channel
    public var speaker: String
    public var text: String
    public init(channel: Channel, speaker: String, text: String) {
        self.channel = channel; self.speaker = speaker; self.text = text
    }
}

public struct RollBody: Codable, Equatable, Sendable {
    public var label: String
    public var result: DiceResult
    public init(label: String, result: DiceResult) {
        self.label = label; self.result = result
    }
}

public struct CheckBody: Codable, Equatable, Sendable {
    public var checkId: String
    public var seatId: String?
    public var name: String
    public var skillName: String
    public var result: CheckResult
    public var pushed: Bool
    public var final: Bool
    public var luckSpent: Int?
    public var reason: String?

    public init(
        checkId: String, seatId: String? = nil, name: String, skillName: String,
        result: CheckResult, pushed: Bool = false, final: Bool = false,
        luckSpent: Int? = nil, reason: String? = nil
    ) {
        self.checkId = checkId; self.seatId = seatId; self.name = name; self.skillName = skillName
        self.result = result; self.pushed = pushed; self.final = final
        self.luckSpent = luckSpent; self.reason = reason
    }
}

public struct TestBody: Codable, Equatable, Sendable {
    public var checkId: String
    public var seatId: String?
    public var name: String
    public var skillName: String
    public var result: TestResult
    public var luckSpent: Int?
    public var reason: String?

    public init(
        checkId: String, seatId: String? = nil, name: String, skillName: String,
        result: TestResult, luckSpent: Int? = nil, reason: String? = nil
    ) {
        self.checkId = checkId; self.seatId = seatId; self.name = name; self.skillName = skillName
        self.result = result; self.luckSpent = luckSpent; self.reason = reason
    }
}

public struct SanBody: Codable, Equatable, Sendable {
    public var seatId: String
    public var reason: String
    public var expr: String
    public var result: SanResult
    public init(seatId: String, reason: String, expr: String, result: SanResult) {
        self.seatId = seatId; self.reason = reason; self.expr = expr; self.result = result
    }
}

public struct StatusBody: Codable, Equatable, Sendable {
    public var seatId: String
    public var set: StatusPatch
    public var note: String
    public init(seatId: String, set: StatusPatch, note: String) {
        self.seatId = seatId; self.set = set; self.note = note
    }
}

public struct ClueBody: Codable, Equatable, Sendable {
    public var clueId: String
    public var title: String
    public var text: String
    public init(clueId: String, title: String, text: String) {
        self.clueId = clueId; self.title = title; self.text = text
    }
}

public struct HandoutBody: Codable, Equatable, Sendable {
    public var handoutId: String
    public var title: String
    public var caption: String
    public var image: String
    public init(handoutId: String, title: String, caption: String = "", image: String) {
        self.handoutId = handoutId; self.title = title; self.caption = caption; self.image = image
    }
}

public struct CombatBody: Codable, Equatable, Sendable {
    public var combat: Combat?
    public var note: String?
    public init(combat: Combat? = nil, note: String? = nil) {
        self.combat = combat; self.note = note
    }
}

/// 全队公共物品的完整清单，所有人可见。
public struct StashBody: Codable, Equatable, Sendable {
    public var items: [BagItem]
    public var note: String
    public init(items: [BagItem], note: String = "") {
        self.items = items; self.note = note
    }
}

public struct AssistantBody: Codable, Equatable, Sendable {
    public var role: String
    public var text: String
    public init(role: String, text: String) {
        self.role = role; self.text = text
    }
}

public struct SeatBody: Codable, Equatable, Sendable {
    public var seat: Seat
    public var removed: Bool
    public init(seat: Seat, removed: Bool = false) {
        self.seat = seat; self.removed = removed
    }
}

public enum GameEventKind: Equatable, Sendable {
    case message(MessageBody)
    case roll(RollBody)
    case check(CheckBody)
    case test(TestBody)
    case san(SanBody)
    case status(StatusBody)
    case clue(ClueBody)
    case handout(HandoutBody)
    case scene(Scene)
    case combat(CombatBody)
    case stash(StashBody)
    case map(MapBody)
    case clock(ClockBody)
    case draw(DrawBody)
    case wall(WallBody)
    case safety(SafetyKind)
    case vote(VoteBody)
    case summary(Summary)
    case assistant(AssistantBody)
    case seat(SeatBody)
    case retract(fromSeq: Int)
}

public struct GameEvent: Codable, Equatable, Sendable, Identifiable {
    public var meta: EventMeta
    public var kind: GameEventKind

    public init(_ kind: GameEventKind, vis: Visibility = .public, by: String = Seat.kp, id: String = "", seq: Int = 0, ts: Int64 = 0) {
        self.meta = EventMeta(id: id, seq: seq, ts: ts, by: by, vis: vis)
        self.kind = kind
    }

    public var id: String { meta.id }
    public var seq: Int { meta.seq }
    public var ts: Int64 { meta.ts }
    public var by: String { meta.by }
    public var vis: Visibility { meta.vis }

    public var isSummary: Bool { if case .summary = kind { return true }; return false }
    public var isAssistant: Bool { if case .assistant = kind { return true }; return false }
    public var isMap: Bool { if case .map = kind { return true }; return false }
    public var isSeat: Bool { if case .seat = kind { return true }; return false }
    public var isRetract: Bool { if case .retract = kind { return true }; return false }

    public func stamped(id: String, seq: Int, ts: Int64, by: String, vis: Visibility) -> GameEvent {
        let finalVis: Visibility = (isSummary || isAssistant || isMap) ? .kp : vis
        return GameEvent(kind, vis: finalVis, by: by, id: id, seq: seq, ts: ts)
    }

    // 便捷工厂方法
    public static func message(_ channel: Channel, speaker: String, text: String, vis: Visibility = .public, by: String = Seat.kp) -> GameEvent {
        GameEvent(.message(MessageBody(channel: channel, speaker: speaker, text: text)), vis: vis, by: by)
    }
    public static func roll(label: String, result: DiceResult, vis: Visibility = .public, by: String = Seat.kp) -> GameEvent {
        GameEvent(.roll(RollBody(label: label, result: result)), vis: vis, by: by)
    }
    public static func check(_ body: CheckBody, vis: Visibility = .public, by: String = Seat.kp) -> GameEvent {
        GameEvent(.check(body), vis: vis, by: by)
    }
    public static func test(_ body: TestBody, vis: Visibility = .public, by: String = Seat.kp) -> GameEvent {
        GameEvent(.test(body), vis: vis, by: by)
    }
    public static func san(seatId: String, reason: String, expr: String, result: SanResult, vis: Visibility = .public, by: String = Seat.kp) -> GameEvent {
        GameEvent(.san(SanBody(seatId: seatId, reason: reason, expr: expr, result: result)), vis: vis, by: by)
    }
    public static func status(seatId: String, set: StatusPatch, note: String, vis: Visibility = .public, by: String = Seat.kp) -> GameEvent {
        GameEvent(.status(StatusBody(seatId: seatId, set: set, note: note)), vis: vis, by: by)
    }
    public static func clue(clueId: String, title: String, text: String, vis: Visibility = .public, by: String = Seat.kp) -> GameEvent {
        GameEvent(.clue(ClueBody(clueId: clueId, title: title, text: text)), vis: vis, by: by)
    }
    public static func handout(handoutId: String, title: String, caption: String = "", image: String, vis: Visibility = .public, by: String = Seat.kp) -> GameEvent {
        GameEvent(.handout(HandoutBody(handoutId: handoutId, title: title, caption: caption, image: image)), vis: vis, by: by)
    }
    public static func scene(title: String, description: String, time: String? = nil, vis: Visibility = .public, by: String = Seat.kp) -> GameEvent {
        GameEvent(.scene(Scene(title: title, description: description, time: time)), vis: vis, by: by)
    }
    public static func combat(_ combat: Combat?, note: String? = nil, vis: Visibility = .public, by: String = Seat.kp) -> GameEvent {
        GameEvent(.combat(CombatBody(combat: combat, note: note)), vis: vis, by: by)
    }
    public static func stash(items: [BagItem], note: String, vis: Visibility = .public, by: String = Seat.kp) -> GameEvent {
        GameEvent(.stash(StashBody(items: items, note: note)), vis: vis, by: by)
    }
    public static func map(_ body: MapBody) -> GameEvent {
        GameEvent(.map(body), vis: .kp, by: Seat.kp)
    }
    public static func clock(_ body: ClockBody, vis: Visibility = .public) -> GameEvent {
        GameEvent(.clock(body), vis: vis, by: Seat.kp)
    }
    public static func draw(_ body: DrawBody, vis: Visibility = .public) -> GameEvent {
        GameEvent(.draw(body), vis: vis, by: Seat.kp)
    }
    public static func wall(_ body: WallBody, vis: Visibility = .public) -> GameEvent {
        GameEvent(.wall(body), vis: vis, by: Seat.kp)
    }
    public static func safety(_ kind: SafetyKind) -> GameEvent {
        GameEvent(.safety(kind), vis: .public, by: Desk.anyone)
    }
    public static func vote(_ body: VoteBody) -> GameEvent {
        GameEvent(.vote(body), vis: .public, by: Seat.kp)
    }
    public static func summary(upToSeq: Int, text: String) -> GameEvent {
        GameEvent(.summary(Summary(upToSeq: upToSeq, text: text)), vis: .kp, by: Seat.kp)
    }
    public static func assistant(role: String, text: String) -> GameEvent {
        GameEvent(.assistant(AssistantBody(role: role, text: text)), vis: .kp, by: Seat.kp)
    }
    public static func seat(_ seat: Seat, removed: Bool = false, vis: Visibility = .public, by: String = Seat.kp) -> GameEvent {
        GameEvent(.seat(SeatBody(seat: seat, removed: removed)), vis: vis, by: by)
    }
    public static func retract(fromSeq: Int, vis: Visibility = .public, by: String = Seat.kp) -> GameEvent {
        GameEvent(.retract(fromSeq: fromSeq), vis: vis, by: by)
    }

    // MARK: - Codable（与 C#/Kotlin 的 `"type"` 多态格式完全一致）

    private enum Keys: String, CodingKey {
        case type, id, seq, ts, by, vis
        case channel, speaker, text
        case label, result
        case checkId, seatId, name, skillName, pushed, final, luckSpent, reason
        case expr
        case set, note
        case clueId, title
        case handoutId, caption, image
        case description, time
        case combat
        case items
        case upToSeq
        case role
        case seat, removed
        case fromSeq
        case kind
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let type = try c.decode(String.self, forKey: .type)
        let id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        let seq = try c.decodeIfPresent(Int.self, forKey: .seq) ?? 0
        let ts = try c.decodeIfPresent(Int64.self, forKey: .ts) ?? 0
        let by = try c.decodeIfPresent(String.self, forKey: .by) ?? Seat.kp
        let defaultVis: Visibility = (type == "summary" || type == "assistant") ? .kp : .public
        let vis = try c.decodeIfPresent(Visibility.self, forKey: .vis) ?? defaultVis
        self.meta = EventMeta(id: id, seq: seq, ts: ts, by: by, vis: vis)
        switch type {
        case "message":
            kind = .message(MessageBody(
                channel: try c.decode(Channel.self, forKey: .channel),
                speaker: try c.decode(String.self, forKey: .speaker),
                text: try c.decode(String.self, forKey: .text)
            ))
        case "roll":
            kind = .roll(RollBody(
                label: try c.decode(String.self, forKey: .label),
                result: try c.decode(DiceResult.self, forKey: .result)
            ))
        case "check":
            kind = .check(CheckBody(
                checkId: try c.decode(String.self, forKey: .checkId),
                seatId: try c.decodeIfPresent(String.self, forKey: .seatId),
                name: try c.decode(String.self, forKey: .name),
                skillName: try c.decode(String.self, forKey: .skillName),
                result: try c.decode(CheckResult.self, forKey: .result),
                pushed: try c.decodeIfPresent(Bool.self, forKey: .pushed) ?? false,
                final: try c.decodeIfPresent(Bool.self, forKey: .final) ?? false,
                luckSpent: try c.decodeIfPresent(Int.self, forKey: .luckSpent),
                reason: try c.decodeIfPresent(String.self, forKey: .reason)
            ))
        case "test":
            kind = .test(TestBody(
                checkId: try c.decode(String.self, forKey: .checkId),
                seatId: try c.decodeIfPresent(String.self, forKey: .seatId),
                name: try c.decode(String.self, forKey: .name),
                skillName: try c.decode(String.self, forKey: .skillName),
                result: try c.decode(TestResult.self, forKey: .result),
                luckSpent: try c.decodeIfPresent(Int.self, forKey: .luckSpent),
                reason: try c.decodeIfPresent(String.self, forKey: .reason)
            ))
        case "san":
            kind = .san(SanBody(
                seatId: try c.decode(String.self, forKey: .seatId),
                reason: try c.decode(String.self, forKey: .reason),
                expr: try c.decode(String.self, forKey: .expr),
                result: try c.decode(SanResult.self, forKey: .result)
            ))
        case "status":
            kind = .status(StatusBody(
                seatId: try c.decode(String.self, forKey: .seatId),
                set: try c.decode(StatusPatch.self, forKey: .set),
                note: try c.decode(String.self, forKey: .note)
            ))
        case "clue":
            kind = .clue(ClueBody(
                clueId: try c.decode(String.self, forKey: .clueId),
                title: try c.decode(String.self, forKey: .title),
                text: try c.decode(String.self, forKey: .text)
            ))
        case "handout":
            kind = .handout(HandoutBody(
                handoutId: try c.decode(String.self, forKey: .handoutId),
                title: try c.decode(String.self, forKey: .title),
                caption: try c.decodeIfPresent(String.self, forKey: .caption) ?? "",
                image: try c.decode(String.self, forKey: .image)
            ))
        case "scene":
            kind = .scene(Scene(
                title: try c.decode(String.self, forKey: .title),
                description: try c.decode(String.self, forKey: .description),
                time: try c.decodeIfPresent(String.self, forKey: .time)
            ))
        case "combat":
            kind = .combat(CombatBody(
                combat: try c.decodeIfPresent(Combat.self, forKey: .combat),
                note: try c.decodeIfPresent(String.self, forKey: .note)
            ))
        case "stash":
            kind = .stash(StashBody(
                items: try c.decode([BagItem].self, forKey: .items),
                note: try c.decodeIfPresent(String.self, forKey: .note) ?? ""
            ))
        case "map":
            kind = .map(try MapBody(from: decoder))
        case "clock":
            kind = .clock(try ClockBody(from: decoder))
        case "draw":
            kind = .draw(try DrawBody(from: decoder))
        case "wall":
            kind = .wall(try WallBody(from: decoder))
        case "safety":
            kind = .safety(try c.decode(SafetyKind.self, forKey: .kind))
        case "vote":
            kind = .vote(try VoteBody(from: decoder))
        case "summary":
            kind = .summary(Summary(
                upToSeq: try c.decode(Int.self, forKey: .upToSeq),
                text: try c.decode(String.self, forKey: .text)
            ))
        case "assistant":
            kind = .assistant(AssistantBody(
                role: try c.decode(String.self, forKey: .role),
                text: try c.decode(String.self, forKey: .text)
            ))
        case "seat":
            kind = .seat(SeatBody(
                seat: try c.decode(Seat.self, forKey: .seat),
                removed: try c.decodeIfPresent(Bool.self, forKey: .removed) ?? false
            ))
        case "retract":
            kind = .retract(fromSeq: try c.decode(Int.self, forKey: .fromSeq))
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "未知的事件类型：\(type)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch kind {
        case .message(let b):
            try c.encode("message", forKey: .type)
            try c.encode(b.channel, forKey: .channel)
            try c.encode(b.speaker, forKey: .speaker)
            try c.encode(b.text, forKey: .text)
        case .roll(let b):
            try c.encode("roll", forKey: .type)
            try c.encode(b.label, forKey: .label)
            try c.encode(b.result, forKey: .result)
        case .check(let b):
            try c.encode("check", forKey: .type)
            try c.encode(b.checkId, forKey: .checkId)
            try c.encodeIfPresent(b.seatId, forKey: .seatId)
            try c.encode(b.name, forKey: .name)
            try c.encode(b.skillName, forKey: .skillName)
            try c.encode(b.result, forKey: .result)
            if b.pushed { try c.encode(true, forKey: .pushed) }
            if b.final { try c.encode(true, forKey: .final) }
            try c.encodeIfPresent(b.luckSpent, forKey: .luckSpent)
            try c.encodeIfPresent(b.reason, forKey: .reason)
        case .test(let b):
            try c.encode("test", forKey: .type)
            try c.encode(b.checkId, forKey: .checkId)
            try c.encodeIfPresent(b.seatId, forKey: .seatId)
            try c.encode(b.name, forKey: .name)
            try c.encode(b.skillName, forKey: .skillName)
            try c.encode(b.result, forKey: .result)
            try c.encodeIfPresent(b.luckSpent, forKey: .luckSpent)
            try c.encodeIfPresent(b.reason, forKey: .reason)
        case .san(let b):
            try c.encode("san", forKey: .type)
            try c.encode(b.seatId, forKey: .seatId)
            try c.encode(b.reason, forKey: .reason)
            try c.encode(b.expr, forKey: .expr)
            try c.encode(b.result, forKey: .result)
        case .status(let b):
            try c.encode("status", forKey: .type)
            try c.encode(b.seatId, forKey: .seatId)
            try c.encode(b.set, forKey: .set)
            try c.encode(b.note, forKey: .note)
        case .clue(let b):
            try c.encode("clue", forKey: .type)
            try c.encode(b.clueId, forKey: .clueId)
            try c.encode(b.title, forKey: .title)
            try c.encode(b.text, forKey: .text)
        case .handout(let b):
            try c.encode("handout", forKey: .type)
            try c.encode(b.handoutId, forKey: .handoutId)
            try c.encode(b.title, forKey: .title)
            try c.encode(b.caption, forKey: .caption)
            try c.encode(b.image, forKey: .image)
        case .scene(let b):
            try c.encode("scene", forKey: .type)
            try c.encode(b.title, forKey: .title)
            try c.encode(b.description, forKey: .description)
            try c.encodeIfPresent(b.time, forKey: .time)
        case .combat(let b):
            try c.encode("combat", forKey: .type)
            try c.encodeIfPresent(b.combat, forKey: .combat)
            try c.encodeIfPresent(b.note, forKey: .note)
        case .stash(let b):
            try c.encode("stash", forKey: .type)
            try c.encode(b.items, forKey: .items)
            try c.encode(b.note, forKey: .note)
        case .map(let b):
            try c.encode("map", forKey: .type)
            try b.encode(to: encoder)
        case .clock(let b):
            try c.encode("clock", forKey: .type)
            try b.encode(to: encoder)
        case .draw(let b):
            try c.encode("draw", forKey: .type)
            try b.encode(to: encoder)
        case .wall(let b):
            try c.encode("wall", forKey: .type)
            try b.encode(to: encoder)
        case .safety(let k):
            try c.encode("safety", forKey: .type)
            try c.encode(k, forKey: .kind)
        case .vote(let b):
            try c.encode("vote", forKey: .type)
            try b.encode(to: encoder)
        case .summary(let b):
            try c.encode("summary", forKey: .type)
            try c.encode(b.upToSeq, forKey: .upToSeq)
            try c.encode(b.text, forKey: .text)
        case .assistant(let b):
            try c.encode("assistant", forKey: .type)
            try c.encode(b.role, forKey: .role)
            try c.encode(b.text, forKey: .text)
        case .seat(let b):
            try c.encode("seat", forKey: .type)
            try c.encode(b.seat, forKey: .seat)
            if b.removed { try c.encode(true, forKey: .removed) }
        case .retract(let fromSeq):
            try c.encode("retract", forKey: .type)
            try c.encode(fromSeq, forKey: .fromSeq)
        }
        try c.encode(meta.vis, forKey: .vis)
        try c.encode(meta.by, forKey: .by)
        try c.encode(meta.id, forKey: .id)
        try c.encode(meta.seq, forKey: .seq)
        try c.encode(meta.ts, forKey: .ts)
    }
}

public struct GameState: Codable, Equatable, Sendable {
    public var events: [GameEvent]
    public var seats: [Seat]
    public var status: [String: Status]
    public var scene: Scene?
    public var clues: [GameEvent]
    public var combat: Combat?
    public var summary: Summary?
    public var lastSeq: Int
    /// 这一局的全部地图，按出现的先后排列
    public var maps: [MapState] = []
    /// 当前展开的地图编号；空串表示没有
    public var activeMap = ""
    /// 进度钟，是否公开看可见范围
    public var clocks: [Posted<GameClock>] = []
    /// 线索墙上的卡和连线
    public var pins: [Posted<WallPin>] = []
    public var links: [Posted<WallLink>] = []
    /// 有人按了“暂停”
    public var paused = false
    /// 正在进行的投票
    public var vote: VoteBody?

    // 地图和桌面由日志推出，不写进 JSON
    enum CodingKeys: String, CodingKey { case events, seats, status, scene, clues, combat, summary, lastSeq }

    public var board: MapState? { activeMap.isEmpty ? nil : maps.first { $0.map.id == activeMap } }

    public var clueList: [ClueBody] {
        clues.compactMap { if case .clue(let b) = $0.kind { return b }; return nil }
    }

    public var handoutList: [(event: GameEvent, body: HandoutBody)] {
        var out: [(GameEvent, HandoutBody)] = []
        for e in events {
            if case .handout(let b) = e.kind {
                out.removeAll { $0.1.handoutId == b.handoutId }
                out.append((e, b))
            }
        }
        return out
    }

    /// 全队公共物品
    public var stash: [BagItem] {
        for e in events.reversed() {
            if case .stash(let b) = e.kind { return b.items }
        }
        return []
    }

    public func seat(_ id: String) -> Seat? { seats.first { $0.id == id } }
    public var investigators: [Seat] { seats.filter { $0.id != Seat.kp && $0.character != nil } }
}

public enum GameLog {
    public static func live(_ log: [GameEvent]) -> [GameEvent] {
        var out: [GameEvent] = []
        for e in log {
            if case .retract(let fromSeq) = e.kind {
                while let last = out.last, last.seq >= fromSeq { out.removeLast() }
            } else {
                out.append(e)
            }
        }
        return out
    }

    /// 编号相同的换成最新的，否则加在最后。
    private static func put<T: Identifiable & Equatable & Sendable>(_ list: inout [Posted<T>], _ value: T, _ e: GameEvent) {
        let item = Posted(value, vis: e.vis, by: e.by)
        if let i = list.firstIndex(where: { $0.value.id == value.id }) { list[i] = item } else { list.append(item) }
    }

    public static func replay(base: [Seat], log: [GameEvent]) -> GameState {
        let events = live(log)
        var seats = base
        var status: [String: Status] = [:]
        var scene: Scene? = nil
        var clues: [GameEvent] = []
        var combat: Combat? = nil
        var summary: Summary? = nil
        var maps: [MapState] = []
        var active = ""
        var clocks: [Posted<GameClock>] = []
        var pins: [Posted<WallPin>] = []
        var links: [Posted<WallLink>] = []
        var paused = false
        var vote: VoteBody? = nil
        for s in seats {
            if let ch = s.character { status[s.id] = Status.initial(ch) }
        }
        for e in events {
            switch e.kind {
            case .status(let b):
                if let cur = status[b.seatId] { status[b.seatId] = b.set.applyTo(cur) }
            case .scene(let sc):
                scene = sc
            case .clue(let cl):
                clues.removeAll {
                    if case .clue(let old) = $0.kind { return old.clueId == cl.clueId }
                    return false
                }
                clues.append(e)
            case .combat(let cb):
                combat = cb.combat
            case .map(let b):
                let i = maps.firstIndex { $0.map.id == b.mapId }
                if let i { maps[i] = MapState.apply(maps[i], b) } else if b.map != nil { maps.append(MapState.apply(nil, b)) }
                if b.active || b.mapId.isEmpty { active = b.mapId }
            case .clock(let b):
                if b.removed { clocks.removeAll { $0.value.id == b.clock.id } } else { put(&clocks, b.clock, e) }
            case .wall(let b):
                if let p = b.pin { put(&pins, p, e) }
                if let l = b.link { put(&links, l, e) }
                if let id = b.removed {
                    pins.removeAll { $0.value.id == id }
                    links.removeAll { $0.value.id == id || $0.value.touches(id) }
                }
            case .safety(let k):
                if k == .pause { paused = true } else if k == .resume { paused = false }
            case .vote(let b):
                if b.open { vote = b } else if vote?.voteId == b.voteId { vote = nil }
            case .summary(let sm):
                summary = sm
            case .seat(let sb):
                let idx = seats.firstIndex(where: { $0.id == sb.seat.id })
                if sb.removed {
                    if let idx { seats.remove(at: idx) }
                } else {
                    let old = idx.map { seats[$0] }
                    if let idx { seats[idx] = sb.seat } else { seats.append(sb.seat) }
                    if let ch = sb.seat.character, old?.character?.id != ch.id {
                        status[sb.seat.id] = Status.initial(ch)
                    }
                }
            default:
                break
            }
        }
        var state = GameState(events: events, seats: seats, status: status, scene: scene, clues: clues, combat: combat, summary: summary, lastSeq: log.last?.seq ?? 0, maps: maps, activeMap: active)
        state.clocks = clocks
        state.pins = pins
        state.links = links
        state.paused = paused
        state.vote = vote
        return state
    }

    public static func visible(_ log: [GameEvent], viewer: String) -> [GameEvent] {
        if viewer == Seat.kp { return log }
        return log.filter { !$0.isSummary && !$0.isAssistant && $0.vis.canSee(viewer) }
    }

    /// 某座位能看的日志，地图换成玩家能看的版本。原始的地图事件只有 KP 能看到，已经被 visible 挡下。
    public static func withMaps(_ log: [GameEvent], viewer: String, after: Int = 0) -> [GameEvent] {
        let seen = visible(log, viewer: viewer).filter { $0.seq > after }
        if viewer == Seat.kp { return seen }
        let maps = MapFog.party(log, after: after)
        if maps.isEmpty { return seen }
        return (seen + maps).sorted { $0.seq < $1.seq }
    }

    public static func stamp(lastSeq: Int, body: GameEvent, by: String, vis: Visibility? = nil, ts: Int64 = Int64(Date().timeIntervalSince1970 * 1000), id: String = CocChars.newId()) -> GameEvent {
        body.stamped(id: id, seq: lastSeq + 1, ts: ts, by: by, vis: vis ?? body.vis)
    }
}

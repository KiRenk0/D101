import Foundation

/// 故事里的时间，从第 1 天清晨算起的总时数。
public struct TimeBody: Codable, Equatable, Sendable {
    /// 过去之后的总时数
    public var hours: Int
    /// 接上了战役里之前的时间
    public var continued: Bool
    public var note: String

    public init(hours: Int, continued: Bool = false, note: String = "") {
        self.hours = hours; self.continued = continued; self.note = note
    }

    enum CodingKeys: String, CodingKey { case hours, continued, note }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hours = try c.decode(Int.self, forKey: .hours)
        continued = try c.decodeIfPresent(Bool.self, forKey: .continued) ?? false
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(hours, forKey: .hours)
        if continued { try c.encode(true, forKey: .continued) }
        try c.encode(note, forKey: .note)
    }
}

/// 区域里的一个地点。
public struct RegionPlace: Codable, Equatable, Sendable, Identifiable, Carried {
    public var id: String
    public var name: String
    public var note: String
    /// 玩家还不知道
    public var hidden: Bool
    public var game: String?

    public init(id: String, name: String, note: String = "", hidden: Bool = false, game: String? = nil) {
        self.id = id; self.name = name; self.note = note; self.hidden = hidden; self.game = game
    }

    enum CodingKeys: String, CodingKey { case id, name, note, hidden, game }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        hidden = try c.decodeIfPresent(Bool.self, forKey: .hidden) ?? false
        game = try c.decodeIfPresent(String.self, forKey: .game)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(note, forKey: .note)
        if hidden { try c.encode(true, forKey: .hidden) }
        try c.encodeIfPresent(game, forKey: .game)
    }
}

/// 两地之间的路，来回相同。
public struct RegionRoute: Codable, Equatable, Sendable, Identifiable, Carried {
    public var id: String
    public var from: String
    public var to: String
    /// 走完要几个小时
    public var hours: Int
    /// 0 安全到 3 危险
    public var risk: Int
    /// 遭遇时抽哪张随机表；没有时按内置的遭遇类型
    public var table: String?
    public var hidden: Bool
    public var game: String?

    public init(id: String, from: String, to: String, hours: Int, risk: Int, table: String? = nil, hidden: Bool = false, game: String? = nil) {
        self.id = id; self.from = from; self.to = to; self.hours = hours; self.risk = risk
        self.table = table; self.hidden = hidden; self.game = game
    }

    enum CodingKeys: String, CodingKey { case id, from, to, hours, risk, table, hidden, game }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        from = try c.decode(String.self, forKey: .from)
        to = try c.decode(String.self, forKey: .to)
        hours = try c.decode(Int.self, forKey: .hours)
        risk = try c.decodeIfPresent(Int.self, forKey: .risk) ?? 0
        table = try c.decodeIfPresent(String.self, forKey: .table)
        hidden = try c.decodeIfPresent(Bool.self, forKey: .hidden) ?? false
        game = try c.decodeIfPresent(String.self, forKey: .game)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(from, forKey: .from)
        try c.encode(to, forKey: .to)
        try c.encode(hours, forKey: .hours)
        try c.encode(risk, forKey: .risk)
        try c.encodeIfPresent(table, forKey: .table)
        if hidden { try c.encode(true, forKey: .hidden) }
        try c.encodeIfPresent(game, forKey: .game)
    }

    /// 从这条路的一头走到另一头；不经过 place 时为空
    public func other(_ place: String) -> String? { from == place ? to : (to == place ? from : nil) }
    public func joins(_ a: String, _ b: String) -> Bool { (from == a && to == b) || (from == b && to == a) }
}

public struct PlaceBody: Codable, Equatable, Sendable {
    public var item: RegionPlace
    public var removed: Bool

    public init(item: RegionPlace, removed: Bool = false) {
        self.item = item; self.removed = removed
    }

    enum CodingKeys: String, CodingKey { case item, removed }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        item = try c.decode(RegionPlace.self, forKey: .item)
        removed = try c.decodeIfPresent(Bool.self, forKey: .removed) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(item, forKey: .item)
        if removed { try c.encode(true, forKey: .removed) }
    }
}

public struct RouteBody: Codable, Equatable, Sendable {
    public var item: RegionRoute
    public var removed: Bool

    public init(item: RegionRoute, removed: Bool = false) {
        self.item = item; self.removed = removed
    }

    enum CodingKeys: String, CodingKey { case item, removed }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        item = try c.decode(RegionRoute.self, forKey: .item)
        removed = try c.decodeIfPresent(Bool.self, forKey: .removed) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(item, forKey: .item)
        if removed { try c.encode(true, forKey: .removed) }
    }
}

/// 全队到了哪个地点。
public struct TravelBody: Codable, Equatable, Sendable {
    public var placeId: String
    public var note: String

    public init(placeId: String, note: String = "") {
        self.placeId = placeId; self.note = note
    }

    enum CodingKeys: String, CodingKey { case placeId, note }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        placeId = try c.decode(String.self, forKey: .placeId)
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
    }
}

/// 要花很多天的事：训练、制作、打听、零工。
public struct Project: Codable, Equatable, Sendable, Identifiable, Carried {
    public var id: String
    /// 角色卡编号
    public var who: String
    public var name: String
    public var need: Int
    public var done: Int
    /// COC7：练成后给哪项技能加成长标记
    public var skill: String?
    public var game: String?

    public init(id: String, who: String, name: String, need: Int, done: Int = 0, skill: String? = nil, game: String? = nil) {
        self.id = id; self.who = who; self.name = name; self.need = need; self.done = done
        self.skill = skill; self.game = game
    }

    public var finished: Bool { done >= need }
}

/// 某名角色用掉了几天空闲时间，可能同时推进一件长期的事。
public struct DowntimeBody: Codable, Equatable, Sendable {
    public var seatId: String
    /// 用到哪个时刻为止，同一段时间不能再用一次
    public var until: Int
    /// need 为 0 表示不再继续
    public var item: Project?
    public var note: String

    public init(seatId: String, until: Int, item: Project? = nil, note: String = "") {
        self.seatId = seatId; self.until = until; self.item = item; self.note = note
    }

    enum CodingKeys: String, CodingKey { case seatId, until, item, note }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seatId = try c.decode(String.self, forKey: .seatId)
        until = try c.decode(Int.self, forKey: .until)
        item = try c.decodeIfPresent(Project.self, forKey: .item)
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
    }
}

/// 能回去的地方。
public struct HomeBase: Codable, Equatable, Sendable, Identifiable, Carried {
    public var id: String
    public var name: String
    /// 在哪个地点；空表示没有说明
    public var place: String
    public var note: String
    /// 住在这里的同伴和来客
    public var people: [String]
    public var items: [BagItem]
    public var game: String?

    public init(id: String, name: String, place: String = "", note: String = "", people: [String] = [], items: [BagItem] = [], game: String? = nil) {
        self.id = id; self.name = name; self.place = place; self.note = note
        self.people = people; self.items = items; self.game = game
    }

    enum CodingKeys: String, CodingKey { case id, name, place, note, people, items, game }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        place = try c.decodeIfPresent(String.self, forKey: .place) ?? ""
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        people = try c.decodeIfPresent([String].self, forKey: .people) ?? []
        items = try c.decodeIfPresent([BagItem].self, forKey: .items) ?? []
        game = try c.decodeIfPresent(String.self, forKey: .game)
    }
}

public struct BaseBody: Codable, Equatable, Sendable {
    public var item: HomeBase
    public var removed: Bool
    public var note: String

    public init(item: HomeBase, removed: Bool = false, note: String = "") {
        self.item = item; self.removed = removed; self.note = note
    }

    enum CodingKeys: String, CodingKey { case item, removed, note }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        item = try c.decode(HomeBase.self, forKey: .item)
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

/// 战役里的时间。
public struct CampaignTime: Codable, Equatable, Sendable {
    public var hours: Int
    /// 出自哪个故事
    public var game: String?

    public init(hours: Int, game: String? = nil) {
        self.hours = hours; self.game = game
    }
}

public enum Journey {
    public static let dayHours = 24
    public static let maxHours = 24 * 3650
    private static let parts = ["清晨", "上午", "下午", "傍晚", "夜里", "深夜"]
    /// 自写的遭遇类型，多数不是战斗
    public static let encounters = [
        "赶路的人，可以搭话", "天气变了，影响行程", "听到一条消息", "路被挡住，要想办法",
        "遇见认识的人", "发现不寻常的东西", "有人在跟踪或观察", "危险就在前面",
    ]

    public static func day(_ hours: Int) -> Int { hours / dayHours + 1 }
    public static func clock(_ hours: Int) -> String { "第 \(day(hours)) 天\(parts[hours % dayHours / 4])" }

    public static func span(_ hours: Int) -> String {
        let days = hours / dayHours, rest = hours % dayHours
        if days > 0 { return rest == 0 ? "\(days) 天" : "\(days) 天 \(rest) 小时" }
        return "\(hours) 小时"
    }

    public static func risk(_ risk: Int) -> String {
        switch risk {
        case ...0: return "安全"
        case 1: return "有些风险"
        case 2: return "危险"
        default: return "非常危险"
        }
    }

    /// 还有几天空闲时间可以用。
    public static func freeDays(_ s: GameState, _ seatId: String) -> Int {
        max(0, (s.hours - (s.spent[seatId] ?? 0)) / dayHours)
    }

    /// 最省时间的走法；到不了时为空。一样久时走风险小的。
    /// - Returns: 依次经过的路，和到达的地点
    public static func way(_ routes: [RegionRoute], from: String, to: String) -> [(route: RegionRoute, to: String)]? {
        var best: [String: (Int, Int)] = [from: (0, 0)]
        var via: [String: (route: RegionRoute, from: String)] = [:]
        var open = [from]
        func far(_ id: String) -> (Int, Int) { best[id] ?? (Int.max, Int.max) }
        while !open.isEmpty {
            var at = open[0]
            for x in open.dropFirst() where far(x) < far(at) || (far(x) == far(at) && x < at) { at = x }
            open.removeAll { $0 == at }
            if at == to { break }
            let here = far(at)
            for r in routes {
                guard let next = r.other(at) else { continue }
                let cost = (here.0 + r.hours, here.1 + r.risk)
                if let old = best[next], old <= cost { continue }
                best[next] = cost
                via[next] = (route: r, from: at)
                if !open.contains(next) { open.append(next) }
            }
        }
        if best[to] == nil { return nil }
        var out: [(route: RegionRoute, to: String)] = []
        var x = to
        while x != from {
            guard let step = via[x] else { return nil }
            out.append((route: step.route, to: x))
            x = step.from
        }
        out.reverse()
        return out
    }

    /// COC7 养伤。轻伤每天恢复 1 点；重伤每满一周做一次体质检定，成功恢复 1D3，极难成功恢复 2D3。
    static func heal(_ c: Character, _ s: Status, days: Int, rng: Rng) throws -> (set: StatusPatch, note: String) {
        let top = c.derived.hpMax
        if s.life == .dead { return (StatusPatch(), "已经死亡") }
        if s.life == .dying { return (StatusPatch(), "伤势尚未稳定，无法靠休养恢复") }
        let con = c.attrs.CON
        var hp = s.hp
        var major = s.majorWound
        var rolls: [String] = []
        if !major {
            hp = min(top, hp + days)
        } else {
            var left = days
            var week = 1
            while week <= days / 7 && major {
                let r = Rules.check(skill: con, rng: rng)
                let gain = r.success ? try Dice.roll(r.level >= .extreme ? "2D3" : "1D3", rng: rng).total : 0
                hp = min(top, hp + gain)
                left -= 7
                rolls.append("第 \(week) 周体质 \(r.roll.value)/\(con)，\(gain > 0 ? "恢复 \(gain)" : "没有好转")")
                // 恢复到一半以上或极难成功，就不再算重伤
                if r.success && (r.level >= .extreme || hp * 2 >= top) { major = false }
                week += 1
            }
            // 重伤痊愈后，剩下的天数按轻伤每天恢复 1 点
            if !major && left > 0 { hp = min(top, hp + left) }
        }
        var about = ""
        if s.majorWound && !major { about = "，重伤痊愈" } else if s.majorWound && days < 7 { about = "（重伤要满一周才有起色）" }
        let detail = rolls.isEmpty ? "" : "（\(rolls.joined(separator: "；"))）"
        var set = StatusPatch()
        if hp != s.hp { set.hp = hp }
        if major != s.majorWound { set.majorWound = major }
        if s.life == .unconscious && hp > 0 { set.life = .ok }
        if s.mp < c.derived.mpMax { set.mp = c.derived.mpMax }
        return (set, "休养 \(days) 天，生命 \(s.hp) → \(hp)\(about)\(detail)")
    }
}

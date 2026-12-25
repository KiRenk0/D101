import Foundation

public enum RuleSystem: String, Codable, CaseIterable, CodingKeyRepresentable, Equatable, Hashable, Sendable {
    case coc7
    case dnd5e
    case cpred
    case custom
}

public enum RestKind: String, Codable, Equatable, Sendable {
    case none
    case short
    case long
}

public struct RpgResource: Codable, Equatable, Sendable {
    public var name: String
    public var cur: Int
    public var max: Int
    public var rest: RestKind

    public init(name: String, cur: Int = 0, max: Int = 0, rest: RestKind = .none) {
        self.name = name; self.cur = cur; self.max = max; self.rest = rest
    }

    enum CodingKeys: String, CodingKey { case name, cur, max, rest }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        cur = try c.decodeIfPresent(Int.self, forKey: .cur) ?? 0
        max = try c.decodeIfPresent(Int.self, forKey: .max) ?? 0
        rest = try c.decodeIfPresent(RestKind.self, forKey: .rest) ?? .none
    }
}

public struct RpgSheet: Codable, Equatable, Sendable {
    public var origin: String
    public var level: Int
    public var stats: [String: Int]
    public var skills: [String: Int]
    public var saves: [String]
    public var armor: Int
    public var headArmor: Int
    public var resources: [RpgResource]
    public var features: String
    public var skillOrder: [String]

    public init(
        origin: String = "", level: Int = 1, stats: [String: Int] = [:], skills: [String: Int] = [:],
        saves: [String] = [], armor: Int = 0, headArmor: Int = 0, resources: [RpgResource] = [],
        features: String = "", skillOrder: [String] = []
    ) {
        self.origin = origin; self.level = level; self.stats = stats; self.skills = skills
        self.saves = saves; self.armor = armor; self.headArmor = headArmor
        self.resources = resources; self.features = features; self.skillOrder = skillOrder
    }

    public static func == (lhs: RpgSheet, rhs: RpgSheet) -> Bool {
        lhs.origin == rhs.origin && lhs.level == rhs.level && lhs.stats == rhs.stats
            && lhs.skills == rhs.skills && lhs.saves == rhs.saves && lhs.armor == rhs.armor
            && lhs.headArmor == rhs.headArmor && lhs.resources == rhs.resources && lhs.features == rhs.features
    }

    enum CodingKeys: String, CodingKey {
        case origin, level, stats, skills, saves, armor, headArmor, resources, features
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        origin = try c.decodeIfPresent(String.self, forKey: .origin) ?? ""
        level = try c.decodeIfPresent(Int.self, forKey: .level) ?? 1
        stats = try c.decodeIfPresent([String: Int].self, forKey: .stats) ?? [:]
        skills = try c.decodeIfPresent([String: Int].self, forKey: .skills) ?? [:]
        saves = try c.decodeIfPresent([String].self, forKey: .saves) ?? []
        armor = try c.decodeIfPresent(Int.self, forKey: .armor) ?? 0
        headArmor = try c.decodeIfPresent(Int.self, forKey: .headArmor) ?? 0
        resources = try c.decodeIfPresent([RpgResource].self, forKey: .resources) ?? []
        features = try c.decodeIfPresent(String.self, forKey: .features) ?? ""
        skillOrder = []
    }

    func valid() -> Bool {
        func num(_ v: Int) -> Bool { (-999...999).contains(v) }
        func mapOk(_ m: [String: Int]) -> Bool { m.count <= 300 && m.allSatisfy { (1...60).contains($0.key.count) && num($0.value) } }
        return origin.count <= 60 && (0...99).contains(level) && mapOk(stats) && mapOk(skills)
            && saves.count <= 30 && saves.allSatisfy { $0.count <= 30 } && num(armor) && num(headArmor)
            && resources.count <= 50 && resources.allSatisfy { (1...40).contains($0.name.count) && (0...9999).contains($0.cur) && (0...9999).contains($0.max) }
            && features.count <= 20000
    }
}

public struct RpgState: Codable, Equatable, Sendable {
    public var resources: [String: Int]
    public var tempHp: Int
    public var deathFails: Int
    public var deathSuccesses: Int
    public var armorLost: Int
    public var headArmorLost: Int

    public init(
        resources: [String: Int] = [:], tempHp: Int = 0, deathFails: Int = 0,
        deathSuccesses: Int = 0, armorLost: Int = 0, headArmorLost: Int = 0
    ) {
        self.resources = resources; self.tempHp = tempHp; self.deathFails = deathFails
        self.deathSuccesses = deathSuccesses; self.armorLost = armorLost; self.headArmorLost = headArmorLost
    }

    enum CodingKeys: String, CodingKey {
        case resources, tempHp, deathFails, deathSuccesses, armorLost, headArmorLost
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        resources = try c.decodeIfPresent([String: Int].self, forKey: .resources) ?? [:]
        tempHp = try c.decodeIfPresent(Int.self, forKey: .tempHp) ?? 0
        deathFails = try c.decodeIfPresent(Int.self, forKey: .deathFails) ?? 0
        deathSuccesses = try c.decodeIfPresent(Int.self, forKey: .deathSuccesses) ?? 0
        armorLost = try c.decodeIfPresent(Int.self, forKey: .armorLost) ?? 0
        headArmorLost = try c.decodeIfPresent(Int.self, forKey: .headArmorLost) ?? 0
    }
}

public enum Compare: String, Codable, Equatable, Sendable {
    case ge, gt, le, lt
}

public enum Outcome: String, Codable, Equatable, Sendable {
    case none, fumble, fail, success, critical
}

public struct TestResult: Codable, Equatable, Sendable {
    public let dice: String
    public let rolls: [Int]
    public let kept: Int
    public let modifier: Int
    public let parts: String
    public let total: Int
    public let target: Int?
    public let compare: Compare
    public let outcome: Outcome
    public let mode: Int

    public init(
        dice: String, rolls: [Int], kept: Int, modifier: Int, parts: String, total: Int,
        target: Int? = nil, compare: Compare = .ge, outcome: Outcome = .none, mode: Int = 0
    ) {
        self.dice = dice; self.rolls = rolls; self.kept = kept; self.modifier = modifier
        self.parts = parts; self.total = total; self.target = target; self.compare = compare
        self.outcome = outcome; self.mode = mode
    }

    enum CodingKeys: String, CodingKey {
        case dice, rolls, kept, modifier, parts, total, target, compare, outcome, mode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dice = try c.decode(String.self, forKey: .dice)
        rolls = try c.decode([Int].self, forKey: .rolls)
        kept = try c.decode(Int.self, forKey: .kept)
        modifier = try c.decode(Int.self, forKey: .modifier)
        parts = try c.decodeIfPresent(String.self, forKey: .parts) ?? ""
        total = try c.decode(Int.self, forKey: .total)
        target = try c.decodeIfPresent(Int.self, forKey: .target)
        compare = try c.decodeIfPresent(Compare.self, forKey: .compare) ?? .ge
        outcome = try c.decodeIfPresent(Outcome.self, forKey: .outcome) ?? .none
        mode = try c.decodeIfPresent(Int.self, forKey: .mode) ?? 0
    }

    public var success: Bool { outcome == .success || outcome == .critical }
}

// MARK: - 规则表

public struct RpgSkill: Codable, Equatable, Sendable {
    public let stat: String
    public let cost: Int
    enum CodingKeys: String, CodingKey { case stat, cost }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        stat = try c.decode(String.self, forKey: .stat)
        cost = try c.decodeIfPresent(Int.self, forKey: .cost) ?? 1
    }
}

public struct ClassResource: Codable, Equatable, Sendable {
    public let name: String
    public let rest: RestKind
    public let steps: [[Int]]?
    public let from: Int
    public let perLevel: Int
    public let stat: String?

    enum CodingKeys: String, CodingKey { case name, rest, steps, from, perLevel, stat }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        rest = try c.decodeIfPresent(RestKind.self, forKey: .rest) ?? .none
        steps = try c.decodeIfPresent([[Int]].self, forKey: .steps)
        from = try c.decodeIfPresent(Int.self, forKey: .from) ?? 1
        perLevel = try c.decodeIfPresent(Int.self, forKey: .perLevel) ?? 0
        stat = try c.decodeIfPresent(String.self, forKey: .stat)
    }
}

public struct RpgClass: Codable, Equatable, Sendable {
    public let name: String
    public let ability: String
    public let note: String
    public let hd: Int
    public let saves: [String]
    public let order: [String]
    public let pick: Int
    public let skills: [String]
    public let weapons: [String]
    public let armor: String
    public let shield: Bool
    public let caster: String?
    public let castStat: String?
    public let unarmored: String?
    public let resources: [ClassResource]
    public let asi: [Int]

    enum CodingKeys: String, CodingKey {
        case name, ability, note, hd, saves, order, pick, skills, weapons, armor, shield
        case caster, castStat, unarmored, resources, asi
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        ability = try c.decodeIfPresent(String.self, forKey: .ability) ?? ""
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        hd = try c.decodeIfPresent(Int.self, forKey: .hd) ?? 8
        saves = try c.decodeIfPresent([String].self, forKey: .saves) ?? []
        order = try c.decodeIfPresent([String].self, forKey: .order) ?? []
        pick = try c.decodeIfPresent(Int.self, forKey: .pick) ?? 0
        skills = try c.decodeIfPresent([String].self, forKey: .skills) ?? []
        weapons = try c.decodeIfPresent([String].self, forKey: .weapons) ?? []
        armor = try c.decodeIfPresent(String.self, forKey: .armor) ?? "无甲"
        shield = try c.decodeIfPresent(Bool.self, forKey: .shield) ?? false
        caster = try c.decodeIfPresent(String.self, forKey: .caster)
        castStat = try c.decodeIfPresent(String.self, forKey: .castStat)
        unarmored = try c.decodeIfPresent(String.self, forKey: .unarmored)
        resources = try c.decodeIfPresent([ClassResource].self, forKey: .resources) ?? []
        asi = try c.decodeIfPresent([Int].self, forKey: .asi) ?? [4, 8, 12, 16, 19]
    }
}

public struct RpgOrigin: Codable, Equatable, Sendable {
    public let name: String
    public let bonus: [String: Int]
    public let free: Int
    public let freeSkills: Int
    public let skills: [String]
    public let speed: Int
    public let hpPerLevel: Int
    public let note: String

    enum CodingKeys: String, CodingKey {
        case name, bonus, free, freeSkills, skills, speed, hpPerLevel, note
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        bonus = try c.decodeIfPresent([String: Int].self, forKey: .bonus) ?? [:]
        free = try c.decodeIfPresent(Int.self, forKey: .free) ?? 0
        freeSkills = try c.decodeIfPresent(Int.self, forKey: .freeSkills) ?? 0
        skills = try c.decodeIfPresent([String].self, forKey: .skills) ?? []
        speed = try c.decodeIfPresent(Int.self, forKey: .speed) ?? 0
        hpPerLevel = try c.decodeIfPresent(Int.self, forKey: .hpPerLevel) ?? 0
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
    }
}

public struct RpgWeapon: Codable, Equatable, Sendable {
    public let name: String
    public let skill: String
    public let damage: String
    public let range: String

    enum CodingKeys: String, CodingKey { case name, skill, damage, range }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        skill = try c.decode(String.self, forKey: .skill)
        damage = try c.decode(String.self, forKey: .damage)
        range = try c.decodeIfPresent(String.self, forKey: .range) ?? ""
    }
}

public struct RpgArmor: Codable, Equatable, Sendable {
    public let name: String
    public let value: Int
    public let cap: Int?
}

public struct RpgSystem: Codable, Equatable, Sendable {
    public let name: String
    public let short: String
    public let gm: String
    public let pc: String
    public let levelName: String
    public let className: String
    public let originName: String
    public let stats: [String]
    public let skills: [String: RpgSkill]
    public let aliases: [String: String]
    public let classes: [RpgClass]
    public let origins: [RpgOrigin]
    public let weapons: [RpgWeapon]
    public let armors: [RpgArmor]
    public let scores: [Int]
    public let slots: [[Int]]
    public let required: [String]
    public let statPoints: Int
    public let statMin: Int
    public let statMax: Int
    public let skillPoints: Int
    public let skillMax: Int
    public var skillOrder: [String]

    public static func == (lhs: RpgSystem, rhs: RpgSystem) -> Bool {
        lhs.name == rhs.name && lhs.short == rhs.short && lhs.gm == rhs.gm && lhs.pc == rhs.pc
            && lhs.levelName == rhs.levelName && lhs.className == rhs.className
            && lhs.originName == rhs.originName && lhs.stats == rhs.stats && lhs.skills == rhs.skills
            && lhs.aliases == rhs.aliases && lhs.classes == rhs.classes && lhs.origins == rhs.origins
            && lhs.weapons == rhs.weapons && lhs.armors == rhs.armors && lhs.scores == rhs.scores
            && lhs.slots == rhs.slots && lhs.required == rhs.required
            && lhs.statPoints == rhs.statPoints && lhs.statMin == rhs.statMin
            && lhs.statMax == rhs.statMax && lhs.skillPoints == rhs.skillPoints
            && lhs.skillMax == rhs.skillMax
    }

    enum CodingKeys: String, CodingKey {
        case name, short, gm, pc, levelName, className, originName, stats, skills, aliases
        case classes, origins, weapons, armors, scores, slots, required
        case statPoints, statMin, statMax, skillPoints, skillMax
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        short = try c.decode(String.self, forKey: .short)
        gm = try c.decode(String.self, forKey: .gm)
        pc = try c.decode(String.self, forKey: .pc)
        levelName = try c.decode(String.self, forKey: .levelName)
        className = try c.decode(String.self, forKey: .className)
        originName = try c.decode(String.self, forKey: .originName)
        stats = try c.decode([String].self, forKey: .stats)
        skills = try c.decode([String: RpgSkill].self, forKey: .skills)
        aliases = try c.decode([String: String].self, forKey: .aliases)
        classes = try c.decode([RpgClass].self, forKey: .classes)
        origins = try c.decode([RpgOrigin].self, forKey: .origins)
        weapons = try c.decode([RpgWeapon].self, forKey: .weapons)
        armors = try c.decode([RpgArmor].self, forKey: .armors)
        scores = try c.decodeIfPresent([Int].self, forKey: .scores) ?? []
        slots = try c.decodeIfPresent([[Int]].self, forKey: .slots) ?? []
        required = try c.decodeIfPresent([String].self, forKey: .required) ?? []
        statPoints = try c.decodeIfPresent(Int.self, forKey: .statPoints) ?? 0
        statMin = try c.decodeIfPresent(Int.self, forKey: .statMin) ?? 0
        statMax = try c.decodeIfPresent(Int.self, forKey: .statMax) ?? 0
        skillPoints = try c.decodeIfPresent(Int.self, forKey: .skillPoints) ?? 0
        skillMax = try c.decodeIfPresent(Int.self, forKey: .skillMax) ?? 0
        skillOrder = []
    }

    public func job(_ name: String) -> RpgClass? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return classes.first { $0.name == n }
    }

    public func origin(_ name: String) -> RpgOrigin? {
        origins.first { $0.name == name }
    }

    private static let all: [String: RpgSystem] = {
        do {
            let raw = GameData.data("systems.json")
            var decoded = try JsonCodec.decode([String: RpgSystem].self, from: raw)
            if let ordered = try? OrderedJson.parse(raw) {
                for key in decoded.keys {
                    decoded[key]?.skillOrder = ordered[key]?["skills"]?.objectKeys ?? []
                }
            }
            return decoded
        } catch {
            fatalError("读取内嵌 systems.json 失败：\(error)")
        }
    }()

    public static func of(_ s: RuleSystem) -> RpgSystem {
        all[s.rawValue]!
    }

    public static func label(_ s: RuleSystem) -> String {
        s == .coc7 ? "克苏鲁的呼唤 第七版" : of(s).name
    }

    public static func shortLabel(_ s: RuleSystem) -> String {
        s == .coc7 ? "COC7" : of(s).short
    }

    public static func pc(_ s: RuleSystem) -> String {
        s == .coc7 ? "调查员" : of(s).pc
    }
}

public struct RpgSpec: Codable, Equatable, Sendable {
    public var system: RuleSystem
    public var name: String
    public var job: String
    public var origin: String
    public var level: Int
    public var stats: [String: Int]
    public var skills: [String: Int]
    public var weapons: [String]
    public var armor: String
    public var shield: Bool
    public var skillOrder: [String]

    public init(
        system: RuleSystem = .coc7, name: String = "", job: String = "", origin: String = "",
        level: Int = 1, stats: [String: Int] = [:], skills: [String: Int] = [:],
        weapons: [String] = [], armor: String = "", shield: Bool = false, skillOrder: [String] = []
    ) {
        self.system = system; self.name = name; self.job = job; self.origin = origin
        self.level = level; self.stats = stats; self.skills = skills
        self.weapons = weapons; self.armor = armor; self.shield = shield; self.skillOrder = skillOrder
    }

    public static func == (lhs: RpgSpec, rhs: RpgSpec) -> Bool {
        lhs.system == rhs.system && lhs.name == rhs.name && lhs.job == rhs.job
            && lhs.origin == rhs.origin && lhs.level == rhs.level && lhs.stats == rhs.stats
            && lhs.skills == rhs.skills && lhs.weapons == rhs.weapons && lhs.armor == rhs.armor
            && lhs.shield == rhs.shield
    }

    enum CodingKeys: String, CodingKey {
        case system, name
        case job = "class"
        case origin, level, stats, skills, weapons, armor, shield
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        system = try c.decodeIfPresent(RuleSystem.self, forKey: .system) ?? .coc7
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        job = try c.decodeIfPresent(String.self, forKey: .job) ?? ""
        origin = try c.decodeIfPresent(String.self, forKey: .origin) ?? ""
        level = try c.decodeIfPresent(Int.self, forKey: .level) ?? 1
        stats = try c.decodeIfPresent([String: Int].self, forKey: .stats) ?? [:]
        skills = try c.decodeIfPresent([String: Int].self, forKey: .skills) ?? [:]
        weapons = try c.decodeIfPresent([String].self, forKey: .weapons) ?? []
        armor = try c.decodeIfPresent(String.self, forKey: .armor) ?? ""
        shield = try c.decodeIfPresent(Bool.self, forKey: .shield) ?? false
        skillOrder = []
    }
}

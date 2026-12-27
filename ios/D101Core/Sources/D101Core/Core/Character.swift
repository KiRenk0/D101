import Foundation

public enum CardSource: String, Codable, Equatable, Sendable {
    case manual
    case ai
    case xlsx
    case text
    case tavern
    case document
    case sample
}

public enum Sanity: String, Codable, Equatable, Sendable {
    case ok
    case temporary
    case indefinite
    case permanent
}

public struct Weapon: Codable, Equatable, Sendable {
    public var name: String
    public var skill: String
    public var damage: String
    public var range: String
    public var attacks: String
    public var ammo: String
    public var malfunction: String

    public init(
        name: String = "", skill: String = Skills.brawl, damage: String = "",
        range: String = "", attacks: String = "1", ammo: String = "", malfunction: String = ""
    ) {
        self.name = name; self.skill = skill; self.damage = damage
        self.range = range; self.attacks = attacks; self.ammo = ammo; self.malfunction = malfunction
    }

    enum CodingKeys: String, CodingKey { case name, skill, damage, range, attacks, ammo, malfunction }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        skill = try c.decodeIfPresent(String.self, forKey: .skill) ?? Skills.brawl
        damage = try c.decodeIfPresent(String.self, forKey: .damage) ?? ""
        range = try c.decodeIfPresent(String.self, forKey: .range) ?? ""
        attacks = try c.decodeIfPresent(String.self, forKey: .attacks) ?? "1"
        ammo = try c.decodeIfPresent(String.self, forKey: .ammo) ?? ""
        malfunction = try c.decodeIfPresent(String.self, forKey: .malfunction) ?? ""
    }
}

public struct Character: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var playerName: String
    public var occupation: String
    public var age: Int
    public var gender: String
    public var residence: String
    public var birthplace: String
    public var era: String
    public var attrs: Attrs
    public var luck: Int
    public var hp: Int
    public var mp: Int
    public var san: Int
    public var hpMax: Int?
    public var mpMax: Int?
    public var skills: [String: Int]
    public var weapons: [Weapon]
    public var items: [String]
    public var cash: String
    public var backstory: String
    public var avatar: String?
    public var source: CardSource
    public var system: RuleSystem
    public var rpg: RpgSheet?
    public var settled: [SettledGame]?
    /// 文字表达不了的物品细节；没有时为空，读取请用 held
    public var bag: [BagItem]?
    /// 用户填写的负重上限；为空时按规则计算
    public var carryMax: Double?
    /// 立场与心事；没有填写时为空。只有本人和 KP 看得到
    public var persona: Persona?

    public var held: [BagItem] { Backpack.of(items, bag) }

    public init(
        id: String, name: String, playerName: String = "", occupation: String = "",
        age: Int = 25, gender: String = "", residence: String = "", birthplace: String = "",
        era: String = "1920s", attrs: Attrs = Attrs(), luck: Int = 50,
        hp: Int = 0, mp: Int = 0, san: Int = 0, hpMax: Int? = nil, mpMax: Int? = nil,
        skills: [String: Int] = [:], weapons: [Weapon] = [], items: [String] = [],
        cash: String = "", backstory: String = "", avatar: String? = nil,
        source: CardSource = .manual, system: RuleSystem = .coc7,
        rpg: RpgSheet? = nil, settled: [SettledGame]? = nil,
        bag: [BagItem]? = nil, carryMax: Double? = nil, persona: Persona? = nil
    ) {
        self.id = id; self.name = name; self.playerName = playerName; self.occupation = occupation
        self.age = age; self.gender = gender; self.residence = residence; self.birthplace = birthplace
        self.era = era; self.attrs = attrs; self.luck = luck
        self.hp = hp; self.mp = mp; self.san = san; self.hpMax = hpMax; self.mpMax = mpMax
        self.skills = skills; self.weapons = weapons; self.items = items
        self.cash = cash; self.backstory = backstory; self.avatar = avatar
        self.source = source; self.system = system; self.rpg = rpg; self.settled = settled
        self.bag = bag; self.carryMax = carryMax; self.persona = persona
    }

    enum CodingKeys: String, CodingKey {
        case id, name, playerName, occupation, age, gender, residence, birthplace, era
        case attrs, luck, hp, mp, san, hpMax, mpMax, skills, weapons, items, cash
        case backstory, avatar, source, system, rpg, settled, bag, carryMax, persona
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        playerName = try c.decodeIfPresent(String.self, forKey: .playerName) ?? ""
        occupation = try c.decodeIfPresent(String.self, forKey: .occupation) ?? ""
        age = try c.decodeIfPresent(Int.self, forKey: .age) ?? 25
        gender = try c.decodeIfPresent(String.self, forKey: .gender) ?? ""
        residence = try c.decodeIfPresent(String.self, forKey: .residence) ?? ""
        birthplace = try c.decodeIfPresent(String.self, forKey: .birthplace) ?? ""
        era = try c.decodeIfPresent(String.self, forKey: .era) ?? "1920s"
        attrs = try c.decodeIfPresent(Attrs.self, forKey: .attrs) ?? Attrs()
        luck = try c.decodeIfPresent(Int.self, forKey: .luck) ?? 50
        hp = try c.decodeIfPresent(Int.self, forKey: .hp) ?? 0
        mp = try c.decodeIfPresent(Int.self, forKey: .mp) ?? 0
        san = try c.decodeIfPresent(Int.self, forKey: .san) ?? 0
        hpMax = try c.decodeIfPresent(Int.self, forKey: .hpMax)
        mpMax = try c.decodeIfPresent(Int.self, forKey: .mpMax)
        skills = try c.decodeIfPresent([String: Int].self, forKey: .skills) ?? [:]
        weapons = try c.decodeIfPresent([Weapon].self, forKey: .weapons) ?? []
        items = try c.decodeIfPresent([String].self, forKey: .items) ?? []
        cash = try c.decodeIfPresent(String.self, forKey: .cash) ?? ""
        backstory = try c.decodeIfPresent(String.self, forKey: .backstory) ?? ""
        avatar = try c.decodeIfPresent(String.self, forKey: .avatar)
        source = try c.decodeIfPresent(CardSource.self, forKey: .source) ?? .manual
        system = try c.decodeIfPresent(RuleSystem.self, forKey: .system) ?? .coc7
        rpg = try c.decodeIfPresent(RpgSheet.self, forKey: .rpg)
        settled = try c.decodeIfPresent([SettledGame].self, forKey: .settled)
        bag = try c.decodeIfPresent([BagItem].self, forKey: .bag)
        carryMax = try c.decodeIfPresent(Double.self, forKey: .carryMax)
        persona = try c.decodeIfPresent(Persona.self, forKey: .persona)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(playerName, forKey: .playerName)
        try c.encode(occupation, forKey: .occupation)
        try c.encode(age, forKey: .age)
        try c.encode(gender, forKey: .gender)
        try c.encode(residence, forKey: .residence)
        try c.encode(birthplace, forKey: .birthplace)
        try c.encode(era, forKey: .era)
        try c.encode(attrs, forKey: .attrs)
        try c.encode(luck, forKey: .luck)
        try c.encode(hp, forKey: .hp)
        try c.encode(mp, forKey: .mp)
        try c.encode(san, forKey: .san)
        try c.encodeIfPresent(hpMax, forKey: .hpMax)
        try c.encodeIfPresent(mpMax, forKey: .mpMax)
        try c.encode(skills, forKey: .skills)
        try c.encode(weapons, forKey: .weapons)
        try c.encode(items, forKey: .items)
        try c.encode(cash, forKey: .cash)
        try c.encode(backstory, forKey: .backstory)
        try c.encodeIfPresent(avatar, forKey: .avatar)
        try c.encode(source, forKey: .source)
        if system != .coc7 { try c.encode(system, forKey: .system) }
        try c.encodeIfPresent(rpg, forKey: .rpg)
        try c.encodeIfPresent(settled, forKey: .settled)
        try c.encodeIfPresent(bag, forKey: .bag)
        try c.encodeIfPresent(carryMax, forKey: .carryMax)
        try c.encodeIfPresent(persona, forKey: .persona)
    }

    public var sanMax: Int { max(0, 99 - (skills[Skills.mythos] ?? 0)) }

    public var derived: Derived {
        let d = Rules.derive(attrs, age: age)
        return Derived(hpMax: hpMax ?? d.hpMax, mpMax: mpMax ?? d.mpMax, sanStart: d.sanStart, mov: d.mov, build: d.build, db: d.db, sanMax: sanMax)
    }

    public func validated() throws -> Character {
        func need(_ ok: Bool, _ what: String) throws {
            if !ok { throw CocError("角色卡的\(what)不合要求") }
        }
        func score(_ v: Int?) -> Bool {
            guard let v else { return true }
            return (0...999).contains(v)
        }
        try need((1...100).contains(id.count), "编号")
        try need((1...60).contains(name.count), "姓名")
        try need(playerName.count <= 60 && occupation.count <= 60 && gender.count <= 20 && residence.count <= 100 && birthplace.count <= 100 && era.count <= 30, "基本信息")
        try need((1...999).contains(age), "年龄")
        try need(Attr.allCases.allSatisfy { score(attrs[$0]) }, "属性")
        try need(score(luck) && score(hp) && score(mp) && score(san) && score(hpMax) && score(mpMax), "当前状态")
        try need(skills.count <= 300 && skills.allSatisfy { (1...60).contains($0.key.count) && score($0.value) }, "技能")
        try need(
            weapons.count <= 30 && weapons.allSatisfy {
                $0.name.count <= 60 && $0.skill.count <= 40 && $0.damage.count <= 60 && $0.range.count <= 30 && $0.attacks.count <= 20 && $0.ammo.count <= 20 && $0.malfunction.count <= 10
            },
            "武器"
        )
        try need(items.count <= 100 && items.allSatisfy { $0.count <= 200 } && cash.count <= 200, "物品")
        try need((bag.map { Backpack.valid($0) } ?? true) && (carryMax.map { (0...99999).contains($0) } ?? true), "物品")
        try need(backstory.count <= 20000, "背景")
        try need(persona?.valid ?? true, "立场")
        if system == .coc7 {
            try need(rpg == nil, "规则数据")
        } else {
            try need(rpg != nil && (hpMax ?? 0) > 0 && rpg!.valid(), "规则数据")
        }
        try need((avatar?.count ?? 0) <= 400_000, "头像")
        try need(settled == nil || (settled!.count <= SettledGame.keep && settled!.allSatisfy { (1...100).contains($0.game.count) && ($0.lines?.count ?? 0) <= 500 }), "结算记录")
        return self
    }

    public static func create(name: String, attrs: Attrs = Attrs(), age: Int = 25, skills: [String: Int] = [:]) -> Character {
        let d = Rules.derive(attrs, age: age)
        var c = Character(id: CocChars.newId(), name: name, age: age, attrs: attrs, hp: d.hpMax, mp: d.mpMax, skills: skills)
        c.san = min(d.sanStart, c.sanMax)
        return c
    }
}

public struct Status: Codable, Equatable, Sendable {
    public var hp: Int
    public var mp: Int
    public var san: Int
    public var luck: Int
    public var majorWound: Bool
    public var life: LifeState
    public var sanity: Sanity
    public var dayStartSan: Int
    public var sanLostToday: Int
    public var conditions: [String]
    public var conditionRounds: [String: Int]?
    public var ammo: [String: Int]?
    public var skills: [String: Int]
    public var ticked: [String]
    public var items: [String]
    public var rpg: RpgState?
    /// 同 Character.bag
    public var bag: [BagItem]?

    public var held: [BagItem] { Backpack.of(items, bag) }

    public init(
        hp: Int, mp: Int, san: Int, luck: Int,
        majorWound: Bool = false, life: LifeState = .ok, sanity: Sanity = .ok,
        dayStartSan: Int = 0, sanLostToday: Int = 0,
        conditions: [String] = [], conditionRounds: [String: Int]? = nil, ammo: [String: Int]? = nil,
        skills: [String: Int] = [:], ticked: [String] = [], items: [String] = [], rpg: RpgState? = nil,
        bag: [BagItem]? = nil
    ) {
        self.hp = hp; self.mp = mp; self.san = san; self.luck = luck
        self.majorWound = majorWound; self.life = life; self.sanity = sanity
        self.dayStartSan = dayStartSan; self.sanLostToday = sanLostToday
        self.conditions = conditions; self.conditionRounds = conditionRounds; self.ammo = ammo
        self.skills = skills; self.ticked = ticked; self.items = items; self.rpg = rpg
        self.bag = bag
    }

    enum CodingKeys: String, CodingKey {
        case hp, mp, san, luck, majorWound, life, sanity, dayStartSan, sanLostToday
        case conditions, conditionRounds, ammo, skills, ticked, items, rpg, bag
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hp = try c.decode(Int.self, forKey: .hp)
        mp = try c.decode(Int.self, forKey: .mp)
        san = try c.decode(Int.self, forKey: .san)
        luck = try c.decode(Int.self, forKey: .luck)
        majorWound = try c.decodeIfPresent(Bool.self, forKey: .majorWound) ?? false
        life = try c.decodeIfPresent(LifeState.self, forKey: .life) ?? .ok
        sanity = try c.decodeIfPresent(Sanity.self, forKey: .sanity) ?? .ok
        dayStartSan = try c.decodeIfPresent(Int.self, forKey: .dayStartSan) ?? 0
        sanLostToday = try c.decodeIfPresent(Int.self, forKey: .sanLostToday) ?? 0
        conditions = try c.decodeIfPresent([String].self, forKey: .conditions) ?? []
        conditionRounds = try c.decodeIfPresent([String: Int].self, forKey: .conditionRounds)
        ammo = try c.decodeIfPresent([String: Int].self, forKey: .ammo)
        skills = try c.decodeIfPresent([String: Int].self, forKey: .skills) ?? [:]
        ticked = try c.decodeIfPresent([String].self, forKey: .ticked) ?? []
        items = try c.decodeIfPresent([String].self, forKey: .items) ?? []
        rpg = try c.decodeIfPresent(RpgState.self, forKey: .rpg)
        bag = try c.decodeIfPresent([BagItem].self, forKey: .bag)
    }

    public static func formatCondition(_ name: String, rounds: [String: Int]?) -> String {
        let r = rounds?[name] ?? 0
        return r > 0 ? "\(name)（剩 \(r) 轮）" : name
    }

    private static func sameRounds(_ a: [String: Int]?, _ b: [String: Int]?) -> Bool {
        let na = a ?? [:]
        let nb = b ?? [:]
        return na == nb
    }

    public static func initial(_ c: Character) -> Status {
        Status(
            hp: c.hp, mp: c.mp, san: c.san, luck: c.luck,
            majorWound: c.system == .cpred && c.hp > 0 && c.hp * 2 < c.derived.hpMax,
            life: (c.system != .coc7 && c.hp == 0) ? .unconscious : .ok,
            dayStartSan: c.san,
            items: c.items,
            rpg: c.rpg.map { r in
                var res: [String: Int] = [:]
                for x in r.resources { res[x.name] = x.cur }
                return RpgState(resources: res)
            },
            bag: c.bag
        )
    }

    public static func diff(_ c: Character, before: Status, after: Status, reason: String = "") -> (StatusPatch, String)? {
        var patch = StatusPatch()
        var parts: [String] = []
        let coc = c.rpg == nil
        let cp = c.system == .cpred

        func sanityName(_ s: Sanity) -> String {
            switch s {
            case .ok: return "正常"
            case .temporary: return "临时疯狂"
            case .indefinite: return "不定期疯狂"
            case .permanent: return "永久疯狂"
            }
        }
        func lifeName(_ l: LifeState) -> String {
            switch l {
            case .ok: return "正常"
            case .unconscious: return "昏迷"
            case .dying: return "濒死"
            case .dead: return "死亡"
            }
        }

        let hp = max(0, min(999, after.hp))
        if hp != before.hp {
            patch.hp = hp
            parts.append("生命 \(before.hp) → \(hp)")
        }
        if coc {
            let mp = max(0, min(999, after.mp))
            let san = max(0, min(99, after.san))
            let luck = max(0, min(99, after.luck))
            if mp != before.mp { patch.mp = mp; parts.append("魔法 \(before.mp) → \(mp)") }
            if san != before.san { patch.san = san; parts.append("理智 \(before.san) → \(san)") }
            if luck != before.luck { patch.luck = luck; parts.append("幸运 \(before.luck) → \(luck)") }
            if after.sanity != before.sanity {
                patch.sanity = after.sanity
                parts.append("神智 \(sanityName(before.sanity)) → \(sanityName(after.sanity))")
            }
        } else if cp {
            let luck = max(0, min(99, after.luck))
            if luck != before.luck { patch.luck = luck; parts.append("幸运 \(before.luck) → \(luck)") }
        }
        if (coc || cp) && after.majorWound != before.majorWound {
            patch.majorWound = after.majorWound
            parts.append(after.majorWound ? "标记重伤" : "解除重伤")
        }
        if after.life != before.life {
            patch.life = after.life
            parts.append("状态 \(lifeName(before.life)) → \(lifeName(after.life))")
        }
        if before.conditions != after.conditions || !sameRounds(before.conditionRounds, after.conditionRounds) {
            let condSet = Set(after.conditions)
            let cleaned = after.conditionRounds?.filter { condSet.contains($0.key) && $0.value > 0 }
            let nonEmpty = (cleaned?.isEmpty == false) ? cleaned : nil
            patch.conditions = after.conditions
            patch.conditionRounds = nonEmpty ?? (before.conditionRounds == nil ? nil : [:])
            let desc = after.conditions.map { formatCondition($0, rounds: nonEmpty) }.joined(separator: "、")
            parts.append("异常状态：\(desc.isEmpty ? "无" : desc)")
        }
        if before.items != after.items {
            patch.items = after.items
            var added = after.items
            var removed: [String] = []
            for x in before.items {
                if let i = added.firstIndex(of: x) { added.remove(at: i) } else { removed.append(x) }
            }
            if !added.isEmpty { parts.append("获得：\(added.joined(separator: "、"))") }
            if !removed.isEmpty { parts.append("失去：\(removed.joined(separator: "、"))") }
            if added.isEmpty && removed.isEmpty { parts.append("调整物品") }
        }
        if let r = c.rpg {
            let b = before.rpg ?? RpgState()
            let a = after.rpg ?? RpgState()
            let tempHp = max(0, min(999, a.tempHp))
            let armorLost = max(0, min(max(0, r.armor), a.armorLost))
            let headLost = max(0, min(max(0, r.headArmor), a.headArmorLost))
            var res = b.resources
            var resChanged = false
            for def in r.resources {
                let oldV = b.resources[def.name] ?? def.cur
                let newV = max(0, min(max(0, def.max), a.resources[def.name] ?? oldV))
                if newV != oldV {
                    res[def.name] = newV
                    resChanged = true
                    parts.append("\(def.name) \(oldV) → \(newV)")
                }
            }
            if tempHp != b.tempHp { parts.append("临时生命 \(b.tempHp) → \(tempHp)") }
            if armorLost != b.armorLost { parts.append("躯干护甲 \(max(0, r.armor - b.armorLost)) → \(max(0, r.armor - armorLost))") }
            if headLost != b.headArmorLost { parts.append("头部护甲 \(max(0, r.headArmor - b.headArmorLost)) → \(max(0, r.headArmor - headLost))") }
            if resChanged || tempHp != b.tempHp || armorLost != b.armorLost || headLost != b.headArmorLost {
                patch.rpg = RpgState(resources: res, tempHp: tempHp, deathFails: b.deathFails, deathSuccesses: b.deathSuccesses, armorLost: armorLost, headArmorLost: headLost)
            }
        }
        guard !parts.isEmpty else { return nil }
        let why = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        if !why.isEmpty { parts.insert(why, at: 0) }
        return (patch, "（手动修正）\(parts.joined(separator: "；"))")
    }
}

public struct SettledGame: Codable, Equatable, Sendable {
    public static let keep = 20
    public let game: String
    public let status: Status
    public let lines: [GrowthLine]?

    public init(game: String, status: Status, lines: [GrowthLine]? = nil) {
        self.game = game; self.status = status; self.lines = lines
    }
}

public enum ValueKind: String, Codable, Equatable, Sendable {
    case attr, luck, san, skill
}

public struct Resolved: Codable, Equatable, Sendable {
    public let name: String
    public let value: Int
    public let kind: ValueKind
}

public struct GrowthLine: Codable, Equatable, Sendable {
    public let skill: String
    public let roll: Int
    public let before: Int
    public let after: Int
}

public struct Settlement: Codable, Equatable, Sendable {
    public let character: Character
    public let lines: [GrowthLine]
    public let sanGain: Int
}

public struct SettleState: Codable, Equatable, Sendable {
    public let settled: Bool
    public let lines: [GrowthLine]
    public let pending: [String]
    public let changed: Bool
}

public enum Sheet {
    public static func resolve(_ c: Character, raw: String, status: Status? = nil) -> Resolved {
        if let a = Skills.attrOf(raw) {
            if a == "LUCK" { return Resolved(name: "幸运", value: status?.luck ?? c.luck, kind: .luck) }
            if a == "SAN" { return Resolved(name: "理智", value: status?.san ?? c.san, kind: .san) }
            let attr = Attr(rawValue: a) ?? .STR
            return Resolved(name: raw.trimmingCharacters(in: .whitespacesAndNewlines), value: c.attrs[attr], kind: .attr)
        }
        let norm = Skills.normalize(raw)
        let val = status?.skills[norm] ?? c.skills[norm] ?? Skills.base(norm, attrs: c.attrs)
        return Resolved(name: norm, value: val, kind: .skill)
    }

    public static func weaponDamage(_ c: Character, damage: String) -> String {
        Rules.replaceDb(damage, db: c.derived.db)
    }

    private static func distinct(_ list: [String]) -> [String] {
        var seen = Set<String>()
        return list.filter { seen.insert($0).inserted }
    }

    public static func settle(_ start: Character, status s: Status, rng: Rng = Dice.crypto, latest: Character? = nil, game: String = "") -> Settlement {
        let c = (latest?.system == start.system ? latest : nil) ?? start
        let last = game.isEmpty ? nil : c.settled?.first(where: { $0.game == game })
        let old = last?.status
        let from = old ?? Status.initial(start)
        let hpMax = c.derived.hpMax
        let hp: Int
        if s.life == .dead {
            hp = (old?.life == .dead) ? c.hp : 0
        } else {
            let beforeHp = (old == nil || old?.life == .dead) ? from.hp : max(1, from.hp)
            hp = min(hpMax, max(1, merge(c.hp, beforeHp, s.hp, hpMax)))
        }
        func record(_ added: [GrowthLine]) -> [SettledGame]? {
            if game.isEmpty { return c.settled }
            let kept = (c.settled ?? []).filter { $0.game != game }.suffix(SettledGame.keep - 1)
            var nextStatus = s
            nextStatus.ticked = distinct(from.ticked + s.ticked)
            let mergedLines: [GrowthLine]? = added.isEmpty ? last?.lines : ((last?.lines ?? []) + added)
            return Array(kept) + [SettledGame(game: game, status: nextStatus, lines: mergedLines)]
        }
        var base = c
        base.hp = hp
        base.luck = merge(c.luck, from.luck, s.luck, 99)
        let carried = Backpack.write(Backpack.merge(c.held, before: from.held, now: s.held))
        base.items = carried.items
        base.bag = carried.bag
        if let r = c.rpg {
            base.settled = record([])
            if c.system == .cpred { base.luck = r.stats["幸运"] ?? 0 }
            var nextR = r
            nextR.resources = r.resources.map { x in
                var res = x
                if let now = s.rpg?.resources[x.name] {
                    let prev = from.rpg?.resources[x.name] ?? now
                    res.cur = max(0, min(x.max, merge(x.cur, prev, now, x.max)))
                }
                return res
            }
            base.rpg = nextR
            return Settlement(character: base, lines: [], sanGain: 0)
        }
        var skills = c.skills
        let skillKeys = Set(s.skills.keys).union(from.skills.keys)
        for k in skillKeys {
            skills[k] = merge(resolve(c, raw: k).value, resolve(start, raw: k, status: from).value, resolve(start, raw: k, status: s).value, 99)
        }
        let fromTicked = Set(from.ticked)
        var sanGain = 0
        var lines: [GrowthLine] = []
        for skill in s.ticked where !fromTicked.contains(skill) {
            var temp = c
            temp.skills = skills
            let before = resolve(temp, raw: skill).value
            let r = Rules.improveSkill(before, rng: rng)
            sanGain += r.sanGain
            if r.gain > 0 { skills[skill] = r.value }
            lines.append(GrowthLine(skill: skill, roll: r.roll, before: before, after: r.value))
        }
        var next = base
        next.skills = skills
        next.settled = record(lines)
        let san = merge(c.san, from.san, s.san, 99)
        next.mp = next.derived.mpMax
        next.san = min(next.sanMax, san + (san > 0 ? sanGain : 0))
        return Settlement(character: next, lines: lines, sanGain: sanGain)
    }

    public static func settled(_ start: Character, status s: Status, latest: Character?, game: String) -> SettleState {
        let last = (!game.isEmpty && latest?.system == start.system) ? latest?.settled?.first(where: { $0.game == game }) : nil
        let doneSet = Set(last?.status.ticked ?? [])
        let pending = s.ticked.filter { !doneSet.contains($0) }
        var changed = (last == nil || !pending.isEmpty)
        if !changed, let latest {
            var a = settle(start, status: s, latest: latest, game: game).character
            a.settled = nil
            var b = latest
            b.settled = nil
            changed = (a != b)
        }
        return SettleState(settled: last != nil, lines: last?.lines ?? [], pending: pending, changed: changed)
    }

    private static func merge(_ latest: Int, _ before: Int, _ now: Int, _ maxVal: Int) -> Int {
        if now == before { return latest }
        if latest == before { return now }
        let cap = max(maxVal, max(latest, now))
        return max(0, min(cap, latest + now - before))
    }
}

import Foundation

public enum Attr: String, Codable, CaseIterable, CodingKeyRepresentable, Equatable, Hashable, Sendable {
    case STR, CON, SIZ, DEX, APP, INT, POW, EDU
}

public enum Difficulty: String, Codable, CaseIterable, Equatable, Sendable {
    case regular
    case hard
    case extreme

    public var divisor: Int {
        switch self {
        case .regular: return 1
        case .hard: return 2
        case .extreme: return 5
        }
    }
}

/// 顺序即优劣，比较时直接用 `ordinal`。
public enum Level: String, Codable, CaseIterable, Comparable, Equatable, Sendable {
    case fumble
    case fail
    case regular
    case hard
    case extreme
    case critical

    public var ordinal: Int {
        switch self {
        case .fumble: return 0
        case .fail: return 1
        case .regular: return 2
        case .hard: return 3
        case .extreme: return 4
        case .critical: return 5
        }
    }

    public static func < (lhs: Level, rhs: Level) -> Bool {
        lhs.ordinal < rhs.ordinal
    }
}

public enum LifeState: String, Codable, CaseIterable, Equatable, Sendable {
    case ok
    case unconscious
    case dying
    case dead
}

public struct Attrs: Codable, Equatable, Sendable {
    public var STR: Int
    public var CON: Int
    public var SIZ: Int
    public var DEX: Int
    public var APP: Int
    public var INT: Int
    public var POW: Int
    public var EDU: Int

    public init(
        STR: Int = 50, CON: Int = 50, SIZ: Int = 50, DEX: Int = 50,
        APP: Int = 50, INT: Int = 50, POW: Int = 50, EDU: Int = 50
    ) {
        self.STR = STR; self.CON = CON; self.SIZ = SIZ; self.DEX = DEX
        self.APP = APP; self.INT = INT; self.POW = POW; self.EDU = EDU
    }

    enum CodingKeys: String, CodingKey {
        case STR, CON, SIZ, DEX, APP, INT, POW, EDU
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        STR = try c.decodeIfPresent(Int.self, forKey: .STR) ?? 50
        CON = try c.decodeIfPresent(Int.self, forKey: .CON) ?? 50
        SIZ = try c.decodeIfPresent(Int.self, forKey: .SIZ) ?? 50
        DEX = try c.decodeIfPresent(Int.self, forKey: .DEX) ?? 50
        APP = try c.decodeIfPresent(Int.self, forKey: .APP) ?? 50
        INT = try c.decodeIfPresent(Int.self, forKey: .INT) ?? 50
        POW = try c.decodeIfPresent(Int.self, forKey: .POW) ?? 50
        EDU = try c.decodeIfPresent(Int.self, forKey: .EDU) ?? 50
    }

    public subscript(_ a: Attr) -> Int {
        get {
            switch a {
            case .STR: return STR
            case .CON: return CON
            case .SIZ: return SIZ
            case .DEX: return DEX
            case .APP: return APP
            case .INT: return INT
            case .POW: return POW
            case .EDU: return EDU
            }
        }
        set {
            switch a {
            case .STR: STR = newValue
            case .CON: CON = newValue
            case .SIZ: SIZ = newValue
            case .DEX: DEX = newValue
            case .APP: APP = newValue
            case .INT: INT = newValue
            case .POW: POW = newValue
            case .EDU: EDU = newValue
            }
        }
    }

    public func with(_ a: Attr, _ v: Int) -> Attrs {
        var copy = self
        copy[a] = v
        return copy
    }

    public static func of(_ value: (Attr) -> Int) -> Attrs {
        var a = Attrs()
        for k in Attr.allCases { a[k] = value(k) }
        return a
    }
}

public struct Judgement: Equatable, Sendable {
    public let level: Level
    public let success: Bool
}

public struct CheckResult: Codable, Equatable, Sendable {
    public let roll: PercentileRoll
    public let skill: Int
    public let difficulty: Difficulty
    public let target: Int
    public let level: Level
    public let success: Bool
}

public struct Derived: Codable, Equatable, Sendable {
    public let hpMax: Int
    public let mpMax: Int
    public let sanStart: Int
    public let mov: Int
    public let build: Int
    public let db: String
    public var sanMax: Int?
    public init(hpMax: Int, mpMax: Int, sanStart: Int, mov: Int, build: Int, db: String, sanMax: Int? = nil) {
        self.hpMax = hpMax; self.mpMax = mpMax; self.sanStart = sanStart
        self.mov = mov; self.build = build; self.db = db; self.sanMax = sanMax
    }
}

public struct AgeRule: Codable, Equatable, Sendable {
    public let eduChecks: Int
    public let eduPenalty: Int
    public let appPenalty: Int
    public let deduct: Int
    public let deductFrom: [Attr]
    public let luckTwice: Bool
}

public struct EduRoll: Codable, Equatable, Sendable {
    public let roll: Int
    public let gain: Int
}

public struct AgedAttrs: Codable, Equatable, Sendable {
    public let attrs: Attrs
    public let eduRolls: [EduRoll]
}

public struct SanLoss: Codable, Equatable, Sendable {
    public let success: String
    public let fail: String
}

public struct SanResult: Codable, Equatable, Sendable {
    public let roll: PercentileRoll
    public let success: Bool
    public let fumble: Bool
    public let loss: Int
    public let lossRoll: DiceResult?
    public let before: Int
    public let after: Int
    public let needsIntCheck: Bool
    public let indefinite: Bool
    public let permanent: Bool
}

public struct DamageResult: Codable, Equatable, Sendable {
    public let damage: Int
    public let hp: Int
    public let hpMax: Int
    public let majorWound: Bool
    public let life: LifeState
    public let newMajorWound: Bool
    public let needsConCheck: Bool
}

public struct Improvement: Codable, Equatable, Sendable {
    public let roll: Int
    public let gain: Int
    public let value: Int
    public let sanGain: Int
}

public struct CocDamageResult: Codable, Equatable, Sendable {
    public let total: Int
    public let maxPart: Int
    public let roll: DiceResult?
    public let impaled: Bool
    public let maxed: Bool
}

public struct VolleyResult: Codable, Equatable, Sendable {
    public let check: CheckResult
    public let bullets: Int
    public let normalHits: Int
    public let impaleHits: Int
    public let malfunctioned: Bool
    public let impossible: Bool
}

public struct FirearmResult: Codable, Equatable, Sendable {
    public let volleys: [VolleyResult]
    public let normalHits: Int
    public let impaleHits: Int
    public let ammoUsed: Int
    public let malfunctioned: Bool
}

public struct MadnessResult: Codable, Equatable, Sendable {
    public let symptomRoll: Int
    public let symptom: String
    public let description: String
    public let rounds: Int
}

public struct TickResult: Codable, Equatable, Sendable {
    public let conditions: [String]
    public let rounds: [String: Int]?
    public let expired: [String]
}

public enum Rules {
    public static func name(_ a: Attr) -> String { GameData.rules.attrNames[a.rawValue] ?? a.rawValue }
    public static func name(_ l: Level) -> String { GameData.rules.levelNames[l.rawValue] ?? l.rawValue }
    public static func name(_ d: Difficulty) -> String { GameData.rules.difficultyNames[d.rawValue] ?? d.rawValue }

    // MARK: - 检定

    public static func targetFor(_ skill: Int, _ d: Difficulty) -> Int { skill / d.divisor }

    /// 大失败看“本次需要掷出的目标值”：低于 50 时 96–100，否则仅 100。
    public static func judge(_ roll: Int, skill: Int, difficulty: Difficulty = .regular) -> Judgement {
        let target = targetFor(skill, difficulty)
        if roll == 1 { return Judgement(level: .critical, success: true) }
        if roll == 100 || (roll >= 96 && target < 50) { return Judgement(level: .fumble, success: false) }
        let level: Level
        if roll <= targetFor(skill, .extreme) {
            level = .extreme
        } else if roll <= targetFor(skill, .hard) {
            level = .hard
        } else if roll <= skill {
            level = .regular
        } else {
            level = .fail
        }
        return Judgement(level: level, success: roll <= target)
    }

    public static func check(skill: Int, difficulty: Difficulty = .regular, bonus: Int = 0, rng: Rng = Dice.crypto) -> CheckResult {
        let roll = Dice.percentile(bonus: bonus, rng: rng)
        let j = judge(roll.value, skill: skill, difficulty: difficulty)
        return CheckResult(roll: roll, skill: skill, difficulty: difficulty, target: targetFor(skill, difficulty), level: j.level, success: j.success)
    }

    public static func luckCost(_ r: CheckResult) -> Int? {
        (r.success || r.level == .fumble) ? nil : (r.roll.value - r.target)
    }

    public static func canPush(_ r: CheckResult) -> Bool {
        !r.success && r.level != .fumble
    }

    private static func rank(_ l: Level) -> Int { max(1, l.ordinal) }

    public static func opposed(skillA: Int, a: Level, skillB: Int, b: Level) -> String {
        let ra = rank(a)
        let rb = rank(b)
        if ra != rb { return ra > rb ? "a" : "b" }
        if ra == 1 || skillA == skillB { return "tie" }
        return skillA > skillB ? "a" : "b"
    }

    public static func resolveMelee(attack: Level, defend: Level, dodge: Bool) -> String {
        let a = rank(attack)
        let d = rank(defend)
        if a == 1 && d == 1 { return "none" }
        if a != d { return a > d ? "attacker" : "defender" }
        return dodge ? "defender" : "attacker"
    }

    // MARK: - 衍生值与年龄

    public static func damageBonus(str: Int, siz: Int) -> (db: String, build: Int) {
        let t = str + siz
        if t <= 64 { return ("-2", -2) }
        if t <= 84 { return ("-1", -1) }
        if t <= 124 { return ("0", 0) }
        if t <= 164 { return ("1D4", 1) }
        let n = max(1, Int(ceil(Double(t - 204) / 80.0)) + 1)
        return ("\(n)D6", n + 1)
    }

    public static func derive(_ a: Attrs, age: Int) -> Derived {
        var mov: Int
        if a.STR < a.SIZ && a.DEX < a.SIZ {
            mov = 7
        } else if a.STR > a.SIZ && a.DEX > a.SIZ {
            mov = 9
        } else {
            mov = 8
        }
        if age >= 40 { mov -= min(5, age / 10 - 3) }
        let (db, build) = damageBonus(str: a.STR, siz: a.SIZ)
        return Derived(hpMax: (a.CON + a.SIZ) / 10, mpMax: a.POW / 5, sanStart: a.POW, mov: mov, build: build, db: db)
    }

    public static func ageRule(_ age: Int) throws -> AgeRule {
        func row(_ checks: Int, _ deduct: Int, _ app: Int) -> AgeRule {
            AgeRule(eduChecks: checks, eduPenalty: 0, appPenalty: app, deduct: deduct, deductFrom: deduct > 0 ? [.STR, .CON, .DEX] : [], luckTwice: false)
        }
        if age < 15 || age > 89 { throw CocError("调查员年龄须在 15–89 岁之间") }
        if age < 20 { return AgeRule(eduChecks: 0, eduPenalty: 5, appPenalty: 0, deduct: 5, deductFrom: [.STR, .SIZ], luckTwice: true) }
        if age < 40 { return row(1, 0, 0) }
        if age < 50 { return row(2, 5, 5) }
        if age < 60 { return row(3, 10, 10) }
        if age < 70 { return row(4, 20, 15) }
        if age < 80 { return row(4, 40, 20) }
        return row(4, 80, 25)
    }

    public static func applyAge(_ start: Attrs, age: Int, split: [Attr: Int], rng: Rng = Dice.crypto) throws -> AgedAttrs {
        let rule = try ageRule(age)
        var attrs = start
        var used = 0
        for k in Attr.allCases {
            let v = split[k] ?? 0
            if v == 0 { continue }
            if v < 0 || !rule.deductFrom.contains(k) {
                throw CocError("该年龄段不能从\(name(k))扣点")
            }
            if attrs[k] - v < 1 {
                throw CocError("\(name(k))扣减后不能低于 1")
            }
            attrs[k] -= v
            used += v
        }
        if used != rule.deduct {
            throw CocError("该年龄段共需扣减 \(rule.deduct) 点，当前分配了 \(used) 点")
        }
        attrs.APP = max(1, attrs.APP - rule.appPenalty)
        attrs.EDU = max(1, attrs.EDU - rule.eduPenalty)
        var rolls: [EduRoll] = []
        for _ in 0..<rule.eduChecks {
            let roll = rng(100)
            let before = attrs.EDU
            if roll > before { attrs.EDU = min(99, before + rng(10)) }
            rolls.append(EduRoll(roll: roll, gain: attrs.EDU - before))
        }
        return AgedAttrs(attrs: attrs, eduRolls: rolls)
    }

    // MARK: - 理智

    private static let sanLossRx = Rx.make("[\(CocChars.wsClass)]*([^/／]+)[/／]([^/／]+)[\(CocChars.wsClass)]*")

    public static func parseSanLoss(_ expr: String) throws -> SanLoss {
        guard let m = Rx.firstMatch(sanLossRx, expr),
              Rx.range(m, in: expr) == (expr.startIndex..<expr.endIndex),
              let a = Rx.group(m, 1, in: expr),
              let b = Rx.group(m, 2, in: expr) else {
            throw CocError("理智损失格式应为“成功/失败”，例如 1/1D6，收到：\(expr)")
        }
        _ = try Dice.range(a)
        _ = try Dice.range(b)
        return SanLoss(success: a.trimmingCharacters(in: .whitespacesAndNewlines), fail: b.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public static func sanCheck(san: Int, dayStartSan: Int, lostToday: Int, loss: String, bonus: Int = 0, rng: Rng = Dice.crypto) throws -> SanResult {
        let parsed = try parseSanLoss(loss)
        let roll = Dice.percentile(bonus: bonus, rng: rng)
        let j = judge(roll.value, skill: san)
        let fumble = j.level == .fumble
        let lossRoll: DiceResult? = fumble ? nil : try Dice.roll(j.success ? parsed.success : parsed.fail, rng: rng)
        let rawAmount: Int
        if let lr = lossRoll {
            rawAmount = lr.total
        } else {
            rawAmount = try Dice.range(parsed.fail).max
        }
        let amount = min(san, max(0, rawAmount))
        let after = san - amount
        return SanResult(
            roll: roll,
            success: j.success,
            fumble: fumble,
            loss: amount,
            lossRoll: lossRoll,
            before: san,
            after: after,
            needsIntCheck: amount >= 5 && after > 0,
            indefinite: amount > 0 && after > 0 && lostToday + amount >= max(1, dayStartSan / 5),
            permanent: after == 0
        )
    }

    // MARK: - 伤害与成长

    public static func applyDamage(hp: Int, hpMax: Int, majorWound: Bool, damage: Int, armor: Int = 0) -> DamageResult {
        let dmg = max(0, damage - max(0, armor))
        let fresh = dmg > 0 && dmg * 2 >= hpMax
        let major = majorWound || fresh
        let left = max(0, hp - dmg)
        let life: LifeState
        if dmg > hpMax {
            life = .dead
        } else if left > 0 {
            life = .ok
        } else if major {
            life = .dying
        } else {
            life = .unconscious
        }
        return DamageResult(damage: dmg, hp: left, hpMax: hpMax, majorWound: major, life: life, newMajorWound: fresh, needsConCheck: fresh && life == .ok)
    }

    public static func improveSkill(_ value: Int, rng: Rng = Dice.crypto) -> Improvement {
        let roll = rng(100)
        let gain = (roll > value || roll > 95) ? rng(10) : 0
        let next = value + gain
        let sanGain = (value < 90 && next >= 90) ? (rng(6) + rng(6)) : 0
        return Improvement(roll: roll, gain: gain, value: next, sanGain: sanGain)
    }

    // MARK: - 战斗、枪械、疯狂与限时状态

    private static let halfDbRx = Rx.make("([+\\-])?[\(CocChars.wsClass)]*(?:1/2|½|半)[\(CocChars.wsClass)]*(?:DB|伤害加值)", options: [.caseInsensitive])
    private static let fullDbRx = Rx.make("([+\\-])?[\(CocChars.wsClass)]*(?:DB|伤害加值)", options: [.caseInsensitive])
    private static let leadingIntRx = Rx.make("^[\(CocChars.wsClass)]*(\\d+)")
    private static let condColonRx = Rx.make("^(.+?)[\(CocChars.wsClass)]*[:：][\(CocChars.wsClass)]*(\\d+)[\(CocChars.wsClass)]*$")
    private static let condParenRx = Rx.make("^(.+?)[\(CocChars.wsClass)]*[（(][\(CocChars.wsClass)]*(?:剩[\(CocChars.wsClass)]*)?(\\d+)[\(CocChars.wsClass)]*轮[\(CocChars.wsClass)]*[）)][\(CocChars.wsClass)]*$")
    private static let impaleWordRx = Rx.make("枪|炮|弓|弩|箭|刀|匕首|剑|矛|斧|刺|叉|钉|锯")
    private static let simpleDiceRx = Rx.make("^(\\d+)D(\\d+)$", options: [.caseInsensitive])

    public static func enemyInjury(hp: Int, hpMax: Int) -> String {
        if hp <= 0 { return "已倒下" }
        if hpMax <= 0 || hp >= hpMax { return "未受伤" }
        if hp * 2 > hpMax { return "轻伤" }
        if hp * 4 > hpMax { return "重伤" }
        return "濒死"
    }

    public static func halfDb(_ db: String) -> String {
        let s = Dice.normalize(db)
        if s == "-2" || s == "-1" { return "-1" }
        if s == "0" { return "0" }
        if s == "1D4" { return "1D2" }
        if s == "1D6" { return "1D3" }
        if let m = Rx.firstMatch(simpleDiceRx, s), Rx.range(m, in: s) == (s.startIndex..<s.endIndex),
           Rx.group(m, 2, in: s) == "6", let n = Int(Rx.group(m, 1, in: s) ?? "") {
            return n % 2 == 0 ? "\(n / 2)D6" : "\(n)D3"
        }
        return s
    }

    public static func parseWeaponInt(_ raw: String?, fallback: Int = 0) -> Int {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return fallback }
        guard let m = Rx.firstMatch(leadingIntRx, raw), let g = Rx.group(m, 1, in: raw), let v = Int(g) else { return fallback }
        return v
    }

    public static func isImpaling(_ w: Weapon) -> Bool {
        if w.skill.hasPrefix("射击:") || w.skill == "格斗:剑" || w.skill == "格斗:斧" || w.skill == "格斗:矛" || w.skill == "格斗:链锯" {
            return true
        }
        if w.skill == "格斗:斗殴" || w.skill == "格斗:鞭" || w.skill == "格斗:连枷" || w.skill == "格斗:绞索" {
            return false
        }
        return Rx.contains(impaleWordRx, w.name)
    }

    public static func replaceDb(_ expr: String, db: String) -> String {
        let half = halfDb(db)
        let s1 = Rx.replace(halfDbRx, in: expr) { m, src in
            if half == "0" { return "" }
            let sign = Rx.group(m, 1, in: src) ?? ""
            return "\(sign)(\(half))"
        }
        let s2 = Rx.replace(fullDbRx, in: s1) { m, src in
            if db == "0" { return "" }
            let sign = Rx.group(m, 1, in: src) ?? ""
            return "\(sign)(\(db))"
        }.trimmingCharacters(in: .whitespacesAndNewlines)
        return s2.isEmpty ? "0" : s2
    }

    private static func stripDb(_ expr: String) -> String {
        let s1 = Rx.replace(halfDbRx, in: expr, with: "")
        var s = Rx.replace(fullDbRx, in: s1, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasSuffix("+") || s.hasSuffix("-") {
            s.removeLast()
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return s.isEmpty ? "0" : s
    }

    public static func cocDamage(_ expr: String, db: String, extreme: Bool, impale: Bool, rng: Rng = Dice.crypto) throws -> CocDamageResult {
        let fullExpr = replaceDb(expr, db: db)
        if !extreme {
            let r = try Dice.roll(fullExpr, rng: rng)
            return CocDamageResult(total: max(0, r.total), maxPart: 0, roll: r, impaled: false, maxed: false)
        }
        let maxPart = max(0, try Dice.range(fullExpr).max)
        if !impale {
            return CocDamageResult(total: maxPart, maxPart: maxPart, roll: nil, impaled: false, maxed: true)
        }
        let extra = try Dice.roll(stripDb(expr), rng: rng)
        return CocDamageResult(total: max(0, maxPart + extra.total), maxPart: maxPart, roll: extra, impaled: true, maxed: true)
    }

    public static func cocFirearm(skill: Int, difficulty: Difficulty, bonus: Int, malfunction: Int, mode: String, shots: Int, rng: Rng = Dice.crypto) -> FirearmResult {
        let malThreshold = malfunction > 0 ? malfunction : 100
        let count = max(1, shots)
        var volleys: [VolleyResult] = []
        var normalTotal = 0
        var impaleTotal = 0
        var ammoUsed = 0
        var mal = false

        func rollOne(_ diff: Difficulty, _ effBonus: Int) -> (CheckResult, Bool) {
            let clamped = max(-2, min(2, effBonus))
            let roll = Dice.percentile(bonus: clamped, rng: rng)
            let j = judge(roll.value, skill: skill, difficulty: diff)
            let hitMal = roll.value >= malThreshold
            let level: Level = hitMal ? (j.level == .fumble ? .fumble : .fail) : j.level
            return (CheckResult(roll: roll, skill: skill, difficulty: diff, target: targetFor(skill, diff), level: level, success: !hitMal && j.success), hitMal)
        }

        if mode == "multi" {
            for _ in 0..<count {
                let (c, hitMal) = rollOne(difficulty, bonus - 1)
                ammoUsed += 1
                let imp = (c.success && (c.level == .extreme || c.level == .critical)) ? 1 : 0
                let nor = (c.success && imp == 0) ? 1 : 0
                normalTotal += nor
                impaleTotal += imp
                volleys.append(VolleyResult(check: c, bullets: 1, normalHits: nor, impaleHits: imp, malfunctioned: hitMal, impossible: false))
                if hitMal { mal = true; break }
            }
            return FirearmResult(volleys: volleys, normalHits: normalTotal, impaleHits: impaleTotal, ammoUsed: ammoUsed, malfunctioned: mal)
        }

        if mode == "auto" {
            let volleySize = max(3, skill / 10)
            var left = count
            var i = 0
            let allDiffs = Difficulty.allCases
            while left > 0 {
                let bullets = min(volleySize, left)
                left -= bullets
                ammoUsed += bullets
                let eff = bonus - i
                i += 1
                let diffSteps = eff < -2 ? (-2 - eff) : 0
                let curIdx = allDiffs.firstIndex(of: difficulty) ?? 0
                let targetDiffIdx = curIdx + diffSteps
                if targetDiffIdx >= allDiffs.count {
                    let impossibleCheck = CheckResult(roll: PercentileRoll(value: 0, units: 0, tens: [], bonus: 0), skill: skill, difficulty: .extreme, target: targetFor(skill, .extreme), level: .fail, success: false)
                    volleys.append(VolleyResult(check: impossibleCheck, bullets: bullets, normalHits: 0, impaleHits: 0, malfunctioned: false, impossible: true))
                    continue
                }
                let effDiff = allDiffs[targetDiffIdx]
                let effBonus = eff < -2 ? -2 : eff
                let (c, hitMal) = rollOne(effDiff, effBonus)
                let half = max(1, bullets / 2)
                var imp = 0
                var nor = 0
                if c.success {
                    if c.level == .extreme || c.level == .critical {
                        imp = half
                        nor = bullets - half
                    } else {
                        nor = half
                    }
                }
                normalTotal += nor
                impaleTotal += imp
                volleys.append(VolleyResult(check: c, bullets: bullets, normalHits: nor, impaleHits: imp, malfunctioned: hitMal, impossible: false))
                if hitMal { mal = true; break }
            }
            return FirearmResult(volleys: volleys, normalHits: normalTotal, impaleHits: impaleTotal, ammoUsed: ammoUsed, malfunctioned: mal)
        }

        let (c, hitMal) = rollOne(difficulty, bonus)
        let imp = (c.success && (c.level == .extreme || c.level == .critical)) ? 1 : 0
        let nor = (c.success && imp == 0) ? 1 : 0
        volleys.append(VolleyResult(check: c, bullets: 1, normalHits: nor, impaleHits: imp, malfunctioned: hitMal, impossible: false))
        return FirearmResult(volleys: volleys, normalHits: nor, impaleHits: imp, ammoUsed: 1, malfunctioned: hitMal)
    }

    public static func rollMadness(rng: Rng = Dice.crypto) -> MadnessResult {
        let table = GameData.rules.madnessSymptoms
        let sRoll = rng(max(1, table.count))
        let sym = table.isEmpty ? MadnessSymptom(name: "失控", desc: "陷入短暂的疯狂状态。") : table[max(0, min(table.count - 1, sRoll - 1))]
        let rounds = rng(10)
        return MadnessResult(symptomRoll: sRoll, symptom: sym.name, description: sym.desc, rounds: rounds)
    }

    public static func tickConditions(_ conditions: [String], rounds: [String: Int]?) -> TickResult {
        guard let rounds, !rounds.isEmpty else {
            return TickResult(conditions: conditions, rounds: nil, expired: [])
        }
        var nextRounds: [String: Int] = [:]
        var expired: [String] = []
        var expiredSet = Set<String>()
        for (k, v) in rounds.sorted(by: { $0.key < $1.key }) {
            if v <= 1 {
                expired.append(k)
                expiredSet.insert(k)
            } else {
                nextRounds[k] = v - 1
            }
        }
        let nextCond = conditions.filter { !expiredSet.contains($0) }
        return TickResult(conditions: nextCond, rounds: nextRounds.isEmpty ? nil : nextRounds, expired: expired)
    }

    public static func parseCondition(_ raw: String) -> (String, Int?) {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let m = Rx.firstMatch(condColonRx, s), Rx.range(m, in: s) == (s.startIndex..<s.endIndex),
           let name = Rx.group(m, 1, in: s), let numStr = Rx.group(m, 2, in: s), let r = Int(numStr), r > 0 {
            return (name.trimmingCharacters(in: .whitespacesAndNewlines), r)
        }
        if let m = Rx.firstMatch(condParenRx, s), Rx.range(m, in: s) == (s.startIndex..<s.endIndex),
           let name = Rx.group(m, 1, in: s), let numStr = Rx.group(m, 2, in: s), let r = Int(numStr), r > 0 {
            return (name.trimmingCharacters(in: .whitespacesAndNewlines), r)
        }
        return (s, nil)
    }
}

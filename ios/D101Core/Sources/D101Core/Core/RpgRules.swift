import Foundation

public struct RpgValue: Codable, Equatable, Sendable {
    public let name: String
    public let modifier: Int
    public let parts: String
}

public struct HurtOptions: Codable, Equatable, Sendable {
    public var head: Bool
    public var ignoreArmor: Bool
    public var halfArmor: Bool
    public var critical: Bool
    public var reduce: Int

    public init(head: Bool = false, ignoreArmor: Bool = false, halfArmor: Bool = false, critical: Bool = false, reduce: Int = 0) {
        self.head = head; self.ignoreArmor = ignoreArmor; self.halfArmor = halfArmor
        self.critical = critical; self.reduce = reduce
    }

    enum CodingKeys: String, CodingKey { case head, ignoreArmor, halfArmor, critical, reduce }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        head = try c.decodeIfPresent(Bool.self, forKey: .head) ?? false
        ignoreArmor = try c.decodeIfPresent(Bool.self, forKey: .ignoreArmor) ?? false
        halfArmor = try c.decodeIfPresent(Bool.self, forKey: .halfArmor) ?? false
        critical = try c.decodeIfPresent(Bool.self, forKey: .critical) ?? false
        reduce = try c.decodeIfPresent(Int.self, forKey: .reduce) ?? 0
    }
}

public struct RpgChange: Codable, Equatable, Sendable {
    public let set: StatusPatch
    public let note: String
    public let taken: Int

    public init(set: StatusPatch, note: String, taken: Int = 0) {
        self.set = set; self.note = note; self.taken = taken
    }
}

public enum RpgRules {
    public static let hitDice = "生命骰"
    public static let humanity = "人性"

    private static let spacesRx = Rx.make("[\(CocChars.wsClass)]+")
    private static let tailRx = Rx.make("(?:检定|鉴定)$")
    private static let weaponSkillRx = Rx.make("^(.*?)([+\\-][0-9]+)?$")
    private static let dicePartRx = Rx.make("([0-9]*)[dD]([0-9]+)")

    public static func signed(_ n: Int) -> String { n >= 0 ? "+\(n)" : "\(n)" }

    /// D&D 属性调整值（向下取整）。
    public static func mod(_ score: Int) -> Int {
        let diff = score - 10
        return diff >= 0 ? diff / 2 : (diff - 1) / 2
    }

    public static func proficiency(_ level: Int) -> Int {
        2 + (max(1, min(20, level)) - 1) / 4
    }

    private static func compact(_ s: String) -> String {
        Rx.replace(spacesRx, in: Dice.halfWidth(s), with: "")
    }

    private static func data(_ c: Character) throws -> RpgSheet {
        guard let r = c.rpg else { throw CocError("\(c.name)的角色卡没有这套规则的数据") }
        return r
    }

    public static func canonical(_ s: RuleSystem, _ raw: String) -> String {
        let trimmed = compact(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        let n = Rx.replace(tailRx, in: trimmed, with: "")
        if s == .custom { return n }
        return RpgSystem.of(s).aliases[n.uppercased()] ?? n
    }

    public static func woundPenalty(_ c: Character, _ s: Status?) -> Int {
        guard c.system == .cpred, let s else { return 0 }
        if s.life == .dying { return -4 }
        return s.majorWound ? -2 : 0
    }

    public static func resolve(_ c: Character, _ raw: String, status: Status? = nil) throws -> RpgValue {
        let r = try data(c)
        let name = canonical(c.system, raw)
        if c.system == .custom {
            let v = r.skills[name] ?? r.stats[name]
            return RpgValue(name: name, modifier: v ?? 0, parts: v == nil ? "卡上没有这一项，按 0 计算" : "\(name)\(v!)")
        }
        let def = RpgSystem.of(c.system)
        var skill = def.skills[name]
        if c.system == .dnd5e {
            let prof = proficiency(r.level)
            func of(_ stat: String) -> Int { mod(r.stats[stat] ?? 10) }
            if name == "先攻" {
                let m = of("敏捷")
                return RpgValue(name: name, modifier: m, parts: "敏捷\(signed(m))")
            }
            if name.hasSuffix("豁免") {
                let stat = canonical(c.system, String(name.dropLast(2)))
                if !def.stats.contains(stat) {
                    throw CocError("豁免要写明属性，如“敏捷豁免”，收到：\(raw)")
                }
                let trained = r.saves.contains(stat)
                let m = of(stat)
                return RpgValue(name: "\(stat)豁免", modifier: m + (trained ? prof : 0), parts: "\(stat)\(signed(m))\(trained ? " 熟练+\(prof)" : "")")
            }
            if def.stats.contains(name) {
                let m = of(name)
                return RpgValue(name: name, modifier: m, parts: "\(name)\(signed(m))")
            }
            let mult = r.skills[name] ?? 0
            let extra = mult > 0 ? "\(mult > 1 ? "专精" : "熟练")+\(prof * mult)" : ""
            if let sk = skill {
                let m = of(sk.stat)
                return RpgValue(name: name, modifier: m + prof * mult, parts: "\(sk.stat)\(signed(m))\(extra.isEmpty ? "" : " \(extra)")")
            }
            if r.skills[name] != nil {
                return RpgValue(name: name, modifier: prof * mult, parts: extra)
            }
        } else {
            let wound = woundPenalty(c, status)
            let end = wound < 0 ? " 伤势\(wound)" : ""
            if def.stats.contains(name) {
                let sv = r.stats[name] ?? 0
                return RpgValue(name: name, modifier: sv + wound, parts: "\(name)\(sv)\(end)")
            }
            let group = String(name.prefix(while: { $0 != ":" }))
            skill = skill ?? def.skills[group]
            if skill != nil || r.skills[name] != nil {
                let statVal = skill.map { r.stats[$0.stat] ?? 0 } ?? 0
                let level = r.skills[name] ?? 0
                let statPart = skill.map { "\($0.stat)\(statVal) " } ?? ""
                return RpgValue(name: name, modifier: statVal + level + wound, parts: "\(statPart)\(name)\(level)\(end)")
            }
        }
        let skillList = def.skillOrder.isEmpty ? def.skills.keys.sorted() : def.skillOrder
        throw CocError("没有“\(raw)”这一项。属性有：\(def.stats.joined(separator: "、"))；技能有：\(skillList.joined(separator: "、"))")
    }

    // MARK: - 检定

    private static func judge(_ total: Int, target: Int?, how: Compare) -> Outcome {
        guard let target else { return .none }
        let ok: Bool
        switch how {
        case .ge: ok = total >= target
        case .gt: ok = total > target
        case .le: ok = total <= target
        case .lt: ok = total < target
        }
        return ok ? .success : .fail
    }

    public static func d20(modifier: Int, parts: String, target: Int?, mode: Int = 0, attack: Bool = false, rng: Rng = Dice.crypto) -> TestResult {
        let rolls = (0..<(mode == 0 ? 1 : 2)).map { _ in rng(20) }
        let kept = mode < 0 ? rolls.min()! : rolls.max()!
        let outcome: Outcome
        if attack && kept == 20 {
            outcome = .critical
        } else if attack && kept == 1 {
            outcome = .fumble
        } else {
            outcome = judge(kept + modifier, target: target, how: .ge)
        }
        return TestResult(dice: "1D20", rolls: rolls, kept: kept, modifier: modifier, parts: parts, total: kept + modifier, target: target, compare: .ge, outcome: outcome, mode: max(-1, min(1, mode)))
    }

    public static func d10(modifier: Int, parts: String, target: Int?, rng: Rng = Dice.crypto) -> TestResult {
        let first = rng(10)
        let rolls = (first == 10 || first == 1) ? [first, rng(10)] : [first]
        let kept: Int
        if first == 10 {
            kept = first + rolls[1]
        } else if first == 1 {
            kept = first - rolls[1]
        } else {
            kept = first
        }
        return TestResult(dice: "1D10", rolls: rolls, kept: kept, modifier: modifier, parts: parts, total: kept + modifier, target: target, compare: .gt, outcome: judge(kept + modifier, target: target, how: .gt))
    }

    public static func free(dice: String, value: Int, parts: String, modifier: Int, target: Int?, low: Bool, rng: Rng = Dice.crypto) throws -> TestResult {
        let r = try Dice.roll(dice, rng: rng)
        let rolls = r.groups.flatMap(\.rolls)
        let sum = value + modifier
        let text = modifier != 0 ? "\(parts) 调整\(signed(modifier))" : parts
        if low {
            return TestResult(dice: r.expr, rolls: rolls, kept: r.total, modifier: sum, parts: text, total: r.total, target: sum, compare: .le, outcome: judge(r.total, target: sum, how: .le))
        } else {
            return TestResult(dice: r.expr, rolls: rolls, kept: r.total, modifier: sum, parts: text, total: r.total + sum, target: target, compare: .ge, outcome: judge(r.total + sum, target: target, how: .ge))
        }
    }

    public static func name(_ o: Outcome) -> String {
        switch o {
        case .critical: return "重击"
        case .fumble: return "失手"
        case .success: return "成功"
        case .fail: return "失败"
        case .none: return ""
        }
    }

    public static func formula(_ r: TestResult) -> String {
        let dice: String
        if r.rolls.count < 2 {
            dice = "\(r.kept)"
        } else if r.mode != 0 {
            dice = "\(r.rolls.map(String.init).joined(separator: "、")) 取\(r.mode > 0 ? "高" : "低")"
        } else if r.dice == "1D10" && r.compare == .gt {
            dice = "\(r.rolls[0])\(r.rolls[0] == 10 ? "+" : "-")\(r.rolls[1])"
        } else {
            dice = r.rolls.map(String.init).joined(separator: "+")
        }
        if r.compare == .le || r.compare == .lt {
            return "\(r.dice)（\(dice)）= \(r.total)"
        }
        return "\(r.dice)（\(dice)）\(signed(r.modifier)) = \(r.total)"
    }

    public static func goal(_ r: TestResult) -> String {
        guard let target = r.target else { return "" }
        switch r.compare {
        case .ge: return "目标 \(target)"
        case .gt: return "须高于 \(target)"
        case .le: return "须不高于 \(target)"
        case .lt: return "须低于 \(target)"
        }
    }

    public static func describe(_ r: TestResult) -> String {
        [goal(r), "掷出 \(formula(r))", name(r.outcome)].filter { !$0.isEmpty }.joined(separator: "，")
    }

    // MARK: - 武器

    public static func doubleDice(_ expr: String) -> String {
        Rx.replace(dicePartRx, in: expr) { m, src in
            let n = Int(Rx.group(m, 1, in: src) ?? "") ?? 1
            let sides = Rx.group(m, 2, in: src) ?? ""
            return "\(n * 2)D\(sides)"
        }
    }

    public static func weaponHit(_ c: Character, _ w: Weapon, status: Status? = nil) throws -> RpgValue {
        let skillCompact = compact(w.skill)
        let m = Rx.firstMatch(weaponSkillRx, skillCompact)!
        let of = Rx.group(m, 1, in: skillCompact) ?? ""
        let bonus = Int(Rx.group(m, 2, in: skillCompact) ?? "") ?? 0
        let v: RpgValue
        if c.system == .dnd5e {
            let r = try data(c)
            let stat: String
            if of == "灵巧" || of.isEmpty {
                stat = mod(r.stats["敏捷"] ?? 10) >= mod(r.stats["力量"] ?? 10) ? "敏捷" : "力量"
            } else {
                stat = of
            }
            let prof = proficiency(r.level)
            let baseV = try resolve(c, stat)
            v = RpgValue(name: baseV.name, modifier: baseV.modifier + prof, parts: "\(baseV.parts) 熟练+\(prof)")
        } else {
            v = try resolve(c, of.isEmpty ? "斗殴" : of, status: status)
        }
        return RpgValue(name: w.name, modifier: v.modifier + bonus, parts: bonus == 0 ? v.parts : "\(v.parts) 武器\(signed(bonus))")
    }

    public static func weaponDamage(_ c: Character, _ w: Weapon) throws -> String {
        var expr = compact(w.damage)
        if expr.isEmpty { return "0" }
        if c.system != .dnd5e { return expr }
        var named = false
        for stat in RpgSystem.of(c.system).stats {
            let rx = Rx.make("\\+?\(NSRegularExpression.escapedPattern(for: stat))")
            expr = Rx.replace(rx, in: expr) { _, _ in
                named = true
                let n = (try? resolve(c, stat).modifier) ?? 0
                return n == 0 ? "" : signed(n)
            }
        }
        if named { return expr }
        let add = try weaponHit(c, w).modifier - proficiency(try data(c).level)
        return add == 0 ? expr : expr + signed(add)
    }

    // MARK: - 伤害与恢复

    private static func stateOf(_ c: Character, _ s: Status) -> RpgState {
        s.rpg ?? Status.initial(c).rpg ?? RpgState()
    }

    private static func seriously(_ hp: Int, _ maxVal: Int) -> Bool {
        hp > 0 && hp * 2 < maxVal
    }

    public static func isCriticalInjury(_ r: DiceResult) -> Bool {
        r.groups.filter { $0.sides == 6 }.reduce(0) { acc, g in acc + g.rolls.filter { $0 == 6 }.count } >= 2
    }

    public static func armorOf(_ c: Character, _ s: Status, head: Bool = false) throws -> Int {
        let r = try data(c)
        let st = stateOf(c, s)
        return max(0, head ? r.headArmor - st.headArmorLost : r.armor - st.armorLost)
    }

    public static func hurt(_ c: Character, _ s: Status, damage: Int, options o: HurtOptions = HurtOptions()) throws -> RpgChange {
        if s.life == .dead { throw CocError("\(c.name)已经死亡") }
        var st = stateOf(c, s)
        let maxHp = c.derived.hpMax
        var notes: [String] = []
        let amount = max(0, damage - max(0, o.reduce))
        if c.system == .cpred {
            var sp = o.ignoreArmor ? 0 : try armorOf(c, s, head: o.head)
            if o.halfArmor { sp = (sp + 1) / 2 }
            var through = max(0, amount - sp)
            if through > 0 && sp > 0 {
                if o.head { st.headArmorLost += 1 } else { st.armorLost += 1 }
                notes.append("\(o.head ? "头部" : "")护甲挡下 \(sp) 点并磨损 1 点")
            } else if amount > 0 && through == 0 {
                notes.append("被护甲完全挡住")
            }
            if o.head { through *= 2 }
            if o.critical { notes.append("造成重创，额外 5 点") }
            let total = through + (o.critical ? 5 : 0)
            let left = max(0, s.hp - total)
            if total > 0 && s.hp == 0 { st.deathFails += 1 }
            notes.insert("受到 \(total) 点伤害，生命 \(s.hp) → \(left)", at: 0)
            if left == 0 {
                notes.append(s.hp == 0 ? "濒死中再次受伤，死亡豁免更难" : "濒死，每回合需要死亡豁免")
            } else if seriously(left, maxHp) && !s.majorWound {
                notes.append("重伤，所有检定 -2")
            }
            return RpgChange(set: StatusPatch(hp: left, majorWound: seriously(left, maxHp), life: left == 0 ? .dying : .ok, rpg: st), note: notes.joined(separator: "，"), taken: total)
        }
        let temp = min(st.tempHp, amount)
        let rest = amount - temp
        let hp = max(0, s.hp - rest)
        notes.append("受到 \(amount) 点伤害\(temp > 0 ? "（临时生命抵消 \(temp) 点）" : "")，生命 \(s.hp) → \(hp)")
        st.tempHp -= temp
        var life = s.life
        if c.system == .custom {
            if hp == 0 { life = .unconscious }
            if life != s.life { notes.append("倒下，失去行动能力") }
        } else if rest > 0 && hp == 0 {
            life = .dying
            if rest - s.hp >= maxHp {
                life = .dead
            } else if s.hp == 0 {
                st.deathFails = min(3, st.deathFails + (o.critical ? 2 : 1))
                notes.append("死亡豁免失败累计 \(st.deathFails) 次")
                if st.deathFails >= 3 { life = .dead }
            } else {
                st.deathFails = 0
                st.deathSuccesses = 0
            }
            notes.append(life == .dead ? "当场死亡" : "倒地濒死，每回合需要死亡豁免")
        }
        return RpgChange(set: StatusPatch(hp: hp, life: life, rpg: st), note: notes.joined(separator: "，"), taken: amount)
    }

    public static func heal(_ c: Character, _ s: Status, amount: Int) throws -> RpgChange {
        if s.life == .dead { throw CocError("\(c.name)已经死亡") }
        let maxHp = c.derived.hpMax
        let hp = min(maxHp, s.hp + max(0, amount))
        var nextRpg: RpgState? = nil
        if hp > 0 {
            var st = stateOf(c, s)
            st.deathFails = 0
            st.deathSuccesses = 0
            nextRpg = st
        }
        let wake = (s.life != .ok && hp > 0) ? "，恢复清醒" : ""
        return RpgChange(set: StatusPatch(hp: hp, majorWound: c.system == .cpred && seriously(hp, maxHp), life: hp > 0 ? .ok : s.life, rpg: nextRpg), note: "生命 \(s.hp) → \(hp)\(wake)")
    }

    public static func deathSave(_ c: Character, _ s: Status, rng: Rng = Dice.crypto) throws -> (TestResult, RpgChange) {
        if s.life != .dying { throw CocError("\(c.name)现在不需要死亡豁免") }
        var st = stateOf(c, s)
        if c.system == .cpred {
            let body = try data(c).stats["体格"] ?? 0
            let roll = rng(10)
            let ok = roll != 10 && roll + st.deathFails < body
            let r = TestResult(
                dice: "1D10", rolls: [roll], kept: roll, modifier: st.deathFails,
                parts: st.deathFails > 0 ? "累计减值\(signed(st.deathFails))" : "",
                total: roll + st.deathFails, target: body, compare: .lt, outcome: ok ? .success : .fail
            )
            st.deathFails += 1
            return (r, RpgChange(set: StatusPatch(life: ok ? .dying : .dead, rpg: st), note: ok ? "撑过了这一回合，仍然濒死" : "没能撑住，死亡"))
        }
        if c.system != .dnd5e { throw CocError("这套规则没有死亡豁免") }
        let t = d20(modifier: 0, parts: "", target: 10, mode: 0, attack: true, rng: rng)
        var clean = st
        clean.deathFails = 0
        clean.deathSuccesses = 0
        if t.kept == 20 {
            return (t, RpgChange(set: StatusPatch(hp: 1, life: .ok, rpg: clean), note: "掷出 20，恢复 1 点生命并醒来"))
        }
        if t.success {
            st.deathSuccesses += 1
        } else {
            st.deathFails = min(3, st.deathFails + (t.kept == 1 ? 2 : 1))
        }
        if st.deathFails >= 3 {
            return (t, RpgChange(set: StatusPatch(life: .dead, rpg: st), note: "第三次失败，死亡"))
        }
        if st.deathSuccesses >= 3 {
            return (t, RpgChange(set: StatusPatch(life: .unconscious, rpg: clean), note: "第三次成功，伤势稳定但仍昏迷"))
        }
        return (t, RpgChange(set: StatusPatch(rpg: st), note: "死亡豁免 成功 \(st.deathSuccesses)/3，失败 \(st.deathFails)/3"))
    }

    public static func rest(_ c: Character, _ s: Status, kind: String, hitDice: Int = 0, rng: Rng = Dice.crypto) throws -> RpgChange {
        let r = try data(c)
        var st = stateOf(c, s)
        var res = st.resources
        let maxHp = c.derived.hpMax
        if kind == "session" {
            let l = r.stats["幸运"] ?? 0
            return RpgChange(set: StatusPatch(luck: l), note: "幸运点恢复到 \(l)")
        }
        if s.life == .dead { return RpgChange(set: StatusPatch(), note: "已经死亡") }
        if kind == "day" {
            return s.hp <= 0 ? RpgChange(set: StatusPatch(), note: "伤势尚未稳定，无法靠休养恢复") : try heal(c, s, amount: r.stats["体格"] ?? 0)
        }
        if kind == "short" {
            for x in r.resources where x.rest == .short { res[x.name] = x.max }
            let n = (s.hp >= 1 && s.hp < maxHp) ? min(hitDice, res[hitDiceKey] ?? 0) : 0
            if n <= 0 {
                st.resources = res
                return RpgChange(set: StatusPatch(rpg: st), note: "短休")
            }
            let con = mod(r.stats["体质"] ?? 10)
            let hd = RpgSystem.of(c.system).job(c.occupation)?.hd ?? 8
            let roll = try Dice.roll("\(n)D\(hd)", rng: rng)
            res[hitDiceKey] = (res[hitDiceKey] ?? 0) - n
            let hp = min(maxHp, s.hp + max(0, roll.total + con * n))
            st.resources = res
            return RpgChange(set: StatusPatch(hp: hp, rpg: st), note: "短休，花费 \(n) 颗生命骰，生命 \(s.hp) → \(hp)")
        }
        if s.hp <= 0 && c.system == .dnd5e {
            return RpgChange(set: StatusPatch(), note: "生命为 0，无法从长休中获益")
        }
        for x in r.resources where x.rest != .none || c.system == .custom {
            if x.name == hitDiceKey && c.system == .dnd5e {
                res[x.name] = min(x.max, (res[x.name] ?? 0) + max(1, x.max / 2))
            } else {
                res[x.name] = x.max
            }
        }
        st.resources = res
        st.tempHp = 0
        st.deathFails = 0
        st.deathSuccesses = 0
        return RpgChange(set: StatusPatch(hp: maxHp, life: .ok, rpg: st), note: "充分休息，生命 \(s.hp) → \(maxHp)，资源恢复")
    }

    private static var hitDiceKey: String { hitDice }

    public static func initiative(_ c: Character, status s: Status? = nil, rng: Rng = Dice.crypto) throws -> TestResult {
        if c.system == .cpred {
            let v = try resolve(c, "反应", status: s)
            let roll = rng(10)
            return TestResult(dice: "1D10", rolls: [roll], kept: roll, modifier: v.modifier, parts: v.parts, total: roll + v.modifier)
        }
        let m: RpgValue
        if c.system == .dnd5e {
            m = try resolve(c, "先攻")
        } else {
            let r = try data(c)
            m = RpgValue(name: "先攻", modifier: r.skills["先攻"] ?? r.stats["先攻"] ?? 0, parts: "")
        }
        return d20(modifier: m.modifier, parts: m.parts, target: nil, mode: 0, attack: false, rng: rng)
    }

    public static func summary(_ c: Character) throws -> [String] {
        let r = try data(c)
        let def = RpgSystem.of(c.system)
        let job = def.job(c.occupation)
        if c.system == .cpred {
            var out = [
                "护甲 躯干\(r.armor) 头部\(r.headArmor)",
                "重伤线 \((c.derived.hpMax + 1) / 2)",
                "死亡豁免 \(r.stats["体格"] ?? 0)",
            ]
            if let job { out.append("职业能力 \(job.ability) \(r.level)") }
            return out
        }
        if c.system != .dnd5e {
            return r.armor != 0 ? ["护甲 \(r.armor)"] : []
        }
        let prof = proficiency(r.level)
        var out = [
            "护甲等级 \(r.armor)",
            "熟练加值 +\(prof)",
            "先攻 \(signed(try resolve(c, "先攻").modifier))",
            "被动察觉 \(10 + (try resolve(c, "察觉").modifier))",
        ]
        if let speed = def.origin(r.origin)?.speed, speed > 0 {
            out.append("速度 \(speed) 尺")
        }
        if let castStat = job?.castStat {
            let m = mod(r.stats[castStat] ?? 10)
            out.append("法术豁免 DC \(8 + prof + m)")
            out.append("法术攻击 \(signed(prof + m))")
        }
        return out
    }
}

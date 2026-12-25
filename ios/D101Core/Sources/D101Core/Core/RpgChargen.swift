import Foundation

public enum RpgChargen {
    private static let buyCost = [0, 1, 2, 3, 4, 5, 7, 9]

    public static func pointCost(_ scores: [Int]) -> Int? {
        var total = 0
        for s in scores {
            guard (8...15).contains(s) else { return nil }
            total += buyCost[s - 8]
        }
        return total
    }

    public static func rollScores(rng: Rng = Dice.crypto) -> [Int] {
        (0..<6).map { _ in
            let rs = (0..<4).map { _ in rng(6) }
            return rs.reduce(0, +) - rs.min()!
        }.sorted(by: >)
    }

    public static func skillPicks(_ x: RpgSpec) -> Int {
        let def = RpgSystem.of(x.system)
        return (def.job(x.job)?.pick ?? 0) + (def.origin(x.origin)?.freeSkills ?? 0)
    }

    private static func group(_ skill: String) -> String {
        String(skill.prefix(while: { $0 != ":" }))
    }

    public static func skillCost(_ s: RuleSystem, _ skills: [String: Int]) -> Int {
        let def = RpgSystem.of(s)
        return skills.reduce(0) { acc, kv in
            acc + kv.value * (def.skills[group(kv.key)]?.cost ?? 1)
        }
    }

    private static func jobOf(_ def: RpgSystem, _ name: String) throws -> RpgClass {
        guard let c = def.job(name) else {
            throw CocError("没有“\(name)”这个\(def.className)")
        }
        return c
    }

    private static func topLevel(_ s: RuleSystem) -> Int { s == .dnd5e ? 20 : 10 }
    private static func statRange(_ s: RuleSystem, _ def: RpgSystem) -> ClosedRange<Int> {
        s == .dnd5e ? 3...18 : def.statMin...def.statMax
    }

    public static func suggest(_ s: RuleSystem, job: String, origin: String = "", level: Int = 0, scores: [Int]? = nil) throws -> RpgSpec {
        let def = RpgSystem.of(s)
        let c = try jobOf(def, job)
        let values = scores ?? def.scores
        var stats: [String: Int] = [:]
        for (k, v) in zip(c.order, values) { stats[k] = v }
        return try fit(RpgSpec(
            system: s,
            job: c.name,
            origin: def.origin(origin)?.name ?? def.origins[0].name,
            level: level > 0 ? level : (s == .cpred ? 4 : 1),
            stats: stats,
            weapons: c.weapons,
            armor: c.armor,
            shield: c.shield
        ))
    }

    public static func check(_ x: RpgSpec) -> [String] {
        let def = RpgSystem.of(x.system)
        guard let c = def.job(x.job) else {
            return ["没有“\(x.job)”这个\(def.className)，可选：\(def.classes.map(\.name).joined(separator: "、"))"]
        }
        guard let o = def.origin(x.origin) else {
            return ["没有“\(x.origin)”这个\(def.originName)，可选：\(def.origins.map(\.name).joined(separator: "、"))"]
        }
        let dnd = x.system == .dnd5e
        var errors: [String] = []
        let top = topLevel(x.system)
        if x.level < 1 || x.level > top { errors.append("\(def.levelName)须在 1–\(top) 之间") }
        let range = statRange(x.system, def)
        for k in def.stats {
            let v = x.stats[k] ?? 0
            if !range.contains(v) { errors.append("\(k)须在 \(range.lowerBound)–\(range.upperBound) 之间，当前 \(v)") }
        }
        for w in x.weapons where !def.weapons.contains(where: { $0.name == w }) {
            errors.append("没有“\(w)”这件武器，可选：\(def.weapons.map(\.name).joined(separator: "、"))")
        }
        if !def.armors.contains(where: { $0.name == x.armor }) {
            errors.append("没有“\(x.armor)”这种护甲，可选：\(def.armors.map(\.name).joined(separator: "、"))")
        }
        if dnd {
            let own = orderedEntries(x.skills, order: x.skillOrder).filter { $0.1 > 0 }.map(\.0)
            let ownSet = Set(own)
            let bad = own.filter { def.skills[$0] == nil }
            if !bad.isEmpty { errors.append("没有这些技能：\(bad.joined(separator: "、"))") }
            if own.filter({ def.skills[$0] != nil && !c.skills.contains($0) }).count > o.freeSkills {
                let extra = o.freeSkills > 0 ? "（另有 \(o.freeSkills) 项不限）" : ""
                errors.append("\(c.name)的技能只能从这些里选：\(c.skills.joined(separator: "、"))\(extra)")
            }
            let picks = skillPicks(x)
            if own.count != picks { errors.append("需要选 \(picks) 项技能，当前 \(own.count) 项") }
            for k in o.skills where ownSet.contains(k) {
                errors.append("\(o.name)自带\(k)，不用再选")
            }
            return errors
        }
        let sum = def.stats.reduce(0) { $0 + (x.stats[$1] ?? 0) }
        if sum != def.statPoints { errors.append("属性合计须为 \(def.statPoints)，当前 \(sum)") }
        for (k, v) in orderedEntries(x.skills, order: x.skillOrder) {
            if def.skills[group(k)] == nil { errors.append("没有“\(k)”这个技能") }
            if v < 0 || v > def.skillMax { errors.append("\(k)须在 0–\(def.skillMax) 之间") }
        }
        let low = def.required.filter { best(x.skills, $0) < 2 }
        if !low.isEmpty { errors.append("这些基础技能至少为 2：\(low.joined(separator: "、"))") }
        let cost = skillCost(x.system, x.skills)
        if cost != def.skillPoints { errors.append("技能点须正好用完 \(def.skillPoints) 点，当前 \(cost) 点（标 ×2 的技能花费加倍）") }
        return errors
    }

    private static func best(_ skills: [String: Int], _ name: String) -> Int {
        skills.filter { group($0.key) == name }.map(\.value).max() ?? 0
    }

    public static func fit(_ spec: RpgSpec) throws -> RpgSpec {
        let def = RpgSystem.of(spec.system)
        let c = try jobOf(def, spec.job)
        let o = def.origin(spec.origin) ?? def.origins[0]
        let range = statRange(spec.system, def)
        var fallback: [String: Int] = [:]
        for (k, v) in zip(c.order, def.scores) { fallback[k] = v }
        var stats: [String: Int] = [:]
        for k in def.stats {
            let v = spec.stats[k] ?? fallback[k] ?? range.lowerBound
            stats[k] = max(range.lowerBound, min(range.upperBound, v))
        }
        let validWeapons = spec.weapons.filter { w in def.weapons.contains { $0.name == w } }
        var x = spec
        x.origin = o.name
        x.level = max(1, min(topLevel(spec.system), spec.level))
        x.weapons = validWeapons.isEmpty ? c.weapons : validWeapons
        x.armor = def.armors.contains(where: { $0.name == spec.armor }) ? spec.armor : c.armor
        if x.system == .dnd5e {
            let picks = skillPicks(x)
            var free = o.freeSkills
            var chosen: [String] = []
            var seen = Set<String>()
            let defSkillList = def.skillOrder.isEmpty ? def.skills.keys.sorted() : def.skillOrder
            let candidates = orderedEntries(spec.skills, order: spec.skillOrder).filter { $0.1 > 0 }.map(\.0) + c.skills + defSkillList
            for k in candidates {
                if chosen.count >= picks || seen.contains(k) || def.skills[k] == nil || o.skills.contains(k) { continue }
                if !c.skills.contains(k) {
                    if free <= 0 { continue }
                    free -= 1
                }
                seen.insert(k)
                chosen.append(k)
            }
            x.stats = stats
            x.skills = Dictionary(uniqueKeysWithValues: chosen.map { ($0, 1) })
            x.skillOrder = chosen
            return x
        }
        let diff = stats.values.reduce(0, +) - def.statPoints
        if diff > 0 {
            for _ in 0..<diff {
                let k = c.order.reversed().max(by: { (stats[$0] ?? 0) < (stats[$1] ?? 0) })!
                stats[k] = (stats[k] ?? 0) - 1
            }
        } else if diff < 0 {
            for _ in 0..<(-diff) {
                let k = c.order.first(where: { (stats[$0] ?? 0) < range.upperBound })!
                stats[k] = (stats[k] ?? 0) + 1
            }
        }
        func cost(_ k: String) -> Int { def.skills[group(k)]?.cost ?? 1 }
        var skills: [String: Int] = [:]
        var skillOrder: [String] = []
        for (k, v) in orderedEntries(spec.skills, order: spec.skillOrder) where def.skills[group(k)] != nil && v > 0 {
            skills[k] = min(v, def.skillMax)
            skillOrder.append(k)
        }
        for k in def.required where best(skills, k) < 2 {
            let key = skillOrder.first(where: { group($0) == k }) ?? k
            if skills[key] == nil { skillOrder.append(key) }
            skills[key] = 2
        }
        var left = def.skillPoints - skillCost(x.system, skills)
        while left < 0 {
            let candidates = skillOrder.compactMap { k -> (String, Int)? in
                guard let v = skills[k], v > (def.required.contains(group(k)) ? 2 : 0) else { return nil }
                return (k, v)
            }
            let picked = candidates.min(by: { a, b in a.1 != b.1 ? a.1 < b.1 : a.0 < b.0 })!
            left += cost(picked.0)
            if picked.1 == 1 {
                skills.removeValue(forKey: picked.0)
                skillOrder.removeAll { $0 == picked.0 }
            } else {
                skills[picked.0] = picked.1 - 1
            }
        }
        let ranked = skillOrder.enumerated()
            .compactMap { idx, k -> (Int, String, Int)? in
                guard let v = skills[k], v > 2 else { return nil }
                return (idx, k, v)
            }
            .sorted { a, b in a.2 != b.2 ? a.2 > b.2 : (a.1 != b.1 ? a.1 < b.1 : a.0 < b.0) }
            .map(\.1)
        let defSkillList = def.skillOrder.isEmpty ? def.skills.keys.sorted() : def.skillOrder
        let order = ranked + c.skills + def.required + defSkillList
        for k in order {
            while left >= cost(k) && (skills[k] ?? 0) < def.skillMax {
                if skills[k] == nil { skillOrder.append(k) }
                skills[k] = (skills[k] ?? 0) + 1
                left -= cost(k)
            }
        }
        x.stats = stats
        x.skills = skills
        x.skillOrder = skillOrder
        return x
    }

    static func classResources(_ def: RpgSystem, _ c: RpgClass, _ level: Int, _ stats: [String: Int]) -> [RpgResource] {
        var out: [RpgResource] = [RpgResource(name: RpgRules.hitDice, cur: level, max: level, rest: .long)]
        for x in c.resources {
            let n: Int
            if let steps = x.steps {
                n = steps.last(where: { $0[0] <= level })?[1] ?? 0
            } else if let st = x.stat {
                n = max(1, RpgRules.mod(stats[st] ?? 10))
            } else {
                n = level >= x.from ? level * x.perLevel : 0
            }
            if n > 0 { out.append(RpgResource(name: x.name, cur: n, max: n, rest: x.rest)) }
        }
        if c.caster == "pact" {
            let n = level == 1 ? 1 : (level <= 10 ? 2 : (level <= 16 ? 3 : 4))
            out.append(RpgResource(name: "\(min(5, (level + 1) / 2))环法术位", cur: n, max: n, rest: .short))
        } else if let caster = c.caster {
            let at = caster != "half" ? level : (level < 2 ? 0 : (level + 1) / 2)
            if at > 0 {
                for (i, n) in def.slots[at - 1].enumerated() {
                    out.append(RpgResource(name: "\(i + 1)环法术位", cur: n, max: n, rest: .long))
                }
            }
        }
        return out
    }

    public static func build(_ x: RpgSpec) -> Character {
        let def = RpgSystem.of(x.system)
        let c = def.job(x.job)!
        let o = def.origin(x.origin)!
        let armor = def.armors.first(where: { $0.name == x.armor })!
        var stats = x.stats
        let weapons = x.weapons.map { wName -> Weapon in
            let w = def.weapons.first(where: { $0.name == wName })!
            return Weapon(name: w.name, skill: w.skill, damage: w.damage, range: w.range)
        }
        var items: [String] = []
        if armor.name != "无甲" { items.append(armor.name) }
        if x.shield && x.system == .dnd5e { items.append("盾牌") }
        let trimmedName = x.name.trimmingCharacters(in: .whitespacesAndNewlines)
        var card = Character(
            id: CocChars.newId(),
            name: trimmedName.isEmpty ? "未命名角色" : trimmedName,
            occupation: c.name,
            era: "",
            luck: 0,
            weapons: weapons,
            items: items,
            system: x.system
        )
        if x.system == .cpred {
            let hp = 10 + 5 * (((stats["体格"] ?? 0) + (stats["意志"] ?? 0) + 1) / 2)
            let humanity = (stats["共情"] ?? 0) * 10
            card.hp = hp
            card.hpMax = hp
            card.luck = stats["幸运"] ?? 0
            let orderedSkills = orderedEntries(x.skills, order: x.skillOrder).filter { $0.1 > 0 }
            card.rpg = RpgSheet(
                origin: o.name, level: x.level, stats: stats,
                skills: Dictionary(uniqueKeysWithValues: orderedSkills),
                armor: armor.value, headArmor: armor.value,
                resources: [RpgResource(name: RpgRules.humanity, cur: humanity, max: humanity)],
                features: "\(c.ability)：\(c.note)",
                skillOrder: orderedSkills.map(\.0)
            )
            return card
        }
        for (k, v) in o.bonus { stats[k, default: 0] += v }
        for k in c.order.filter({ o.bonus[$0] == nil }).prefix(o.free) { stats[k, default: 0] += 1 }
        var points = c.asi.filter { $0 <= x.level }.count * 2
        for k in c.order {
            while points > 0 && (stats[k] ?? 0) < 20 {
                stats[k, default: 0] += 1
                points -= 1
            }
        }
        func m(_ k: String) -> Int { RpgRules.mod(stats[k] ?? 10) }
        var ac = armor.value + min(m("敏捷"), armor.cap ?? 99) + (x.shield ? 2 : 0)
        if armor.name == "无甲", let unarmored = c.unarmored, !(x.shield && unarmored == "感知") {
            ac += m(unarmored)
        }
        let con = m("体质")
        let hp = max(x.level, c.hd + con + (x.level - 1) * (c.hd / 2 + 1 + con) + x.level * o.hpPerLevel)
        let orderedSkills = orderedEntries(x.skills, order: x.skillOrder).filter { $0.1 > 0 }
        var skills = Dictionary(uniqueKeysWithValues: orderedSkills)
        var skillOrder = orderedSkills.map(\.0)
        for sk in o.skills {
            if skills[sk] == nil { skillOrder.append(sk) }
            skills[sk] = 1
        }
        card.hp = hp
        card.hpMax = hp
        card.rpg = RpgSheet(
            origin: o.name, level: x.level, stats: stats, skills: skills, saves: c.saves, armor: ac,
            resources: classResources(def, c, x.level, stats), features: o.note,
            skillOrder: skillOrder
        )
        return card
    }

    public static func levelUp(_ card: Character) throws -> (Character, String) {
        guard card.system == .dnd5e, var r = card.rpg else {
            throw CocError("只有 D&D 角色可以自动升级")
        }
        if r.level >= 20 { throw CocError("已经是最高等级") }
        let def = RpgSystem.of(card.system)
        guard let c = def.job(card.occupation) else {
            throw CocError("“\(card.occupation)”不在内置职业里，请手动修改等级和生命")
        }
        let level = r.level + 1
        let gain = max(1, c.hd / 2 + 1 + RpgRules.mod(r.stats["体质"] ?? 10) + (def.origin(r.origin)?.hpPerLevel ?? 0))
        let fresh = classResources(def, c, level, r.stats)
        let builtIn = Set((classResources(def, c, r.level, r.stats) + fresh).map(\.name))
        var next = card
        next.hp = card.hp + gain
        next.hpMax = card.derived.hpMax + gain
        r.level = level
        r.resources = fresh + r.resources.filter { !builtIn.contains($0.name) }
        next.rpg = r
        let asiNote = c.asi.contains(level) ? "。这一级可以提升属性：把 2 点加到属性上" : ""
        return (next, "升到 \(level) 级，生命上限 +\(gain)\(asiNote)")
    }

    public static func blank(_ s: RuleSystem, name: String = "未命名角色") -> Character {
        let base = s == .dnd5e ? 10 : 5
        let stats = Dictionary(uniqueKeysWithValues: RpgSystem.of(s).stats.map { ($0, base) })
        return Character(
            id: CocChars.newId(), name: name, era: "", luck: 0, hp: 10, hpMax: 10, system: s,
            rpg: RpgSheet(stats: stats, armor: s == .dnd5e ? 10 : 0)
        )
    }
}

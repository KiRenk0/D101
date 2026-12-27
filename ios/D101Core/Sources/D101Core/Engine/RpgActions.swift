import Foundation

enum RpgActions {
    static let tools: [String: [ToolDef]] = {
        (try? JsonCodec.decode([String: [ToolDef]].self, from: GameData.text("tools-rpg.json"))) ?? [:]
    }()

    static func run(_ ctx: ActionContext, name: String, a: Args) async throws -> String {
        guard (tools[ctx.system.rawValue] ?? []).contains(where: { $0.name == name }) else {
            throw CocError("没有名为 \(name) 的工具")
        }
        switch name {
        case "request_check": return try await check(ctx, a)
        case "npc_check": return try await npcCheck(ctx, a)
        case "opposed_check": return try await opposed(ctx, a)
        case "attack": return try await attack(ctx, a)
        case "npc_attack": return try await npcAttack(ctx, a)
        case "apply_damage": return try await damage(ctx, a)
        case "update_status": return try await update(ctx, a)
        case "death_save": return try await deathSave(ctx, a)
        case "rest": return try await rest(ctx, a)
        default: throw CocError("没有名为 \(name) 的工具")
        }
    }

    private static func statusOf(_ ctx: ActionContext, _ s: Seat) -> Status {
        ctx.state().status[s.id] ?? Status.initial(s.character!)
    }

    private static func npcTest(_ npc: String, _ name: String, _ r: TestResult, hidden: Bool = false, reason: String? = nil) -> GameEvent {
        .test(TestBody(checkId: CocChars.newId(), seatId: nil, name: npc, skillName: name, result: r, reason: reason), vis: hidden ? .kp : .public)
    }

    private struct RollOpts {
        var target: Int? = nil
        var mode: Int = 0
        var modifier: Int = 0
        var luck: Int = 0
        var attack: Bool = false
        var hidden: Bool = false
        var reason: String = ""
        var dice: String = "1D20"
        var low: Bool = false
    }

    private static func doRoll(_ ctx: ActionContext, seat: Seat, o given: RollOpts, value: () throws -> RpgValue) async throws -> TestResult {
        var o = given
        let name = try value().name
        if o.luck > statusOf(ctx, seat).luck {
            throw CocError("\(seat.displayName)只剩 \(statusOf(ctx, seat).luck) 点幸运")
        }
        if seat.control != .ai && !o.hidden, let gates = ctx.gates {
            try await gates.confirmRoll(seat: seat, what: "\(name)\(o.attack ? "攻击" : "检定")\(o.reason.isEmpty ? "" : "：\(o.reason)")")
        }
        let v = try value()
        // 有人帮忙：按各规则给加成，用过就没了。通用规则由主持人决定
        let boost: GameEvent? = o.hidden ? nil : SceneActions.boost(ctx, seat)
        if boost != nil {
            if ctx.system == .dnd5e { o.mode = min(1, o.mode + 1) }
            if ctx.system == .cpred { o.modifier += 1 }
        }
        let parts = [
            v.parts,
            (ctx.system != .custom && o.modifier != 0) ? "调整\(RpgRules.signed(o.modifier))" : "",
            o.luck > 0 ? "幸运+\(o.luck)" : "",
        ].filter { !$0.isEmpty }.joined(separator: " ")
        let sum = v.modifier + o.modifier + o.luck
        let r: TestResult
        switch ctx.system {
        case .dnd5e: r = RpgRules.d20(modifier: sum, parts: parts, target: o.target, mode: o.mode, attack: o.attack, rng: ctx.rng)
        case .cpred: r = RpgRules.d10(modifier: sum, parts: parts, target: o.target, rng: ctx.rng)
        default: r = try RpgRules.free(dice: o.dice, value: v.modifier, parts: v.parts, modifier: o.modifier, target: o.target, low: o.low, rng: ctx.rng)
        }
        var evs: [GameEvent] = [
            .test(TestBody(checkId: CocChars.newId(), seatId: seat.id, name: seat.displayName, skillName: name, result: r, luckSpent: o.luck > 0 ? o.luck : nil, reason: o.reason), vis: o.hidden ? .kp : .public)
        ]
        if o.luck > 0 {
            let curLuck = statusOf(ctx, seat).luck
            evs.append(.status(seatId: seat.id, set: StatusPatch(luck: max(0, curLuck - o.luck)), note: "花费 \(o.luck) 点幸运"))
        }
        if let boost { evs.append(boost) }
        try await ctx.emit(evs)
        return r
    }

    static func freeRoll(_ ctx: ActionContext, _ a: Args) throws -> (dice: String, low: Bool, target: Int?) {
        let low = try a.choice("compare", fallback: (ctx.check?.low == true) ? "at_most" : "at_least", "at_least", "at_most") == "at_most"
        let dice = try a.str("dice", fallback: ctx.check?.dice ?? "1D20")
        let target = try a.optInt("target", -999, 999) ?? (low ? nil : ctx.check?.target)
        return (dice, low, target)
    }

    private static func check(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let seat = try Actions.findSeat(ctx.state(), name: try a.str("character"))
        let name = try a.str("name")
        let free = ctx.system == .custom ? try freeRoll(ctx, a) : nil
        let target: Int?
        switch ctx.system {
        case .dnd5e: target = try a.optInt("dc", 1, 40)
        case .cpred: target = try a.optInt("dv", 1, 60)
        default: target = free?.target
        }
        let o = RollOpts(
            target: target,
            mode: try a.int("advantage", -1, 1, fallback: 0),
            modifier: try a.int("modifier", -999, 999, fallback: 0),
            luck: ctx.system == .cpred ? try a.int("luck", 0, 10, fallback: 0) : 0,
            hidden: try a.bool("hidden"),
            reason: try a.str("reason", fallback: ""),
            dice: free?.dice ?? "1D20",
            low: free?.low == true
        )
        if ctx.system == .custom { _ = try Dice.range(o.dice) }
        let res = try await doRoll(ctx, seat: seat, o: o) {
            try RpgRules.resolve(seat.character!, name, status: statusOf(ctx, seat))
        }
        return "\(seat.displayName) \(name)：\(RpgRules.describe(res))"
    }

    private static func npcCheck(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let npc = try a.str("npc")
        let name = try a.str("name")
        let hidden = try a.bool("hidden", fallback: true)
        let r: TestResult
        switch ctx.system {
        case .dnd5e:
            r = RpgRules.d20(modifier: try a.int("modifier", -20, 30), parts: "", target: try a.int("dc", 1, 40), mode: try a.int("advantage", -1, 1, fallback: 0), attack: false, rng: ctx.rng)
        case .cpred:
            r = RpgRules.d10(modifier: try a.int("base", 0, 40), parts: "", target: try a.int("dv", 1, 60), rng: ctx.rng)
        default:
            let f = try freeRoll(ctx, a)
            r = try RpgRules.free(dice: f.dice, value: try a.int("value", -999, 999), parts: "", modifier: 0, target: f.target, low: f.low, rng: ctx.rng)
        }
        try await ctx.emit([npcTest(npc, name, r, hidden: hidden)])
        return "\(npc) \(name)：\(RpgRules.describe(r))"
    }

    private static func opposed(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let seat = try Actions.findSeat(ctx.state(), name: try a.str("character"))
        let name = try a.str("name")
        let npc = try a.str("npc")
        let npcName = try a.str("npc_name")
        let me = seat.displayName
        let cp = ctx.system == .cpred
        let theirs = cp ? try a.int("npc_base", 0, 40) : try a.int("npc_modifier", -20, 30)
        let active: Bool
        if cp {
            active = try a.choice("attacker", fallback: "character", "character", "npc") == "character"
        } else {
            active = true
        }
        let mine = try await doRoll(ctx, seat: seat, o: RollOpts(
            mode: try a.int("advantage", -1, 1, fallback: 0),
            luck: cp ? try a.int("luck", 0, 10, fallback: 0) : 0,
            reason: "与\(npc)对抗"
        )) { try RpgRules.resolve(seat.character!, name, status: statusOf(ctx, seat)) }
        let other = cp ? RpgRules.d10(modifier: theirs, parts: "", target: nil, rng: ctx.rng) : RpgRules.d20(modifier: theirs, parts: "", target: nil, rng: ctx.rng)
        try await ctx.emit([npcTest(npc, npcName, other)])
        let verdict: String
        if mine.total > other.total { verdict = "\(me)获胜" }
        else if mine.total < other.total { verdict = "\(npc)获胜" }
        else if !cp { verdict = "平手，维持原状" }
        else { verdict = "平手，防守方\(active ? npc : me)获胜" }
        return "\(me) \(name)：\(RpgRules.describe(mine))\n\(npc) \(npcName)：\(RpgRules.describe(other))\n判定：\(verdict)"
    }

    private static func findWeapon(_ seat: Seat, _ name: String) throws -> Weapon {
        let c = seat.character!
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = c.weapons.first(where: { $0.name == n }) { return exact }
        if !n.isEmpty, let near = c.weapons.first(where: { $0.name.contains(n) || n.contains($0.name) }) { return near }
        let bare = n == "徒手" || n == "拳头"
        if c.system == .dnd5e && bare { return Weapon(name: "徒手", skill: "力量", damage: "1") }
        if c.system == .cpred && (bare || n == "斗殴") {
            let body = c.rpg?.stats["体格"] ?? 0
            let dmg = body <= 4 ? "1D6" : (body <= 6 ? "2D6" : (body <= 10 ? "3D6" : "4D6"))
            return Weapon(name: "徒手", skill: "斗殴", damage: dmg)
        }
        throw CocError("\(seat.displayName)没有“\(name)”。可用武器：\((c.weapons.map(\.name) + ["徒手"]).joined(separator: "、"))")
    }

    private static func isMelee(_ w: Weapon) -> Bool {
        ["近战武器", "斗殴", "武术"].contains { w.skill.hasPrefix($0) }
    }

    private static func attack(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let seat = try Actions.findSeat(ctx.state(), name: try a.str("character"))
        let w = try findWeapon(seat, try a.str("weapon"))
        let target = try a.str("target")
        let enemy = Actions.findEnemy(ctx.state(), name: target)
        let me = seat.displayName
        let c = seat.character!
        let damage = try RpgRules.weaponDamage(c, w)
        _ = try Dice.range(damage)

        if ctx.system == .dnd5e {
            let ac: Int
            if a.has("target_ac") {
                ac = try a.int("target_ac", 1, 40)
            } else if let ea = enemy?.armor {
                ac = ea
            } else {
                throw CocError("请提供目标护甲等级 target_ac，或在开战时登记\(target)的 ac")
            }
            let hit = try await doRoll(ctx, seat: seat, o: RollOpts(
                target: ac, mode: try a.int("advantage", -1, 1, fallback: 0),
                modifier: try a.int("modifier", -20, 20, fallback: 0),
                attack: true, reason: "攻击\(target)"
            )) { try RpgRules.weaponHit(c, w, status: statusOf(ctx, seat)) }
            let line = "\(me)用\(w.name)攻击\(target)：\(RpgRules.describe(hit))"
            if !hit.success { return "\(line)，没有命中" }
            let crit = hit.outcome == .critical
            let d = try Dice.roll(crit ? RpgRules.doubleDice(damage) : damage, rng: ctx.rng)
            let dmg = max(0, d.total)
            try await ctx.emit([.roll(label: "\(w.name)伤害\(crit ? "（重击）" : "")", result: d)])
            if let enemy, enemy.hp != nil {
                let hurtLine = try await Actions.hurtEnemy(ctx, enemy: enemy, amount: dmg, armorOverride: nil)
                if !hurtLine.isEmpty { return "\(line)，造成 \(dmg) 点伤害。\(hurtLine)" }
            }
            return "\(line)，造成 \(dmg) 点伤害，请从\(target)的生命中扣除"
        }

        let head = try a.bool("head")
        let modifier = try a.int("modifier", -20, 20, fallback: 0) - (head ? 8 : 0)
        let luck = try a.int("luck", 0, 10, fallback: 0)
        let defense = try a.optInt("defense_base", 0, 40)
        if defense == nil && !a.has("dv") { throw CocError("远程攻击需要 dv，近战攻击需要 defense_base") }
        var dv = defense == nil ? try a.int("dv", 1, 60) : 0
        let explicitSp = try a.optInt("target_sp", 0, 30)
        let armor = explicitSp ?? (head ? (enemy?.headArmor ?? enemy?.armor) : enemy?.armor)
        var lines: [String] = []
        if let defense {
            let dodge = RpgRules.d10(modifier: defense, parts: "", target: nil, rng: ctx.rng)
            try await ctx.emit([npcTest(target, "闪避", dodge)])
            dv = dodge.total
            lines.append("\(target) 闪避：\(RpgRules.describe(dodge))")
        }
        let r = try await doRoll(ctx, seat: seat, o: RollOpts(
            target: dv, modifier: modifier, luck: luck, attack: true,
            reason: "攻击\(target)\(head ? "的头部" : "")"
        )) { try RpgRules.weaponHit(c, w, status: statusOf(ctx, seat)) }
        lines.append("\(me)用\(w.name)攻击\(target)：\(RpgRules.describe(r))")
        if !r.success { return (lines + ["没有命中"]).joined(separator: "\n") }
        let d = try Dice.roll(damage, rng: ctx.rng)
        try await ctx.emit([.roll(label: "\(w.name)伤害", result: d)])
        let injury = RpgRules.isCriticalInjury(d)
        if let enemy, enemy.hp != nil {
            let hurtLine = try await Actions.hurtEnemy(ctx, enemy: enemy, amount: d.total, armorOverride: explicitSp, head: head, halfArmor: isMelee(w), critical: injury)
            lines.append("伤害 \(d.total)。\(hurtLine)")
        } else if let armor {
            let real = isMelee(w) ? (armor + 1) / 2 : armor
            let through = max(0, d.total - real) * (head ? 2 : 1)
            lines.append("伤害 \(d.total)，护甲挡下 \(min(real, d.total))，\(target)实际失去 \(through + (injury ? 5 : 0)) 点生命\((through > 0 && armor > 0) ? "，护甲值降为 \(armor - 1)" : "")")
        } else {
            lines.append("伤害 \(d.total)，请减去\(target)的护甲值\(isMelee(w) ? "的一半" : "")后扣除生命\(head ? "，穿透部分翻倍" : "")\(injury ? "，再加 5 点" : "")；有伤害穿透时护甲值减 1")
        }
        if injury { lines.append("造成重创，请描述具体伤情") }
        return lines.joined(separator: "\n")
    }

    private static func hurt(_ ctx: ActionContext, seat: Seat, d: DiceResult, o: HurtOptions, reason: String, amount: Int? = nil) async throws -> String {
        let x = try RpgRules.hurt(seat.character!, statusOf(ctx, seat), damage: amount ?? d.total, options: o)
        var evs: [GameEvent] = []
        if !d.groups.isEmpty { evs.append(.roll(label: "对\(seat.displayName)的伤害", result: d)) }
        evs.append(.status(seatId: seat.id, set: x.set, note: reason.isEmpty ? x.note : "\(reason)；\(x.note)"))
        try await ctx.emit(evs)
        return x.note
    }

    private static func npcAttack(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let seat = try Actions.findSeat(ctx.state(), name: try a.str("character"))
        let npc = try a.str("npc")
        let how = try a.str("attack", fallback: "攻击")
        let damage = try a.str("damage")
        let me = seat.displayName
        _ = try Dice.range(damage)
        if statusOf(ctx, seat).life == .dead { throw CocError("\(me)已经死亡") }
        if ctx.system == .dnd5e {
            // 有人掩护时按半身掩护算
            let cover = SceneActions.boost(ctx, seat, cover: true)
            let armor = seat.character!.rpg!.armor + (cover == nil ? 0 : 2)
            let hit = RpgRules.d20(modifier: try a.int("to_hit", -10, 30), parts: "", target: armor, mode: try a.int("advantage", -1, 1, fallback: 0), attack: true, rng: ctx.rng)
            try await ctx.emit([npcTest(npc, how, hit, reason: "攻击\(me)")] + (cover.map { [$0] } ?? []))
            if !hit.success { return "\(npc) \(how)：\(RpgRules.describe(hit))，没有命中\(me)" }
            let crit = hit.outcome == .critical
            let dmgRoll = try Dice.roll(crit ? RpgRules.doubleDice(damage) : damage, rng: ctx.rng)
            let note = try await hurt(ctx, seat: seat, d: dmgRoll, o: HurtOptions(critical: crit), reason: "\(npc)的\(how)")
            return "\(npc) \(how)：\(RpgRules.describe(hit))。\(me)\(note)"
        }
        let skill = try a.int("base", 0, 40)
        let head = try a.bool("head")
        let melee = try a.bool("melee")
        var lines: [String] = []
        let dv: Int
        if let optDv = try a.optInt("dv", 1, 60) {
            dv = optDv
        } else {
            let dodge = try await doRoll(ctx, seat: seat, o: RollOpts(reason: "躲开\(npc)的\(how)")) {
                try RpgRules.resolve(seat.character!, "闪避", status: statusOf(ctx, seat))
            }
            lines.append("\(me) 闪避：\(RpgRules.describe(dodge))")
            dv = dodge.total
        }
        let r = RpgRules.d10(modifier: skill - (head ? 8 : 0), parts: "", target: dv, rng: ctx.rng)
        try await ctx.emit([npcTest(npc, how, r, reason: "攻击\(me)\(head ? "的头部" : "")")])
        lines.append("\(npc) \(how)：\(RpgRules.describe(r))")
        if !r.success { return (lines + ["没有命中\(me)"]).joined(separator: "\n") }
        let d = try Dice.roll(damage, rng: ctx.rng)
        let injury = RpgRules.isCriticalInjury(d)
        let note = try await hurt(ctx, seat: seat, d: d, o: HurtOptions(head: head, halfArmor: melee, critical: injury), reason: "\(npc)的\(how)")
        lines.append(me + note)
        if injury { lines.append("请描述具体伤情，并用 update_status 记为状态") }
        return lines.joined(separator: "\n")
    }

    private static func damage(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let who = try a.str("character")
        let half = try a.bool("half")
        let head = try a.bool("head")
        let ignore = try a.bool("ignore_armor")
        let armor = try a.int("armor", 0, 999, fallback: 0)
        let hasArmor = a.has("armor")
        let reason = try a.str("reason", fallback: "")
        let seat: Seat
        do {
            seat = try Actions.findSeat(ctx.state(), name: who)
        } catch let e as CocError {
            guard let enemy = Actions.findEnemy(ctx.state(), name: who), enemy.hp != nil else { throw e }
            let dr = try Dice.roll(try a.str("damage"), rng: ctx.rng)
            if !dr.groups.isEmpty { try await ctx.emit([.roll(label: "对\(enemy.name)的伤害", result: dr)]) }
            let crit = ctx.system == .cpred && RpgRules.isCriticalInjury(dr)
            return try await Actions.hurtEnemy(ctx, enemy: enemy, amount: dr.total, armorOverride: (ctx.system == .custom && hasArmor) ? armor : nil, half: half, head: head, ignoreArmor: ignore, critical: crit)
        }
        let d = try Dice.roll(try a.str("damage"), rng: ctx.rng)
        let o = HurtOptions(head: head, ignoreArmor: ignore, critical: ctx.system == .cpred && RpgRules.isCriticalInjury(d), reduce: ctx.system == .custom ? armor : 0)
        let note = try await hurt(ctx, seat: seat, d: d, o: o, reason: reason, amount: half ? d.total / 2 : d.total)
        return seat.displayName + note
    }

    private static func update(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let seat = try Actions.findSeat(ctx.state(), name: try a.str("character"))
        let c = seat.character!
        let me = seat.displayName
        let hp = try a.int("hp", -999, 999, fallback: 0)
        let temp = try a.int("temp_hp", 0, 999, fallback: 0)
        let luck = try a.int("luck", -10, 10, fallback: 0)
        let wanted = try a.map("resources")
        let addC = try a.list("add_conditions")
        let delC = try a.list("remove_conditions")
        let condRounds = try a.map("condition_rounds")
        let addI = try a.list("add_items")
        let delI = try a.list("remove_items")
        let repair = try a.bool("repair_armor")
        let reason = try a.str("reason", fallback: "")

        var notes: [String] = []
        var st = statusOf(ctx, seat)
        _ = try ItemActions.change(st, StatusPatch(), add: addI, del: delI)
        var res = st.rpg?.resources ?? [:]
        for (raw, by) in wanted {
            let name: String
            if res[raw] != nil {
                name = raw
            } else if let found = res.keys.first(where: { $0.contains(raw) || raw.contains($0) }) {
                name = found
            } else {
                let avail = res.keys.sorted().joined(separator: "、")
                throw CocError("\(me)没有“\(raw)”。现有资源：\(avail.isEmpty ? "无" : avail)")
            }
            let nowVal = res[name] ?? 0
            if nowVal + by < 0 { throw CocError("\(name)不足，只剩 \(nowVal)") }
            let maxVal = c.rpg?.resources.first(where: { $0.name == name })?.max ?? 9999
            let to = min(maxVal, nowVal + by)
            notes.append("\(name) \(nowVal) → \(to)")
            res[name] = to
        }
        if hp < 0 {
            let hNote = try await hurt(ctx, seat: seat, d: DiceResult(expr: "\(-hp)", total: -hp, groups: []), o: HurtOptions(ignoreArmor: true), reason: reason)
            notes.insert(hNote, at: 0)
            st = statusOf(ctx, seat)
        }
        var set = StatusPatch()
        var nowRpg = st.rpg ?? RpgState()
        if hp > 0 {
            let h = try RpgRules.heal(c, st, amount: hp)
            set = h.set
            if let hr = h.set.rpg { nowRpg = hr }
            notes.append(h.note)
        }
        if !wanted.isEmpty { nowRpg.resources = res }
        if temp > nowRpg.tempHp {
            nowRpg.tempHp = temp
            notes.append("临时生命 \(temp)")
        }
        if repair {
            nowRpg.armorLost = 0
            nowRpg.headArmorLost = 0
            notes.append("护甲修复如新")
        }
        if nowRpg != st.rpg { set.rpg = nowRpg }
        if luck != 0 && ctx.system == .cpred {
            let maxLuck = max(0, c.rpg?.stats["幸运"] ?? 0)
            let to = max(0, min(maxLuck, st.luck + luck))
            notes.append("幸运 \(st.luck) → \(to)")
            set.luck = to
        }
        if !addC.isEmpty || !delC.isEmpty || !condRounds.isEmpty {
            let m = Actions.mergeConditions(cur: st.conditions, curRounds: st.conditionRounds, addRaw: addC, delRaw: delC, explicitRounds: condRounds)
            set.conditions = m.conditions
            set.conditionRounds = m.rounds ?? (st.conditionRounds == nil ? nil : [:])
            if !m.added.isEmpty { notes.append("状态：\(m.added.joined(separator: "、"))") }
            if !m.removed.isEmpty { notes.append("解除：\(m.removed.joined(separator: "、"))") }
        }
        let base = set
        let now = st
        try await ctx.update { (s: GameState) throws -> [GameEvent] in
            let (full, itemNotes) = try ItemActions.change(s.status[seat.id] ?? now, base, add: addI, del: delI)
            notes += itemNotes
            if full == StatusPatch() { return [] }
            // 失去生命的部分已经单独写过日志
            let shown = hp < 0 ? Array(notes.dropFirst()) : ([reason] + notes)
            return [GameEvent.status(seatId: seat.id, set: full, note: shown.filter { !$0.isEmpty }.joined(separator: "；"))]
        }
        return "\(me)：\(notes.isEmpty ? "没有变化" : notes.joined(separator: "；"))"
    }

    private static func deathSave(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let seat = try Actions.findSeat(ctx.state(), name: try a.str("character"))
        let me = seat.displayName
        if statusOf(ctx, seat).life != .dying { throw CocError("\(me)现在不需要死亡豁免") }
        if seat.control != .ai, let gates = ctx.gates {
            try await gates.confirmRoll(seat: seat, what: "死亡豁免")
        }
        let (r, x) = try RpgRules.deathSave(seat.character!, statusOf(ctx, seat), rng: ctx.rng)
        try await ctx.emit([
            .test(TestBody(checkId: CocChars.newId(), seatId: seat.id, name: me, skillName: "死亡豁免", result: r)),
            .status(seatId: seat.id, set: x.set, note: x.note),
        ])
        return "\(me) 死亡豁免：\(RpgRules.describe(r))。\(x.note)"
    }

    private static func rest(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let kind: String
        switch ctx.system {
        case .dnd5e: kind = try a.choice("kind", fallback: "", "short", "long")
        case .cpred: kind = try a.choice("kind", fallback: "", "day", "session")
        default: kind = "long"
        }
        let dice = try a.int("hit_dice", 0, 20, fallback: 0)
        let s = ctx.state()
        var evs: [GameEvent] = []
        var lines: [String] = []
        for seat in s.investigators {
            let x = try RpgRules.rest(seat.character!, s.status[seat.id] ?? Status.initial(seat.character!), kind: kind, hitDice: dice, rng: ctx.rng)
            evs.append(.status(seatId: seat.id, set: x.set, note: x.note))
            lines.append("\(seat.displayName)：\(x.note)")
        }
        try await ctx.emit(evs)
        return lines.joined(separator: "\n")
    }

    static func initiative(_ ctx: ActionContext, _ a: Args) throws -> [Combatant] {
        let s = ctx.state()
        let npcArgs = try a.objects("npcs")
        let pcs = s.here.filter { s.status[$0.id]?.life == .ok }.compactMap { seat -> Combatant? in
            guard let ch = seat.character else { return nil }
            let total = (try? RpgRules.initiative(ch, status: s.status[seat.id], rng: ctx.rng).total) ?? 0
            return Combatant(id: seat.id, name: seat.displayName, dex: total, seatId: seat.id)
        }
        let npcs = try npcArgs.enumerated().map { i, n in
            let initVal = ctx.rng(ctx.system == .cpred ? 10 : 20) + (try n.int("initiative", -99, 99, fallback: 0))
            return try Actions.makeNpc(system: ctx.system, id: "npc\(i)", n, dex: initVal)
        }
        return (pcs + npcs).sorted { $0.dex > $1.dex }
    }
}

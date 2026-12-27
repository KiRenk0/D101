import Foundation

/// 真人玩家参与掷骰的时机。AI 座位不会触发。
public protocol Gates: AnyObject {
    func confirmRoll(seat: Seat, what: String) async throws
    func offerLuck(seat: Seat, result: CheckResult, cost: Int) async throws -> Bool
}

public final class ActionContext {
    public let state: () -> GameState
    public let emit: ([GameEvent]) async throws -> Void
    public let rng: Rng
    public let gates: Gates?
    public let lookupModule: (String) -> String
    public let lookupLore: (String) -> String
    public let system: RuleSystem
    public let lookupRules: (String) -> String
    public let check: RuleSheet?
    /// 按写入那一刻的状态生成事件，用于不能被别人的操作打断的修改
    public let update: (@escaping (GameState) throws -> [GameEvent]) async throws -> Void
    /// 带着问题看当前地图的底图
    public let lookMap: ((String) async throws -> String)?
    /// 放到桌上的随机表和牌堆
    public let tables: [RandomTable]

    public init(
        state: @escaping () -> GameState,
        emit: @escaping ([GameEvent]) async throws -> Void,
        rng: @escaping Rng = Dice.crypto,
        gates: Gates? = nil,
        lookupModule: @escaping (String) -> String = { _ in "" },
        lookupLore: @escaping (String) -> String = { _ in "" },
        system: RuleSystem = .coc7,
        lookupRules: @escaping (String) -> String = { _ in "" },
        check: RuleSheet? = nil,
        update: ((@escaping (GameState) throws -> [GameEvent]) async throws -> Void)? = nil,
        lookMap: ((String) async throws -> String)? = nil,
        tables: [RandomTable] = []
    ) {
        self.state = state; self.emit = emit; self.rng = rng; self.gates = gates
        self.lookupModule = lookupModule; self.lookupLore = lookupLore
        self.system = system; self.lookupRules = lookupRules; self.check = check
        self.lookMap = lookMap
        self.tables = tables
        self.update = update ?? { build in try await emit(try build(state())) }
    }
}

/// 读取并校验动作参数。模型常把数字写成字符串，这里一并接受。
final class Args {
    let o: [String: JsonValue]
    init(_ o: [String: JsonValue]) { self.o = o }

    private func bad(_ key: String, _ why: String) -> CocError {
        CocError("参数不正确：\(key) \(why)")
    }

    private func raw(_ key: String) -> JsonValue? {
        guard let v = o[key], !v.isNull else { return nil }
        return v
    }

    func has(_ key: String) -> Bool { raw(key) != nil }

    func str(_ key: String, fallback: String? = nil) throws -> String {
        guard let v = raw(key) else {
            if let fallback { return fallback }
            throw bad(key, "不能为空")
        }
        switch v {
        case .string(let s): return s
        case .number: return v.asString
        default: throw bad(key, "应为文字")
        }
    }

    func int(_ key: String, _ min: Int, _ max: Int, fallback: Int? = nil) throws -> Int {
        guard raw(key) != nil else {
            if let fallback { return fallback }
            throw bad(key, "不能为空")
        }
        let s = try str(key).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let d = Double(s), d.isFinite, d.truncatingRemainder(dividingBy: 1.0) == 0.0 else {
            throw bad(key, "应为整数")
        }
        let n = Int(d)
        guard n >= min && n <= max else { throw bad(key, "须在 \(min)–\(max) 之间") }
        return n
    }

    func optInt(_ key: String, _ min: Int, _ max: Int) throws -> Int? {
        has(key) ? try int(key, min, max) : nil
    }

    /// 可以留空的数字；没有给出时保留原值，空文字表示清空
    func number(_ key: String, fallback: Double?) throws -> Double? {
        guard has(key) else { return fallback }
        let t = try str(key).trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return nil }
        guard let v = Double(t), v.isFinite else { throw bad(key, "应为数字") }
        return v
    }

    func map(_ key: String) throws -> [String: Int] {
        guard let v = raw(key) else { return [:] }
        guard case .object(let obj) = v else { throw bad(key, "应为对象") }
        let sub = Args(obj)
        var out: [String: Int] = [:]
        for k in obj.keys {
            out[k] = try sub.int(k, -9999, 9999)
        }
        return out
    }

    func bool(_ key: String, fallback: Bool = false) throws -> Bool {
        guard let v = raw(key) else { return fallback }
        guard case .bool(let b) = v else { throw bad(key, "应为 true 或 false") }
        return b
    }

    func list(_ key: String) throws -> [String] {
        guard let v = raw(key) else { return [] }
        guard case .array(let arr) = v else { throw bad(key, "应为列表") }
        return try arr.map { item in
            guard case .string(let s) = item else { throw bad(key, "应为文字列表") }
            return s
        }
    }

    func objects(_ key: String) throws -> [Args] {
        guard let v = raw(key) else { return [] }
        guard case .array(let arr) = v else { throw bad(key, "应为列表") }
        return try arr.map { item in
            guard case .object(let obj) = item else { throw bad(key, "格式不正确") }
            return Args(obj)
        }
    }

    func choice(_ key: String, fallback: String, _ options: String...) throws -> String {
        let v = try str(key, fallback: fallback)
        if !options.contains(v) {
            throw bad(key, "只能是 \(options.joined(separator: "、"))")
        }
        return v
    }

    var difficulty: Difficulty {
        get throws {
            switch try choice("difficulty", fallback: "regular", "regular", "hard", "extreme") {
            case "hard": return .hard
            case "extreme": return .extreme
            default: return .regular
            }
        }
    }

    var bonus: Int {
        get throws { try int("bonus", -2, 2, fallback: 0) }
    }
}

/// AI KP 与真人 KP 共用的动作。所有骰子和数值变化都在这里发生。
public enum Actions {
    public static let tools: [ToolDef] = {
        (try? JsonCodec.decode([ToolDef].self, from: GameData.text("tools.json"))) ?? []
    }()

    private static let rulesTool: ToolDef? = {
        try? JsonCodec.decode(ToolDef.self, from: GameData.text("tool-rules.json"))
    }()

    /// - Parameters:
    ///   - rules: 本局选用了规则书，另给查阅工具
    ///   - picture: 当前地图有底图，另给看图工具
    ///   - tables: 桌上有随机表或牌堆，另给抽表工具
    ///   - now: 按当前局面省去用不上的工具，未传时返回完整列表
    public static func toolsFor(_ s: RuleSystem, rules: Bool = false, picture: Bool = false, tables: Bool = false, now: GameState? = nil) -> [ToolDef] {
        var all = s == .coc7 ? tools : (RpgActions.tools[s.rawValue] ?? [])
        if let tool = RulingActions.tool(s) { all.append(tool) }
        if let tool = PartyActions.tool { all.append(tool) }
        if let tool = MemoryActions.tool { all.append(tool) }
        all += WorldActions.tools
        all += SceneActions.tools
        all += JourneyActions.tools
        if rules, let tool = rulesTool { all.append(tool) }
        if picture, let tool = MapActions.lookTool { all.append(tool) }
        if tables, let tool = DeskActions.drawTool { all.append(tool) }
        guard let now else { return all }
        return all.filter { tool in
            switch tool.name {
            case "split_party": return now.investigators.count > 1
            case "set_light", "noise": return now.board != nil
            case "travel": return now.places.count > 1
            case "downtime": return now.hours >= Journey.dayHours || !now.projects.isEmpty
            case "base": return now.hours > 0 || !now.places.isEmpty || !now.bases.isEmpty
            default: return true
            }
        }
    }

    private static let sharedTools: Set<String> = [
        "roll_dice", "give_clue", "set_scene", "whisper", "combat", "move_item",
        "lookup_module", "lookup_lore", "lookup_rules",
    ]
    static let noTick: Set<String> = [Skills.credit, Skills.mythos]

    /// 不在跑团时整理角色卡上的物品，规则与局内相同。
    public static func moveOnCard(_ card: Character, _ m: ItemMsg) async throws -> Character {
        try await ItemActions.onCard(card, m)
    }

    public static func findSeat(_ s: GameState, name: String) throws -> Seat {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = s.investigators
        if let exact = all.first(where: { $0.id == n || $0.displayName == n || $0.name == n }) {
            return exact
        }
        let near = n.isEmpty ? [] : all.filter { $0.displayName.contains(n) || n.contains($0.displayName) }
        if near.count == 1 { return near[0] }
        let list = all.map(\.displayName).joined(separator: "、")
        let pc = RpgSystem.pc(all.first?.character?.system ?? .coc7)
        throw CocError("没有叫“\(name)”的\(pc)。在场的有：\(list.isEmpty ? "无" : list)")
    }

    public static func findEnemy(_ s: GameState, name: String) -> Combatant? {
        guard let c = s.combat else { return nil }
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let npcs = c.order.filter { $0.seatId == nil }
        if let exact = npcs.first(where: { $0.id == n || $0.name == n }) { return exact }
        let near = n.isEmpty ? [] : npcs.filter { $0.name.contains(n) || n.contains($0.name) }
        return near.count == 1 ? near[0] : nil
    }

    static func hurtEnemy(
        _ ctx: ActionContext,
        enemy: Combatant,
        amount: Int,
        armorOverride: Int?,
        half: Bool = false,
        head: Bool = false,
        halfArmor: Bool = false,
        ignoreArmor: Bool = false,
        critical: Bool = false
    ) async throws -> String {
        guard let combat = ctx.state().combat, let hp = enemy.hp, let hpMax = enemy.hpMax else { return "" }
        let raw = half ? amount / 2 : amount
        var taken = raw
        var blocked = 0
        var armor = enemy.armor
        var headArmor = enemy.headArmor
        var worn = false

        switch ctx.system {
        case .cpred:
            let curSp = ignoreArmor ? 0 : (armorOverride ?? (head ? (headArmor ?? armor) : armor) ?? 0)
            let effSp = halfArmor ? (curSp + 1) / 2 : curSp
            var through = max(0, raw - effSp)
            blocked = min(effSp, raw)
            if through > 0 && effSp > 0 && !ignoreArmor && armorOverride == nil {
                if head, let ha = headArmor, ha > 0 { headArmor = ha - 1; worn = true }
                else if !head, let ba = armor, ba > 0 { armor = ba - 1; worn = true }
            }
            if head { through *= 2 }
            taken = through + (critical ? 5 : 0)
        case .coc7, .custom:
            let effArmor = ignoreArmor ? 0 : max(0, armorOverride ?? armor ?? 0)
            blocked = min(effArmor, raw)
            taken = max(0, raw - effArmor)
        case .dnd5e:
            break
        }

        let nextHp = max(0, hp - taken)
        let injury = Rules.enemyInjury(hp: nextHp, hpMax: hpMax)
        var updated = enemy
        updated.hp = nextHp; updated.armor = armor; updated.headArmor = headArmor; updated.injury = injury
        var nextCombat = combat
        nextCombat.order = combat.order.map { $0.id == enemy.id ? updated : $0 }
        try await ctx.emit([.combat(nextCombat, note: "\(enemy.name)：\(injury)")])
        let armorNote = blocked > 0 ? "护甲挡下 \(blocked) 点，" : ""
        let wearNote = worn ? "，护甲磨损为 \((head ? updated.headArmor : updated.armor) ?? 0)" : ""
        return "\(enemy.name) \(armorNote)失去 \(taken) 点生命（剩余 \(nextHp)/\(hpMax)，\(injury)\(wearNote)）"
    }

    struct MergedConditions {
        let conditions: [String]
        let rounds: [String: Int]?
        let added: [String]
        let removed: [String]
    }

    static func mergeConditions(
        cur: [String], curRounds: [String: Int]?,
        addRaw: [String], delRaw: [String], explicitRounds: [String: Int]
    ) -> MergedConditions {
        var list = cur
        var rounds = curRounds ?? [:]
        var added: [String] = []
        var removed: [String] = []
        for d in delRaw {
            let (name, _) = Rules.parseCondition(d)
            let before = list.count
            list.removeAll { $0 == name || $0 == d }
            if list.count != before { removed.append(name) }
            rounds.removeValue(forKey: name)
            rounds.removeValue(forKey: d)
        }
        for raw in addRaw {
            let (name, parsed) = Rules.parseCondition(raw)
            if name.isEmpty { continue }
            if !list.contains(name) { list.append(name) }
            if let r = parsed, r > 0 {
                rounds[name] = r
                added.append(Status.formatCondition(name, rounds: [name: r]))
            } else {
                added.append(name)
            }
        }
        for (rawKey, rVal) in explicitRounds where rVal > 0 {
            let (name, _) = Rules.parseCondition(rawKey)
            if name.isEmpty { continue }
            if !list.contains(name) { list.append(name) }
            rounds[name] = rVal
        }
        return MergedConditions(conditions: list, rounds: rounds.isEmpty ? nil : rounds, added: added, removed: removed)
    }

    private static func findCocWeapon(_ seat: Seat, name: String) throws -> Weapon {
        let all = seat.character?.weapons ?? []
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = all.first(where: { $0.name == n }) { return exact }
        if !n.isEmpty, let near = all.first(where: { $0.name.contains(n) || n.contains($0.name) }) { return near }
        if n == "徒手" || n == "拳头" || n == "斗殴" {
            return Weapon(name: "徒手", skill: Skills.brawl, damage: "1D3+DB")
        }
        let avail = (all.map(\.name) + ["徒手"]).joined(separator: "、")
        throw CocError("\(seat.displayName)没有“\(name)”。可用武器：\(avail)")
    }

    static func makeNpc(system: RuleSystem, id: String, _ n: Args, dex: Int) throws -> Combatant {
        let hp = try n.optInt("hp", 1, 9999)
        let armor: Int?
        switch system {
        case .dnd5e: armor = try n.optInt("ac", 1, 40)
        case .cpred: armor = try n.optInt("sp", 0, 30)
        default: armor = try n.optInt("armor", 0, 999)
        }
        let headArmor = system == .cpred ? (try n.optInt("head_sp", 0, 30) ?? armor) : nil
        return Combatant(id: id, name: try n.str("name"), dex: dex, seatId: nil, hp: hp, hpMax: hp, armor: armor, headArmor: headArmor, injury: hp.map { Rules.enemyInjury(hp: $0, hpMax: $0) })
    }

    public static func describe(_ r: CheckResult) -> String { Prompts.describeCheck(r) }

    private static func hiddenVis(_ hidden: Bool) -> Visibility { hidden ? .kp : .public }
    private static func joinNote(_ xs: String...) -> String { xs.filter { !$0.isEmpty }.joined(separator: "；") }

    private struct CheckOptions {
        var difficulty: Difficulty = .regular
        var bonus: Int = 0
        var hidden: Bool = false
        var reason: String? = nil
        var pushed: Bool = false
        var final: Bool = false
        var checkId: String = CocChars.newId()
    }

    private struct Checked {
        let result: CheckResult
        let name: String
        let luckSpent: Int
    }

    private static func doCheck(_ ctx: ActionContext, seat: Seat, skill: String, o: CheckOptions) async throws -> Checked {
        guard let card = seat.character else { throw CocError("座位没有角色卡") }
        let human = seat.control != .ai && !o.hidden
        let curSt = ctx.state().status[seat.id] ?? Status.initial(card)
        if human, let gates = ctx.gates {
            let reason = (o.reason?.isEmpty == false) ? "：\(o.reason!)" : ""
            try await gates.confirmRoll(seat: seat, what: "\(Sheet.resolve(card, raw: skill, status: curSt).name)检定\(reason)")
        }
        let stBefore = ctx.state().status[seat.id] ?? Status.initial(card)
        let v = Sheet.resolve(card, raw: skill, status: stBefore)
        // 有人帮忙时多一颗奖励骰，用过就没了
        let boost: GameEvent? = o.pushed || o.hidden ? nil : SceneActions.boost(ctx, seat)
        var result = Rules.check(skill: v.value, difficulty: o.difficulty, bonus: min(2, o.bonus + (boost == nil ? 0 : 1)), rng: ctx.rng)
        let vis = hiddenVis(o.hidden)
        func makeEv(spent: Int?) -> GameEvent {
            .check(CheckBody(checkId: o.checkId, seatId: seat.id, name: seat.displayName, skillName: v.name, result: result, pushed: o.pushed, final: o.final, luckSpent: spent, reason: o.reason), vis: vis)
        }
        try await ctx.emit([makeEv(spent: nil)] + (boost.map { [$0] } ?? []))

        var spent = 0
        let cost = Rules.luckCost(result)
        let luckNow = ctx.state().status[seat.id]?.luck ?? stBefore.luck
        if human && !o.pushed && !o.final && v.kind != .luck && v.kind != .san,
           let cost, cost <= luckNow, let gates = ctx.gates,
           try await gates.offerLuck(seat: seat, result: result, cost: cost) {
            spent = cost
            let level: Level
            switch result.difficulty {
            case .extreme: level = .extreme
            case .hard: level = .hard
            case .regular: level = .regular
            }
            result = CheckResult(roll: result.roll, skill: result.skill, difficulty: result.difficulty, target: result.target, level: level, success: true)
            let latestLuck = ctx.state().status[seat.id]?.luck ?? luckNow
            try await ctx.emit([
                makeEv(spent: cost),
                .status(seatId: seat.id, set: StatusPatch(luck: max(0, latestLuck - cost)), note: "花费 \(cost) 点幸运"),
            ])
        }
        let stAfter = ctx.state().status[seat.id] ?? stBefore
        if result.success && v.kind == .skill && spent == 0 && result.roll.bonus <= 0 && !noTick.contains(v.name) && !stAfter.ticked.contains(v.name) {
            try await ctx.emit([.status(seatId: seat.id, set: StatusPatch(ticked: stAfter.ticked + [v.name]), note: "", vis: vis)])
        }
        return Checked(result: result, name: v.name, luckSpent: spent)
    }

    public static func push(_ ctx: ActionContext, checkId: String) async throws -> String {
        let past = ctx.state().events.compactMap { e -> (CheckBody, Visibility)? in
            if case .check(let b) = e.kind, b.checkId == checkId { return (b, e.vis) }
            return nil
        }
        guard let (last, vis) = past.last, let seatId = last.seatId else {
            throw CocError("找不到这次检定")
        }
        if past.contains(where: { $0.0.pushed }) { throw CocError("同一次检定只能孤注一掷一次") }
        if last.final { throw CocError("这类检定不能孤注一掷") }
        if !Rules.canPush(last.result) { throw CocError("只有失败且不是大失败的检定才能孤注一掷") }
        let seat = try findSeat(ctx.state(), name: seatId)
        let r = try await doCheck(ctx, seat: seat, skill: last.skillName, o: CheckOptions(
            difficulty: last.result.difficulty, bonus: last.result.roll.bonus,
            hidden: vis == .kp, reason: last.reason, pushed: true, checkId: checkId
        ))
        return "\(seat.displayName)孤注一掷 \(r.name)：\(describe(r.result))"
    }

    public static func run(_ ctx: ActionContext, name: String, args: [String: JsonValue], fromModel: Bool = false) async throws -> String {
        let a = Args(args)
        // 模型漏登记时先退回请求，避免掷完伤害却没有地方扣血。真人 KP 仍可单独掷骰。
        if fromModel && ctx.system == .coc7 {
            if name == "combat", ["start", "add"].contains(try a.str("action")), try a.objects("npcs").contains(where: { !$0.has("hp") }) {
                throw CocError("请给每个敌人填写 hp 后重新登记")
            }
            if name == "attack", try !a.bool("reload") {
                let s = ctx.state()
                let target = try a.str("target")
                guard let enemy = findEnemy(s, name: target) else {
                    throw CocError("尚未掷骰。请先用 combat \(s.combat == nil ? "start" : "add") 登记\(target)的 dex、hp 和 armor，再按顺序用 attack")
                }
                if enemy.hp == nil { throw CocError("\(target)没有登记生命，尚未掷骰，请先核对敌人数值") }
            }
        }
        if MapActions.names.contains(name) {
            // 地图和迷雾由全队共用，分头行动时改动会让另一组看到
            if ctx.state().split != nil && name != "map_area" && name != "look_map" {
                throw CocError("分头行动时不能改动共用的地图，请用文字描述位置，会合后再用")
            }
            return try await MapActions.run(ctx, name: name, a)
        }
        if DeskActions.names.contains(name) { return try await DeskActions.run(ctx, name: name, a) }
        if RulingActions.names.contains(name) {
            if fromModel && name != "offer_ruling" { throw CocError("只有真人可以回应裁定或修改桌规") }
            return try await RulingActions.run(ctx, name: name, a)
        }
        if JourneyActions.names.contains(name) { return try await JourneyActions.run(ctx, name: name, a) }
        if SceneActions.names.contains(name) { return try await SceneActions.run(ctx, name: name, a) }
        if WorldActions.names.contains(name) { return try await WorldActions.run(ctx, name: name, a, fromModel: fromModel) }
        if name == MemoryActions.name { return try await MemoryActions.run(ctx, a, fromModel: fromModel) }
        if name == PartyActions.name { return try await PartyActions.run(ctx, a, fromModel: fromModel) }
        if name != "attack" && name != "npc_attack" { return try await runRules(ctx, name, a) }
        // 攻击照规则结算，再附上地图上的距离。以攻击前的位置为准；参数不对时由动作本身报错
        var hint = ""
        if let who = try? findSeat(ctx.state(), name: a.str(ctx.system == .coc7 ? "investigator" : "character")),
           let target = try? a.str(name == "attack" ? "target" : "npc") {
            hint = MapActions.hint(ctx.state(), who.displayName, target)
        }
        return try await runRules(ctx, name, a) + hint
    }

    static func runRules(_ ctx: ActionContext, _ name: String, _ a: Args) async throws -> String {
        if ctx.system != .coc7 && !sharedTools.contains(name) {
            return try await RpgActions.run(ctx, name: name, a: a)
        }
        switch name {
        case "request_check":
            let seat = try findSeat(ctx.state(), name: try a.str("investigator"))
            let r = try await doCheck(ctx, seat: seat, skill: try a.str("skill"), o: CheckOptions(
                difficulty: try a.difficulty, bonus: try a.bonus, hidden: try a.bool("hidden"), reason: try a.str("reason", fallback: "")
            ))
            let luck = r.luckSpent > 0 ? "（花费 \(r.luckSpent) 点幸运改为成功）" : ""
            return "\(seat.displayName) \(r.name)：\(describe(r.result))\(luck)"

        case "npc_check":
            let npc = try a.str("npc")
            let skill = try a.str("skill")
            let hidden = try a.bool("hidden", fallback: true)
            let r = Rules.check(skill: try a.int("value", 1, 999), difficulty: try a.difficulty, bonus: try a.bonus, rng: ctx.rng)
            try await ctx.emit([.check(CheckBody(checkId: CocChars.newId(), seatId: nil, name: npc, skillName: skill, result: r), vis: hiddenVis(hidden))])
            return "\(npc) \(skill)：\(describe(r))"

        case "opposed_check":
            let seat = try findSeat(ctx.state(), name: try a.str("investigator"))
            let npc = try a.str("npc")
            let npcSkill = try a.str("npc_skill")
            let npcValue = try a.int("npc_value", 1, 999)
            let melee = try a.choice("kind", fallback: "opposed", "opposed", "melee") == "melee"
            let attacking = try a.choice("attacker", fallback: "npc", "investigator", "npc") == "investigator"
            let dodge = try a.choice("defense", fallback: "dodge", "dodge", "fightback") == "dodge"
            let mine = try await doCheck(ctx, seat: seat, skill: try a.str("skill"), o: CheckOptions(bonus: try a.bonus, reason: "与\(npc)对抗", final: true))
            let theirs = Rules.check(skill: npcValue, rng: ctx.rng)
            try await ctx.emit([.check(CheckBody(checkId: CocChars.newId(), seatId: nil, name: npc, skillName: npcSkill, result: theirs))])
            let me = seat.displayName
            let verdict: String
            if !melee {
                switch Rules.opposed(skillA: mine.result.skill, a: mine.result.level, skillB: npcValue, b: theirs.level) {
                case "a": verdict = "\(me)获胜"
                case "b": verdict = "\(npc)获胜"
                default: verdict = "平局，双方僵持"
                }
            } else {
                let (atk, def) = attacking ? (me, npc) : (npc, me)
                let res = attacking
                    ? Rules.resolveMelee(attack: mine.result.level, defend: theirs.level, dodge: dodge)
                    : Rules.resolveMelee(attack: theirs.level, defend: mine.result.level, dodge: dodge)
                switch res {
                case "none": verdict = "双方都没有命中"
                case "attacker": verdict = "\(atk)命中，应掷伤害"
                default: verdict = dodge ? "\(def)成功闪避" : "\(def)反击命中，应掷伤害"
                }
            }
            return "\(me) \(mine.name)：\(describe(mine.result))\n\(npc) \(npcSkill)：\(describe(theirs))\n判定：\(verdict)"

        case "attack":
            return try await cocAttack(ctx, a)

        case "roll_dice":
            let label = try a.str("label", fallback: "掷骰")
            let hidden = try a.bool("hidden")
            let r = try Dice.roll(try a.str("expr"), rng: ctx.rng)
            try await ctx.emit([.roll(label: label, result: r, vis: hiddenVis(hidden))])
            return "\(label)：\(r.expr) = \(r.total)"

        case "san_check":
            return try await sanCheck(ctx, a)

        case "apply_damage":
            let who = try a.str("investigator")
            let armor = try a.int("armor", 0, 999, fallback: 0)
            let hasArmor = a.has("armor")
            let reason = try a.str("reason", fallback: "")
            let seat: Seat
            do {
                seat = try findSeat(ctx.state(), name: who)
            } catch let e as CocError {
                guard let enemy = findEnemy(ctx.state(), name: who), enemy.hp != nil else { throw e }
                let roll = try Dice.roll(try a.str("damage"), rng: ctx.rng)
                if !roll.groups.isEmpty { try await ctx.emit([.roll(label: "对\(enemy.name)的伤害", result: roll)]) }
                return try await hurtEnemy(ctx, enemy: enemy, amount: roll.total, armorOverride: hasArmor ? armor : nil)
            }
            if ctx.state().status[seat.id]?.life == .dead { throw CocError("\(seat.displayName)已经死亡") }
            let roll = try Dice.roll(try a.str("damage"), rng: ctx.rng)
            return try await hurt(ctx, seat: seat, amount: roll.total, armor: armor, reason: reason, rollEv: roll.groups.isEmpty ? nil : .roll(label: "对\(seat.displayName)的伤害", result: roll))

        case "update_status":
            return try await updateStatus(ctx, a)

        case "new_day":
            let s = ctx.state()
            let evs = s.investigators.compactMap { seat -> GameEvent? in
                guard let st = s.status[seat.id] else { return nil }
                return .status(seatId: seat.id, set: StatusPatch(dayStartSan: st.san, sanLostToday: 0), note: "新的一天")
            }
            try await ctx.emit(evs)
            return "已进入新的一天"

        case "give_clue":
            let title = try a.str("title")
            let text = try a.str("text")
            let to = try a.list("to")
            let vis: Visibility = to.isEmpty ? .public : .seats(try to.map { try findSeat(ctx.state(), name: $0).id })
            let old = ctx.state().clueList.first(where: { $0.title == title })
            try await ctx.emit([.clue(clueId: old?.clueId ?? CocChars.newId(), title: title, text: text, vis: vis)])
            return "线索“\(title)”已记录"

        case "set_scene":
            return try await WorldActions.setScene(ctx, a)

        case "whisper":
            let to = try a.list("to")
            if to.isEmpty { throw CocError("参数不正确：to 不能为空") }
            let vis = Visibility.seats(try to.map { try findSeat(ctx.state(), name: $0).id })
            try await ctx.emit([.message(.narration, speaker: "KP", text: try a.str("text"), vis: vis)])
            return "已私下告知"

        case "combat":
            return try await combatAction(ctx, a)

        case "move_item":
            return try await ItemActions.move(ctx, a)

        case "lookup_module":
            let res = ctx.lookupModule(try a.str("query"))
            return res.isEmpty ? "模组里没有找到相关内容" : res

        case "lookup_lore":
            let res = ctx.lookupLore(try a.str("query"))
            return res.isEmpty ? "资料里没有找到相关内容" : res

        case "lookup_rules":
            let res = ctx.lookupRules(try a.str("query"))
            return res.isEmpty ? "规则书里没有找到相关内容" : res

        default:
            throw CocError("没有名为 \(name) 的工具")
        }
    }

    private static func cocAttack(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let seat = try findSeat(ctx.state(), name: try a.str("investigator"))
        let w = try findCocWeapon(seat, name: try a.str("weapon"))
        guard let c = seat.character else { throw CocError("座位没有角色卡") }
        let me = seat.displayName
        var st = ctx.state().status[seat.id] ?? Status.initial(c)
        let maxAmmo = Rules.parseWeaponInt(w.ammo)

        if try a.bool("reload") {
            if maxAmmo <= 0 { throw CocError("\(w.name)不需要装填弹药") }
            var ammo = st.ammo ?? [:]
            ammo[w.name] = maxAmmo
            try await ctx.emit([.status(seatId: seat.id, set: StatusPatch(ammo: ammo), note: "\(w.name)装填弹药至 \(maxAmmo)/\(maxAmmo)")])
            return "\(me)为\(w.name)装填弹药至 \(maxAmmo)/\(maxAmmo)"
        }

        let target = try a.str("target")
        let enemy = findEnemy(ctx.state(), name: target)
        let armorOverride = try a.optInt("armor", 0, 999)
        let impale = a.has("impale") ? try a.bool("impale") : Rules.isImpaling(w)
        let isFirearm = (w.skill.hasPrefix("射击:") && !w.skill.contains("弓")) || maxAmmo > 0
        let mode = a.has("mode") ? try a.choice("mode", fallback: "single", "single", "multi", "auto", "melee") : (isFirearm ? "single" : "melee")
        let skillName = w.skill.isEmpty ? (isFirearm ? "射击:手枪" : Skills.brawl) : w.skill
        let db = c.derived.db
        let damageExpr = w.damage.isEmpty ? "1D3+DB" : w.damage
        _ = try Dice.range(Rules.replaceDb(damageExpr, db: db))

        func resolveDamage(normalHits: Int, impaleHits: Int) async throws -> String {
            let totalHits = normalHits + impaleHits
            var totalDmg = 0
            var details: [String] = []
            for _ in 0..<normalHits {
                let d = try Rules.cocDamage(damageExpr, db: db, extreme: false, impale: impale, rng: ctx.rng)
                totalDmg += d.total
                details.append("普通 \(d.total)")
            }
            for _ in 0..<impaleHits {
                let d = try Rules.cocDamage(damageExpr, db: db, extreme: true, impale: impale, rng: ctx.rng)
                totalDmg += d.total
                details.append(d.impaled ? "贯穿 \(d.total)（满伤 \(d.maxPart)+掷 \(d.roll?.total ?? 0)）" : "极难满伤 \(d.total)")
            }
            let suffix = totalHits > 1 ? "（命中 \(totalHits) 发）" : (impaleHits > 0 ? (impale ? "（贯穿）" : "（满伤）") : "")
            try await ctx.emit([.roll(label: "\(w.name)伤害\(suffix)", result: DiceResult(expr: Rules.replaceDb(damageExpr, db: db), total: totalDmg, groups: []))])
            let detailStr = (details.count > 1 || impaleHits > 0) ? "（\(details.joined(separator: "，"))）" : ""
            let msg = "造成 \(totalDmg) 点伤害\(detailStr)"
            if let enemy, enemy.hp != nil {
                let hurtLine = try await hurtEnemy(ctx, enemy: enemy, amount: totalDmg, armorOverride: armorOverride)
                if !hurtLine.isEmpty { return "\(msg)。\(hurtLine)" }
            }
            return "\(msg)，请结合\(target)的护甲处理"
        }

        if mode != "melee" {
            let defaultShots = mode == "auto" ? 3 : (mode == "multi" ? 2 : 1)
            let shots = try a.int("shots", 1, 100, fallback: defaultShots)
            if maxAmmo > 0 {
                let curAmmo = st.ammo?[w.name] ?? maxAmmo
                if curAmmo < shots { throw CocError("\(w.name)弹药不足（剩余 \(curAmmo)/\(maxAmmo)），请先装填或减少发数") }
            }
            if seat.control != .ai, let gates = ctx.gates {
                try await gates.confirmRoll(seat: seat, what: "\(w.name)射击（\(target)）")
            }
            st = ctx.state().status[seat.id] ?? st
            let v = Sheet.resolve(c, raw: skillName, status: st)
            let mal = Rules.parseWeaponInt(w.malfunction, fallback: 100)
            var res = Rules.cocFirearm(skill: v.value, difficulty: try a.difficulty, bonus: try a.bonus, malfunction: mal, mode: mode, shots: shots, rng: ctx.rng)
            var lines: [String] = []
            for (i, vol) in res.volleys.enumerated() {
                if vol.impossible {
                    lines.append("第 \(i + 1) 轮点射（\(vol.bullets) 发）：难度过高无法命中")
                } else {
                    let reason = mode == "single" ? "射击\(target)" : "射击\(target)（第 \(i + 1) 轮，\(vol.bullets) 发）"
                    try await ctx.emit([.check(CheckBody(checkId: CocChars.newId(), seatId: seat.id, name: me, skillName: v.name, result: vol.check, final: mode != "single", reason: reason))])
                    let prefix = mode == "single" ? "\(me) \(v.name)" : "第 \(i + 1) 轮点射（\(vol.bullets) 发）"
                    lines.append("\(prefix)：\(describe(vol.check))\(vol.malfunctioned ? "【故障卡壳！】" : "")")
                }
            }
            if mode == "single" && res.volleys.count == 1 && !res.malfunctioned && !res.volleys[0].check.success && seat.control != .ai,
               let cost = Rules.luckCost(res.volleys[0].check), cost <= st.luck, let gates = ctx.gates,
               try await gates.offerLuck(seat: seat, result: res.volleys[0].check, cost: cost) {
                let luckNow = ctx.state().status[seat.id]?.luck ?? st.luck
                let oldC = res.volleys[0].check
                let upLvl: Level = oldC.difficulty == .extreme ? .extreme : (oldC.difficulty == .hard ? .hard : .regular)
                let upgraded = CheckResult(roll: oldC.roll, skill: oldC.skill, difficulty: oldC.difficulty, target: oldC.target, level: upLvl, success: true)
                try await ctx.emit([
                    .check(CheckBody(checkId: CocChars.newId(), seatId: seat.id, name: me, skillName: v.name, result: upgraded, luckSpent: cost, reason: "射击\(target)")),
                    .status(seatId: seat.id, set: StatusPatch(luck: max(0, luckNow - cost)), note: "花费 \(cost) 点幸运"),
                ])
                let imp = (upLvl == .extreme || upLvl == .critical) ? 1 : 0
                let nor = 1 - imp
                res = FirearmResult(volleys: [VolleyResult(check: upgraded, bullets: 1, normalHits: nor, impaleHits: imp, malfunctioned: false, impossible: false)], normalHits: nor, impaleHits: imp, ammoUsed: 1, malfunctioned: false)
                lines[lines.count - 1] = "\(me) \(v.name)：\(describe(upgraded))（花费 \(cost) 点幸运改为成功）"
            }
            if maxAmmo > 0 {
                let latestSt = ctx.state().status[seat.id] ?? st
                let curAmmo = latestSt.ammo?[w.name] ?? maxAmmo
                let leftAmmo = max(0, curAmmo - res.ammoUsed)
                var nextAmmo = latestSt.ammo ?? [:]
                nextAmmo[w.name] = leftAmmo
                try await ctx.emit([.status(seatId: seat.id, set: StatusPatch(ammo: nextAmmo), note: "\(w.name)弹药 \(curAmmo) → \(leftAmmo)")])
                lines.append("弹药 \(curAmmo) → \(leftAmmo)/\(maxAmmo)")
            }
            if res.malfunctioned { lines.append("\(w.name)发生故障卡壳，剩余子弹未能射出") }
            lines.append(res.normalHits + res.impaleHits > 0 ? try await resolveDamage(normalHits: res.normalHits, impaleHits: res.impaleHits) : "没有命中")
            return lines.joined(separator: "\n")
        }

        let defense = try a.choice("defense", fallback: "none", "none", "dodge", "fightback")
        let hasDef = defense != "none" && a.has("npc_value")
        if !hasDef {
            let r = try await doCheck(ctx, seat: seat, skill: skillName, o: CheckOptions(difficulty: try a.difficulty, bonus: try a.bonus, reason: "攻击\(target)"))
            if !r.result.success { return "\(me)用\(w.name)攻击\(target)：\(describe(r.result))，没有命中" }
            let ext = r.result.level == .extreme || r.result.level == .critical
            return "\(me)用\(w.name)攻击\(target)：\(describe(r.result))。\n\(try await resolveDamage(normalHits: ext ? 0 : 1, impaleHits: ext ? 1 : 0))"
        }
        let npcSkill = try a.str("npc_skill", fallback: defense == "dodge" ? "闪避" : "格斗")
        let npcValue = try a.int("npc_value", 1, 999)
        let dodge = defense == "dodge"
        let mine = try await doCheck(ctx, seat: seat, skill: skillName, o: CheckOptions(bonus: try a.bonus, reason: "用\(w.name)攻击\(target)", final: true))
        let theirs = Rules.check(skill: npcValue, rng: ctx.rng)
        try await ctx.emit([.check(CheckBody(checkId: CocChars.newId(), seatId: nil, name: target, skillName: npcSkill, result: theirs))])
        let winner = Rules.resolveMelee(attack: mine.result.level, defend: theirs.level, dodge: dodge)
        let head = "\(me) \(mine.name)：\(describe(mine.result))\n\(target) \(npcSkill)：\(describe(theirs))"
        if winner == "attacker" {
            let ext = mine.result.level == .extreme || mine.result.level == .critical
            return "\(head)\n判定：\(me)命中。\n\(try await resolveDamage(normalHits: ext ? 0 : 1, impaleHits: ext ? 1 : 0))"
        }
        let resText = winner == "none" ? "双方都没有命中" : (dodge ? "\(target)成功闪避" : "\(target)反击命中，应对\(me)调用 apply_damage")
        return "\(head)\n判定：\(resText)"
    }

    private static func sanCheck(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let seat = try findSeat(ctx.state(), name: try a.str("investigator"))
        let me = seat.displayName
        let reason = try a.str("reason", fallback: "")
        let loss = try a.str("loss")
        _ = try Rules.parseSanLoss(loss)
        guard let st0 = ctx.state().status[seat.id], st0.san > 0 else {
            throw CocError("\(me)的理智已经归零")
        }
        if seat.control != .ai, let gates = ctx.gates {
            try await gates.confirmRoll(seat: seat, what: "理智检定\(reason.isEmpty ? "" : "：\(reason)")")
        }
        let st = ctx.state().status[seat.id] ?? st0
        let r = try Rules.sanCheck(san: st.san, dayStartSan: st.dayStartSan, lostToday: st.sanLostToday, loss: loss, bonus: 0, rng: ctx.rng)
        let sanity: Sanity? = r.permanent ? .permanent : ((r.indefinite && st.sanity != .permanent) ? .indefinite : nil)
        try await ctx.emit([
            .san(seatId: seat.id, reason: reason, expr: loss, result: r),
            .status(seatId: seat.id, set: StatusPatch(san: r.after, sanity: sanity, sanLostToday: st.sanLostToday + r.loss), note: r.loss == 0 ? "" : "理智 \(r.before) → \(r.after)"),
        ])
        var notes = ["\(me) 理智检定：掷出 \(r.roll.value)，\(r.fumble ? "大失败" : (r.success ? "成功" : "失败"))，损失 \(r.loss) 点，理智 \(r.before) → \(r.after)"]
        if r.permanent {
            notes.append("\(me)理智归零，陷入永久疯狂，不再受玩家控制")
        } else {
            var bout = false
            if r.needsIntCheck {
                if try await doCheck(ctx, seat: seat, skill: "智力", o: CheckOptions(reason: "是否理解了眼前的恐怖", final: true)).result.success {
                    bout = true
                    let mad = Rules.rollMadness(rng: ctx.rng)
                    let cur = ctx.state().status[seat.id] ?? st
                    let condName = "疯狂发作：\(mad.symptom)"
                    let nextConds = cur.conditions.contains(condName) ? cur.conditions : cur.conditions + [condName]
                    var nextRounds = cur.conditionRounds ?? [:]
                    nextRounds[condName] = mad.rounds
                    let tempSanity: Sanity? = (!r.indefinite && cur.sanity == .ok) ? .temporary : nil
                    try await ctx.emit([.status(seatId: seat.id, set: StatusPatch(sanity: tempSanity, conditions: nextConds, conditionRounds: nextRounds), note: "陷入疯狂发作：\(mad.symptom)（\(mad.rounds) 轮）")])
                    notes.append("智力检定成功，\(me)陷入疯狂发作：\(mad.symptom)（\(mad.description)），持续 \(mad.rounds) 轮")
                } else {
                    notes.append("智力检定失败，压抑了记忆，没有陷入临时疯狂")
                }
            }
            if r.indefinite {
                notes.append("当日损失已达五分之一，\(me)陷入不定期疯狂")
                if !bout {
                    let mad = Rules.rollMadness(rng: ctx.rng)
                    let cur = ctx.state().status[seat.id] ?? st
                    let condName = "疯狂发作：\(mad.symptom)"
                    let nextConds = cur.conditions.contains(condName) ? cur.conditions : cur.conditions + [condName]
                    var nextRounds = cur.conditionRounds ?? [:]
                    nextRounds[condName] = mad.rounds
                    try await ctx.emit([.status(seatId: seat.id, set: StatusPatch(conditions: nextConds, conditionRounds: nextRounds), note: "疯狂发作：\(mad.symptom)（\(mad.rounds) 轮）")])
                    notes.append("发作症状：\(mad.symptom)（\(mad.description)），持续 \(mad.rounds) 轮")
                }
            }
        }
        return notes.joined(separator: "。")
    }

    private static func hurt(_ ctx: ActionContext, seat: Seat, amount: Int, armor: Int, reason: String, rollEv: GameEvent?) async throws -> String {
        let me = seat.displayName
        guard let ch = seat.character, let st = ctx.state().status[seat.id] else { throw CocError("找不到角色状态") }
        if st.life == .dead { throw CocError("\(me)已经死亡") }
        let r = Rules.applyDamage(hp: st.hp, hpMax: ch.derived.hpMax, majorWound: st.majorWound, damage: amount, armor: armor)
        var notes = ["受到 \(r.damage) 点伤害，生命 \(st.hp) → \(r.hp)"]
        if r.newMajorWound { notes.append("受到重伤") }
        switch r.life {
        case .unconscious: notes.append("陷入昏迷")
        case .dying: notes.append("濒死，需尽快急救")
        case .dead: notes.append("当场死亡")
        case .ok: break
        }
        var evs: [GameEvent] = []
        if let rollEv { evs.append(rollEv) }
        evs.append(.status(seatId: seat.id, set: StatusPatch(hp: r.hp, majorWound: r.majorWound, life: r.life), note: joinNote(reason, notes.joined(separator: "，"))))
        try await ctx.emit(evs)
        if r.needsConCheck {
            let ok = try await doCheck(ctx, seat: seat, skill: "体质", o: CheckOptions(reason: "重伤后保持清醒", final: true)).result.success
            if !ok { try await ctx.emit([.status(seatId: seat.id, set: StatusPatch(life: .unconscious), note: "因重伤昏迷")]) }
            notes.append(ok ? "体质检定成功，仍保持清醒" : "体质检定失败，昏迷")
        }
        return me + notes.joined(separator: "，")
    }

    private static func updateStatus(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let seat = try findSeat(ctx.state(), name: try a.str("investigator"))
        guard let ch = seat.character else { throw CocError("座位没有角色卡") }
        let me = seat.displayName
        func delta(_ key: String) throws -> Int { try a.int(key, -999, 999, fallback: 0) }
        let hp = try delta("hp")
        let mp = try delta("mp")
        let sanBy = try delta("san")
        let luck = try delta("luck")
        let mythos = try a.int("mythos", 0, 99, fallback: 0)
        let addC = try a.list("add_conditions")
        var delC = try a.list("remove_conditions")
        let condRounds = try a.map("condition_rounds")
        let reloadName = try a.str("reload_weapon", fallback: "")
        let addI = try a.list("add_items")
        let delI = try a.list("remove_items")
        let heal = try a.bool("heal_major_wound")
        let recover = try a.bool("recover_sanity")
        let reason = try a.str("reason", fallback: "")

        // 物品名不对时先报错，免得伤害已经写入
        _ = try ItemActions.change(ctx.state().status[seat.id] ?? Status.initial(ch), StatusPatch(), add: addI, del: delI)
        var notes: [String] = []
        if hp < 0 {
            let h = try await hurt(ctx, seat: seat, amount: -hp, armor: 0, reason: reason, rollEv: nil)
            notes.append(h.hasPrefix(me) ? String(h.dropFirst(me.count)) : h)
        }
        let d = ch.derived
        let st = ctx.state().status[seat.id] ?? Status.initial(ch)
        var set = StatusPatch()
        func shift(_ label: String, _ from: Int, _ by: Int, _ maxVal: Int) -> Int {
            let to = max(0, min(max(0, maxVal), from + by))
            notes.append("\(label) \(from) → \(to)")
            return to
        }
        var known = st.skills[Skills.mythos] ?? ch.skills[Skills.mythos] ?? 0
        if mythos > 0 {
            known = shift(Skills.mythos, known, mythos, 99)
            var sk = st.skills
            sk[Skills.mythos] = known
            set.skills = sk
        }
        if hp > 0 {
            if st.life == .dead { throw CocError("\(me)已经死亡") }
            set.hp = shift("生命", st.hp, hp, d.hpMax)
            set.life = .ok
        }
        if mp != 0 { set.mp = shift("魔法", st.mp, mp, d.mpMax) }
        if luck != 0 { set.luck = shift("幸运", st.luck, luck, 99) }
        let san = max(0, min(99 - known, st.san + sanBy))
        if san != st.san {
            notes.append("理智 \(st.san) → \(san)")
            set.san = san
            if san < st.san { set.sanLostToday = st.sanLostToday + st.san - san }
            if san == 0 { set.sanity = .permanent }
        }
        if heal {
            set.majorWound = false
            if st.majorWound { notes.append("重伤痊愈") }
        }
        if recover && st.sanity != .permanent && san > 0 {
            set.sanity = .ok
            let madConds = st.conditions.filter { $0.hasPrefix("疯狂发作") }
            if !madConds.isEmpty { delC.append(contentsOf: madConds) }
            if st.sanity != .ok || !madConds.isEmpty { notes.append("恢复神智") }
        }
        if !addC.isEmpty || !delC.isEmpty || !condRounds.isEmpty {
            let m = mergeConditions(cur: st.conditions, curRounds: st.conditionRounds, addRaw: addC, delRaw: delC, explicitRounds: condRounds)
            set.conditions = m.conditions
            set.conditionRounds = m.rounds ?? (st.conditionRounds == nil ? nil : [:])
            if !m.added.isEmpty { notes.append("状态：\(m.added.joined(separator: "、"))") }
            if !m.removed.isEmpty { notes.append("解除：\(m.removed.joined(separator: "、"))") }
        }
        if !reloadName.isEmpty {
            let w = try findCocWeapon(seat, name: reloadName)
            let maxAmmo = Rules.parseWeaponInt(w.ammo)
            if maxAmmo <= 0 { throw CocError("\(w.name)不需要装填弹药") }
            var ammo = st.ammo ?? [:]
            ammo[w.name] = maxAmmo
            set.ammo = ammo
            notes.append("\(w.name)装填至 \(maxAmmo)/\(maxAmmo)")
        }
        let base = set
        try await ctx.update { (s: GameState) throws -> [GameEvent] in
            let (full, itemNotes) = try ItemActions.change(s.status[seat.id] ?? st, base, add: addI, del: delI)
            notes += itemNotes
            if full == StatusPatch() { return [] }
            return [GameEvent.status(seatId: seat.id, set: full, note: Actions.joinNote(reason, notes.joined(separator: "；")))]
        }
        return "\(me)：\(notes.isEmpty ? "没有变化" : notes.joined(separator: "；"))"
    }

    /// 写入新的战斗序列，并在地图上放好还没有棋子的人。返回说明。
    private static func begin(_ ctx: ActionContext, _ fight: Combat, note: String? = nil) async throws -> String {
        let spots = MapActions.placeFighters(ctx.state(), fight)
        var events: [GameEvent] = [.combat(fight, note: note)]
        if let spots { events.append(spots.event) }
        try await ctx.emit(events)
        return spots?.text ?? ""
    }

    private static func combatAction(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let s = ctx.state()
        let act = try a.choice("action", fallback: "", "start", "next", "end", "add", "update")
        switch act {
        case "end":
            let how: String
            switch try a.choice("outcome", fallback: "", "", "won", "fled", "talked", "evaded", "captured") {
            case "won": how = "打赢了"
            case "fled": how = "成功撤离"
            case "talked": how = "谈成了"
            case "evaded": how = "躲过去了"
            case "captured": how = "制服了对方"
            default: how = ""
            }
            let over: String? = how.isEmpty ? nil : "战斗结束：\(how)"
            if s.combat != nil { try await ctx.emit([.combat(nil, note: over)]) }
            return over ?? "战斗结束"

        case "start":
            if ctx.system != .coc7 {
                let rolled = try RpgActions.initiative(ctx, a)
                if rolled.isEmpty { throw CocError("没有可以参战的角色") }
                let spots = try await begin(ctx, Combat(round: 1, turn: 0, order: rolled))
                return "第 1 轮，先攻顺序：\(rolled.map { "\($0.name)(\($0.dex))" }.joined(separator: " → "))。现在轮到 \(rolled[0].name)\(spots)"
            }
            let npcArgs = try a.objects("npcs")
            let npcs = try npcArgs.enumerated().map { i, n in try makeNpc(system: ctx.system, id: "npc\(i)", n, dex: try n.int("dex", 0, 999)) }
            let pcs = s.here.filter { s.status[$0.id]?.life == .ok }.map { Combatant(id: $0.id, name: $0.displayName, dex: $0.character?.attrs.DEX ?? 50, seatId: $0.id) }
            let order = (pcs + npcs).sorted { $0.dex > $1.dex }
            if order.isEmpty { throw CocError("没有可以参战的角色") }
            let spots = try await begin(ctx, Combat(round: 1, turn: 0, order: order))
            return "第 1 轮，行动顺序：\(order.map { "\($0.name)(\($0.dex))" }.joined(separator: " → "))。现在轮到 \(order[0].name)\(spots)"

        case "add":
            guard let cur = s.combat else { throw CocError("当前没有战斗，请先 start") }
            let currentId = cur.order[cur.turn].id
            let existing = cur.order.filter { $0.seatId == nil }.count
            let npcArgs = try a.objects("npcs")
            let added = try npcArgs.enumerated().map { i, n in
                let initVal = ctx.system == .coc7
                    ? try n.int("dex", 0, 999)
                    : (ctx.rng(ctx.system == .cpred ? 10 : 20) + (try n.int("initiative", -99, 99, fallback: 0)))
                return try makeNpc(system: ctx.system, id: "npc\(existing + i)_\(CocChars.newId().prefix(4))", n, dex: initVal)
            }
            if added.isEmpty { throw CocError("请提供要加入战斗的敌人") }
            let nextOrder = (cur.order + added).sorted { $0.dex > $1.dex }
            let nextTurn = max(0, nextOrder.firstIndex(where: { $0.id == currentId }) ?? 0)
            let note = "敌人加入战斗：\(added.map(\.name).joined(separator: "、"))"
            let spots = try await begin(ctx, Combat(round: cur.round, turn: nextTurn, order: nextOrder), note: note)
            return "\(note)。当前仍轮到 \(nextOrder[nextTurn].name)\(spots)"

        case "update":
            guard let cur = s.combat else { throw CocError("当前没有战斗，请先 start") }
            let targetName = try a.str("target")
            guard var enemy = findEnemy(s, name: targetName) else {
                throw CocError("战斗中没有叫“\(targetName)”的敌人")
            }
            var notes: [String] = []
            if a.has("hp"), let hp = enemy.hp, let hpMax = enemy.hpMax {
                let delta = try a.int("hp", -999, 999)
                let newHp = max(0, min(hpMax, hp + delta))
                enemy.hp = newHp
                notes.append(Rules.enemyInjury(hp: newHp, hpMax: hpMax))
            }
            switch ctx.system {
            case .dnd5e: if a.has("ac") { enemy.armor = try a.int("ac", 1, 40) }
            case .cpred:
                if a.has("sp") { enemy.armor = try a.int("sp", 0, 30) }
                if a.has("head_sp") { enemy.headArmor = try a.int("head_sp", 0, 30) }
            default: if a.has("armor") { enemy.armor = try a.int("armor", 0, 999) }
            }
            let addC = try a.list("add_conditions")
            let delC = try a.list("remove_conditions")
            let expR = try a.map("condition_rounds")
            if !addC.isEmpty || !delC.isEmpty || !expR.isEmpty {
                let m = mergeConditions(cur: enemy.conditions ?? [], curRounds: enemy.conditionRounds, addRaw: addC, delRaw: delC, explicitRounds: expR)
                enemy.conditions = m.conditions.isEmpty ? nil : m.conditions
                enemy.conditionRounds = m.rounds
                if !m.added.isEmpty { notes.append("状态：\(m.added.joined(separator: "、"))") }
                if !m.removed.isEmpty { notes.append("解除：\(m.removed.joined(separator: "、"))") }
            }
            if let hp = enemy.hp, let hpMax = enemy.hpMax {
                enemy.injury = Rules.enemyInjury(hp: hp, hpMax: hpMax)
            }
            var nextCombat = cur
            nextCombat.order = cur.order.map { $0.id == enemy.id ? enemy : $0 }
            let note = notes.isEmpty ? "\(enemy.name)状态已更新" : "\(enemy.name)：\(notes.joined(separator: "；"))"
            try await ctx.emit([.combat(nextCombat, note: note)])
            let kpInfo = (enemy.hp != nil && enemy.hpMax != nil) ? "（生命 \(enemy.hp!)/\(enemy.hpMax!)）" : ""
            return "\(note)\(kpInfo)"

        default:
            guard let c = s.combat else { throw CocError("当前没有战斗，请先 start") }
            var round = c.round
            var turn = c.turn
            func dying(_ id: String?) -> Bool {
                guard let id else { return false }
                return ctx.system != .coc7 && s.status[id]?.life == .dying
            }
            for _ in c.order.indices {
                turn += 1
                if turn >= c.order.count { turn = 0; round += 1 }
                let who = c.order[turn]
                if who.seatId == nil {
                    if (who.hp ?? 1) > 0 { break }
                    continue
                }
                if s.status[who.seatId!]?.life == .ok || dying(who.seatId) { break }
            }
            var orderNow = c.order
            var expiredNotes: [String] = []
            var evs: [GameEvent] = []
            if round > c.round {
                for seat in s.here {
                    guard let st = s.status[seat.id], let rounds = st.conditionRounds, !rounds.isEmpty else { continue }
                    let ticked = Rules.tickConditions(st.conditions, rounds: rounds)
                    let expNote = ticked.expired.isEmpty ? "" : "状态到期已解除：\(ticked.expired.joined(separator: "、"))"
                    if !ticked.expired.isEmpty { expiredNotes.append("\(seat.displayName)的「\(ticked.expired.joined(separator: "、"))」已到期") }
                    evs.append(.status(seatId: seat.id, set: StatusPatch(conditions: ticked.conditions, conditionRounds: ticked.rounds ?? [:]), note: expNote))
                }
                orderNow = orderNow.map { x in
                    guard x.seatId == nil, let rounds = x.conditionRounds, !rounds.isEmpty else { return x }
                    let ticked = Rules.tickConditions(x.conditions ?? [], rounds: rounds)
                    if !ticked.expired.isEmpty { expiredNotes.append("\(x.name)的「\(ticked.expired.joined(separator: "、"))」已到期") }
                    var copy = x
                    copy.conditions = ticked.conditions.isEmpty ? nil : ticked.conditions
                    copy.conditionRounds = ticked.rounds
                    return copy
                }
                for t in DeskActions.tick(s) {
                    evs.append(t.event)
                    expiredNotes.append(t.note)
                }
            }
            evs.insert(.combat(Combat(round: round, turn: turn, order: orderNow)), at: 0)
            try await ctx.emit(evs)
            let tail = expiredNotes.isEmpty ? "" : "。提醒：\(expiredNotes.joined(separator: "；"))"
            return "第 \(round) 轮，轮到 \(orderNow[turn].name)\(dying(orderNow[turn].seatId) ? "（濒死，请用 death_save）" : "")\(tail)"
        }
    }
}

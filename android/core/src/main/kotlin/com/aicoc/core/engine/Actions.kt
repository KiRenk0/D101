package com.aicoc.core.engine

import com.aicoc.core.*
import com.aicoc.core.llm.ToolDef
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlin.math.abs

/** 真人玩家参与掷骰的时机。AI 座位不会触发。 */
interface Gates {
    suspend fun confirmRoll(seat: Seat, what: String)

    /** 失败后是否花费幸运改为成功 */
    suspend fun offerLuck(seat: Seat, result: CheckResult, cost: Int): Boolean
}

class ActionContext(
    val state: () -> GameState,
    /** 可见范围取事件自带的 vis */
    val emit: suspend (List<GameEvent>) -> Unit,
    val rng: Rng,
    val gates: Gates?,
    val lookupModule: (String) -> String,
    val lookupLore: (String) -> String,
    val system: RuleSystem = RuleSystem.Coc7,
    val lookupRules: (String) -> String = { "" },
    /** 规则书给出的默认检定方式，只用于通用规则 */
    val check: RuleSheet? = null,
    /** 按写入那一刻的状态生成事件，用于不能被别人的操作打断的修改 */
    val update: suspend ((GameState) -> List<GameEvent>) -> Unit = { emit(it(state())) },
    /** 带着问题看当前地图的底图 */
    val lookMap: (suspend (String) -> String)? = null,
    /** 放到桌上的随机表和牌堆 */
    val tables: List<RandomTable> = emptyList(),
)

/** 读取并校验动作参数。模型常把数字写成字符串，这里一并接受。 */
internal class Args(private val o: JsonObject) {
    val raw: JsonObject get() = o
    private fun bad(key: String, why: String) = CocException("参数不正确：$key $why")
    private fun raw(key: String) = o[key].takeUnless { it is JsonNull }
    fun has(key: String): Boolean = raw(key) != null

    fun str(key: String, fallback: String? = null): String = when (val v = raw(key)) {
        null -> fallback ?: throw bad(key, "不能为空")
        is JsonPrimitive -> if (v.isString || v.booleanOrNull == null) v.content else throw bad(key, "应为文字")
        else -> throw bad(key, "应为文字")
    }

    fun int(key: String, min: Int, max: Int, fallback: Int? = null): Int {
        if (raw(key) == null) return fallback ?: throw bad(key, "不能为空")
        val n = str(key).trim().toDoubleOrNull()?.takeIf { it % 1 == 0.0 } ?: throw bad(key, "应为整数")
        return if (n >= min && n <= max) n.toInt() else throw bad(key, "须在 $min–$max 之间")
    }

    fun optInt(key: String, min: Int, max: Int): Int? = if (has(key)) int(key, min, max) else null

    /** 可以留空的数字；没有给出时保留原值，空文字表示清空 */
    fun number(key: String, fallback: Double?): Double? {
        if (!has(key)) return fallback
        val t = str(key).trim()
        return if (t.isEmpty()) null else t.toDoubleOrNull()?.takeIf { !it.isNaN() && !it.isInfinite() } ?: throw bad(key, "应为数字")
    }

    /** 名称到整数的对象，如资源变化 */
    fun map(key: String): Map<String, Int> = when (val v = raw(key)) {
        null -> emptyMap()
        is JsonObject -> Args(v).let { m -> v.keys.associateWith { m.int(it, -9999, 9999) } }
        else -> throw bad(key, "应为对象")
    }

    fun bool(key: String, fallback: Boolean = false): Boolean {
        val v = raw(key) ?: return fallback
        return (v as? JsonPrimitive)?.takeUnless { it.isString }?.booleanOrNull ?: throw bad(key, "应为 true 或 false")
    }

    private fun array(key: String): List<kotlinx.serialization.json.JsonElement> = when (val v = raw(key)) {
        null -> emptyList()
        is JsonArray -> v
        else -> throw bad(key, "应为列表")
    }

    fun list(key: String): List<String> = array(key).map { (it as? JsonPrimitive)?.takeIf { p -> p.isString }?.content ?: throw bad(key, "应为文字列表") }
    fun objects(key: String): List<Args> = array(key).map { Args(it as? JsonObject ?: throw bad(key, "格式不正确")) }

    fun choice(key: String, fallback: String, vararg options: String): String =
        str(key, fallback).also { if (it !in options) throw bad(key, "只能是 ${options.joinToString("、")}") }

    val difficulty: Difficulty
        get() = when (choice("difficulty", "regular", "regular", "hard", "extreme")) {
            "hard" -> Difficulty.Hard
            "extreme" -> Difficulty.Extreme
            else -> Difficulty.Regular
        }
    val bonus: Int get() = int("bonus", -2, 2, 0)
}

/** AI KP 与真人 KP 共用的动作。所有骰子和数值变化都在这里发生。 */
object Actions {
    val tools: List<ToolDef> by lazy { json.decodeFromString(GameData.text("tools.json")) }
    private val rulesTool: ToolDef by lazy { json.decodeFromString(GameData.text("tool-rules.json")) }

    /**
     * @param rules 本局选用了规则书，另给查阅工具
     * @param picture 当前地图有底图，另给看图工具
     * @param tables 桌上有随机表或牌堆，另给抽表工具
     */
    fun toolsFor(s: RuleSystem, rules: Boolean = false, picture: Boolean = false, tables: Boolean = false, now: GameState? = null): List<ToolDef> =
        ((if (s == RuleSystem.Coc7) tools else RpgActions.tools.getValue(s)) + RulingActions.tool(s) + PartyActions.tool + MemoryActions.tool + WorldActions.tools + SceneActions.tools + JourneyActions.tools + (if (rules) listOf(rulesTool) else emptyList()) + (if (picture) listOf(MapActions.lookTool) else emptyList()) + if (tables) listOf(DeskActions.drawTool) else emptyList()).filter { t ->
            now == null || when (t.name) {
                "split_party" -> now.investigators.size > 1
                "set_light", "noise" -> now.board != null
                "travel" -> now.places.size > 1
                "downtime" -> now.hours >= Journey.DAY_HOURS || now.projects.isNotEmpty()
                "base" -> now.hours > 0 || now.places.isNotEmpty() || now.bases.isNotEmpty()
                else -> true
            }
        }

    fun freeDays(s: GameState, seatId: String) = maxOf(0, (s.hours - (s.spent[seatId] ?: 0)) / Journey.DAY_HOURS)

    private val shared = setOf("roll_dice", "give_clue", "set_scene", "whisper", "combat", "move_item", "lookup_module", "lookup_lore", "lookup_rules")
    internal val noTick = setOf(Skills.CREDIT, Skills.MYTHOS)

    /** 不在跑团时整理角色卡上的物品，规则与局内相同。 */
    suspend fun moveOnCard(card: Character, m: com.aicoc.core.net.ItemMsg): Character = ItemActions.onCard(card, m)

    fun findSeat(s: GameState, name: String): Seat {
        val n = name.trim()
        val all = s.investigators
        all.find { it.id == n || it.displayName == n || it.name == n }?.let { return it }
        val near = if (n.isEmpty()) emptyList() else all.filter { n in it.displayName || it.displayName in n }
        return near.singleOrNull() ?: throw CocException("没有叫“$name”的${RpgSystem.pc(all.firstOrNull()?.character?.system ?: RuleSystem.Coc7)}。在场的有：${all.joinToString("、") { it.displayName }.ifEmpty { "无" }}")
    }

    /** 镜头所在处的角色。没有分头行动时是全部。 */
    internal fun here(s: GameState): List<Seat> = s.focusGroup.let { g -> if (g == null) s.investigators else s.investigators.filter { it.id in g.seats } }

    fun findEnemy(s: GameState, name: String): Combatant? {
        val c = s.combat ?: return null
        val n = name.trim()
        val npcs = c.order.filter { it.seatId == null }
        npcs.find { it.id == n || it.name == n }?.let { return it }
        val near = if (n.isEmpty()) emptyList() else npcs.filter { n in it.name || it.name in n }
        return near.singleOrNull()
    }

    internal suspend fun hurtEnemy(
        ctx: ActionContext,
        enemy: Combatant,
        amount: Int,
        armorOverride: Int?,
        half: Boolean = false,
        head: Boolean = false,
        halfArmor: Boolean = false,
        ignoreArmor: Boolean = false,
        critical: Boolean = false,
    ): String {
        val combat = ctx.state().combat ?: return ""
        val hp = enemy.hp ?: return ""
        val hpMax = enemy.hpMax ?: return ""
        val raw = if (half) amount / 2 else amount
        var taken = raw
        var blocked = 0
        var armor = enemy.armor
        var headArmor = enemy.headArmor
        var worn = false

        when (ctx.system) {
            RuleSystem.Cpred -> {
                val curSp = if (ignoreArmor) 0 else armorOverride ?: (if (head) headArmor ?: armor else armor) ?: 0
                val effSp = if (halfArmor) (curSp + 1) / 2 else curSp
                var through = maxOf(0, raw - effSp)
                blocked = minOf(effSp, raw)
                if (through > 0 && effSp > 0 && !ignoreArmor && armorOverride == null) {
                    if (head && (headArmor ?: 0) > 0) { headArmor = headArmor!! - 1; worn = true }
                    else if (!head && (armor ?: 0) > 0) { armor = armor!! - 1; worn = true }
                }
                if (head) through *= 2
                taken = through + if (critical) 5 else 0
            }
            RuleSystem.Coc7, RuleSystem.Custom -> {
                val effArmor = if (ignoreArmor) 0 else maxOf(0, armorOverride ?: armor ?: 0)
                blocked = minOf(effArmor, raw)
                taken = maxOf(0, raw - effArmor)
            }
            RuleSystem.Dnd5e -> Unit
        }

        val nextHp = maxOf(0, hp - taken)
        val injury = Rules.enemyInjury(nextHp, hpMax)
        val updated = enemy.copy(hp = nextHp, armor = armor, headArmor = headArmor, injury = injury)
        val nextOrder = combat.order.map { if (it.id == enemy.id) updated else it }
        ctx.emit(listOf(CombatEvent(combat.copy(order = nextOrder), "${enemy.name}：$injury")))
        val armorNote = if (blocked > 0) "护甲挡下 $blocked 点，" else ""
        val wearNote = if (worn) "，护甲磨损为 ${if (head) updated.headArmor else updated.armor}" else ""
        return "${enemy.name} ${armorNote}失去 $taken 点生命（剩余 $nextHp/$hpMax，$injury$wearNote）"
    }

    internal data class MergedConditions(val conditions: List<String>, val rounds: Map<String, Int>?, val added: List<String>, val removed: List<String>)

    internal fun mergeConditions(
        cur: List<String>,
        curRounds: Map<String, Int>?,
        addRaw: List<String>,
        delRaw: List<String>,
        explicitRounds: Map<String, Int>,
    ): MergedConditions {
        val list = cur.toMutableList()
        val rounds = LinkedHashMap(curRounds.orEmpty())
        val added = mutableListOf<String>()
        val removed = mutableListOf<String>()
        for (d in delRaw) {
            val (name, _) = Rules.parseCondition(d)
            if (list.removeAll { it == name || it == d }) removed += name
            rounds.remove(name)
            rounds.remove(d)
        }
        for (raw in addRaw) {
            val (name, parsed) = Rules.parseCondition(raw)
            if (name.isEmpty()) continue
            if (name !in list) list += name
            if (parsed != null && parsed > 0) rounds[name] = parsed
            added += if (parsed != null && parsed > 0) Status.formatCondition(name, mapOf(name to parsed)) else name
        }
        for ((rawKey, rVal) in explicitRounds) {
            val (name, _) = Rules.parseCondition(rawKey)
            if (name.isEmpty() || rVal <= 0) continue
            if (name !in list) list += name
            rounds[name] = rVal
        }
        return MergedConditions(list, rounds.ifEmpty { null }, added, removed)
    }

    private fun findCocWeapon(seat: Seat, name: String): Weapon {
        val all = seat.character!!.weapons
        val n = name.trim()
        all.find { it.name == n }?.let { return it }
        if (n.isNotEmpty()) all.find { n in it.name || it.name in n }?.let { return it }
        if (n == "徒手" || n == "拳头" || n == "斗殴") return Weapon("徒手", Skills.BRAWL, "1D3+DB")
        throw CocException("${seat.displayName}没有“$name”。可用武器：${(all.map { it.name } + "徒手").joinToString("、")}")
    }

    internal fun makeNpc(system: RuleSystem, id: String, n: Args, dex: Int): Combatant {
        val hp = n.optInt("hp", 1, 9999)
        val armor = when (system) {
            RuleSystem.Dnd5e -> n.optInt("ac", 1, 40)
            RuleSystem.Cpred -> n.optInt("sp", 0, 30)
            else -> n.optInt("armor", 0, 999)
        }
        val headArmor = if (system == RuleSystem.Cpred) n.optInt("head_sp", 0, 30) ?: armor else null
        return Combatant(id, n.str("name"), dex, null, hp, hp, armor, headArmor, hp?.let { Rules.enemyInjury(it, it) })
    }

    fun describe(r: CheckResult): String {
        val mod = if (r.roll.bonus == 0) "" else "，${if (r.roll.bonus > 0) "奖励" else "惩罚"}骰${abs(r.roll.bonus)}"
        return "目标 ${r.target}（${Rules.name(r.difficulty)}$mod），掷出 ${r.roll.value}，${Rules.name(r.level)}，${if (r.success) "通过" else "未通过"}"
    }

    private fun ActionContext.statusOf(s: Seat) = state().status.getValue(s.id)
    private fun hiddenVis(hidden: Boolean) = if (hidden) Visibility.Kp else Visibility.Public
    private fun note(vararg xs: String) = xs.filter { it.isNotEmpty() }.joinToString("；")

    private data class CheckOptions(
        val difficulty: Difficulty = Difficulty.Regular,
        val bonus: Int = 0,
        val hidden: Boolean = false,
        val reason: String? = null,
        val pushed: Boolean = false,
        /** 规则自动触发的检定，不能花幸运，也不能孤注一掷 */
        val final: Boolean = false,
        val checkId: String = newId(),
    )

    private class Checked(val result: CheckResult, val name: String, val luckSpent: Int)

    private suspend fun ActionContext.doCheck(seat: Seat, skill: String, o: CheckOptions): Checked {
        val card = seat.character!!
        val human = seat.control != Control.Ai && !o.hidden
        if (human) gates?.confirmRoll(seat, "${Sheet.resolve(card, skill, statusOf(seat)).name}检定${if (o.reason.isNullOrEmpty()) "" else "：${o.reason}"}")
        // 等待期间数值可能已变化，掷骰前才取
        val v = Sheet.resolve(card, skill, statusOf(seat))
        val boost = if (o.pushed || o.hidden) null else SceneActions.boostOf(this, seat)
        var result = Rules.check(v.value, o.difficulty, minOf(2, o.bonus + if (boost == null) 0 else 1), rng)
        val vis = hiddenVis(o.hidden)
        fun event(spent: Int?) = CheckEvent(o.checkId, seat.id, seat.displayName, v.name, result, o.pushed, o.final, spent, o.reason, vis)
        emit(listOfNotNull(event(null), boost))

        // 幸运与理智检定、孤注一掷不能花费幸运
        var spent = 0
        val cost = Rules.luckCost(result)
        if (human && !o.pushed && !o.final && v.kind != ValueKind.Luck && v.kind != ValueKind.San && cost != null && cost <= statusOf(seat).luck && gates?.offerLuck(seat, result, cost) == true) {
            spent = cost
            val level = when (result.difficulty) {
                Difficulty.Extreme -> Level.Extreme
                Difficulty.Hard -> Level.Hard
                Difficulty.Regular -> Level.Regular
            }
            result = result.copy(success = true, level = level)
            emit(listOf(event(cost), StatusEvent(seat.id, StatusPatch(luck = maxOf(0, statusOf(seat).luck - cost)), "花费 $cost 点幸运")))
        }
        val st = statusOf(seat)
        // 用了奖励骰或幸运的成功不记成长
        if (result.success && v.kind == ValueKind.Skill && spent == 0 && result.roll.bonus <= 0 && v.name !in noTick && v.name !in st.ticked)
            emit(listOf(StatusEvent(seat.id, StatusPatch(ticked = st.ticked + v.name), "", vis)))
        return Checked(result, v.name, spent)
    }

    /** 孤注一掷：重掷一次已失败的检定。 */
    suspend fun push(ctx: ActionContext, checkId: String): String {
        val past = ctx.state().events.filterIsInstance<CheckEvent>().filter { it.checkId == checkId }
        val last = past.lastOrNull()
        val seatId = last?.seatId ?: throw CocException("找不到这次检定")
        if (past.any { it.pushed }) throw CocException("同一次检定只能孤注一掷一次")
        if (last.final) throw CocException("这类检定不能孤注一掷")
        if (!Rules.canPush(last.result)) throw CocException("只有失败且不是大失败的检定才能孤注一掷")
        val seat = findSeat(ctx.state(), seatId)
        val r = ctx.doCheck(seat, last.skillName, CheckOptions(last.result.difficulty, last.result.roll.bonus, last.vis == Visibility.Kp, last.reason, pushed = true, checkId = checkId))
        return "${seat.displayName}孤注一掷 ${r.name}：${describe(r.result)}"
    }

    /** 执行一个动作，返回给 AI 看的结果。参数或规则不允许时抛出 CocException。 */
    suspend fun run(ctx: ActionContext, name: String, args: JsonObject, fromModel: Boolean = false): String {
        val a = Args(args)
        // 模型漏登记时先退回请求，避免掷完伤害却没有地方扣血。真人 KP 仍可单独掷骰。
        if (fromModel && ctx.system == RuleSystem.Coc7) {
            if (name == "combat" && a.str("action") in listOf("start", "add") && a.objects("npcs").any { !it.has("hp") })
                throw CocException("请给每个敌人填写 hp 后重新登记")
            if (name == "attack" && !a.bool("reload")) {
                val s = ctx.state()
                val target = a.str("target")
                val enemy = findEnemy(s, target) ?: throw CocException("尚未掷骰。请先用 combat ${if (s.combat == null) "start" else "add"} 登记${target}的 dex、hp 和 armor，再按顺序用 attack")
                if (enemy.hp == null) throw CocException("${target}没有登记生命，尚未掷骰，请先核对敌人数值")
            }
        }
        if (name in MapActions.names) {
            // 地图和迷雾由全队共用，分头行动时改动会让另一组看到
            if (ctx.state().split != null && name != "map_area" && name != "look_map") throw CocException("分头行动时不能改动共用的地图，请用文字描述位置，会合后再用")
            return MapActions.run(ctx, name, a)
        }
        if (fromModel && (name == "answer_ruling" || name == "house_rule")) throw CocException("只有真人可以处理裁定或修改本桌规矩")
        if (name in JourneyActions.names) return JourneyActions.run(ctx, name, a)
        if (name in DeskActions.names) return DeskActions.run(ctx, name, a)
        if (name in RulingActions.names) return RulingActions.run(ctx, name, a)
        if (name in SceneActions.names) return SceneActions.run(ctx, name, a)
        if (name == "consequence") return WorldActions.consequence(ctx, a)
        if (name == "standing") return WorldActions.standing(ctx, a, fromModel)
        if (name == "remember") return MemoryActions.remember(ctx, a, fromModel)
        if (name == "split_party") return PartyActions.split(ctx, a, fromModel)
        if (name != "attack" && name != "npc_attack") return runRules(ctx, name, a)
        // 攻击照规则结算，再附上地图上的距离。以攻击前的位置为准；参数不对时由动作本身报错
        val hint = try {
            val who = findSeat(ctx.state(), a.str(if (ctx.system == RuleSystem.Coc7) "investigator" else "character"))
            MapActions.hint(ctx.state(), who.displayName, a.str(if (name == "attack") "target" else "npc"))
        } catch (_: CocException) {
            ""
        }
        return runRules(ctx, name, a) + hint
    }

    internal suspend fun runRules(ctx: ActionContext, name: String, a: Args): String {
        if (ctx.system != RuleSystem.Coc7 && name !in shared) return RpgActions.run(ctx, name, a)
        return when (name) {
            "request_check" -> ctx.requestCheck(a)
            "npc_check" -> ctx.npcCheck(a)
            "opposed_check" -> ctx.opposedCheck(a)
            "attack" -> ctx.cocAttack(a)
            "roll_dice" -> ctx.rollDice(a)
            "san_check" -> ctx.sanCheck(a)
            "apply_damage" -> ctx.applyDamage(a)
            "update_status" -> ctx.updateStatus(a)
            "new_day" -> ctx.newDay()
            "give_clue" -> ctx.giveClue(a)
            "set_scene" -> ctx.setScene(a)
            "whisper" -> ctx.whisper(a)
            "combat" -> ctx.combat(a)
            "move_item" -> ItemActions.move(ctx, a)
            "lookup_module" -> ctx.lookupModule(a.str("query")).ifEmpty { "模组里没有找到相关内容" }
            "lookup_lore" -> ctx.lookupLore(a.str("query")).ifEmpty { "资料里没有找到相关内容" }
            "lookup_rules" -> ctx.lookupRules(a.str("query")).ifEmpty { "规则书里没有找到相关内容" }
            else -> throw CocException("没有名为 $name 的工具")
        }
    }

    private suspend fun ActionContext.requestCheck(a: Args): String {
        val seat = findSeat(state(), a.str("investigator"))
        val r = doCheck(seat, a.str("skill"), CheckOptions(a.difficulty, a.bonus, a.bool("hidden"), a.str("reason", "")))
        return "${seat.displayName} ${r.name}：${describe(r.result)}${if (r.luckSpent > 0) "（花费 ${r.luckSpent} 点幸运改为成功）" else ""}"
    }

    private fun npcEvent(npc: String, skill: String, r: CheckResult, hidden: Boolean) = CheckEvent(newId(), null, npc, skill, r, vis = hiddenVis(hidden))

    private suspend fun ActionContext.npcCheck(a: Args): String {
        val npc = a.str("npc")
        val skill = a.str("skill")
        val hidden = a.bool("hidden", true)
        val r = Rules.check(a.int("value", 1, 999), a.difficulty, a.bonus, rng)
        emit(listOf(npcEvent(npc, skill, r, hidden)))
        return "$npc $skill：${describe(r)}"
    }

    private suspend fun ActionContext.opposedCheck(a: Args): String {
        val seat = findSeat(state(), a.str("investigator"))
        val npc = a.str("npc")
        val npcSkill = a.str("npc_skill")
        val npcValue = a.int("npc_value", 1, 999)
        val melee = a.choice("kind", "opposed", "opposed", "melee") == "melee"
        val attacking = a.choice("attacker", "npc", "investigator", "npc") == "investigator"
        val dodge = a.choice("defense", "dodge", "dodge", "fightback") == "dodge"
        val mine = doCheck(seat, a.str("skill"), CheckOptions(bonus = a.bonus, final = true, reason = "与${npc}对抗"))
        val theirs = Rules.check(npcValue, rng = rng)
        emit(listOf(npcEvent(npc, npcSkill, theirs, false)))
        val me = seat.displayName
        val verdict = if (!melee) when (Rules.opposed(mine.result.skill, mine.result.level, npcValue, theirs.level)) {
            "a" -> "${me}获胜"
            "b" -> "${npc}获胜"
            else -> "平局，双方僵持"
        } else {
            val (atk, def) = if (attacking) me to npc else npc to me
            when (if (attacking) Rules.resolveMelee(mine.result.level, theirs.level, dodge) else Rules.resolveMelee(theirs.level, mine.result.level, dodge)) {
                "none" -> "双方都没有命中"
                "attacker" -> "${atk}命中，应掷伤害"
                else -> if (dodge) "${def}成功闪避" else "${def}反击命中，应掷伤害"
            }
        }
        return "$me ${mine.name}：${describe(mine.result)}\n$npc $npcSkill：${describe(theirs)}\n判定：$verdict"
    }

    private suspend fun ActionContext.rollDice(a: Args): String {
        val label = a.str("label", "掷骰")
        val hidden = a.bool("hidden")
        val r = Dice.roll(a.str("expr"), rng)
        emit(listOf(RollEvent(label, r, hiddenVis(hidden))))
        return "$label：${r.expr} = ${r.total}"
    }

    private suspend fun ActionContext.cocAttack(a: Args): String {
        val seat = findSeat(state(), a.str("investigator"))
        val w = findCocWeapon(seat, a.str("weapon"))
        val c = seat.character!!
        val me = seat.displayName
        var st = statusOf(seat)
        val maxAmmo = Rules.parseWeaponInt(w.ammo)

        if (a.bool("reload")) {
            if (maxAmmo <= 0) throw CocException("${w.name}不需要装填弹药")
            val ammo = st.ammo.orEmpty() + (w.name to maxAmmo)
            emit(listOf(StatusEvent(seat.id, StatusPatch(ammo = ammo), "${w.name}装填弹药至 $maxAmmo/$maxAmmo")))
            return "${me}为${w.name}装填弹药至 $maxAmmo/$maxAmmo"
        }

        val target = a.str("target")
        val enemy = findEnemy(state(), target)
        val armorOverride = a.optInt("armor", 0, 999)
        val impale = if (a.has("impale")) a.bool("impale") else Rules.isImpaling(w)
        val isFirearm = (w.skill.startsWith("射击:") && '弓' !in w.skill) || maxAmmo > 0
        val mode = if (a.has("mode")) a.choice("mode", "single", "single", "multi", "auto", "melee") else if (isFirearm) "single" else "melee"
        val skillName = w.skill.ifEmpty { if (isFirearm) "射击:手枪" else Skills.BRAWL }
        val db = c.derived.db
        val damageExpr = w.damage.ifEmpty { "1D3+DB" }
        Dice.range(Rules.replaceDb(damageExpr, db))

        suspend fun resolveDamage(normalHits: Int, impaleHits: Int): String {
            val totalHits = normalHits + impaleHits
            var totalDmg = 0
            val details = mutableListOf<String>()
            repeat(normalHits) {
                val d = Rules.cocDamage(damageExpr, db, extreme = false, impale = impale, rng = rng)
                totalDmg += d.total
                details += "普通 ${d.total}"
            }
            repeat(impaleHits) {
                val d = Rules.cocDamage(damageExpr, db, extreme = true, impale = impale, rng = rng)
                totalDmg += d.total
                details += if (d.impaled) "贯穿 ${d.total}（满伤 ${d.maxPart}+掷 ${d.roll?.total}）" else "极难满伤 ${d.total}"
            }
            val label = "${w.name}伤害${if (totalHits > 1) "（命中 $totalHits 发）" else if (impaleHits > 0) (if (impale) "（贯穿）" else "（满伤）") else ""}"
            emit(listOf(RollEvent(label, DiceResult(Rules.replaceDb(damageExpr, db), totalDmg, emptyList()))))
            val msg = "造成 $totalDmg 点伤害${if (details.size > 1 || impaleHits > 0) "（${details.joinToString("，")}）" else ""}"
            if (enemy?.hp != null) {
                val hurtLine = hurtEnemy(this, enemy, totalDmg, armorOverride)
                if (hurtLine.isNotEmpty()) return "$msg。$hurtLine"
            }
            return "$msg，请结合${target}的护甲处理"
        }

        if (mode != "melee") {
            val defaultShots = if (mode == "auto") 3 else if (mode == "multi") 2 else 1
            val shots = a.int("shots", 1, 100, defaultShots)
            if (maxAmmo > 0) {
                val curAmmo = st.ammo?.get(w.name) ?: maxAmmo
                if (curAmmo < shots) throw CocException("${w.name}弹药不足（剩余 $curAmmo/$maxAmmo），请先装填或减少发数")
            }
            if (seat.control != Control.Ai) gates?.confirmRoll(seat, "${w.name}射击（$target）")
            st = statusOf(seat)
            val v = Sheet.resolve(c, skillName, st)
            val mal = Rules.parseWeaponInt(w.malfunction, 100)
            var res = Rules.cocFirearm(v.value, a.difficulty, a.bonus, mal, mode, shots, rng)
            val lines = mutableListOf<String>()
            res.volleys.forEachIndexed { i, vol ->
                if (vol.impossible) {
                    lines += "第 ${i + 1} 轮点射（${vol.bullets} 发）：难度过高无法命中"
                } else {
                    val reason = if (mode == "single") "射击$target" else "射击$target（第 ${i + 1} 轮，${vol.bullets} 发）"
                    emit(listOf(CheckEvent(newId(), seat.id, me, v.name, vol.check, final = mode != "single", reason = reason)))
                    lines += "${if (mode == "single") "$me ${v.name}" else "第 ${i + 1} 轮点射（${vol.bullets} 发）"}：${describe(vol.check)}${if (vol.malfunctioned) "【故障卡壳！】" else ""}"
                }
            }
            if (mode == "single" && res.volleys.size == 1 && !res.malfunctioned && !res.volleys[0].check.success && seat.control != Control.Ai) {
                val cost = Rules.luckCost(res.volleys[0].check)
                if (cost != null && cost <= st.luck && gates?.offerLuck(seat, res.volleys[0].check, cost) == true) {
                    val luck = statusOf(seat).luck
                    val upgradedLevel = when (res.volleys[0].check.difficulty) {
                        Difficulty.Extreme -> Level.Extreme
                        Difficulty.Hard -> Level.Hard
                        Difficulty.Regular -> Level.Regular
                    }
                    val upgraded = res.volleys[0].check.copy(success = true, level = upgradedLevel)
                    emit(listOf(
                        CheckEvent(newId(), seat.id, me, v.name, upgraded, luckSpent = cost, reason = "射击$target"),
                        StatusEvent(seat.id, StatusPatch(luck = maxOf(0, luck - cost)), "花费 $cost 点幸运"),
                    ))
                    val imp = if (upgradedLevel == Level.Extreme || upgradedLevel == Level.Critical) 1 else 0
                    val nor = 1 - imp
                    res = FirearmResult(listOf(VolleyResult(upgraded, 1, nor, imp, false, false)), nor, imp, 1, false)
                    lines[lines.lastIndex] = "$me ${v.name}：${describe(upgraded)}（花费 $cost 点幸运改为成功）"
                }
            }
            if (maxAmmo > 0) {
                val curAmmo = statusOf(seat).ammo?.get(w.name) ?: maxAmmo
                val leftAmmo = maxOf(0, curAmmo - res.ammoUsed)
                val nextAmmo = statusOf(seat).ammo.orEmpty() + (w.name to leftAmmo)
                emit(listOf(StatusEvent(seat.id, StatusPatch(ammo = nextAmmo), "${w.name}弹药 $curAmmo → $leftAmmo")))
                lines += "弹药 $curAmmo → $leftAmmo/$maxAmmo"
            }
            if (res.malfunctioned) lines += "${w.name}发生故障卡壳，剩余子弹未能射出"
            lines += if (res.normalHits + res.impaleHits > 0) resolveDamage(res.normalHits, res.impaleHits) else "没有命中"
            return lines.joinToString("\n")
        }

        // 近战攻击
        val defense = a.choice("defense", "none", "none", "dodge", "fightback")
        val hasDef = defense != "none" && a.has("npc_value")
        if (!hasDef) {
            val r = doCheck(seat, skillName, CheckOptions(a.difficulty, a.bonus, reason = "攻击$target"))
            if (!r.result.success) return "${me}用${w.name}攻击$target：${describe(r.result)}，没有命中"
            val ext = r.result.level == Level.Extreme || r.result.level == Level.Critical
            return "${me}用${w.name}攻击$target：${describe(r.result)}。\n${resolveDamage(if (ext) 0 else 1, if (ext) 1 else 0)}"
        }
        val npcSkill = a.str("npc_skill", if (defense == "dodge") "闪避" else "格斗")
        val npcValue = a.int("npc_value", 1, 999)
        val dodge = defense == "dodge"
        val mine = doCheck(seat, skillName, CheckOptions(bonus = a.bonus, final = true, reason = "用${w.name}攻击$target"))
        val theirs = Rules.check(npcValue, rng = rng)
        emit(listOf(npcEvent(target, npcSkill, theirs, false)))
        val winner = Rules.resolveMelee(mine.result.level, theirs.level, dodge)
        val head = "$me ${mine.name}：${describe(mine.result)}\n$target $npcSkill：${describe(theirs)}"
        if (winner == "attacker") {
            val ext = mine.result.level == Level.Extreme || mine.result.level == Level.Critical
            return "$head\n判定：${me}命中。\n${resolveDamage(if (ext) 0 else 1, if (ext) 1 else 0)}"
        }
        return "$head\n判定：${if (winner == "none") "双方都没有命中" else if (dodge) "${target}成功闪避" else "${target}反击命中，应对${me}调用 apply_damage"}"
    }

    private suspend fun ActionContext.sanCheck(a: Args): String {
        val seat = findSeat(state(), a.str("investigator"))
        val me = seat.displayName
        val reason = a.str("reason", "")
        val loss = a.str("loss")
        // 先检查格式，免得玩家点了掷骰才报错
        Rules.parseSanLoss(loss)
        if (statusOf(seat).san <= 0) throw CocException("${me}的理智已经归零")
        if (seat.control != Control.Ai) gates?.confirmRoll(seat, "理智检定${if (reason.isEmpty()) "" else "：$reason"}")
        val st = statusOf(seat)
        val r = Rules.sanCheck(st.san, st.dayStartSan, st.sanLostToday, loss, 0, rng)
        val sanity = if (r.permanent) Sanity.Permanent else if (r.indefinite && st.sanity != Sanity.Permanent) Sanity.Indefinite else null
        emit(listOf(SanEvent(seat.id, reason, loss, r), StatusEvent(seat.id, StatusPatch(san = r.after, sanLostToday = st.sanLostToday + r.loss, sanity = sanity), if (r.loss == 0) "" else "理智 ${r.before} → ${r.after}")))
        val notes = mutableListOf("$me 理智检定：掷出 ${r.roll.value}，${if (r.fumble) "大失败" else if (r.success) "成功" else "失败"}，损失 ${r.loss} 点，理智 ${r.before} → ${r.after}")
        if (r.permanent) notes += "${me}理智归零，陷入永久疯狂，不再受玩家控制"
        else {
            var bout = false
            if (r.needsIntCheck) {
                if (doCheck(seat, "智力", CheckOptions(reason = "是否理解了眼前的恐怖", final = true)).result.success) {
                    bout = true
                    val mad = Rules.rollMadness(rng)
                    val cur = statusOf(seat)
                    val condName = "疯狂发作：${mad.symptom}"
                    val nextConds = if (condName in cur.conditions) cur.conditions else cur.conditions + condName
                    val nextRounds = cur.conditionRounds.orEmpty() + (condName to mad.rounds)
                    emit(listOf(StatusEvent(
                        seat.id,
                        StatusPatch(
                            sanity = if (!r.indefinite && cur.sanity == Sanity.Ok) Sanity.Temporary else null,
                            conditions = nextConds,
                            conditionRounds = nextRounds,
                        ),
                        "陷入疯狂发作：${mad.symptom}（${mad.rounds} 轮）",
                    )))
                    notes += "智力检定成功，${me}陷入疯狂发作：${mad.symptom}（${mad.description}），持续 ${mad.rounds} 轮"
                } else notes += "智力检定失败，压抑了记忆，没有陷入临时疯狂"
            }
            if (r.indefinite) {
                notes += "当日损失已达五分之一，${me}陷入不定期疯狂"
                if (!bout) {
                    val mad = Rules.rollMadness(rng)
                    val cur = statusOf(seat)
                    val condName = "疯狂发作：${mad.symptom}"
                    val nextConds = if (condName in cur.conditions) cur.conditions else cur.conditions + condName
                    val nextRounds = cur.conditionRounds.orEmpty() + (condName to mad.rounds)
                    emit(listOf(StatusEvent(seat.id, StatusPatch(conditions = nextConds, conditionRounds = nextRounds), "疯狂发作：${mad.symptom}（${mad.rounds} 轮）")))
                    notes += "发作症状：${mad.symptom}（${mad.description}），持续 ${mad.rounds} 轮"
                }
            }
        }
        return notes.joinToString("。")
    }

    private suspend fun ActionContext.applyDamage(a: Args): String {
        val who = a.str("investigator")
        val armor = a.int("armor", 0, 999, 0)
        val hasArmor = a.has("armor")
        val reason = a.str("reason", "")
        val seat = try { findSeat(state(), who) } catch (e: CocException) {
            val enemy = findEnemy(state(), who)?.takeIf { it.hp != null } ?: throw e
            val roll = Dice.roll(a.str("damage"), rng)
            if (roll.groups.isNotEmpty()) emit(listOf(RollEvent("对${enemy.name}的伤害", roll)))
            return hurtEnemy(this, enemy, roll.total, if (hasArmor) armor else null)
        }
        if (statusOf(seat).life == LifeState.Dead) throw CocException("${seat.displayName}已经死亡")
        val roll = Dice.roll(a.str("damage"), rng)
        return hurt(seat, roll.total, armor, reason, if (roll.groups.isEmpty()) null else RollEvent("对${seat.displayName}的伤害", roll))
    }

    private suspend fun ActionContext.hurt(seat: Seat, amount: Int, armor: Int, reason: String, roll: RollEvent?): String {
        val me = seat.displayName
        val st = statusOf(seat)
        if (st.life == LifeState.Dead) throw CocException("${me}已经死亡")
        val r = Rules.applyDamage(st.hp, seat.character!!.derived.hpMax, st.majorWound, amount, armor)
        val notes = mutableListOf("受到 ${r.damage} 点伤害，生命 ${st.hp} → ${r.hp}")
        if (r.newMajorWound) notes += "受到重伤"
        when (r.life) {
            LifeState.Unconscious -> notes += "陷入昏迷"
            LifeState.Dying -> notes += "濒死，需尽快急救"
            LifeState.Dead -> notes += "当场死亡"
            LifeState.Ok -> Unit
        }
        emit(listOfNotNull(roll, StatusEvent(seat.id, StatusPatch(hp = r.hp, majorWound = r.majorWound, life = r.life), note(reason, *notes.toTypedArray()))))
        if (r.needsConCheck) {
            val ok = doCheck(seat, "体质", CheckOptions(reason = "重伤后保持清醒", final = true)).result.success
            if (!ok) emit(listOf(StatusEvent(seat.id, StatusPatch(life = LifeState.Unconscious), "因重伤昏迷")))
            notes += if (ok) "体质检定成功，仍保持清醒" else "体质检定失败，昏迷"
        }
        return me + notes.joinToString("，")
    }

    private suspend fun ActionContext.updateStatus(a: Args): String {
        val seat = findSeat(state(), a.str("investigator"))
        val me = seat.displayName
        fun delta(key: String) = a.int(key, -999, 999, 0)
        val hp = delta("hp")
        val mp = delta("mp")
        val sanBy = delta("san")
        val luck = delta("luck")
        val mythos = a.int("mythos", 0, 99, 0)
        val addC = a.list("add_conditions")
        var delC = a.list("remove_conditions")
        val condRounds = a.map("condition_rounds")
        val reloadName = a.str("reload_weapon", "")
        val addI = a.list("add_items")
        val delI = a.list("remove_items")
        val heal = a.bool("heal_major_wound")
        val recover = a.bool("recover_sanity")
        val reason = a.str("reason", "")

        // 物品名不对时先报错，免得伤害已经写入
        ItemActions.change(statusOf(seat), StatusPatch(), addI, delI)
        val notes = mutableListOf<String>()
        if (hp < 0) notes += hurt(seat, -hp, 0, reason, null).removePrefix(me)
        val d = seat.character!!.derived
        val st = statusOf(seat)
        var set = StatusPatch()
        fun shift(label: String, from: Int, by: Int, max: Int): Int {
            val to = (from + by).coerceIn(0, maxOf(max, 0))
            notes += "$label $from → $to"
            return to
        }
        var known = st.skills[Skills.MYTHOS] ?: seat.character.skills[Skills.MYTHOS] ?: 0
        if (mythos > 0) {
            known = shift(Skills.MYTHOS, known, mythos, 99)
            set = set.copy(skills = st.skills + (Skills.MYTHOS to known))
        }
        if (hp > 0) {
            if (st.life == LifeState.Dead) throw CocException("${me}已经死亡")
            set = set.copy(hp = shift("生命", st.hp, hp, d.hpMax), life = LifeState.Ok)
        }
        if (mp != 0) set = set.copy(mp = shift("魔法", st.mp, mp, d.mpMax))
        if (luck != 0) set = set.copy(luck = shift("幸运", st.luck, luck, 99))
        // 神话知识增长会压低理智上限
        val san = (st.san + sanBy).coerceIn(0, 99 - known)
        if (san != st.san) {
            notes += "理智 ${st.san} → $san"
            set = set.copy(san = san, sanLostToday = if (san < st.san) st.sanLostToday + st.san - san else null, sanity = if (san == 0) Sanity.Permanent else null)
        }
        if (heal) {
            set = set.copy(majorWound = false)
            if (st.majorWound) notes += "重伤痊愈"
        }
        if (recover && st.sanity != Sanity.Permanent && san > 0) {
            set = set.copy(sanity = Sanity.Ok)
            val madConds = st.conditions.filter { it.startsWith("疯狂发作") }
            if (madConds.isNotEmpty()) delC = delC + madConds
            if (st.sanity != Sanity.Ok || madConds.isNotEmpty()) notes += "恢复神智"
        }
        if ((addC + delC).isNotEmpty() || condRounds.isNotEmpty()) {
            val m = mergeConditions(st.conditions, st.conditionRounds, addC, delC, condRounds)
            set = set.copy(conditions = m.conditions, conditionRounds = m.rounds ?: if (st.conditionRounds == null) null else emptyMap())
            if (m.added.isNotEmpty()) notes += "状态：${m.added.joinToString("、")}"
            if (m.removed.isNotEmpty()) notes += "解除：${m.removed.joinToString("、")}"
        }
        if (reloadName.isNotEmpty()) {
            val w = findCocWeapon(seat, reloadName)
            val maxAmmo = Rules.parseWeaponInt(w.ammo)
            if (maxAmmo <= 0) throw CocException("${w.name}不需要装填弹药")
            set = set.copy(ammo = st.ammo.orEmpty() + (w.name to maxAmmo))
            notes += "${w.name}装填至 $maxAmmo/$maxAmmo"
        }
        update { s ->
            val (full, itemNotes) = ItemActions.change(s.status.getValue(seat.id), set, addI, delI)
            notes += itemNotes
            if (full == StatusPatch()) emptyList() else listOf(StatusEvent(seat.id, full, note(reason, *notes.toTypedArray())))
        }
        return "$me：${notes.joinToString("；").ifEmpty { "没有变化" }}"
    }

    private suspend fun ActionContext.newDay(): String {
        val s = state()
        emit(s.investigators.map { StatusEvent(it.id, StatusPatch(dayStartSan = s.status.getValue(it.id).san, sanLostToday = 0), "新的一天") })
        return "已进入新的一天"
    }

    private fun ActionContext.only(names: List<String>) = Visibility.Seats(names.map { findSeat(state(), it).id })

    private suspend fun ActionContext.giveClue(a: Args): String {
        val title = a.str("title")
        val text = a.str("text")
        val to = a.list("to")
        val old = state().clueList.find { it.title == title }
        emit(listOf(ClueEvent(old?.clueId ?: newId(), title, text, if (to.isEmpty()) Visibility.Public else only(to))))
        return "线索“$title”已记录"
    }

    private suspend fun ActionContext.setScene(a: Args): String {
        val title = a.str("title")
        val first = state().sceneNow == null
        emit(listOf(SceneEvent(title, a.str("description", ""), a.str("time", "").ifEmpty { null })))
        // 开场不算换场景
        val ticks = if (first) emptyList() else WorldActions.tickScene(state())
        if (ticks.isNotEmpty()) emit(ticks)
        val now = state()
        val due = now.consequences.filter { Ledger.due(now, it.item) }.joinToString("") { "\n- ${it.item.id.take(8)} ${Ledger.line(it.item)}" }
        return "场景已切换为“$title”${ticks.joinToString("") { "。${it.note}" }}${if (due.isEmpty()) "" else "\n可以兑现的后果：$due"}"
    }

    private suspend fun ActionContext.whisper(a: Args): String {
        val to = a.list("to").ifEmpty { throw CocException("参数不正确：to 不能为空") }
        emit(listOf(MessageEvent(Channel.Narration, "KP", a.str("text"), only(to))))
        return "已私下告知"
    }

    private suspend fun ActionContext.combat(a: Args): String {
        val s = state()
        when (a.choice("action", "", "start", "next", "end", "add", "update")) {
            "end" -> {
                val how = when (a.choice("outcome", "", "", "won", "fled", "talked", "evaded", "captured")) {
                    "won" -> "打赢了"
                    "fled" -> "成功撤离"
                    "talked" -> "谈成了"
                    "evaded" -> "躲过去了"
                    "captured" -> "制服了对方"
                    else -> ""
                }
                val over = if (how.isEmpty()) null else "战斗结束：$how"
                if (s.combat != null) emit(listOf(CombatEvent(null, over)))
                return over ?: "战斗结束"
            }
            "start" -> {
                if (system != RuleSystem.Coc7) {
                    val rolled = RpgActions.initiative(this, a)
                    if (rolled.isEmpty()) throw CocException("没有可以参战的角色")
                    val fight = Combat(1, 0, rolled)
                    val spots = MapActions.placeFighters(s, fight)
                    emit(listOfNotNull(CombatEvent(fight), spots?.first))
                    return "第 1 轮，先攻顺序：${rolled.joinToString(" → ") { "${it.name}(${it.dex})" }}。现在轮到 ${rolled[0].name}${spots?.second.orEmpty()}"
                }
                val npcs = a.objects("npcs").mapIndexed { i, n -> makeNpc(system, "npc$i", n, n.int("dex", 0, 999)) }
                val order = (here(s).filter { s.status.getValue(it.id).life == LifeState.Ok }.map { Combatant(it.id, it.displayName, it.character!!.attrs.DEX, it.id) } + npcs).sortedByDescending { it.dex }
                if (order.isEmpty()) throw CocException("没有可以参战的角色")
                val fight = Combat(1, 0, order)
                val spots = MapActions.placeFighters(s, fight)
                emit(listOfNotNull(CombatEvent(fight), spots?.first))
                return "第 1 轮，行动顺序：${order.joinToString(" → ") { "${it.name}(${it.dex})" }}。现在轮到 ${order[0].name}${spots?.second.orEmpty()}"
            }
            "add" -> {
                val cur = s.combat ?: throw CocException("当前没有战斗，请先 start")
                val currentId = cur.order[cur.turn].id
                val existing = cur.order.count { it.seatId == null }
                val added = a.objects("npcs").mapIndexed { i, n ->
                    val init = if (system == RuleSystem.Coc7) n.int("dex", 0, 999)
                    else rng(if (system == RuleSystem.Cpred) 10 else 20) + n.int("initiative", -99, 99, 0)
                    makeNpc(system, "npc${existing + i}_${newId().take(4)}", n, init)
                }
                if (added.isEmpty()) throw CocException("请提供要加入战斗的敌人")
                val nextOrder = (cur.order + added).sortedByDescending { it.dex }
                val nextTurn = maxOf(0, nextOrder.indexOfFirst { it.id == currentId })
                val note = "敌人加入战斗：${added.joinToString("、") { it.name }}"
                val fight = Combat(cur.round, nextTurn, nextOrder)
                val spots = MapActions.placeFighters(s, fight)
                emit(listOfNotNull(CombatEvent(fight, note), spots?.first))
                return "$note。当前仍轮到 ${nextOrder[nextTurn].name}${spots?.second.orEmpty()}"
            }
            "update" -> {
                val cur = s.combat ?: throw CocException("当前没有战斗，请先 start")
                val targetName = a.str("target")
                val enemy = findEnemy(s, targetName) ?: throw CocException("战斗中没有叫“${targetName}”的敌人")
                var hp = enemy.hp
                val hpMax = enemy.hpMax
                var armor = enemy.armor
                var headArmor = enemy.headArmor
                val notes = mutableListOf<String>()
                if (a.has("hp")) {
                    val delta = a.int("hp", -999, 999)
                    if (hp != null && hpMax != null) {
                        hp = (hp + delta).coerceIn(0, hpMax)
                        notes += Rules.enemyInjury(hp, hpMax)
                    }
                }
                when (system) {
                    RuleSystem.Dnd5e -> if (a.has("ac")) armor = a.int("ac", 1, 40)
                    RuleSystem.Cpred -> {
                        if (a.has("sp")) armor = a.int("sp", 0, 30)
                        if (a.has("head_sp")) headArmor = a.int("head_sp", 0, 30)
                    }
                    else -> if (a.has("armor")) armor = a.int("armor", 0, 999)
                }
                var conds = enemy.conditions
                var condRounds = enemy.conditionRounds
                val addC = a.list("add_conditions")
                val delC = a.list("remove_conditions")
                val expR = a.map("condition_rounds")
                if ((addC + delC).isNotEmpty() || expR.isNotEmpty()) {
                    val m = mergeConditions(conds.orEmpty(), condRounds, addC, delC, expR)
                    conds = m.conditions.ifEmpty { null }
                    condRounds = m.rounds
                    if (m.added.isNotEmpty()) notes += "状态：${m.added.joinToString("、")}"
                    if (m.removed.isNotEmpty()) notes += "解除：${m.removed.joinToString("、")}"
                }
                val injury = if (hp != null && hpMax != null) Rules.enemyInjury(hp, hpMax) else enemy.injury
                val updated = enemy.copy(hp = hp, armor = armor, headArmor = headArmor, injury = injury, conditions = conds, conditionRounds = condRounds)
                val nextOrder = cur.order.map { if (it.id == enemy.id) updated else it }
                val note = if (notes.isNotEmpty()) "${enemy.name}：${notes.joinToString("；")}" else "${enemy.name}状态已更新"
                emit(listOf(CombatEvent(cur.copy(order = nextOrder), note)))
                val kpInfo = if (hp != null && hpMax != null) "（生命 $hp/$hpMax）" else ""
                return "$note$kpInfo"
            }
        }
        val c = s.combat ?: throw CocException("当前没有战斗，请先 start")
        var round = c.round
        var turn = c.turn
        fun dying(id: String?) = system != RuleSystem.Coc7 && s.status[id]?.life == LifeState.Dying
        // 跳过已倒下的调查员与敌人；濒死的角色在 COC 以外的规则里轮到时要做死亡豁免
        for (i in c.order.indices) {
            if (++turn >= c.order.size) {
                turn = 0
                round++
            }
            val who = c.order[turn]
            if (who.seatId == null) {
                if ((who.hp ?: 1) > 0) break
                continue
            }
            if (s.status[who.seatId]?.life == LifeState.Ok || dying(who.seatId)) break
        }
        var orderNow = c.order
        val expiredNotes = mutableListOf<String>()
        val eventsToEmit = mutableListOf<GameEvent>()
        if (round > c.round) {
            for (seat in here(s)) {
                val st = s.status.getValue(seat.id)
                if (st.conditionRounds.isNullOrEmpty()) continue
                val ticked = Rules.tickConditions(st.conditions, st.conditionRounds)
                val expNote = if (ticked.expired.isNotEmpty()) "状态到期已解除：${ticked.expired.joinToString("、")}" else ""
                if (ticked.expired.isNotEmpty()) expiredNotes += "${seat.displayName}的「${ticked.expired.joinToString("、")}」已到期"
                eventsToEmit += StatusEvent(seat.id, StatusPatch(conditions = ticked.conditions, conditionRounds = ticked.rounds ?: emptyMap()), expNote)
            }
            orderNow = orderNow.map { x ->
                if (x.seatId != null || x.conditionRounds.isNullOrEmpty()) x else {
                    val ticked = Rules.tickConditions(x.conditions.orEmpty(), x.conditionRounds)
                    if (ticked.expired.isNotEmpty()) expiredNotes += "${x.name}的「${ticked.expired.joinToString("、")}」已到期"
                    x.copy(conditions = ticked.conditions.ifEmpty { null }, conditionRounds = ticked.rounds)
                }
            }
            for (clock in DeskActions.tick(s)) {
                eventsToEmit += clock
                expiredNotes += clock.note
            }
        }
        eventsToEmit.add(0, CombatEvent(Combat(round, turn, orderNow)))
        emit(eventsToEmit)
        val tail = if (expiredNotes.isNotEmpty()) "。提醒：${expiredNotes.joinToString("；")}" else ""
        return "第 $round 轮，轮到 ${orderNow[turn].name}${if (dying(orderNow[turn].seatId)) "（濒死，请用 death_save）" else ""}$tail"
    }
}

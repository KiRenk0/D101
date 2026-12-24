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
)

/** 读取并校验动作参数。模型常把数字写成字符串，这里一并接受。 */
internal class Args(private val o: JsonObject) {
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

    /** @param rules 本局选用了规则书，另给查阅工具 */
    fun toolsFor(s: RuleSystem, rules: Boolean = false): List<ToolDef> = (if (s == RuleSystem.Coc7) tools else RpgActions.tools.getValue(s)) + if (rules) listOf(rulesTool) else emptyList()
    private val shared = setOf("roll_dice", "give_clue", "set_scene", "whisper", "combat", "lookup_module", "lookup_lore", "lookup_rules")
    private val noTick = setOf(Skills.CREDIT, Skills.MYTHOS)

    fun findSeat(s: GameState, name: String): Seat {
        val n = name.trim()
        val all = s.investigators
        all.find { it.id == n || it.displayName == n || it.name == n }?.let { return it }
        val near = if (n.isEmpty()) emptyList() else all.filter { n in it.displayName || it.displayName in n }
        return near.singleOrNull() ?: throw CocException("没有叫“$name”的${RpgSystem.pc(all.firstOrNull()?.character?.system ?: RuleSystem.Coc7)}。在场的有：${all.joinToString("、") { it.displayName }.ifEmpty { "无" }}")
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
        var result = Rules.check(v.value, o.difficulty, o.bonus, rng)
        val vis = hiddenVis(o.hidden)
        fun event(spent: Int?) = CheckEvent(o.checkId, seat.id, seat.displayName, v.name, result, o.pushed, o.final, spent, o.reason, vis)
        emit(listOf(event(null)))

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
    suspend fun run(ctx: ActionContext, name: String, args: JsonObject): String {
        val a = Args(args)
        if (ctx.system != RuleSystem.Coc7 && name !in shared) return RpgActions.run(ctx, name, a)
        return when (name) {
            "request_check" -> ctx.requestCheck(a)
            "npc_check" -> ctx.npcCheck(a)
            "opposed_check" -> ctx.opposedCheck(a)
            "roll_dice" -> ctx.rollDice(a)
            "san_check" -> ctx.sanCheck(a)
            "apply_damage" -> ctx.applyDamage(a)
            "update_status" -> ctx.updateStatus(a)
            "new_day" -> ctx.newDay()
            "give_clue" -> ctx.giveClue(a)
            "set_scene" -> ctx.setScene(a)
            "whisper" -> ctx.whisper(a)
            "combat" -> ctx.combat(a)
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
            if (r.needsIntCheck) {
                if (doCheck(seat, "智力", CheckOptions(reason = "是否理解了眼前的恐怖", final = true)).result.success) {
                    val rounds = Dice.roll("1D10", rng).total
                    if (!r.indefinite && statusOf(seat).sanity == Sanity.Ok) emit(listOf(StatusEvent(seat.id, StatusPatch(sanity = Sanity.Temporary), "陷入临时疯狂")))
                    notes += "智力检定成功，${me}陷入疯狂发作，持续 $rounds 轮，请描述其症状"
                } else notes += "智力检定失败，压抑了记忆，没有陷入临时疯狂"
            }
            if (r.indefinite) notes += "当日损失已达五分之一，${me}陷入不定期疯狂"
        }
        return notes.joinToString("。")
    }

    private suspend fun ActionContext.applyDamage(a: Args): String {
        val seat = findSeat(state(), a.str("investigator"))
        val armor = a.int("armor", 0, 999, 0)
        val reason = a.str("reason", "")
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
        val delC = a.list("remove_conditions")
        val addI = a.list("add_items")
        val delI = a.list("remove_items")
        val heal = a.bool("heal_major_wound")
        val recover = a.bool("recover_sanity")
        val reason = a.str("reason", "")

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
            if (st.sanity != Sanity.Ok) notes += "恢复神智"
        }
        if ((addC + delC).isNotEmpty()) set = set.copy(conditions = ((st.conditions - delC.toSet()) + addC).distinct())
        if ((addI + delI).isNotEmpty()) set = set.copy(items = (st.items - delI.toSet()) + addI)
        for ((label, xs) in listOf("获得" to addI, "失去" to delI, "状态" to addC, "解除" to delC)) if (xs.isNotEmpty()) notes += "$label：${xs.joinToString("、")}"
        if (set != StatusPatch()) emit(listOf(StatusEvent(seat.id, set, note(reason, *notes.toTypedArray()))))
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
        emit(listOf(SceneEvent(title, a.str("description", ""), a.str("time", "").ifEmpty { null })))
        return "场景已切换为“$title”"
    }

    private suspend fun ActionContext.whisper(a: Args): String {
        val to = a.list("to").ifEmpty { throw CocException("参数不正确：to 不能为空") }
        emit(listOf(MessageEvent(Channel.Narration, "KP", a.str("text"), only(to))))
        return "已私下告知"
    }

    private suspend fun ActionContext.combat(a: Args): String {
        val s = state()
        when (a.choice("action", "", "start", "next", "end")) {
            "end" -> {
                if (s.combat != null) emit(listOf(CombatEvent(null)))
                return "战斗结束"
            }
            "start" -> {
                if (system != RuleSystem.Coc7) {
                    val rolled = RpgActions.initiative(this, a)
                    if (rolled.isEmpty()) throw CocException("没有可以参战的角色")
                    emit(listOf(CombatEvent(Combat(1, 0, rolled))))
                    return "第 1 轮，先攻顺序：${rolled.joinToString(" → ") { "${it.name}(${it.dex})" }}。现在轮到 ${rolled[0].name}"
                }
                val npcs = a.objects("npcs").mapIndexed { i, n -> Combatant("npc$i", n.str("name"), n.int("dex", 0, 999)) }
                val order = (s.investigators.filter { s.status.getValue(it.id).life == LifeState.Ok }.map { Combatant(it.id, it.displayName, it.character!!.attrs.DEX, it.id) } + npcs).sortedByDescending { it.dex }
                if (order.isEmpty()) throw CocException("没有可以参战的角色")
                emit(listOf(CombatEvent(Combat(1, 0, order))))
                return "第 1 轮，行动顺序：${order.joinToString(" → ") { "${it.name}(${it.dex})" }}。现在轮到 ${order[0].name}"
            }
        }
        val c = s.combat ?: throw CocException("当前没有战斗，请先 start")
        var round = c.round
        var turn = c.turn
        fun dying(id: String?) = system != RuleSystem.Coc7 && s.status[id]?.life == LifeState.Dying
        // 跳过已倒下的调查员；濒死的角色在 COC 以外的规则里轮到时要做死亡豁免
        for (i in c.order.indices) {
            if (++turn >= c.order.size) {
                turn = 0
                round++
            }
            val id = c.order[turn].seatId
            if (id == null || s.status[id]?.life == LifeState.Ok || dying(id)) break
        }
        emit(listOf(CombatEvent(Combat(round, turn, c.order))))
        return "第 $round 轮，轮到 ${c.order[turn].name}${if (dying(c.order[turn].seatId)) "（濒死，请用 death_save）" else ""}"
    }
}

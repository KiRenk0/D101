package com.aicoc.core.engine

import com.aicoc.core.*
import com.aicoc.core.llm.ToolDef
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlin.math.abs

/** 先问清再掷骰的裁定，以及本桌的规矩。各规则通用。 */
internal object RulingActions {
    const val MAX_HOUSE_RULES = 50

    /** 后两个只给界面用，不给模型看。 */
    val names = setOf("offer_ruling", "answer_ruling", "house_rule")
    private val tools: Map<RuleSystem, ToolDef> by lazy { json.decodeFromString(GameData.text("tool-ruling.json")) }
    private val apart = setOf("investigator", "character", "goal", "risk", "fail", "reason")

    fun tool(s: RuleSystem): ToolDef = tools.getValue(s)

    suspend fun run(ctx: ActionContext, name: String, a: Args): String = when (name) {
        "offer_ruling" -> offer(ctx, a)
        "answer_ruling" -> answer(ctx, a)
        else -> houseRule(ctx, a)
    }

    private fun who(ctx: ActionContext) = if (ctx.system == RuleSystem.Coc7) "investigator" else "character"
    fun limited(a: Args, key: String, max: Int, fallback: String? = null): String =
        a.str(key, fallback).trim().also { if (it.length > max) throw CocException("参数不正确：$key 最多 $max 字") }

    /** 给玩家看的检定说明。目标值不写，暗骰只说由主持人掷。 */
    private fun checkText(ctx: ActionContext, seat: Seat, a: Args): String {
        val coc = ctx.system == RuleSystem.Coc7
        val asked = a.str(if (coc) "skill" else "name", "").trim()
        if (asked.isEmpty()) return ""
        val st = ctx.state().status.getValue(seat.id)
        val marks = mutableListOf<String>()
        val name: String
        if (coc) {
            name = Sheet.resolve(seat.character!!, asked, st).name
            if (a.difficulty != Difficulty.Regular) marks += Rules.name(a.difficulty)
            if (a.bonus != 0) marks += "${if (a.bonus > 0) "奖励" else "惩罚"}骰${abs(a.bonus)}"
        } else {
            name = RpgRules.resolve(seat.character!!, asked, st).name
            when (ctx.system) {
                RuleSystem.Dnd5e -> {
                    a.int("dc", 1, 40)
                    val mode = RpgActions.mode(a)
                    if (mode != 0) marks += if (mode > 0) "优势" else "劣势"
                }
                RuleSystem.Cpred -> {
                    a.int("dv", 1, 60)
                    a.int("luck", 0, 10, 0)
                }
                else -> Dice.range(with(RpgActions) { ctx.freeRoll(a) }.dice)
            }
            a.int("modifier", -999, 999, 0)
        }
        if (a.bool("hidden")) return "由主持人暗中掷骰"
        return "$name${if (marks.isEmpty()) "" else "（${marks.joinToString("，")}）"}"
    }

    private suspend fun offer(ctx: ActionContext, a: Args): String {
        val seat = Actions.findSeat(ctx.state(), a.str(who(ctx)))
        if (seat.control == Control.Ai) throw CocException("${seat.displayName}由 AI 扮演，不用征求同意，直接裁定")
        val goal = limited(a, "goal", 200)
        if (goal.isEmpty()) throw CocException("请写明玩家想达到什么")
        val risk = limited(a, "risk", 300, "")
        val fail = limited(a, "fail", 500, "")
        // 名称、难度有误时现在就报错，不要等玩家答应了才发现
        val check = checkText(ctx, seat, a)
        if (check.isEmpty() && risk.isEmpty()) throw CocException("既不用掷骰也没有代价时，直接叙述结果即可")
        val roll = if (check.isEmpty()) null else JsonObject(a.raw.filterKeys { it !in apart })
        val id = newId()
        ctx.emit(listOf(RulingEvent(id, seat.id, goal, check, risk), RulingNoteEvent(id, roll, fail)))
        return "已经向${seat.displayName}说明，等待决定"
    }

    private suspend fun answer(ctx: ActionContext, a: Args): String {
        val id = a.str("ruling")
        val choice = a.str("choice").let { c -> RulingChoice.entries.find { it.name.equals(c, ignoreCase = true) } } ?: throw CocException("没有这个选择")
        lateinit var ruling: RulingEvent
        lateinit var seat: Seat
        var found: RulingNoteEvent? = null
        var asked: Seat? = null
        ctx.update { s ->
            ruling = s.rulings.find { it.rulingId == id } ?: throw CocException("这次裁定已经过去了")
            seat = Actions.findSeat(s, ruling.seatId)
            val by = a.str("seat")
            if (by != seat.id && by != Seat.KP) throw CocException("由${seat.displayName}的玩家决定")
            if (choice == RulingChoice.Help) asked = Actions.findSeat(s, a.str("helper")).also { if (it.id == seat.id || !s.together(seat.id, it.id)) throw CocException("请选择同组的另一个人帮忙") }
            found = s.rulingNotes[id]
            listOf(RulingAnswerEvent(id, seat.id, choice, asked?.id))
        }
        val me = seat.displayName
        if (choice == RulingChoice.Drop) return "${me}决定不这样做。"
        if (choice == RulingChoice.Help) return "${me}想请${asked!!.displayName}帮忙：${ruling.goal}。合适就按规则给予加成，再用 offer_ruling 重新说明；不合适就说明原因。"
        val note = found
        val fail = if (note == null || note.fail.isEmpty()) "" else "\n事先定好的失败后果（失败时才用，不要照念）：${note.fail}"
        val roll = note?.roll ?: return "${me}接受代价照做：${ruling.goal}。不用掷骰，直接叙述结果。${if (ruling.risk.isEmpty()) "" else "代价：${ruling.risk}"}$fail"
        val args = JsonObject(roll + mapOf(who(ctx) to JsonPrimitive(seat.id), "reason" to JsonPrimitive(ruling.goal)))
        return "${me}决定照做，结果如下，请直接叙述，不要再要求同一次检定。\n${Actions.runRules(ctx, "request_check", Args(args))}$fail"
    }

    private suspend fun houseRule(ctx: ActionContext, a: Args): String {
        val remove = a.bool("remove")
        val id = a.str("id", "")
        val text = if (remove) "" else limited(a, "text", 300)
        if (!remove && text.isEmpty()) throw CocException("请先写下这条规矩")
        ctx.update { s ->
            val old = if (id.isEmpty()) null else s.houseRules.find { it.ruleId == id } ?: throw CocException("这条规矩已经删掉了")
            if (remove) return@update listOf((old ?: throw CocException("请指定要删掉哪一条")).copy(removed = true))
            if (old?.text == text) return@update emptyList()
            if (s.houseRules.any { it.text == text }) throw CocException("已经有同样的规矩了")
            if (old == null && s.houseRules.size >= MAX_HOUSE_RULES) throw CocException("最多记 $MAX_HOUSE_RULES 条，先删掉用不到的")
            listOf(HouseRuleEvent(old?.ruleId ?: newId(), text))
        }
        return if (remove) "已删掉" else "已记下：$text"
    }
}

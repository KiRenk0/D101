package com.aicoc.core.engine

import com.aicoc.core.*
import com.aicoc.core.llm.ToolDef

/** 长期后果和势力口碑，各规则通用。 */
internal object WorldActions {
    val tools: List<ToolDef> by lazy { json.decodeFromString(GameData.text("tool-world.json")) }

    /** 模型用提示词里的短编号。 */
    fun sameId(full: String, id: String): Boolean = full == id || (id.length >= 4 && full.startsWith(id))

    suspend fun consequence(ctx: ActionContext, a: Args): String {
        val action = a.choice("action", "add", "add", "edit", "done", "cancel")
        var text = ""
        ctx.update { s ->
            val old = if (action == "add") null else a.str("id").trim().let { id -> s.consequences.filter { sameId(it.item.id, id) } }.singleOrNull() ?: throw CocException("找不到这条后果")
            val was = old?.item
            if (old != null && action == "cancel") {
                text = "已取消：${old.item.effect}"
                return@update listOf(old.copy(removed = true))
            }
            if (old != null && action == "done") {
                text = "已兑现：${old.item.effect}"
                return@update listOf(ConsequenceEvent(old.item.copy(done = true)))
            }
            if (old == null && s.consequences.count { !it.item.done } >= Ledger.MAX_COUNT) throw CocException("还没兑现的后果太多了，先兑现或取消几条")
            val cause = RulingActions.limited(a, "cause", 200, was?.cause)
            val effect = RulingActions.limited(a, "effect", 300, was?.effect)
            if (cause.isEmpty() || effect.isEmpty()) throw CocException("请写明起因和之后会怎样")
            val usual = when (was?.whenever) {
                ConsequenceWhen.Scene -> "scene"
                ConsequenceWhen.NextGame -> "next_game"
                ConsequenceWhen.Day -> "day"
                else -> "later"
            }
            val time = when (a.choice("when", usual, "later", "scene", "next_game", "day")) {
                "scene" -> ConsequenceWhen.Scene
                "next_game" -> ConsequenceWhen.NextGame
                "day" -> ConsequenceWhen.Day
                else -> ConsequenceWhen.Later
            }
            val at = if (time == ConsequenceWhen.Scene) RulingActions.limited(a, "at", 60, was?.at.orEmpty()) else ""
            if (time == ConsequenceWhen.Scene && at.isEmpty()) throw CocException("请写明到哪个地点时兑现")
            val knows = RulingActions.limited(a, "knows", 200, was?.knows.orEmpty())
            val day = when {
                time != ConsequenceWhen.Day -> null
                a.has("after_days") || was?.day == null -> Journey.day(s.hours) + a.int("after_days", 1, 3650)
                else -> was.day
            }
            val made = Consequence(was?.id ?: newId(), cause, effect, knows, time, at.ifEmpty { null }, was?.done == true, if (was == null) s.story else was.game, day)
            text = "已记下：${Ledger.line(made)}"
            listOf(ConsequenceEvent(made))
        }
        return text
    }

    suspend fun standing(ctx: ActionContext, a: Args, fromModel: Boolean): String {
        val name = RulingActions.limited(a, "who", 60)
        if (name.isEmpty()) throw CocException("请写明是谁的态度")
        val remove = a.bool("remove")
        if (remove && fromModel) throw CocException("口碑由真人删除，你只能改变态度")
        var text = ""
        ctx.update { s ->
            val place = RulingActions.limited(a, "place", 60, "")
            val old = s.standings.find { it.item.id == name } ?: s.standings.find { it.item.name == name && (place.isEmpty() || it.item.place == place) }
            if (remove) {
                text = "已删掉"
                return@update listOf((old ?: throw CocException("找不到这条口碑")).copy(removed = true, note = ""))
            }
            // 没听说过这件事的人，态度不会凭空改变
            val heard = RulingActions.limited(a, "heard", 100)
            val reason = RulingActions.limited(a, "reason", 200)
            val change = a.int("change", -2, 2)
            if (heard.isEmpty()) throw CocException("请写明对方是怎么知道这件事的；还不知道时先用 consequence 记下")
            if (reason.isEmpty()) throw CocException("请写明原因")
            if (old == null && s.standings.size >= Ledger.MAX_COUNT) throw CocException("口碑条目太多了，先删掉用不到的")
            val was = old?.item ?: Standing(newId(), name, 0, place, game = s.story)
            val shown = was.shown || a.bool("shown")
            // 由隐藏转为公开时，不把此前的保密原因随公开事件发出去
            val prior = if (!was.shown && shown) emptyList() else was.reasons
            val next = was.copy(
                level = (was.level + change).coerceIn(-3, 3), shown = shown, place = place.ifEmpty { was.place },
                reasons = (prior + "$reason（$heard）").takeLast(Ledger.KEEP_REASONS),
            )
            text = "${next.name}对你们的态度：${Ledger.attitude(next.level)}"
            listOf(StandingEvent(next, note = if (shown) text else "", vis = if (shown) Visibility.Public else Visibility.Kp))
        }
        return text
    }

    /** 换场景时推进没人管的事。 */
    fun tickScene(s: GameState): List<ClockEvent> = s.clocks.filter { it.clock.eachScene > 0 && !it.clock.full }.map {
        val next = it.clock.add(it.clock.eachScene)
        ClockEvent(next, note = "“${next.title}”推进到 ${DeskActions.fraction(next)}", vis = it.vis)
    }
}

package com.aicoc.core.engine

import com.aicoc.core.*
import com.aicoc.core.llm.ToolDef

/** 分头行动：分组、切换镜头、会合。各规则通用。 */
internal object PartyActions {
    val tool: ToolDef by lazy { json.decodeFromString(GameData.text("tool-split.json")) }

    suspend fun split(ctx: ActionContext, a: Args, fromModel: Boolean): String {
        val action = a.choice("action", "", "split", "focus", "join")
        if (action == "join") {
            ctx.update { s ->
                if (s.split == null) throw CocException("现在没有分头行动")
                if (s.combat != null) throw CocException("请先结束这边的战斗，再会合")
                listOf(SplitEvent(emptyList(), "", "大家会合了"))
            }
            // 分开期间各组的伤势等没有告诉对方，现在补上
            ctx.update { s -> s.investigators.map { StatusEvent(it.id, StatusPatch.shown(s.status.getValue(it.id)), "") } }
            return "已经会合，之后的内容所有人都能看到。请用 set_scene 说明会合的地点。各组经历过什么由玩家自己决定要不要说，不要替玩家讲出来"
        }
        var text = ""
        ctx.update { s ->
            fun who(id: String) = s.seat(id)?.displayName ?: id
            fun human(g: PartyGroup) = g.seats.any { s.seat(it)?.control != Control.Ai }
            var groups = s.split?.groups.orEmpty()
            if (action == "split") {
                if (s.combat != null) throw CocException("请先结束战斗，再分头行动")
                groups = a.objects("groups").mapIndexed { i, g -> PartyGroup("g${i + 1}", g.str("title").trim(), g.list("members").map { Actions.findSeat(s, it).id }.distinct()) }
                if (groups.size !in 2..4 || groups.any { it.seats.isEmpty() }) throw CocException("请分成 2–4 组，每组至少一人")
                if (groups.any { it.title.length !in 1..30 } || groups.distinctBy { it.title }.size < groups.size) throw CocException("每组要有不同的名字，最多 30 字")
                val all = groups.flatMap { it.seats }
                if (all.distinct().size < all.size) throw CocException("同一名角色不能同时在两组")
                val left = s.investigators.filter { it.id !in all }
                if (left.isNotEmpty()) throw CocException("还没有分组：${left.joinToString("、") { it.displayName }}")
            } else if (s.split == null) throw CocException("现在没有分头行动，请先用 split 分组")
            else if (s.combat != null) throw CocException("请先结束这边的战斗，再切换镜头")
            val to = a.str("to", "").trim()
            val focus = when {
                to.isNotEmpty() -> groups.find { it.id == to || it.title == to } ?: Actions.findSeat(s, to).id.let { id -> groups.find { id in it.seats } } ?: throw CocException("没有叫“$to”的组")
                action == "focus" -> throw CocException("请写明镜头切到哪一组")
                else -> groups.find(::human) ?: groups[0]
            }
            if (fromModel && !human(focus) && groups.any(::human)) throw CocException("“${focus.title}”里没有真人玩家，不用单独切过去，会合时再交代")
            val made = SplitEvent(groups, focus.id).let { it.copy(note = if (action == "split") "分头行动：${Party.describe(it, ::who)}" else "镜头切到${focus.title}") }
            text = "${made.note}。镜头在${focus.title}（${focus.seats.joinToString("、", transform = ::who)}），接下来写的只有这一组看得到"
            if (action == "focus" && s.split?.focus == focus.id) emptyList() else listOf(made)
        }
        return text
    }
}

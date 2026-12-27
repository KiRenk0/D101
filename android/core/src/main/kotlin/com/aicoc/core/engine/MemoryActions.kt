package com.aicoc.core.engine

import com.aicoc.core.*
import com.aicoc.core.llm.ToolDef

/** 共同回忆。主持人可以记下和了结，修改和删除由真人来做。 */
internal object MemoryActions {
    val tool: ToolDef by lazy { json.decodeFromString(GameData.text("tool-remember.json")) }

    suspend fun remember(ctx: ActionContext, a: Args, fromModel: Boolean): String {
        val action = a.choice("action", "add", "add", "close", "reopen", "edit", "remove")
        if (fromModel && action != "add" && action != "close") throw CocException("回忆由真人核对和修改，你只能 add 或 close")
        val by = a.str("seat", Seat.KP)
        var text = ""
        ctx.update { s ->
            val dueAt = a.optInt("due_days", 1, 3650)?.let { s.hours + it * Journey.DAY_HOURS }
            fun day(at: Int?) = at?.let { "第 ${Journey.day(it)} 天" }
            fun due(old: Memory? = null): String? {
                val label = RulingActions.limited(a, "due", 40, if (dueAt != null) "" else old?.due.orEmpty())
                return if (label.isEmpty() || (dueAt != null && label == day(old?.dueAt))) day(dueAt) else label
            }
            fun words(old: String? = null) = RulingActions.limited(a, "text", Memories.MAX_TEXT, old).ifEmpty { throw CocException("请写下要记住什么") }
            fun kind(old: MemoryKind? = null) = a.str("kind", old?.name).let { k -> MemoryKind.entries.find { it.name.equals(k, ignoreCase = true) } } ?: throw CocException("没有这种回忆")
            fun present(): List<Seat>? = if (a.has("present")) a.list("present").map { Actions.findSeat(s, it) }.distinctBy { it.id } else null

            // 同时只推进一件，免得每个人都抢着说自己的事
            fun oneQuest(except: String) = s.memories.find { it.memory.kind == MemoryKind.Quest && !it.memory.closed && it.memory.id != except }?.let { throw CocException("还有一件心事没有了结：${it.memory.text}。先把它演完再开始下一件") }

            if (action == "add") {
                val kind = kind()
                if (kind == MemoryKind.Quest) oneQuest("")
                if (s.memories.size >= Memories.MAX_COUNT) throw CocException("最多记 ${Memories.MAX_COUNT} 条，先删掉不重要的")
                val who = present() ?: Actions.here(s)
                if (who.isEmpty()) throw CocException("至少要有一个人在场")
                if (by != Seat.KP && who.none { it.id == by }) throw CocException("只能记下自己在场的事")
                val said = words()
                if (s.memories.any { it.memory.text == said && it.vis.canSee(by) }) throw CocException("已经记过了")
                val made = Memory(
                    newId(), kind, said, who.map { it.character!!.id }, who.map { it.displayName }, due(), dueAt = dueAt,
                    game = s.story, eventId = s.events.lastOrNull { it is MessageEvent && it.vis.canSee(who[0].id) }?.id,
                )
                text = "已记下：${Memories.line(made)}"
                return@update listOf(Memories.stamp(s, made))
            }
            // 模型用提示词里的短编号
            val id = a.str("id").trim()
            val old = s.memories.filter { it.vis.canSee(by) && WorldActions.sameId(it.memory.id, id) }.singleOrNull() ?: throw CocException("找不到这条回忆")
            val m = old.memory
            if (action == "remove") {
                text = "已删掉"
                return@update listOf(old.copy(removed = true))
            }
            if (action == "close" || action == "reopen") {
                val close = action == "close"
                if (!close && m.kind == MemoryKind.Quest) oneQuest(m.id)
                text = if (close) "已了结：${m.text}" else "重新开始：${m.text}"
                return@update if (m.closed == close) emptyList() else listOf(MemoryEvent(m.copy(closed = close), vis = old.vis))
            }
            val label = due(m)
            var next = m.copy(kind = kind(m.kind), text = words(m.text), due = label, dueAt = if (label == null) null else dueAt ?: m.dueAt)
            if (next.kind == MemoryKind.Quest && !next.closed) oneQuest(m.id)
            present()?.let { people ->
                if (people.isEmpty() || (by != Seat.KP && people.none { it.id == by })) throw CocException("只能记下自己在场的事")
                // 不在这一局的人照旧保留
                val here = s.investigators.mapTo(HashSet()) { it.character!!.id }
                next = next.copy(
                    who = m.who.filter { it !in here } + people.map { it.character!!.id },
                    names = m.names.filterIndexed { i, _ -> i < m.who.size && m.who[i] !in here } + people.map { it.displayName },
                )
            }
            text = "已改为：${Memories.line(next)}"
            val changed = Memories.stamp(s, next)
            // 有人不再算在场：先让那边消失
            if (Memories.seats(old).any { it !in Memories.seats(changed) }) listOf(old.copy(removed = true), changed) else listOf(changed)
        }
        return text
    }
}

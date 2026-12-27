package com.aicoc.core.engine

import com.aicoc.core.*
import com.aicoc.core.llm.ToolDef

/** 进度钟、抽表和线索墙，各规则通用。 */
internal object DeskActions {
    /** 其中 wall 只给界面用，不给模型看。 */
    val names = setOf("clock", "draw_table", "wall")
    val drawTool: ToolDef by lazy { json.decodeFromString(GameData.text("tool-draw.json")) }

    suspend fun run(ctx: ActionContext, name: String, a: Args): String = when (name) {
        "clock" -> clock(ctx, a)
        "draw_table" -> draw(ctx, a)
        else -> wall(ctx, a)
    }

    fun fraction(c: GameClock) = "${c.filled}/${c.size}${if (c.full) "，已满" else ""}"
    private fun vis(kp: Boolean) = if (kp) Visibility.Kp else Visibility.Public

    suspend fun clock(ctx: ActionContext, a: Args): String {
        val action = a.choice("action", "", "start", "advance", "edit", "remove")
        val title = a.str("title").trim()
        if (title.length !in 1..60) throw CocException("进度钟的名字应为 1–60 字")
        var text = ""
        ctx.update { s ->
            val old = s.clocks.find { it.clock.id == title || it.clock.title == title }
            if (action == "start") {
                if (old != null) throw CocException("已经有叫“$title”的进度钟，用 advance 推进")
                if (s.clocks.size >= 30) throw CocException("进度钟太多了，先移除用不到的")
                val made = GameClock(newId(), title, a.int("size", 2, 24, 6), 0).add(a.int("by", 0, 24, 0)).copy(eachRound = a.int("each_round", 0, 24, 0), eachScene = a.int("each_scene", 0, 24, 0), eachDay = a.int("each_day", 0, 24, 0))
                text = "进度钟“$title”开始，${fraction(made)}"
                return@update listOf(ClockEvent(made, note = text, vis = vis(a.bool("hidden"))))
            }
            if (old == null) throw CocException("没有叫“$title”的进度钟。现有：${s.clocks.joinToString("、") { it.clock.title }.ifEmpty { "无" }}")
            val clock = old.clock
            if (action == "remove") {
                text = "进度钟“${clock.title}”已移除"
                return@update listOf(old.copy(removed = true, note = text))
            }
            val vis = if (a.has("hidden")) vis(a.bool("hidden")) else old.vis
            var next = if (action == "advance") clock.add(a.int("by", -24, 24, 1)) else clock
            next = next.copy(size = a.int("size", 2, 24, next.size), eachRound = a.int("each_round", 0, 24, next.eachRound), eachScene = a.int("each_scene", 0, 24, next.eachScene), eachDay = a.int("each_day", 0, 24, next.eachDay)).add(0)
            text = "“${clock.title}”${if (next.filled == clock.filled) "现在" else if (next.filled > clock.filled) "推进到" else "退回到"} ${fraction(next)}"
            if (next == clock && vis == old.vis) return@update emptyList()
            // 由公开改为只给 KP：先让玩家那边的消失
            if (old.vis == Visibility.Public && vis == Visibility.Kp) listOf(old.copy(removed = true, note = ""), ClockEvent(next, vis = vis))
            else listOf(ClockEvent(next, note = if (next.filled == clock.filled && vis == old.vis) "" else text, vis = vis))
        }
        return text
    }

    /** 战斗过了一轮，推进设为自动的钟。 */
    fun tick(s: GameState): List<ClockEvent> = s.clocks.filter { it.clock.eachRound > 0 && !it.clock.full }.map {
        val next = it.clock.add(it.clock.eachRound)
        ClockEvent(next, note = "“${next.title}”推进到 ${fraction(next)}", vis = it.vis)
    }

    private suspend fun draw(ctx: ActionContext, a: Args): String {
        val name = a.str("table").trim()
        val all = ctx.tables
        val table = all.find { it.id == name || it.title == name } ?: (if (name.length > 1) all.filter { name in it.title || it.title in name } else emptyList()).singleOrNull()
            ?: throw CocException("桌上没有叫“$name”的随机表或牌堆。现有：${all.joinToString("、") { it.title }.ifEmpty { "无" }}")
        val count = a.int("count", 0, 10, 1)
        val vis = vis(a.bool("hidden"))
        val shuffle = a.bool("shuffle") && table.deck
        if (count == 0 && !shuffle) throw CocException("参数不正确：count 须在 1–10 之间")
        var made = emptyList<DrawEvent>()
        ctx.update { s ->
            val out = mutableListOf<DrawEvent>()
            var drawn = Desk.drawn(s.events, table.id)
            if (shuffle) {
                drawn = emptyList()
                out += DrawEvent(table.id, table.title, left = table.cards, shuffled = true, vis = vis)
            }
            repeat(count) {
                val d = table.draw(drawn, ctx.rng).copy(vis = vis)
                drawn = (if (d.shuffled) emptyList() else drawn) + d.text
                out += d
            }
            made = out
            out
        }
        return made.joinToString("\n") { Desk.text(it) } + made.last().left?.let { "\n还剩 $it 张" }.orEmpty()
    }

    private suspend fun wall(ctx: ActionContext, a: Args): String {
        val action = a.choice("action", "", "pin", "move", "edit", "remove", "link")
        val seat = a.str("seat")
        val secret = a.bool("secret")
        fun limited(key: String, old: String, max: Int): String = a.str(key, old).trim().also { if (it.length > max) throw CocException("最多 $max 字") }
        ctx.update { s ->
            fun x(old: Int = 0) = a.int("x", 0, Desk.WALL_WIDTH, old)
            fun y(old: Int = 0) = a.int("y", 0, Desk.WALL_HEIGHT, old)
            // 看不见的卡等于不存在，不能借报错探出来
            fun card(id: String) = s.pins.find { it.pin!!.id == id && it.vis.canSee(seat) } ?: throw CocException("这张卡已经不在墙上了")
            fun source(kind: PinKind, id: String?): Pair<String, Visibility>? = when (kind) {
                PinKind.Clue -> s.clueList.find { it.clueId == id && it.vis.canSee(seat) }?.let { it.title to it.vis }
                PinKind.Handout -> s.handoutList.find { it.handoutId == id && it.vis.canSee(seat) }?.let { it.title to it.vis }
                else -> null
            }
            when (action) {
                "pin" -> {
                    if (s.pins.size >= Desk.MAX_PINS) throw CocException("墙上最多 ${Desk.MAX_PINS} 张卡")
                    val kind = PinKind.entries.find { it.name.equals(a.str("kind"), ignoreCase = true) } ?: throw CocException("没有这种卡片")
                    if (kind == PinKind.Clue || kind == PinKind.Handout) {
                        val id = a.str("ref")
                        val from = source(kind, id) ?: throw CocException("找不到这条线索或手书")
                        // 线索刚公开时，墙上可能还有只给别人看的那张：沿用它的编号，不重复钉
                        val had = s.pins.find { it.pin!!.ref == id && it.pin.kind == kind }
                        if (had != null && had.vis.canSee(seat)) throw CocException("“${from.first}”已经在墙上了")
                        return@update listOf(WallEvent(WallPin(had?.pin?.id ?: newId(), kind, from.first, x(), y(), id), vis = from.second))
                    }
                    val made = WallPin(newId(), kind, limited("title", "", 80), x(), y(), text = limited("text", "", 500))
                    if (made.title.isEmpty() && made.text.isEmpty()) throw CocException("请先写点内容")
                    listOf(WallEvent(made, vis = if (!secret) Visibility.Public else if (seat == Seat.KP) Visibility.Kp else Visibility.Seats(listOf(seat))))
                }
                "move" -> {
                    val card = card(a.str("id"))
                    val old = card.pin!!
                    val pin = old.copy(x = x(old.x), y = y(old.y))
                    // 线索后来可能公开了，趁移动按最新的范围发出
                    val vis = source(pin.kind, pin.ref)?.second ?: card.vis
                    if (pin == old && vis == card.vis) emptyList() else listOf(WallEvent(pin, vis = vis))
                }
                "edit" -> {
                    val id = a.str("id")
                    s.links.find { it.link!!.id == id && it.vis.canSee(seat) }?.let {
                        return@update listOf(WallEvent(link = it.link!!.copy(text = limited("text", it.link.text, 200)), vis = it.vis))
                    }
                    val card = card(id)
                    val old = card.pin!!
                    if (old.kind == PinKind.Clue || old.kind == PinKind.Handout) throw CocException("线索和手书的内容不能在墙上修改")
                    val next = old.copy(title = limited("title", old.title, 80), text = limited("text", old.text, 500))
                    if (next.title.isEmpty() && next.text.isEmpty()) throw CocException("请先写点内容")
                    if (next == old) emptyList() else listOf(WallEvent(next, vis = card.vis))
                }
                "remove" -> {
                    val id = a.str("id")
                    listOf(WallEvent(removed = id, vis = s.links.find { it.link!!.id == id && it.vis.canSee(seat) }?.vis ?: card(id).vis))
                }
                else -> {
                    val from = card(a.str("from"))
                    val to = card(a.str("to"))
                    val ends = setOf(from.pin!!.id, to.pin!!.id)
                    if (ends.size == 1) throw CocException("不能和自己相连")
                    if (s.links.any { it.vis.canSee(seat) && setOf(it.link!!.from, it.link.to) == ends }) throw CocException("这两张已经连好了")
                    if (s.links.size >= Desk.MAX_PINS * 2) throw CocException("连线太多了")
                    val vis = Desk.meet(from.vis, to.vis) ?: throw CocException("这两条线索分别只给了不同的玩家，连起来会泄露给对方")
                    listOf(WallEvent(link = WallLink(newId(), from.pin.id, to.pin.id, limited("text", "", 200)), vis = vis))
                }
            }
        }
        return ""
    }
}

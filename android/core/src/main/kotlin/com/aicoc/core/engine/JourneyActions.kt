package com.aicoc.core.engine

import com.aicoc.core.*
import com.aicoc.core.engine.RulingActions.limited
import com.aicoc.core.llm.ToolDef
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** 时间、路线、幕间和据点。所有库存与空闲的变动都按写入时的状态结算。 */
internal object JourneyActions {
    val names = setOf("pass_time", "region", "travel", "downtime", "base")
    val tools: List<ToolDef> by lazy { json.decodeFromString(GameData.text("tool-journey.json")) }

    suspend fun run(ctx: ActionContext, name: String, a: Args): String {
        if (name == "travel") return travel(ctx, a)
        var text = ""
        ctx.update { s ->
            when (name) {
                "pass_time" -> {
                    val hours = a.int("hours", 0, 24 * 365, 0) + a.int("days", 0, 365, 0) * Journey.DAY_HOURS
                    if (hours == 0) throw CocException("请写明过了几小时或几天")
                    elapse(ctx, s, hours) { text = it }
                }
                "region" -> region(ctx, s, a) { text = it }
                "downtime" -> downtime(ctx, s, a) { text = it }
                else -> base(s, a) { text = it }
            }
        }
        return if (name == "pass_time") text + dueText(ctx.state()) else text
    }

    private fun elapse(ctx: ActionContext, s: GameState, hours: Int, tell: (String) -> Unit): MutableList<GameEvent> {
        if (s.combat != null) throw CocException("战斗中按轮计算，结束后再推进时间")
        if (hours > Journey.MAX_HOURS - s.hours) throw CocException("时间过得太久了")
        val to = s.hours + hours
        val days = Journey.day(to) - Journey.day(s.hours)
        // 原因可能只有一组人知道，公开记录只写经过多久。
        val time = TimeEvent(to, note = "过了 ${Journey.span(hours)}，现在是${Journey.clock(to)}")
        val events = mutableListOf<GameEvent>(time)
        var text = time.note
        if (days > 0) {
            for (c in s.clocks.filter { it.clock.eachDay > 0 && !it.clock.full }) {
                val next = c.clock.add(minOf(1000L, c.clock.eachDay.toLong() * days).toInt())
                val note = "“${next.title}”推进到 ${DeskActions.fraction(next)}"
                events += ClockEvent(next, note = note, vis = c.vis)
                text += "。$note"
            }
            if (ctx.system == RuleSystem.Coc7) for (x in s.investigators) {
                events += StatusEvent(x.id, StatusPatch(dayStartSan = s.status.getValue(x.id).san, sanLostToday = 0), "")
            }
        }
        tell(text)
        return events
    }

    private fun dueText(s: GameState) = buildString {
        val due = s.consequences.map { it.item }.filter { Ledger.due(s, it) }
        val late = s.memories.map { it.memory }.filter { Memories.late(it, s.hours) }
        if (due.isNotEmpty()) append("\n可以兑现的后果：")
        for (x in due) append("\n- ${x.id.take(8)} ${Ledger.line(x)}")
        if (late.isNotEmpty()) append("\n已经过了期限：")
        for (x in late) append("\n- ${x.id.take(8)} ${Memories.line(x)}")
    }

    private fun GameState.place(name: String): RegionPlace = places.find { it.item.id == name }?.item
        ?: places.find { it.item.name == name.trim() }?.item
        ?: throw CocException("路线图上没有“$name”。已有：${places.joinToString("、") { it.item.name }.ifEmpty { "无" }}")

    private fun vis(hidden: Boolean) = if (hidden) Visibility.Kp else Visibility.Public

    private fun region(ctx: ActionContext, s: GameState, a: Args, tell: (String) -> Unit): List<GameEvent> {
        val action = a.choice("action", "place", "place", "route", "remove", "here")
        if (action == "place") {
            val name = limited(a, "name", 40)
            if (name.isEmpty()) throw CocException("请写明地点的名字")
            val old = s.places.find { it.item.id == a.str("id", "") || it.item.name == name }?.item
            if (old == null && s.places.size >= Ledger.MAX_COUNT) throw CocException("地点太多了，先移除用不到的")
            val made = (old ?: RegionPlace(newId(), name, game = s.story)).copy(
                name = name, note = limited(a, "note", 200, old?.note.orEmpty()), hidden = a.bool("hidden", old?.hidden == true),
            )
            tell("已记下地点：$name")
            val events = mutableListOf<GameEvent>()
            if (made.hidden && old != null && !old.hidden) {
                if (s.here == old.id) throw CocException("大家正在这里，不能藏起来")
                events += PlaceEvent(old, removed = true)
                for (r in s.routes.filter { !it.item.hidden && it.item.touches(old.id) }) {
                    events += r.copy(removed = true)
                    events += RouteEvent(r.item.copy(hidden = true), vis = Visibility.Kp)
                }
            }
            events += PlaceEvent(made, vis = vis(made.hidden))
            if (s.here == null && !made.hidden && s.split == null) events += TravelEvent(made.id)
            return events
        }
        val from = s.place(a.str("name"))
        if (action == "here") {
            val text = "大家在${from.name}"
            tell(text)
            return if (s.here == from.id) emptyList() else found(from, null) + TravelEvent(from.id, note = text)
        }
        if (action == "remove" && !a.has("to")) {
            if (s.here == from.id) throw CocException("大家正在这里，不能移除")
            tell("已移除${from.name}")
            return s.routes.filter { it.item.touches(from.id) }.map { it.copy(removed = true) } + PlaceEvent(from, removed = true, vis = vis(from.hidden))
        }
        val to = s.place(a.str("to"))
        if (from.id == to.id) throw CocException("起点和终点不能是同一处")
        val was = s.routes.find { it.item.touches(from.id) && it.item.touches(to.id) }
        if (action == "remove") {
            if (was == null) throw CocException("这两地之间没有路")
            tell("已移除${from.name}到${to.name}的路")
            return listOf(was.copy(removed = true))
        }
        val table = limited(a, "table", 60, was?.item?.table.orEmpty())
        if (table.isNotEmpty() && ctx.tables.none { it.title == table || it.id == table }) throw CocException("桌上没有叫“$table”的随机表")
        val way = (was?.item ?: RegionRoute(newId(), from.id, to.id, 1, 0, game = s.story)).copy(
            hours = a.int("hours", 1, 24 * 60, was?.item?.hours), risk = a.int("risk", 0, 3, was?.item?.risk ?: 0), table = table.ifEmpty { null },
            hidden = from.hidden || to.hidden || a.bool("hidden", was?.item?.hidden == true),
        )
        tell("${from.name}到${to.name}：${Journey.span(way.hours)}，${Journey.risk(way.risk)}")
        val changed = RouteEvent(way, vis = vis(way.hidden))
        return if (was != null && !was.item.hidden && way.hidden) listOf(was.copy(removed = true), changed) else listOf(changed)
    }

    private fun found(place: RegionPlace, route: RegionRoute?) = buildList<GameEvent> {
        if (place.hidden) add(PlaceEvent(place.copy(hidden = false)))
        if (route?.hidden == true) add(RouteEvent(route.copy(hidden = false)))
    }

    private suspend fun travel(ctx: ActionContext, a: Args): String {
        val s = ctx.state()
        if (s.combat != null) throw CocException("请先结束战斗再赶路")
        if (s.split != null) throw CocException("分头行动时请用文字交代各自去哪，会合后再一起赶路")
        val to = s.place(a.str("to"))
        val from = s.here ?: throw CocException("还没有说明大家现在在哪，请先用 region here")
        if (from == to.id) throw CocException("大家已经在${to.name}了")
        val way = Journey.way(s.routes.map { it.item }, from, to.id) ?: throw CocException("没有通往${to.name}的路，请先用 region route 补上")
        val lines = mutableListOf<String>()
        for ((route, next) in way) {
            val name = s.place(next).name
            val roll = Dice.roll("1D6", ctx.rng).total
            val met = roll <= route.risk
            ctx.update { now ->
                val events = elapse(ctx, now, route.hours) { lines += it }
                if (!met) {
                    events += found(now.place(next), route)
                    events += TravelEvent(next, note = "到了$name")
                }
                events
            }
            if (!met) {
                lines += "到了$name"
                continue
            }
            val table = route.table
            val what = if (table != null && ctx.tables.any { it.title == table || it.id == table }) {
                DeskActions.run(ctx, "draw_table", Args(buildJsonObject { put("table", table); put("hidden", true) }))
            } else Journey.encounters[Dice.roll("1D8", ctx.rng).total - 1]
            lines += "快到${name}的路上有遭遇（风险 ${route.risk}，掷出 $roll）：$what。请先演完这一段，再用 region here 写明到了$name；后面还有路要走时重新 travel"
            break
        }
        return lines.joinToString("\n") + dueText(ctx.state())
    }

    private fun downtime(ctx: ActionContext, s: GameState, a: Args, tell: (String) -> Unit): List<GameEvent> {
        if (s.combat != null) throw CocException("请先结束战斗再安排休整")
        val seat = Actions.findSeat(s, a.str("character"))
        val action = a.choice("action", "rest", "rest", "work", "drop")
        val days = if (action == "drop") 0 else a.int("days", 1, 365)
        val me = seat.displayName
        val c = seat.character!!
        val st = s.status.getValue(seat.id)
        val name = if (action == "rest") "" else limited(a, "project", 60)
        val old = s.projects.find { it.who == c.id && (it.id == name || it.name == name) }
        val spent = s.spent[seat.id] ?: 0
        if (action == "drop") {
            if (old == null) throw CocException("没有这件事")
            val text = "${me}不再继续${old.name}"
            tell(text)
            return listOf(DowntimeEvent(seat.id, spent, old.copy(need = 0), text))
        }
        val free = Actions.freeDays(s, seat.id)
        if (days > free) throw CocException("${me}只有 $free 天空闲。先用 pass_time 让时间过去，再安排这几天做什么")
        val until = spent + days * Journey.DAY_HOURS
        if (action == "rest") {
            val (set, note) = recuperate(ctx, c, st, days)
            tell("$me：$note")
            return listOf(DowntimeEvent(seat.id, until), StatusEvent(seat.id, set, note))
        }
        if (name.isEmpty()) throw CocException("请写明在做什么")
        if (old == null && s.projects.size >= Ledger.MAX_COUNT) throw CocException("进行中的事太多了")
        val skill = limited(a, "skill", 40, old?.skill.orEmpty()).takeIf { it.isNotEmpty() }?.let {
            if (ctx.system != RuleSystem.Coc7) throw CocException("只有 COC7 会给技能加成长标记，其他规则练成后请手动处理")
            val chosen = Sheet.resolve(c, it, st)
            if (chosen.kind != ValueKind.Skill) throw CocException("只能训练技能")
            if (chosen.name in Actions.noTick) throw CocException("${chosen.name}不能靠训练提高")
            chosen.name
        }
        val work = old ?: Project(newId(), c.id, name, a.int("need", 1, 3650), 0, game = s.story)
        if (work.finished) throw CocException("${work.name}已经完成了")
        val made = work.copy(skill = skill, done = minOf(work.need, work.done + days))
        var text = "$me：${made.name} ${made.done}/${made.need} 天${if (made.finished) "，完成了" else ""}"
        val events = mutableListOf<GameEvent>(DowntimeEvent(seat.id, until, made, text))
        if (made.finished && skill != null && skill !in st.ticked) {
            events += StatusEvent(seat.id, StatusPatch(ticked = st.ticked + skill), "${skill}可以做成长检定")
            text += "，结团时${skill}可以做成长检定"
        }
        tell(text)
        return events
    }

    private fun recuperate(ctx: ActionContext, c: Character, st: Status, days: Int): Pair<StatusPatch, String> {
        if (ctx.system == RuleSystem.Coc7) return Journey.heal(c, st, days, ctx.rng)
        if (ctx.system != RuleSystem.Cpred) return RpgRules.rest(c, st, "long", 0, ctx.rng).let { it.set to it.note }
        var now = st
        repeat(days) { now = RpgRules.rest(c, now, "day", 0, ctx.rng).set.applyTo(now) }
        if (now.hp == st.hp) return StatusPatch() to RpgRules.rest(c, st, "day", 0, ctx.rng).note
        return StatusPatch.shown(now).copy(rpg = now.rpg) to "休养 $days 天，生命 ${st.hp} → ${now.hp}"
    }

    private fun base(s: GameState, a: Args, tell: (String) -> Unit): List<GameEvent> {
        val action = a.choice("action", "set", "set", "remove", "store", "take", "guest", "leave")
        val name = limited(a, "name", 80, s.bases.singleOrNull()?.item?.name)
        val old = s.bases.find { it.item.id == name || it.item.name == name }?.item
        fun changed(item: HomeBase, text: String): BaseEvent {
            tell(text)
            return BaseEvent(item, removed = action == "remove", note = text)
        }
        if (action == "set") {
            if (name.isEmpty() || (old == null && name.length > 40)) throw CocException("请给据点起个不超过 40 字的名字")
            if (old == null && s.bases.size >= 5) throw CocException("最多 5 处据点")
            val where = if (a.has("place")) a.str("place").trim().takeIf { it.isNotEmpty() }?.let { s.place(it).id }.orEmpty() else old?.place ?: s.here.orEmpty()
            val made = (old ?: HomeBase(newId(), name, game = s.story)).copy(place = where, note = limited(a, "note", 300, old?.note.orEmpty()))
            return listOf(changed(made, "据点${if (old == null) "" else "已更新"}：${made.name}"))
        }
        if (old == null) throw CocException("没有叫“$name”的据点")
        if (action == "remove") {
            if (old.items.isNotEmpty()) throw CocException("里面还放着东西，请先取走")
            return listOf(changed(old, "不再使用据点：${old.name}"))
        }
        if (action == "guest" || action == "leave") {
            val who = limited(a, "who", 40)
            if (who.isEmpty()) throw CocException("请写明是谁")
            val add = action == "guest"
            if ((who in old.people) == add) throw CocException(if (add) "${who}已经在这里了" else "${who}不在这里")
            if (add && old.people.size >= 30) throw CocException("住不下了")
            return listOf(changed(old.copy(people = if (add) old.people + who else old.people - who), if (add) "${who}住进了${old.name}" else "${who}离开了${old.name}"))
        }
        val seat = Actions.findSeat(s, a.str("character"))
        if (s.split != null) throw CocException("分头行动时不能动据点里的东西，会合后再整理")
        if (old.place.isNotEmpty() && s.here != old.place) throw CocException("大家不在${old.name}，到了那里才能存取东西")
        val st = s.status.getValue(seat.id)
        val store = action == "store"
        val (from, into) = if (store) st.held to old.items else old.items to st.held
        val (rest, taken) = Backpack.take(from, Backpack.find(from, a.str("item")).id, a.optInt("count", 1, Backpack.MAX_COUNT))
        val next = Backpack.put(into, taken)
        val (mine, theirs) = if (store) rest to next else next to rest
        val text = seat.displayName + if (store) "把${Backpack.names(taken)}放进了${old.name}" else "从${old.name}取走了${Backpack.names(taken)}"
        return listOf(StatusEvent(seat.id, StatusPatch().carrying(st, mine), ""), changed(old.copy(items = theirs), text))
    }
}

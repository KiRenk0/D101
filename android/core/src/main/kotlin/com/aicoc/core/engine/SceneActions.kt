package com.aicoc.core.engine

import com.aicoc.core.*
import com.aicoc.core.llm.ToolDef
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** 能动手的物件、光、声响和互相配合。各规则通用，没有地图时也能用。 */
internal object SceneActions {
    val names = setOf("prop", "set_light", "noise", "assist")
    val tools: List<ToolDef> by lazy { json.decodeFromString(GameData.text("tool-scene.json")) }

    suspend fun run(ctx: ActionContext, name: String, a: Args): String = when (name) {
        "prop" -> prop(ctx, a)
        "set_light" -> light(ctx, a)
        "noise" -> noise(ctx, a)
        else -> assist(ctx, a)
    }

    private suspend fun prop(ctx: ActionContext, a: Args): String {
        val name = RulingActions.limited(a, "name", 60)
        if (name.isEmpty()) throw CocException("请写明是什么东西")
        val remove = a.bool("remove")
        val hidden = a.bool("hidden")
        var text = ""
        ctx.update { game ->
            // 分头行动时不动全队共用的地图，物件记在场景里
            val board = if (game.split == null) game.board else null
            // 人物拿起或放下光源
            val person = board?.tokens?.find { it.prop == null && (it.id == name || it.name == name) }
            if (board != null && person != null) {
                if (!a.has("light")) throw CocException("“$name”是人物，不是物件；只能用 light 说明拿着多亮的光源")
                val held = a.int("light", 0, 60)
                text = if (held > 0) "${person.name}拿着光源，照亮 $held 格" else "${person.name}没有光源了"
                return@update listOf(with(MapActions) { board.with(person.copy(light = held.takeIf { it > 0 })) }.look().since(board, detail = text))
            }
            val token = board?.tokens?.find { it.prop != null && (it.id == name || it.name == name) }
            if (board != null && token != null && remove) {
                text = "${token.name}已经不在了"
                return@update listOf(board.copy(tokens = board.tokens.filter { it.id != token.id }).look().since(board, text.takeIf { seen(board, token) }, "移除 ${token.name}"))
            }
            if (board != null && !remove && (token != null || a.has("at"))) return@update listOf(place(board, token, name, a, hidden) { text = it })

            val here = game.sceneNow?.title.orEmpty()
            val was = game.props.find { it.prop.id == name || (it.prop.name == name && it.prop.place == here) }
            if (remove) {
                if (was == null) throw CocException("这里没有记过“$name”")
                text = "${was.prop.name}已经不在了"
                return@update listOf(was.copy(removed = true))
            }
            if (was == null && game.props.size >= 100) throw CocException("记下的物件太多了，先移除用不到的")
            val made = SceneProp(was?.prop?.id ?: newId(), was?.prop?.name ?: name, here, RulingActions.limited(a, "state", 40, was?.prop?.state.orEmpty()))
            text = "${made.name}${if (made.state.isEmpty()) "" else "：${made.state}"}"
            val vis = if (a.has("hidden")) (if (hidden) Visibility.Kp else Visibility.Public) else was?.vis ?: Visibility.Public
            val changed = PropEvent(made, vis = vis)
            when {
                made == was?.prop && vis == was.vis -> emptyList()
                was != null && was.vis != Visibility.Kp && vis == Visibility.Kp -> listOf(was.copy(removed = true), changed)
                else -> listOf(changed)
            }
        }
        return text
    }

    /** 在地图上放下或修改一件东西。 */
    private fun place(old: MapState, token: MapToken?, name: String, a: Args, hidden: Boolean, say: (String) -> Unit): MapEvent {
        val was = token ?: MapToken(MapActions.tokenId(old, name), name, prop = MapProp())
        val prop = was.prop!!
        val usual = when (prop.block) {
            PropBlock.None -> "none"
            PropBlock.Move -> "move"
            PropBlock.Sight -> "sight"
        }
        val block = when (a.choice("blocks", usual, "none", "move", "sight")) {
            "move" -> PropBlock.Move
            "sight" -> PropBlock.Sight
            else -> PropBlock.None
        }
        val light = if (a.has("light")) a.int("light", 0, 60) else was.light ?: 0
        val state = RulingActions.limited(a, "state", 40, prop.state)
        val at = if (a.has("at")) MapActions.spot(old, a.str("at")) else was.at
        if (!MapActions.fits(old, MapGrid(old.map), at, was.side, was.id, flat = block == PropBlock.None)) throw CocException("${name}不能放在 $at：那里有墙、障碍或别的棋子")
        val t = was.copy(x = at.x, y = at.y, prop = MapProp(block, state), light = light.takeIf { it > 0 }, hidden = if (a.has("hidden")) hidden else was.hidden)
        val now = (if (token == null) old.copy(tokens = old.tokens + t) else with(MapActions) { old.with(t) }).look()
        val text = "${t.name}在 $at${MapRules.propText(t).let { if (it.isEmpty()) "" else "（$it）" }}"
        say(text)
        val moved = token != null && token.at != at
        // 玩家看得见时才写进公开的记录
        val public = !t.hidden && (seen(now, t) || (token != null && seen(old, token)))
        return now.since(
            old, if (public) "${t.name}${if (state.isNotEmpty()) "：$state" else if (moved) "被挪动了" else ""}" else null,
            if (token == null) "放置 $text" else "$text${if (moved) "（原在 ${token.at}）" else ""}",
        )
    }

    private fun seen(s: MapState, t: MapToken) = !t.hidden && t.cells.any(s::isVisible)

    private suspend fun light(ctx: ActionContext, a: Args): String {
        val dark = a.bool("dark")
        ctx.update { game ->
            if (game.split != null) throw CocException("分头行动时不能改动共用的地图，请用文字描述明暗")
            val old = game.board ?: throw CocException("没有展开地图时，直接用文字描述明暗即可")
            if (old.map.dark == dark) emptyList() else listOf(old.copy(map = old.map.copy(dark = dark)).look().since(old, if (dark) "四周暗了下来" else "四周亮了起来"))
        }
        return if (dark) "已经变暗：只有光源照到的地方和身边一格看得清" else "已经变亮"
    }

    /** 一声响动谁听得到。只告诉主持人，由主持人决定反应。 */
    private suspend fun noise(ctx: ActionContext, a: Args): String {
        val what = RulingActions.limited(a, "what", 100)
        val reach = when (a.choice("loud", "normal", "quiet", "normal", "loud")) {
            "quiet" -> 3
            "loud" -> 30
            else -> 10
        }
        val game = ctx.state()
        val board = if (game.split == null && a.has("at")) game.board else null
        // 坐标错误时不推进警戒钟，重试也只算一次。
        val from = board?.let { MapActions.spot(it, a.str("at")) }
        val alarm = a.str("alarm", "").trim()
        val told = if (alarm.isEmpty()) "" else "\n" + DeskActions.clock(ctx, Args(buildJsonObject {
            put("action", "advance")
            put("title", alarm)
            put("by", a.int("by", 1, 24, 1))
        }))
        val s = board
        if (s == null || from == null) return "$what：没有用到地图，请按距离和遮挡判断谁听得到$told"
        val grid = s.grid()
        fun far(t: MapToken) = MapGrid.distance(from, t.at, 1, t.side)
        // 隔着墙的声音按两倍距离算
        val near = s.tokens.filter { it.prop == null && it.seatId == null }.map { t -> t to far(t) * if (t.cells.any { grid.sees(from, it) }) 1 else 2 }
            .filter { it.second <= reach }.sortedBy { it.second }.map { it.first }
        if (near.isEmpty()) return "$what：附近没有人听得到$told"
        return "$what：听得到的有 ${near.joinToString("、") { "${it.name}${if (it.hidden) "（隐藏）" else ""}，距离 ${MapRules.length(s.map, far(it))}" }}$told"
    }

    private suspend fun assist(ctx: ActionContext, a: Args): String {
        val helper = Actions.findSeat(ctx.state(), a.str("helper"))
        val target = Actions.findSeat(ctx.state(), a.str("target"))
        if (helper.id == target.id) throw CocException("不能自己帮自己")
        val kind = when (a.choice("kind", "help", "help", "distract", "cover")) {
            "distract" -> BoostKind.Distract
            "cover" -> BoostKind.Cover
            else -> BoostKind.Help
        }
        val how = RulingActions.limited(a, "how", 100)
        if (how.isEmpty()) throw CocException("请写明怎么帮")
        val made = BoostEvent(target.id, helper.id, kind, how)
        ctx.update { s ->
            if (s.status.getValue(helper.id).life != LifeState.Ok) throw CocException("${helper.displayName}现在帮不上忙")
            if (!s.together(helper.id, target.id)) throw CocException("${helper.displayName}不在${target.displayName}身边")
            s.boosts[made.key]?.let { throw CocException("${target.displayName}已经有人${BoostEvent.name(it.kind)}了，先用掉再说") }
            listOf(made)
        }
        return made.text(ctx.system) { Actions.findSeat(ctx.state(), it).displayName }
    }

    /** 取出可以用在这次检定上的配合。 */
    fun boostOf(ctx: ActionContext, seat: Seat, cover: Boolean = false): BoostEvent? = ctx.state().boosts[BoostEvent.keyOf(seat.id, cover)]?.copy(used = true)
}

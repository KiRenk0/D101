package com.aicoc.core.engine

import com.aicoc.core.*
import com.aicoc.core.llm.ToolDef
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.decodeFromJsonElement
import kotlin.math.abs
import kotlin.math.floor

/** 地图与棋子，各规则通用。 */
object MapActions {
    /** 读模型写的地图：数字可以带引号，null 当作没有写。 */
    internal val loose = Json(json) {
        coerceInputValues = true
        decodeEnumsCaseInsensitive = true
    }
    internal val lookTool: ToolDef by lazy { json.decodeFromString(GameData.text("tool-look.json")) }

    /** 其中 step_token 与 edit_map 不给模型看：玩家走自己的棋子、界面编辑地图。 */
    internal val names = setOf("draw_map", "move_token", "map_area", "map_door", "reveal_map", "switch_map", "step_token", "edit_map", "look_map")

    internal suspend fun run(ctx: ActionContext, name: String, a: Args): String = when (name) {
        "draw_map" -> draw(ctx, a)
        "move_token" -> move(ctx, a)
        "step_token" -> step(ctx, a)
        "map_area" -> area(ctx, a)
        "map_door" -> door(ctx, a)
        "reveal_map" -> reveal(ctx, a)
        "switch_map" -> switch(ctx, a)
        "look_map" -> (ctx.lookMap ?: throw CocException("现在不能看图"))(a.str("question"))
        else -> edit(ctx, a)
    }

    private fun board(s: GameState): MapState = s.board ?: throw CocException("还没有展开地图，请先用 draw_map 画一张")

    /** 坐标或棋子名字都可以。 */
    internal fun spot(s: MapState, text: String): Cell {
        find(s, text)?.let { return it.at }
        val c = Cell.parse(text)
        return if (c.x < s.map.width && c.y < s.map.height) c else throw CocException("$c 超出了地图，右下角是 ${Cell(s.map.width - 1, s.map.height - 1)}")
    }

    private fun find(s: MapState, text: String): MapToken? {
        val n = text.trim()
        s.tokens.find { it.id == n || it.name == n }?.let { return it }
        return (if (n.length > 1) s.tokens.filter { n in it.name || it.name in n } else emptyList()).singleOrNull()
    }

    internal fun tokenId(s: MapState, name: String): String {
        var id = name
        var n = 2
        while (s.token(id) != null) id = "$name#${n++}"
        return id
    }

    /** @param flat 不挡路的东西，可以和别的棋子在同一格 */
    internal fun fits(s: MapState, g: MapGrid, at: Cell, size: Int, self: String? = null, flat: Boolean = false): Boolean = MapGrid.footprint(at, size).all { c ->
        g.inside(c) && g.at(c) != BattleMap.SOLID && g.at(c) != BattleMap.OBSTACLE && (flat || s.tokens.none { it.id != self && it.prop?.block != PropBlock.None && c in it.cells })
    }

    /** 离 near 大约 distance 格、能走到又没被占的格子。 */
    private fun free(s: MapState, near: Cell, distance: Int = 0): Cell? {
        val g = s.grid()
        return (g.reach(near, MapGrid.ANY) + near).filter { fits(s, g, it, 1) }.minWithOrNull(compareBy({ abs(MapGrid.distance(near, it) - distance) }, { it.y }, { it.x }))
    }

    /** 没有棋子的角色放在队友旁边；还没有队友时放在入口或第一个区域。 */
    private fun placeParty(start: MapState, game: GameState): MapState {
        var s = start
        for (seat in game.investigators) {
            if (s.token(seat.id) != null || game.status.getValue(seat.id).life == LifeState.Dead) continue
            val m = s.map
            val anchor = s.tokens.find { it.seatId != null }?.at ?: m.labels.find { "入口" in it.text }?.let { Cell(it.x, it.y) } ?: m.areas.firstOrNull()?.let { BattleMap.box(it).first }
                ?: MapGrid(m).let { g -> (0 until m.width * m.height).map { Cell(it % m.width, it / m.width) }.firstOrNull { fits(s, g, it, 1) } }
            val at = anchor?.let { free(s, it) } ?: continue
            s = s.copy(tokens = s.tokens + MapToken(seat.id, seat.displayName, at.x, at.y, seatId = seat.id))
        }
        return s
    }

    /** 开战时为还没有棋子的角色和敌人安排位置。没有展开地图时返回空。 */
    internal fun placeFighters(game: GameState, combat: Combat): Pair<MapEvent, String>? {
        // 分头行动时不动全队共用的地图
        if (game.split != null) return null
        val old = game.board ?: return null
        var s = placeParty(old, game)
        val placed = mutableListOf<String>()
        for (x in combat.order) {
            if (x.seatId != null || find(s, x.name) != null) continue
            val lead = s.tokens.find { it.seatId != null } ?: continue
            val at = free(s, lead.at, 6) ?: continue
            s = s.copy(tokens = s.tokens + MapToken(tokenId(s, x.name), x.name, at.x, at.y))
            placed += "${x.name} $at"
        }
        if (s == old) return null
        return s.look().since(old) to if (placed.isEmpty()) "" else "。棋子暂放在：${placed.joinToString("、")}，位置不对请用 move_token 调整"
    }

    /** 攻击结果后面附上距离和遮挡，命中与否仍按规则判定。 */
    internal fun hint(game: GameState, who: String, target: String): String {
        val s = game.board ?: return ""
        val a = find(s, who) ?: return ""
        val b = find(s, target)?.takeIf { it != a } ?: return ""
        return "\n地图：${a.name}与${b.name}相距 ${MapRules.length(s.map, MapGrid.distance(a.at, b.at, a.side, b.side))}${if (MapRules.sees(s.grid(), a, b)) "" else "，视线被挡住，请判断是否合理"}"
    }

    private suspend fun draw(ctx: ActionContext, a: Args): String {
        val plan = try {
            loose.decodeFromJsonElement<MapPlan>(a.raw)
        } catch (_: IllegalArgumentException) {
            throw CocException("地图的写法不正确：房间写作 {\"name\":\"前厅\",\"from\":\"A1\",\"to\":\"D4\"}，门写作 {\"at\":\"D2\",\"side\":\"e\"}")
        }
        val (size, unit) = MapRules.scale(ctx.system)
        val map = MapRules.checked(
            plan.build().copy(
                id = newId(), title = plan.title.trim(), cellSize = a.number("cell_size", null) ?: size, unit = a.str("unit", unit),
                fog = when (a.choice("fog", "sight", "sight", "manual", "off")) {
                    "manual" -> FogMode.Manual
                    "off" -> FogMode.Off
                    else -> FogMode.Sight
                },
            ),
        )
        class Placed(val name: String, val at: String, val hidden: Boolean, val size: Int)
        val placed = a.objects("tokens").map { Placed(it.str("name").trim(), it.str("at"), it.bool("hidden"), it.int("size", 1, 4, 1)) }
        var text = ""
        ctx.update { game ->
            var s = MapState(map, explored = if (map.fog == FogMode.Off) "" else CellSet.encode(map.width, map.height) { false })
            val g = MapGrid(map)
            for (t in placed) {
                val at = spot(s, t.at)
                if (!fits(s, g, at, t.size)) throw CocException("${t.name}不能放在 $at：那里有墙、障碍或别的棋子")
                val seat = game.investigators.find { it.displayName == t.name || it.id == t.name }
                s = s.copy(tokens = s.tokens + MapToken(seat?.id ?: tokenId(s, t.name), seat?.displayName ?: t.name, at.x, at.y, t.size.takeIf { it > 1 }, seat?.id, seat == null && t.hidden))
            }
            s = placeParty(s, game).look()
            text = MapRules.describe(s, true)
            listOf(s.since(null, "展开地图《${map.title}》", active = true))
        }
        return "地图已画好。\n$text"
    }

    /** 沿路走过去，返回新的棋子和路线；走不到时抛出。界面拖动时也用它预览。 */
    fun planMove(game: GameState, s: MapState, t: MapToken, to: Cell, player: Boolean): Pair<MapToken, MapPath> {
        // 玩家只能按自己知道的情况走，隐藏的敌人不会因此露馅
        val seen = if (player) s.public() else s
        val foes = game.combat?.order.orEmpty().filter { it.seatId == null && it.hp != 0 }.mapTo(HashSet()) { it.name }
        // 挡路的物件已经算进网格，不挡路的可以直接走过去
        val (blocked, friends) = seen.tokens.filter { it.id != t.id && it.prop == null }.partition { if (t.seatId == null) it.seatId != null else it.name in foes }
        val path = seen.grid(t.id).path(t.at, to, t.side, blocked.flatMapTo(HashSet()) { it.cells }, friends.flatMapTo(HashSet()) { it.cells })
            ?: throw CocException("${t.name}走不到 $to：中间有墙、关着的门、障碍或别的棋子")
        val turn = MapRules.turnOf(game.combat)
        return t.copy(x = to.x, y = to.y, moved = if (turn == null) 0 else (if (t.turn == turn) t.moved else 0) + path.cost, turn = turn) to path
    }

    internal fun MapState.with(t: MapToken) = copy(tokens = tokens.map { if (it.id == t.id) t else it })
    private fun card(game: GameState, t: MapToken): Character? = t.seatId?.let { game.seat(it)?.character }

    /** KP 放置、移动、隐藏或移除棋子。 */
    private suspend fun move(ctx: ActionContext, a: Args): String {
        val name = a.str("token").trim()
        if (name.length !in 1..60) throw CocException("棋子的名字应为 1–60 字")
        val to = a.str("to", "").trim()
        val force = a.bool("force")
        val remove = a.bool("remove")
        val size = a.optInt("size", 1, 4)
        val sight = a.optInt("sight", 0, 60)
        var text = ""
        ctx.update { game ->
            val old = board(game)
            val found = find(old, name)
            if (remove) {
                if (found == null) throw CocException("地图上没有“$name”")
                text = "已移除${found.name}的棋子"
                return@update listOf(old.copy(tokens = old.tokens.filter { it.id != found.id }).look().since(old, detail = "移除 ${found.name}"))
            }
            var s = old
            if (found == null && to.isEmpty()) throw CocException("地图上没有“$name”，要放置请用 to 指明格子")
            var t = found ?: run {
                val seat = game.investigators.find { it.displayName == name || it.id == name }
                MapToken(seat?.id ?: tokenId(s, name), seat?.displayName ?: name, seatId = seat?.id).also { s = s.copy(tokens = s.tokens + it) }
            }
            t = t.copy(
                size = (size ?: t.side).takeIf { it > 1 }, hidden = if (a.has("hidden")) t.seatId == null && a.bool("hidden") else t.hidden,
                sight = sight ?: t.sight, speed = a.number("speed", t.speed),
            )
            var path: MapPath? = null
            if (to.isNotEmpty()) {
                val at = spot(old, to)
                if (!fits(s, MapGrid(s.map), at, t.side, t.id)) throw CocException("${t.name}不能放在 $at：那里有墙、障碍或别的棋子")
                // 战斗中按规则走过去；平时或 force 时直接放下
                if (found != null && at != found.at && game.combat != null && !force) {
                    val left = MapRules.left(t, card(game, t), s.map, game.combat)
                    val (moved, way) = planMove(game, s, t, at, false)
                    if (left != null && left < way.cost) throw CocException("${t.name}这一轮还能走 $left 格，到 $at 需要 ${way.cost} 格。换近一些的格子；疾跑或有特殊能力时加上 force")
                    t = moved
                    path = way
                } else t = t.copy(x = at.x, y = at.y)
            }
            s = s.with(t).look(if (path == null || t.seatId == null) null else t, path?.cells.orEmpty())
            val cost = path?.let { "，走了 ${MapRules.length(s.map, it.cost)}" }.orEmpty()
            text = "${t.name}在 ${t.at}$cost${if (t.hidden) "（隐藏，玩家看不到）" else ""}"
            listOf(s.since(old, detail = if (found == null) "放置 ${t.name} ${t.at}" else if (found.at == t.at) "调整 ${t.name}" else "${t.name} ${found.at} → ${t.at}$cost"))
        }
        return text
    }

    /** 玩家移动自己的棋子。 */
    private suspend fun step(ctx: ActionContext, a: Args): String {
        val seat = Actions.findSeat(ctx.state(), a.str("character"))
        val to = a.str("to")
        val me = seat.displayName
        var text = ""
        ctx.update { game ->
            val old = board(game)
            val t = old.token(seat.id) ?: throw CocException("你的棋子不在这张地图上")
            if (game.status.getValue(seat.id).life != LifeState.Ok) throw CocException("${me}现在无法移动")
            game.combat?.let { c -> c.order[c.turn.coerceIn(0, c.order.lastIndex)] }?.let { if (it.seatId != seat.id) throw CocException("现在轮到 ${it.name}，还不能移动") }
            val at = Cell.parse(to)
            if (at == t.at) return@update emptyList()
            if (at.x >= old.map.width || at.y >= old.map.height || !old.isExplored(at)) throw CocException("那里还没有探索过")
            val left = MapRules.left(t, card(game, t), old.map, game.combat)
            val (moved, path) = planMove(game, old, t, at, true)
            // 黑暗里看不见的东西也挡得住人
            val bumped = old.tokens.filter { it.prop != null && it.prop.block != PropBlock.None }.flatMapTo(HashSet()) { it.cells }
            if (path.cells.any { c -> MapGrid.footprint(c, t.side).any { it in bumped } }) throw CocException("走不过去，中间有东西挡着")
            if (left != null && left < path.cost) throw CocException("这一轮还能走 $left 格，到 $at 需要 ${path.cost} 格。想疾跑请告诉主持人")
            text = "${me}移动到 $at"
            listOf(old.with(moved).look(moved, path.cells).since(old, detail = "$me ${t.at} → $at，走了 ${MapRules.length(old.map, path.cost)}"))
        }
        return text
    }

    private fun area(ctx: ActionContext, a: Args): String {
        val s = board(ctx.state())
        val length = a.number("length", null) ?: throw CocException("参数不正确：length 不能为空")
        val cells = s.grid().area(a.str("shape", "circle"), spot(s, a.str("origin")), floor(length / s.map.cellSize + 1e-9).toInt(), if (a.has("toward")) spot(s, a.str("toward")) else null).toSet()
        val hit = s.tokens.filter { t -> t.cells.any { it in cells } }.map { it.name + if (it.hidden) "（隐藏）" else "" }
        return "范围共 ${cells.size} 格，其中有：${hit.joinToString("、").ifEmpty { "没有棋子" }}"
    }

    private suspend fun door(ctx: ActionContext, a: Args): String {
        val at = a.str("at")
        val side = a.choice("side", "", "n", "e", "s", "w")
        var text = ""
        ctx.update { game ->
            val old = board(game)
            val c = spot(old, at)
            val e = MapPlan.edge(c, side)
            val door = old.map.edges.find { it.x == e.first && it.y == e.second && it.side == e.third && it.kind == EdgeKind.Door } ?: throw CocException("$c 的 $side 边没有门")
            val next = door.copy(open = a.bool("open", door.open), secret = !(a.bool("reveal") || a.bool("open")) && door.secret)
            text = "$c 的门${if (next.open) "开着" else "关着"}${if (next.secret) "，玩家还没发现" else ""}"
            if (next == door) emptyList() else listOf(old.copy(map = old.map.copy(edges = old.map.edges.map { if (it == door) next else it })).look().since(old, detail = text))
        }
        return text
    }

    private suspend fun reveal(ctx: ActionContext, a: Args): String {
        val hide = a.bool("hide")
        ctx.update { game ->
            val old = board(game)
            if (old.map.fog == FogMode.Off) throw CocException("这张地图没有迷雾")
            val from = spot(old, a.str("from"))
            val to = spot(old, a.str("to", a.str("from")))
            val (p, q) = BattleMap.corners(from, to)
            val next = old.copy(explored = CellSet.encode(old.map.width, old.map.height) { if (it.x in p.x..q.x && it.y in p.y..q.y) !hide else old.isExplored(it) }).look()
            if (next == old) emptyList() else listOf(next.since(old, detail = "${if (hide) "遮住" else "揭开"} $from–$to"))
        }
        return if (hide) "已遮住" else "已揭开，玩家可以看到这片区域"
    }

    private suspend fun switch(ctx: ActionContext, a: Args): String {
        val title = a.str("title", "").trim()
        var text = ""
        ctx.update { game ->
            if (title.isEmpty()) {
                text = "已收起地图"
                return@update if (game.activeMap.isEmpty()) emptyList() else listOf(MapEvent("", note = "收起地图"))
            }
            val old = game.maps.values.lastOrNull { it.map.id == title || it.map.title == title }
                ?: throw CocException("没有叫“$title”的地图。已有：${game.maps.values.joinToString("、") { it.map.title }.ifEmpty { "无" }}")
            text = "已切换到地图《${old.map.title}》"
            listOf(placeParty(old, game).look().since(old, "展开地图《${old.map.title}》", active = true))
        }
        return text
    }

    /** 界面保存编辑后的地图或导入的底图。棋子站不下时留在原处。 */
    private suspend fun edit(ctx: ActionContext, a: Args): String {
        val (given, tiles) = try {
            json.decodeFromJsonElement<BattleMap>(a.raw["map"] ?: throw SerializationException()) to a.raw["tiles"]?.let { json.decodeFromJsonElement<Map<String, String>>(it) }
        } catch (_: IllegalArgumentException) {
            throw CocException("地图数据不正确")
        }
        val map = MapRules.checked(given).let { if (it.id.isEmpty()) it.copy(id = newId()) else it }
        ctx.update { game ->
            val old = game.maps[map.id]
            val resized = old == null || old.map.width != map.width || old.map.height != map.height
            var s = (old ?: MapState()).copy(map = map, explored = if (!resized) old.explored else if (map.fog == FogMode.Off) "" else CellSet.encode(map.width, map.height) { false })
            // 从“无迷雾”改成有迷雾时，已经看过的不再遮住
            if (s.explored.isEmpty() && map.fog != FogMode.Off) s = s.copy(explored = CellSet.encode(map.width, map.height) { true })
            if (tiles != null) s = s.copy(tileHead = a.str("tile_head", ""), tiles = tiles)
            if (resized) s = s.copy(tokens = s.tokens.filter { it.x + it.side <= map.width && it.y + it.side <= map.height })
            val show = old == null || game.activeMap != map.id
            if (show) s = placeParty(s, game)
            listOf(s.look().since(old, if (show) "展开地图《${map.title}》" else null, "修改地图", show))
        }
        return "地图已保存"
    }
}

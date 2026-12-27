package com.aicoc.core

import kotlinx.serialization.EncodeDefault
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/**
 * 棋子。生命、状态和轮到谁从战斗与角色状态里取，这里不另存。敌人按名字对应战斗序列。
 * @param id 角色为座位编号，其余由名字生成
 * @param hidden 玩家看不到
 * @param sight 视野格数；为空表示不限
 * @param speed 每轮移动距离，为空时按规则计算
 * @param moved turn 那一回合里已经走了几格
 * @param prop 不为空时是一件东西，不是人物
 * @param light 带着光源，照亮几格远
 */
@Serializable
data class MapToken(
    val id: String = "",
    val name: String = "",
    val x: Int = 0,
    val y: Int = 0,
    val size: Int? = null,
    val seatId: String? = null,
    @EncodeDefault(EncodeDefault.Mode.NEVER) val hidden: Boolean = false,
    val sight: Int? = null,
    val speed: Double? = null,
    @EncodeDefault(EncodeDefault.Mode.NEVER) val moved: Int = 0,
    val turn: String? = null,
    val prop: MapProp? = null,
    val light: Int? = null,
) {
    val at: Cell get() = Cell(x, y)
    val side: Int get() = size ?: 1
    val cells: List<Cell> get() = MapGrid.footprint(at, side)
}

/**
 * 地图的变化，只写有改动的部分。原始事件只有 KP 能看到；发给玩家的由 MapFog 另行生成，类型相同、内容经过过滤。
 * @param mapId 空串表示收起地图
 * @param tokens 全部棋子
 * @param explored 已探索的格子，见 CellSet；空串表示全部。visible 为正看得见的
 * @param tileHead 各小图相同的开头。与原来不同时，旧的小图全部作废
 * @param tiles 底图按格切开的小图，键为格子坐标，值为去掉相同开头后的 base64
 * @param active 切换到这张地图
 * @param note 可以公开显示的说明
 * @param detail 只给 KP 和 AI 主持看的说明，如谁走到了哪里
 */
@Serializable
@SerialName("map")
data class MapEvent(
    val mapId: String,
    val map: BattleMap? = null,
    val tokens: List<MapToken>? = null,
    val explored: String? = null,
    val visible: String? = null,
    val tileHead: String? = null,
    val tiles: Map<String, String>? = null,
    @EncodeDefault(EncodeDefault.Mode.NEVER) val active: Boolean = false,
    val note: String? = null,
    val detail: String? = null,
    override val vis: Visibility = Visibility.Kp, override val by: String = Seat.KP, override val id: String = "", override val seq: Int = 0, override val ts: Long = 0,
) : GameEvent() {
    override fun stamped(id: String, seq: Int, ts: Long, by: String, vis: Visibility) = copy(id = id, seq = seq, ts = ts, by = by, vis = vis)
}

/** 一组格子写成文字：每行每四格一个十六进制字符。空串表示全部。 */
object CellSet {
    private val HEX = "0123456789abcdef".toCharArray()

    fun encode(width: Int, height: Int, has: (Cell) -> Boolean): String {
        val span = (width + 3) ushr 2
        val chars = CharArray(height * span)
        var pos = 0
        for (y in 0 until height) for (x in 0 until width step 4) {
            var v = 0
            for (i in 0 until 4) v = (v shl 1) or if (x + i < width && has(Cell(x + i, y))) 1 else 0
            chars[pos++] = HEX[v]
        }
        return String(chars)
    }

    private fun hexVal(c: Char): Int = when (c) {
        in '0'..'9' -> c - '0'
        in 'a'..'f' -> c - 'a' + 10
        in 'A'..'F' -> c - 'A' + 10
        else -> 0
    }

    fun has(set: String, width: Int, x: Int, y: Int): Boolean {
        if (set.isEmpty()) return true
        val i = y * ((width + 3) ushr 2) + (x ushr 2)
        return i in set.indices && ((hexVal(set[i]) shr (3 - (x and 3))) and 1) == 1
    }
}

/** 一张地图现在的样子，由 MapEvent 依次推出。 */
data class MapState(
    val map: BattleMap = BattleMap(),
    val tokens: List<MapToken> = emptyList(),
    val explored: String = "",
    val visible: String = "",
    val tileHead: String = "",
    val tiles: Map<String, String> = emptyMap(),
) {
    fun isExplored(c: Cell): Boolean = CellSet.has(explored, map.width, c.x, c.y)
    fun isVisible(c: Cell): Boolean = CellSet.has(visible, map.width, c.x, c.y)
    fun token(id: String): MapToken? = tokens.find { it.id == id }

    /**
     * 算上物件的网格：挡路的当作障碍，挡视线的当作实心。
     * @param except 正在移动的那件东西自己不算
     */
    fun grid(except: String? = null): MapGrid {
        val block = tokens.filter { it.id != except && it.prop != null && it.prop.block != PropBlock.None }
        if (block.isEmpty()) return MapGrid(map)
        val rows = map.rows.map { it.toCharArray() }
        for (t in block) for (c in t.cells) {
            if (c.x !in 0 until map.width || c.y !in 0 until map.height || rows[c.y][c.x] == BattleMap.SOLID || rows[c.y][c.x] == BattleMap.UNKNOWN) continue
            rows[c.y][c.x] = if (t.prop!!.block == PropBlock.Sight) BattleMap.SOLID else BattleMap.OBSTACLE
        }
        return MapGrid(map.copy(rows = rows.map { String(it) }))
    }

    /** 按迷雾方式重新计算已探索和看得见的格子。via 为刚走过的格子，沿途看到的也算探索过。 */
    fun look(walker: MapToken? = null, via: List<Cell> = emptyList()): MapState {
        if (map.fog == FogMode.Off) return copy(explored = "", visible = "")
        if (map.fog == FogMode.Manual) return copy(visible = explored)
        val grid = grid()
        val lit = if (map.dark) tokens.filter { (it.light ?: 0) > 0 }.flatMapTo(HashSet()) { grid.view(it.at, it.side, it.light) } else null
        // 走动的人带着光源时，沿途照亮的也算
        fun eyes(t: MapToken, at: Cell): List<Cell> {
            val all = grid.view(at, t.side, t.sight)
            if (lit == null) return all
            val own = if ((t.light ?: 0) > 0 && at != t.at) grid.view(at, t.side, t.light).toSet() else emptySet()
            return all.filter { it in lit || it in own || MapGrid.distance(at, it, t.side) <= 1 }
        }
        val now = tokens.filter { it.seatId != null }.flatMapTo(HashSet()) { eyes(it, it.at) }
        val seen = HashSet(now)
        if (walker != null) for (c in via) seen += eyes(walker, c)
        return copy(
            visible = CellSet.encode(map.width, map.height) { it in now },
            explored = CellSet.encode(map.width, map.height) { it in seen || isExplored(it) },
        )
    }

    /** 从 old 变到这里的事件，只写有改动的部分。 */
    fun since(old: MapState?, note: String? = null, detail: String? = null, active: Boolean = false) = MapEvent(
        map.id,
        map = map.takeIf { old?.map != it }, tokens = tokens.takeIf { old?.tokens != it },
        explored = explored.takeIf { old?.explored != it }, visible = visible.takeIf { old?.visible != it },
        tileHead = tileHead.takeIf { it != (old?.tileHead ?: "") }, tiles = tiles.takeIf { it.isNotEmpty() && old?.tiles !== it },
        active = active, note = note, detail = detail,
    )

    /** 玩家能知道的部分：没探索的格子、暗门、秘密标注和看不见的棋子都去掉。不含小图。 */
    fun public(): MapState {
        fun known(x: Int, y: Int) = x >= 0 && y >= 0 && x < map.width && y < map.height && CellSet.has(explored, map.width, x, y)
        return copy(
            map = map.copy(
                rows = map.rows.mapIndexed { y, r -> String(CharArray(r.length) { x -> if (known(x, y)) r[x] else BattleMap.UNKNOWN }) },
                edges = map.edges.filter { known(it.x, it.y) || if (it.side == "n") known(it.x, it.y - 1) else known(it.x - 1, it.y) }
                    .map { if (it.secret) it.copy(secret = false, open = false, kind = EdgeKind.Wall) else it },
                labels = map.labels.filter { !it.secret && known(it.x, it.y) },
                areas = map.areas.filter { BattleMap.box(it).let { (p, q) -> (p.y..q.y).all { y -> (p.x..q.x).all { x -> known(x, y) } } } },
            ),
            tokens = tokens.filter { t -> !t.hidden && (t.seatId != null || t.cells.any(::isVisible)) }.map { if (it.seatId == null) it.copy(sight = null, speed = null, moved = 0, turn = null) else it },
            tiles = emptyMap(),
        )
    }

    companion object {
        fun apply(old: MapState?, e: MapEvent): MapState {
            val s = old ?: MapState()
            val fresh = e.tileHead != null && e.tileHead != s.tileHead
            val more = e.tiles.orEmpty()
            return MapState(
                e.map ?: s.map, e.tokens ?: s.tokens, e.explored ?: s.explored, e.visible ?: s.visible, e.tileHead ?: s.tileHead,
                if (fresh) more else if (more.isEmpty()) s.tiles else if (s.tiles.isEmpty()) more else s.tiles + more,
            )
        }
    }
}

/** 增量追踪 MapFog.party 状态，避免每次同步从头重放地图。 */
class MapFogTracker {
    private class Past(val seq: Int, val active: String, val maps: Map<String, MapState>)

    private val past = arrayListOf(Past(0, "", emptyMap()))
    private val party = ArrayList<MapEvent>()
    private var processed = 0

    fun feed(log: List<GameEvent>) {
        if (log.size < processed) {
            past.clear()
            past += Past(0, "", emptyMap())
            party.clear()
            processed = 0
        }
        for (i in processed until log.size) {
            val ev = log[i]
            if (ev is RetractEvent) {
                while (past.size > 1 && past.last().seq >= ev.fromSeq) past.removeAt(past.size - 1)
                continue
            }
            if (ev !is MapEvent) continue
            val top = past.last()
            val old = top.maps[ev.mapId]
            val next = if (ev.mapId.isEmpty()) null else MapState.apply(old, ev)
            past += Past(ev.seq, if (ev.mapId.isEmpty()) "" else if (ev.active) ev.mapId else top.active, if (next == null) top.maps else top.maps + (ev.mapId to next))
            MapFog.show(ev, old, next, top.active)?.let { party += it }
        }
        processed = log.size
    }

    fun after(after: Int): List<MapEvent> {
        if (party.isEmpty()) return emptyList()
        var start = 0
        if (after > 0) {
            var lo = 0
            var hi = party.size
            while (lo < hi) {
                val mid = (lo + hi) ushr 1
                if (party[mid].seq <= after) lo = mid + 1 else hi = mid
            }
            start = lo
        }
        return if (start >= party.size) emptyList() else party.subList(start, party.size).toList()
    }
}

/** 把只给 KP 的地图事件换成玩家能看的版本。全队共享视野，所以每名玩家看到的相同。 */
object MapFog {
    /** 按完整日志（含已撤回的和撤回本身）推算，只返回序号大于 after 的。 */
    fun party(log: List<GameEvent>, after: Int = 0): List<MapEvent> {
        val tracker = MapFogTracker()
        tracker.feed(log)
        return tracker.after(after)
    }

    internal fun show(e: MapEvent, old: MapState?, next: MapState?, active: String): MapEvent? {
        if (next == null) return if (active.isEmpty()) null else e.copy(vis = Visibility.Public, detail = null)
        val now = next.public()
        // 只有新探索的和换过图的格子才带小图
        val same = old != null && old.tileHead == next.tileHead && old.map.id == next.map.id
        val tiles = next.tiles.filter { (k, v) -> Cell.parse(k).let { c -> next.isExplored(c) && !(same && old.isExplored(c) && old.tiles[k] == v) } }
        if (old?.public() == now && tiles.isEmpty() && !e.active && e.note == null) return null
        return MapEvent(
            e.mapId, now.map, now.tokens, now.explored, now.visible, now.tileHead.takeIf { it.isNotEmpty() || !old?.tileHead.isNullOrEmpty() }, tiles.ifEmpty { null }, e.active, e.note,
            vis = Visibility.Public, by = e.by, id = e.id, seq = e.seq, ts = e.ts,
        )
    }

    /** 玩家眼里当前展开的地图；没有时为空。 */
    fun board(log: List<GameEvent>): MapState? {
        var active = ""
        val maps = HashMap<String, MapState>()
        for (e in GameLog.live(log)) if (e is MapEvent) {
            if (e.mapId.isNotEmpty()) maps[e.mapId] = MapState.apply(maps[e.mapId], e)
            active = if (e.mapId.isEmpty()) "" else if (e.active) e.mapId else active
        }
        return maps[active]?.public()
    }
}

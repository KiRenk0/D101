package com.aicoc.core

import kotlinx.serialization.EncodeDefault
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.util.PriorityQueue
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sign

/** 格子坐标，从 0 起。给人和模型看时写作“C5”：列用字母，行从 1 起。 */
data class Cell(val x: Int, val y: Int) {
    override fun toString(): String = "${if (x >= 26) "${'A' + x / 26 - 1}" else ""}${'A' + x % 26}${y + 1}"

    companion object {
        private val pattern = Regex("([A-Za-z]{1,2})([1-9][0-9]?)")

        fun parse(text: String): Cell {
            val m = pattern.matchEntire(text.trim()) ?: throw CocException("“$text”不是格子坐标，写法例如 C5")
            var x = 0
            for (c in m.groupValues[1]) x = x * 26 + ((if (c in 'a'..'z') c - 32 else c) - 'A' + 1)
            return Cell(x - 1, m.groupValues[2].toInt() - 1)
        }
    }
}

@Serializable
enum class EdgeKind {
    @SerialName("wall") Wall,
    @SerialName("door") Door,
    @SerialName("window") Window,
}

/** Off 全部可见；Manual 由 KP 揭开；Sight 按角色视线自动探索 */
@Serializable
enum class FogMode {
    @SerialName("off") Off,
    @SerialName("manual") Manual,
    @SerialName("sight") Sight,
}

/**
 * 格子边上的墙、门或窗。只记上边（n）和左边（w），下边和右边属于相邻的格子。
 * @param side n 或 w
 * @param secret 暗门：玩家发现之前看起来是墙
 */
@Serializable
data class MapEdge(
    val x: Int, val y: Int, val side: String, val kind: EdgeKind,
    @EncodeDefault(EncodeDefault.Mode.NEVER) val open: Boolean = false,
    @EncodeDefault(EncodeDefault.Mode.NEVER) val secret: Boolean = false,
)

/** @param secret 只有 KP 能看到 */
@Serializable
data class MapLabel(val x: Int, val y: Int, val text: String, @EncodeDefault(EncodeDefault.Mode.NEVER) val secret: Boolean = false)

/**
 * @param cellSize 每格的距离
 * @param rows 每行一个字符串，每格一个字符
 * @param areas 有名字的房间或区域
 * @param dark 一片漆黑：只有光源照到的地方和身边一格看得清
 */
@Serializable
data class BattleMap(
    val id: String = "",
    val title: String = "",
    val width: Int = 0,
    val height: Int = 0,
    val cellSize: Double = 1.0,
    val unit: String = "",
    val rows: List<String> = emptyList(),
    val edges: List<MapEdge> = emptyList(),
    val labels: List<MapLabel> = emptyList(),
    val areas: List<PlanRoom> = emptyList(),
    @EncodeDefault(EncodeDefault.Mode.NEVER) val fog: FogMode = FogMode.Off,
    @EncodeDefault(EncodeDefault.Mode.NEVER) val dark: Boolean = false,
) {
    companion object {
        const val MAX_SIDE = 60

        /** 地面、困难地形、挡路但不挡视线的障碍、实心；最后一个只出现在发给玩家的地图里，表示还没探索 */
        const val FLOOR = '.'
        const val ROUGH = '~'
        const val OBSTACLE = 'o'
        const val SOLID = '#'
        const val UNKNOWN = '?'

        fun box(r: PlanRoom): Pair<Cell, Cell> = corners(Cell.parse(r.from), Cell.parse(r.to))
        fun corners(a: Cell, b: Cell): Pair<Cell, Cell> = Cell(min(a.x, b.x), min(a.y, b.y)) to Cell(max(a.x, b.x), max(a.y, b.y))
    }
}

/** 寻路结果。cost 按格计，困难地形每格算两格；cells 不含起点。 */
data class MapPath(val cost: Int, val cells: List<Cell>)

/** 地图上的全部计算，只用整数，保证各端结果相同。 */
class MapGrid(private val map: BattleMap) {
    val width: Int = map.width
    val height: Int = map.height

    // 多一行一列，最外侧的下边和右边也有位置
    private val moveN = BooleanArray((width + 1) * (height + 1))
    private val moveW = BooleanArray(moveN.size)
    private val sightN = BooleanArray(moveN.size)
    private val sightW = BooleanArray(moveN.size)

    init {
        for (e in map.edges) {
            if (e.x < 0 || e.y < 0 || e.x > width || e.y > height) continue
            val i = edge(e.x, e.y)
            val shut = e.kind != EdgeKind.Door || !e.open
            val move = if (e.side == "n") moveN else moveW
            val sight = if (e.side == "n") sightN else sightW
            if (shut) move[i] = true
            if (shut && e.kind != EdgeKind.Window) sight[i] = true
        }
    }

    private fun edge(x: Int, y: Int) = y * (width + 1) + x
    private fun inside(x: Int, y: Int) = x >= 0 && y >= 0 && x < width && y < height
    fun inside(c: Cell): Boolean = inside(c.x, c.y)
    fun at(c: Cell): Char = map.rows[c.y][c.x]
    private fun at(x: Int, y: Int) = map.rows[y][x]
    private fun passable(c: Cell) = inside(c) && at(c).let { it != BattleMap.SOLID && it != BattleMap.OBSTACLE && it != BattleMap.UNKNOWN }

    /** 相邻两格之间的边是否挡住。只用于上下左右。 */
    private fun shut(sight: Boolean, x: Int, y: Int, dx: Int, dy: Int): Boolean =
        if (dx != 0) (if (sight) sightW else moveW)[edge(if (dx > 0) x + 1 else x, y)]
        else (if (sight) sightN else moveN)[edge(x, if (dy > 0) y + 1 else y)]

    // ---------- 移动 ----------

    private fun step(c: Cell, dx: Int, dy: Int, blocked: Set<Cell>): Boolean {
        val to = Cell(c.x + dx, c.y + dy)
        if (!passable(to) || to in blocked) return false
        if (dx == 0 || dy == 0) return !shut(false, c.x, c.y, dx, dy)
        // 斜走不能擦过墙角
        fun corner(x: Int, y: Int) = inside(x, y) && at(x, y).let { it != BattleMap.SOLID && it != BattleMap.UNKNOWN }
        return corner(c.x + dx, c.y) && corner(c.x, c.y + dy) && !shut(false, c.x, c.y, dx, 0) && !shut(false, c.x, c.y, 0, dy) &&
            !shut(false, c.x + dx, c.y, 0, dy) && !shut(false, c.x, c.y + dy, dx, 0)
    }

    /** 从起点出发的最短路。goal 为空时走遍 budget 以内的格子。 */
    private fun walk(start: Cell, size: Int, blocked: Set<Cell>, budget: Int, goal: Cell?): Pair<Map<Cell, Int>, Map<Cell, Cell>> {
        val best = hashMapOf(start to 0)
        val from = HashMap<Cell, Cell>()
        val done = HashSet<Cell>()
        val queue = PriorityQueue<Triple<Int, Int, Cell>>(64) { a, b -> if (a.first != b.first) a.first.compareTo(b.first) else a.second.compareTo(b.second) }
        queue.add(Triple(0, 0, start))
        while (true) {
            val c = (queue.poll() ?: break).third
            if (!done.add(c)) continue
            if (c == goal) break
            for ((dx, dy) in steps) {
                if (!footprint(c, size).all { step(it, dx, dy, blocked) }) continue
                val to = Cell(c.x + dx, c.y + dy)
                val rough = footprint(to, size).any { at(it) == BattleMap.ROUGH }
                // 低位记斜走次数，同样长时少走斜线
                val cost = best.getValue(c) + (if (rough) 2 else 1) * STEP + if (dx != 0 && dy != 0) 1 else 0
                if (cost / STEP > budget || best[to].let { it != null && it <= cost }) continue
                best[to] = cost
                from[to] = c
                queue.add(Triple(cost, to.y * width + to.x, to))
            }
        }
        return best.filterKeys { it in done }.mapValues { it.value / STEP } to from
    }

    /**
     * @param blocked 不能穿过的格子，如敌人所在处
     * @param occupied 可以穿过、但不能停下的格子，如队友所在处
     * @return 走不到时为空
     */
    fun path(start: Cell, goal: Cell, size: Int = 1, blocked: Set<Cell> = emptySet(), occupied: Set<Cell> = emptySet()): MapPath? {
        if (!footprint(goal, size).all { passable(it) && it !in occupied }) return null
        val (cost, from) = walk(start, size, blocked, ANY, goal)
        val total = cost[goal] ?: return null
        val cells = ArrayList<Cell>()
        var c = goal
        while (c != start) {
            cells += c
            c = from.getValue(c)
        }
        cells.reverse()
        return MapPath(total, cells)
    }

    /** 移动力以内能停下的格子，不含起点，按行列排序。 */
    fun reach(start: Cell, budget: Int, size: Int = 1, blocked: Set<Cell> = emptySet(), occupied: Set<Cell> = emptySet()): List<Cell> =
        walk(start, size, blocked, budget, null).first.keys.filter { c -> c != start && footprint(c, size).none { it in occupied } }.sortedWith(compareBy({ it.y }, { it.x }))

    // ---------- 视线 ----------

    /** 两格中心的连线是否畅通。正好经过格角时，两侧有一侧通就算看得见。来回结果相同。 */
    fun sees(a: Cell, b: Cell): Boolean {
        val nx = abs(b.x - a.x)
        val ny = abs(b.y - a.y)
        val sx = (b.x - a.x).sign
        val sy = (b.y - a.y).sign
        var ix = 0
        var iy = 0
        var x = a.x
        var y = a.y
        fun clear(x: Int, y: Int) = (x == b.x && y == b.y) || at(x, y) != BattleMap.SOLID
        while (ix < nx || iy < ny) {
            val side = (1 + 2 * ix) * ny - (1 + 2 * iy) * nx
            if (side == 0) {
                val one = !shut(true, x, y, sx, 0) && clear(x + sx, y) && !shut(true, x + sx, y, 0, sy)
                val two = !shut(true, x, y, 0, sy) && clear(x, y + sy) && !shut(true, x, y + sy, sx, 0)
                if (!one && !two) return false
                x += sx
                y += sy
                ix++
                iy++
            } else if (side < 0) {
                if (shut(true, x, y, sx, 0)) return false
                x += sx
                ix++
            } else {
                if (shut(true, x, y, 0, sy)) return false
                y += sy
                iy++
            }
            if (!clear(x, y)) return false
        }
        return true
    }

    private fun all(): List<Cell> = (0 until height).flatMap { y -> (0 until width).map { x -> Cell(x, y) } }

    /** 从 at 看得见的格子，range 为视野格数，空表示不限。 */
    fun view(at: Cell, size: Int = 1, range: Int? = null): List<Cell> {
        val eyes = footprint(at, size).filter(::inside)
        return all().filter { c -> (range == null || distance(at, c, size) <= range) && eyes.any { sees(it, c) } }
    }

    // ---------- 范围 ----------

    /**
     * 法术、爆炸等影响到的格子；被墙挡住的部分不算。
     * @param shape circle 圆形、square 方形、cone 锥形、line 直线
     * @param length 半径或长度，按格计
     * @param toward 锥形和直线的方向
     */
    fun area(shape: String, origin: Cell, length: Int, toward: Cell? = null): List<Cell> {
        if (!inside(origin)) throw CocException("$origin 不在地图里")
        if (length < 0) throw CocException("范围不能是负数")
        val directed = shape == "cone" || shape == "line"
        if (directed && (toward == null || toward == origin)) throw CocException("锥形和直线需要指明朝向哪一格")
        val ux = if (directed) toward!!.x - origin.x else 0
        val uy = if (directed) toward!!.y - origin.y else 0
        fun hit(c: Cell): Boolean {
            val dx = c.x - origin.x
            val dy = c.y - origin.y
            val near = 4 * (dx * dx + dy * dy) <= (2 * length + 1) * (2 * length + 1)
            val along = dx * ux + dy * uy
            val off = abs(dx * uy - dy * ux)
            return when (shape) {
                "circle" -> near
                "square" -> max(abs(dx), abs(dy)) <= length
                // 锥形的宽度等于所在处到顶点的距离
                "cone" -> near && along > 0 && 2 * off <= along
                "line" -> near && along > 0 && 4 * off * off <= ux * ux + uy * uy
                else -> throw CocException("范围形状只能是 circle、square、cone 或 line")
            }
        }
        return all().filter { hit(it) && sees(origin, it) }
    }

    companion object {
        private const val STEP = 4096
        internal const val ANY = 100_000

        // 先直后斜，同样长的路优先走直线
        private val steps = listOf(0 to -1, 1 to 0, 0 to 1, -1 to 0, 1 to -1, 1 to 1, -1 to 1, -1 to -1)

        /** 两个棋子之间最近的格数，斜走算一格。大体型以左上角为准。 */
        fun distance(a: Cell, b: Cell, sizeA: Int = 1, sizeB: Int = 1): Int {
            fun gap(a: Int, sa: Int, b: Int, sb: Int) = max(0, max(b - (a + sa - 1), a - (b + sb - 1)))
            return max(gap(a.x, sizeA, b.x, sizeB), gap(a.y, sizeA, b.y, sizeB))
        }

        fun footprint(at: Cell, size: Int): List<Cell> = if (size == 1) listOf(at) else (0 until size).flatMap { y -> (0 until size).map { x -> Cell(at.x + x, at.y + y) } }
    }
}

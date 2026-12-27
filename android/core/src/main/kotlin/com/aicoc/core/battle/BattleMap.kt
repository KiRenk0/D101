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
        fun parse(text: String): Cell {
            val s = text.trim()
            if (s.length !in 2..4) throw CocException("“$text”不是格子坐标，写法例如 C5")
            var i = 0
            var x = 0
            while (i < s.length && i < 2) {
                val c = s[i]
                val d = when (c) {
                    in 'A'..'Z' -> c - 'A' + 1
                    in 'a'..'z' -> c - 'a' + 1
                    else -> break
                }
                x = x * 26 + d
                i++
            }
            if (i == 0 || i >= s.length) throw CocException("“$text”不是格子坐标，写法例如 C5")
            val digits = s.length - i
            if (digits !in 1..2 || s[i] !in '1'..'9') throw CocException("“$text”不是格子坐标，写法例如 C5")
            var y = s[i] - '0'
            if (digits == 2) {
                if (s[i + 1] !in '0'..'9') throw CocException("“$text”不是格子坐标，写法例如 C5")
                y = y * 10 + (s[i + 1] - '0')
            }
            return Cell(x - 1, y - 1)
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
    private val cells = ByteArray(width * height)
    private val moveN = BooleanArray((width + 1) * (height + 1))
    private val moveW = BooleanArray(moveN.size)
    private val sightN = BooleanArray(moveN.size)
    private val sightW = BooleanArray(moveN.size)

    init {
        for (y in 0 until height) {
            val row = map.rows[y]
            val off = y * width
            for (x in 0 until width) cells[off + x] = row[x].code.toByte()
        }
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
    fun at(c: Cell): Char = cells[c.y * width + c.x].toInt().toChar()
    private fun atByte(x: Int, y: Int): Byte = cells[y * width + x]
    private fun passable(x: Int, y: Int): Boolean {
        if (!inside(x, y)) return false
        val b = cells[y * width + x]
        return b != SOLID_B && b != OBSTACLE_B && b != UNKNOWN_B
    }
    private fun passable(c: Cell) = passable(c.x, c.y)

    /** 相邻两格之间的边是否挡住。只用于上下左右。 */
    private fun shut(sight: Boolean, x: Int, y: Int, dx: Int, dy: Int): Boolean =
        if (dx != 0) (if (sight) sightW else moveW)[edge(if (dx > 0) x + 1 else x, y)]
        else (if (sight) sightN else moveN)[edge(x, if (dy > 0) y + 1 else y)]

    // ---------- 移动 ----------

    private fun stepOne(cx: Int, cy: Int, dx: Int, dy: Int, blockedMask: BooleanArray?): Boolean {
        val tx = cx + dx
        val ty = cy + dy
        if (!passable(tx, ty)) return false
        if (blockedMask != null && blockedMask[ty * width + tx]) return false
        if (dx == 0 || dy == 0) return !shut(false, cx, cy, dx, dy)
        // 斜走不能擦过墙角
        fun corner(x: Int, y: Int): Boolean {
            if (!inside(x, y)) return false
            val b = atByte(x, y)
            return b != SOLID_B && b != UNKNOWN_B
        }
        return corner(tx, cy) && corner(cx, ty) && !shut(false, cx, cy, dx, 0) && !shut(false, cx, cy, 0, dy) &&
            !shut(false, tx, cy, 0, dy) && !shut(false, cx, ty, dx, 0)
    }

    private fun stepSize(cx: Int, cy: Int, size: Int, dx: Int, dy: Int, blockedMask: BooleanArray?): Boolean {
        if (size == 1) return stepOne(cx, cy, dx, dy, blockedMask)
        for (oy in 0 until size) for (ox in 0 until size) if (!stepOne(cx + ox, cy + oy, dx, dy, blockedMask)) return false
        return true
    }

    private fun isRough(cx: Int, cy: Int, size: Int): Boolean {
        if (size == 1) return atByte(cx, cy) == ROUGH_B
        for (oy in 0 until size) for (ox in 0 until size) if (inside(cx + ox, cy + oy) && atByte(cx + ox, cy + oy) == ROUGH_B) return true
        return false
    }

    private fun buildMask(set: Set<Cell>): BooleanArray? {
        if (set.isEmpty()) return null
        val mask = BooleanArray(width * height)
        for (c in set) if (inside(c.x, c.y)) mask[c.y * width + c.x] = true
        return mask
    }

    /** 扁平数组 + 最小堆 Dijkstra，零装箱且严格保持同代价平局顺序。 */
    private fun walkFlat(start: Cell, size: Int, blockedMask: BooleanArray?, budget: Int, goal: Cell?): Triple<IntArray, IntArray, BooleanArray> {
        val total = width * height
        val best = IntArray(total) { Int.MAX_VALUE }
        val from = IntArray(total) { -1 }
        val done = BooleanArray(total)
        val startIdx = start.y * width + start.x
        val goalIdx = goal?.let { it.y * width + it.x } ?: -1
        best[startIdx] = 0

        var heapKey = IntArray(max(16, min(total, 256)))
        var heapIdx = IntArray(heapKey.size)
        var heapLen = 0
        fun push(key: Int, idx: Int) {
            if (heapLen == heapKey.size) {
                heapKey = heapKey.copyOf(heapKey.size * 2)
                heapIdx = heapIdx.copyOf(heapIdx.size * 2)
            }
            var i = heapLen++
            while (i > 0) {
                val p = (i - 1) ushr 1
                if (heapKey[p] < key || (heapKey[p] == key && heapIdx[p] <= idx)) break
                heapKey[i] = heapKey[p]
                heapIdx[i] = heapIdx[p]
                i = p
            }
            heapKey[i] = key
            heapIdx[i] = idx
        }
        fun pop(): Int {
            val res = heapIdx[0]
            val last = --heapLen
            if (last > 0) {
                val key = heapKey[last]
                val idx = heapIdx[last]
                var i = 0
                while (true) {
                    val l = (i shl 1) + 1
                    if (l >= last) break
                    val r = l + 1
                    val c = if (r < last && (heapKey[r] < heapKey[l] || (heapKey[r] == heapKey[l] && heapIdx[r] < heapIdx[l]))) r else l
                    if (heapKey[c] > key || (heapKey[c] == key && heapIdx[c] >= idx)) break
                    heapKey[i] = heapKey[c]
                    heapIdx[i] = heapIdx[c]
                    i = c
                }
                heapKey[i] = key
                heapIdx[i] = idx
            }
            return res
        }

        push(0, startIdx)
        while (heapLen > 0) {
            val idx = pop()
            if (done[idx]) continue
            done[idx] = true
            if (idx == goalIdx) break
            val cx = idx % width
            val cy = idx / width
            val curCost = best[idx]
            for (s in 0 until 8) {
                val dx = STEP_DX[s]
                val dy = STEP_DY[s]
                if (!stepSize(cx, cy, size, dx, dy, blockedMask)) continue
                val tx = cx + dx
                val ty = cy + dy
                val toIdx = ty * width + tx
                if (done[toIdx]) continue
                val cost = curCost + (if (isRough(tx, ty, size)) 2 else 1) * STEP + if (dx != 0 && dy != 0) 1 else 0
                if (cost / STEP > budget || cost >= best[toIdx]) continue
                best[toIdx] = cost
                from[toIdx] = idx
                push(cost, toIdx)
            }
        }
        return Triple(best, from, done)
    }

    /**
     * @param blocked 不能穿过的格子，如敌人所在处
     * @param occupied 可以穿过、但不能停下的格子，如队友所在处
     * @return 走不到时为空
     */
    fun path(start: Cell, goal: Cell, size: Int = 1, blocked: Set<Cell> = emptySet(), occupied: Set<Cell> = emptySet()): MapPath? {
        for (oy in 0 until size) for (ox in 0 until size) {
            val c = Cell(goal.x + ox, goal.y + oy)
            if (!passable(c.x, c.y) || c in occupied) return null
        }
        val (best, from, done) = walkFlat(start, size, buildMask(blocked), ANY, goal)
        val goalIdx = goal.y * width + goal.x
        if (!done[goalIdx]) return null
        val cells = ArrayList<Cell>()
        val startIdx = start.y * width + start.x
        var idx = goalIdx
        while (idx != startIdx) {
            cells += Cell(idx % width, idx / width)
            idx = from[idx]
        }
        cells.reverse()
        return MapPath(best[goalIdx] / STEP, cells)
    }

    /** 移动力以内能停下的格子，不含起点，按行列排序。 */
    fun reach(start: Cell, budget: Int, size: Int = 1, blocked: Set<Cell> = emptySet(), occupied: Set<Cell> = emptySet()): List<Cell> {
        val (_, _, done) = walkFlat(start, size, buildMask(blocked), budget, null)
        val occMask = buildMask(occupied)
        val startIdx = start.y * width + start.x
        val out = ArrayList<Cell>()
        for (y in 0 until height) for (x in 0 until width) {
            val idx = y * width + x
            if (!done[idx] || idx == startIdx) continue
            if (occMask != null) {
                var hit = false
                for (oy in 0 until size) {
                    if (hit) break
                    for (ox in 0 until size) if (inside(x + ox, y + oy) && occMask[(y + oy) * width + (x + ox)]) { hit = true; break }
                }
                if (hit) continue
            }
            out += Cell(x, y)
        }
        return out
    }

    // ---------- 视线 ----------

    /** 两格中心的连线是否畅通。正好经过格角时，两侧有一侧通就算看得见。来回结果相同。 */
    fun sees(a: Cell, b: Cell): Boolean = sees(a.x, a.y, b.x, b.y)

    private fun sees(ax: Int, ay: Int, bx: Int, by: Int): Boolean {
        val nx = abs(bx - ax)
        val ny = abs(by - ay)
        val sx = (bx - ax).sign
        val sy = (by - ay).sign
        var ix = 0
        var iy = 0
        var x = ax
        var y = ay
        while (ix < nx || iy < ny) {
            val side = (1 + 2 * ix) * ny - (1 + 2 * iy) * nx
            if (side == 0) {
                val clearH = (x + sx == bx && y == by) || atByte(x + sx, y) != SOLID_B
                val clearV = (x == bx && y + sy == by) || atByte(x, y + sy) != SOLID_B
                val one = !shut(true, x, y, sx, 0) && clearH && !shut(true, x + sx, y, 0, sy)
                val two = !shut(true, x, y, 0, sy) && clearV && !shut(true, x, y + sy, sx, 0)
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
            if ((x != bx || y != by) && atByte(x, y) == SOLID_B) return false
        }
        return true
    }

    /** 从 at 看得见的格子，range 为视野格数，空表示不限。 */
    fun view(at: Cell, size: Int = 1, range: Int? = null): List<Cell> {
        val minX = if (range != null) max(0, at.x - range) else 0
        val maxX = if (range != null) min(width - 1, at.x + size - 1 + range) else width - 1
        val minY = if (range != null) max(0, at.y - range) else 0
        val maxY = if (range != null) min(height - 1, at.y + size - 1 + range) else height - 1
        val out = ArrayList<Cell>()
        if (size == 1) {
            if (!inside(at.x, at.y)) return out
            for (y in minY..maxY) for (x in minX..maxX) if (sees(at.x, at.y, x, y)) out += Cell(x, y)
            return out
        }
        val eyes = footprint(at, size).filter(::inside)
        if (eyes.isEmpty()) return out
        for (y in minY..maxY) for (x in minX..maxX) {
            val c = Cell(x, y)
            if (range != null && distance(at, c, size) > range) continue
            for (i in eyes.indices) if (sees(eyes[i].x, eyes[i].y, x, y)) { out += c; break }
        }
        return out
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
        val mode = when (shape) {
            "circle" -> 0
            "square" -> 1
            "cone" -> 2
            "line" -> 3
            else -> throw CocException("范围形状只能是 circle、square、cone 或 line")
        }
        val ux = if (directed) toward!!.x - origin.x else 0
        val uy = if (directed) toward!!.y - origin.y else 0
        val ulen2 = ux * ux + uy * uy
        val rad2 = (2 * length + 1) * (2 * length + 1)
        val minX = max(0, origin.x - length)
        val maxX = min(width - 1, origin.x + length)
        val minY = max(0, origin.y - length)
        val maxY = min(height - 1, origin.y + length)
        val out = ArrayList<Cell>()
        for (y in minY..maxY) for (x in minX..maxX) {
            val dx = x - origin.x
            val dy = y - origin.y
            val hit = when (mode) {
                0 -> 4 * (dx * dx + dy * dy) <= rad2
                1 -> true
                2 -> {
                    val along = dx * ux + dy * uy
                    4 * (dx * dx + dy * dy) <= rad2 && along > 0 && 2 * abs(dx * uy - dy * ux) <= along
                }
                else -> {
                    val along = dx * ux + dy * uy
                    val off = abs(dx * uy - dy * ux).toLong()
                    4 * (dx * dx + dy * dy) <= rad2 && along > 0 && 4 * off * off <= ulen2
                }
            }
            if (hit && sees(origin.x, origin.y, x, y)) out += Cell(x, y)
        }
        return out
    }

    companion object {
        private const val STEP = 4096
        internal const val ANY = 100_000
        private const val SOLID_B = BattleMap.SOLID.code.toByte()
        private const val OBSTACLE_B = BattleMap.OBSTACLE.code.toByte()
        private const val UNKNOWN_B = BattleMap.UNKNOWN.code.toByte()
        private const val ROUGH_B = BattleMap.ROUGH.code.toByte()
        private val STEP_DX = intArrayOf(0, 1, 0, -1, 1, 1, -1, -1)
        private val STEP_DY = intArrayOf(-1, 0, 1, 0, -1, 1, 1, -1)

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

package com.aicoc.core

import kotlinx.serialization.Serializable

// 都有默认值：模型漏写时按空文字处理，由后面的检查说明缺了什么

/** 房间或走廊，两个对角格之间的矩形。 */
@Serializable
data class PlanRoom(val name: String = "", val from: String = "", val to: String = "")

/** @param side 门窗在这一格的哪一边：n、e、s、w */
@Serializable
data class PlanDoor(val at: String = "", val side: String = "", val kind: EdgeKind = EdgeKind.Door, val open: Boolean = false, val secret: Boolean = false)

/** 沿着一排格子的同一边砌墙。 */
@Serializable
data class PlanWall(val from: String = "", val to: String = "", val side: String = "")

/** @param kind floor、rough、obstacle、solid */
@Serializable
data class PlanTerrain(val kind: String = "", val from: String = "", val to: String = "")

@Serializable
data class PlanLabel(val at: String = "", val text: String = "", val secret: Boolean = false)

/** 模型或人用房间、门和标注描述的地图，由程序检查并画成格子。 */
@Serializable
data class MapPlan(
    val title: String = "",
    val width: Int = 0,
    val height: Int = 0,
    val rooms: List<PlanRoom> = emptyList(),
    val doors: List<PlanDoor> = emptyList(),
    val walls: List<PlanWall> = emptyList(),
    val terrain: List<PlanTerrain> = emptyList(),
    val labels: List<PlanLabel> = emptyList(),
) {
    private fun at(text: String): Cell {
        val c = Cell.parse(text)
        return if (c.x < width && c.y < height) c else throw CocException("$c 超出了地图，右下角是 ${Cell(width - 1, height - 1)}")
    }

    private fun box(from: String, to: String) = BattleMap.corners(at(from), at(to))

    /**
     * 画成地图。有房间时，房间以外都是实心；没有房间就是一片空地。
     * 越界、房间重叠、门不在墙上、房间走不到时抛出，说明怎样改。
     * @param skipped 不为空时按草稿处理：有问题的内容逐项跳过并记在这里，也不要求房间连通
     */
    fun build(skipped: MutableList<String>? = null): BattleMap {
        fun attempt(run: () -> Unit) {
            if (skipped == null) return run()
            try {
                run()
            } catch (e: CocException) {
                skipped += e.message.orEmpty()
            }
        }
        if (width !in 3..BattleMap.MAX_SIDE || height !in 3..BattleMap.MAX_SIDE) throw CocException("地图的宽和高应在 3–${BattleMap.MAX_SIDE} 格之间")
        val cells = CharArray(width * height) { if (rooms.isNotEmpty()) BattleMap.SOLID else BattleMap.FLOOR }
        val owner = IntArray(width * height) { -1 }
        val edges = HashMap<Triple<Int, Int, String>, MapEdge>()
        fun wall(e: Triple<Int, Int, String>) {
            edges[e] = MapEdge(e.first, e.second, e.third, EdgeKind.Wall)
        }
        rooms.forEachIndexed { r, room ->
            attempt {
                val (a, b) = box(room.from, room.to)
                for (y in a.y..b.y) for (x in a.x..b.x) {
                    val i = y * width + x
                    val c = Cell(x, y)
                    if (owner[i] >= 0) throw CocException("“${room.name}”和“${rooms[owner[i]].name}”在 $c 重叠了，请让房间互不相交")
                    owner[i] = r
                    cells[i] = BattleMap.FLOOR
                    if (x == a.x) wall(edge(c, "w"))
                    if (x == b.x) wall(edge(c, "e"))
                    if (y == a.y) wall(edge(c, "n"))
                    if (y == b.y) wall(edge(c, "s"))
                }
            }
        }
        for (w in walls) attempt {
            val (a, b) = box(w.from, w.to)
            if (a.x != b.x && a.y != b.y) throw CocException("墙 ${w.from}–${w.to} 必须在同一行或同一列")
            for (y in a.y..b.y) for (x in a.x..b.x) wall(edge(Cell(x, y), w.side))
        }
        for (t in terrain) attempt {
            val mark = when (t.kind) {
                "floor" -> BattleMap.FLOOR
                "rough" -> BattleMap.ROUGH
                "obstacle" -> BattleMap.OBSTACLE
                "solid" -> BattleMap.SOLID
                else -> throw CocException("“${t.kind}”不是地形，只能是 floor、rough、obstacle、solid")
            }
            val (a, b) = box(t.from, t.to)
            for (y in a.y..b.y) for (x in a.x..b.x) cells[y * width + x] = mark
        }
        for (d in doors) attempt {
            val e = edge(at(d.at), d.side)
            if (e !in edges) throw CocException("${d.at} 的 ${d.side} 边没有墙，门窗要开在墙上")
            edges[e] = MapEdge(e.first, e.second, e.third, d.kind, d.kind == EdgeKind.Door && d.open, d.secret)
        }
        val marks = mutableListOf<MapLabel>()
        for (l in labels) attempt {
            val c = at(l.at)
            if (l.text.trim().length !in 1..80) throw CocException("$c 的标注应为 1–80 字")
            marks += MapLabel(c.x, c.y, l.text, l.secret)
        }
        val map = BattleMap(
            title = title, width = width, height = height, rows = (0 until height).map { String(cells, it * width, width) },
            edges = edges.values.sortedWith(compareBy({ it.y }, { it.x }, { it.side })), labels = marks,
        )
        if (skipped == null) connected(map, owner)
        return map.copy(areas = rooms.filterIndexed { i, r -> r.name.isNotEmpty() && i in owner })
    }

    /** 门全部打开后，每个房间都要能从第一个房间走到。 */
    private fun connected(map: BattleMap, owner: IntArray) {
        if (rooms.size < 2) return
        val grid = MapGrid(map.copy(edges = map.edges.map { if (it.kind == EdgeKind.Door) it.copy(open = true) else it }))
        val first = owner.indices.filter { owner[it] == 0 }.map { Cell(it % width, it / width) }.firstOrNull { grid.at(it) == BattleMap.FLOOR || grid.at(it) == BattleMap.ROUGH }
            ?: throw CocException("“${rooms[0].name}”里没有可以站立的格子")
        val seen = (grid.reach(first, MapGrid.ANY) + first).mapTo(HashSet()) { owner[it.y * width + it.x] }
        val lost = rooms.indices.filter { it !in seen }.map { rooms[it].name }
        if (lost.isNotEmpty()) throw CocException("从“${rooms[0].name}”走不到：${lost.joinToString("、")}。请用门把相邻的房间连起来")
    }

    internal companion object {
        /** 换成只用上边和左边的写法：x、y、n 或 w */
        fun edge(c: Cell, side: String): Triple<Int, Int, String> = when (side) {
            "n", "w" -> Triple(c.x, c.y, side)
            "s" -> Triple(c.x, c.y + 1, "n")
            "e" -> Triple(c.x + 1, c.y, "w")
            else -> throw CocException("“$side”不是方向，只能是 n、e、s、w")
        }
    }
}

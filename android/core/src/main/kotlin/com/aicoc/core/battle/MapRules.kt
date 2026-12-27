package com.aicoc.core

import kotlin.math.floor
import kotlin.math.max

/** 各规则的格子大小、移动力，以及写给模型看的地图文字。 */
object MapRules {
    /** 新地图每格的距离 */
    fun scale(s: RuleSystem): Pair<Double, String> = when (s) {
        RuleSystem.Dnd5e -> 5.0 to "尺"
        RuleSystem.Cpred -> 2.0 to "米"
        RuleSystem.Coc7 -> 2.0 to "码"
        RuleSystem.Custom -> 1.0 to "格"
    }

    /** 角色一轮能移动的距离；通用规则没有规定时为空，表示不限制。 */
    fun speed(c: Character): Double? = when (c.system) {
        RuleSystem.Coc7 -> c.derived.mov * 5.0
        RuleSystem.Dnd5e -> (RpgSystem.of(c.system).origins.find { it.name == c.rpg?.origin }?.speed?.takeIf { it > 0 } ?: 30).toDouble()
        RuleSystem.Cpred -> c.rpg?.stats?.get("移动")?.let { it * 2.0 }
        RuleSystem.Custom -> null
    }

    /** 棋子在当前回合的标记，换了回合移动力就重新计算。不在战斗中时为空。 */
    fun turnOf(c: Combat?): String? = c?.let { "${it.round}-${it.turn}" }

    /** 还能走几格；为空表示不限。 */
    fun left(t: MapToken, c: Character?, map: BattleMap, combat: Combat?): Int? {
        val turn = turnOf(combat) ?: return null
        val speed = t.speed ?: c?.let(::speed) ?: return null
        return max(0, floor(speed / map.cellSize + 1e-9).toInt() - if (t.turn == turn) t.moved else 0)
    }

    fun length(m: BattleMap, cells: Int): String = if (m.unit == "格" || m.unit.isEmpty()) "$cells 格" else "$cells 格（${Backpack.number(cells * m.cellSize)} ${m.unit}）"

    /** 当前地图的文字说明。传入玩家视角的地图时，自然只含玩家知道的内容。 */
    fun describe(s: MapState, kp: Boolean): String {
        val m = s.map
        val grid = s.grid()
        val (props, people) = s.tokens.partition { it.prop != null }
        val lines = mutableListOf("地图《${m.title}》：${m.width}×${m.height} 格，每格 ${Backpack.number(m.cellSize)} ${m.unit.ifEmpty { "格" }}，左上角 A1，右下角 ${Cell(m.width - 1, m.height - 1)}")
        if (m.areas.isNotEmpty()) lines += "区域：${m.areas.joinToString("；") { "${it.name} ${it.from}–${it.to}" }}"
        if (m.dark) lines += "一片漆黑，只有光源照到的地方和身边一格看得清"
        if (people.isNotEmpty())
            lines += "棋子：${people.take(30).joinToString("；") { "${it.name} ${it.at}${if (it.side > 1) "（占 ${it.side}×${it.side}）" else ""}${if ((it.light ?: 0) > 0) "（光照 ${it.light} 格）" else ""}${if (kp && it.hidden) "（隐藏）" else ""}" }}"
        if (props.isNotEmpty())
            lines += "物件：${props.take(30).joinToString("；") { t -> "${t.name} ${t.at}${propText(t).let { if (it.isEmpty()) "" else "（$it）" }}${if (kp && t.hidden) "（玩家还没发现）" else ""}" }}"
        // 只列角色与其他棋子的距离，全部两两列出太长
        val pairs = people.filter { it.seatId != null }.flatMap { a -> people.filter { it.seatId == null }.map { a to it } }
            .sortedBy { (a, b) -> MapGrid.distance(a.at, b.at, a.side, b.side) }.take(12)
            .map { (a, b) -> "${a.name}–${b.name} ${length(m, MapGrid.distance(a.at, b.at, a.side, b.side))}${if (sees(grid, a, b)) "" else "，视线被挡"}" }
        if (pairs.isNotEmpty()) lines += "距离：${pairs.joinToString("；")}"
        val doors = m.edges.filter { it.kind == EdgeKind.Door }.take(20).map { "${Cell(it.x, it.y)} ${if (it.side == "n") "上边" else "左边"}${if (it.open) "开着" else "关着"}${if (kp && it.secret) "，暗门" else ""}" }
        if (doors.isNotEmpty()) lines += "门：${doors.joinToString("；")}"
        if (m.labels.isNotEmpty()) lines += "标注：${m.labels.take(30).joinToString("；") { "${Cell(it.x, it.y)} ${it.text}${if (kp && it.secret) "（仅KP）" else ""}" }}"
        return lines.joinToString("\n")
    }

    /** 物件的状态、挡不挡路和光照 */
    fun propText(t: MapToken): String = listOfNotNull(
        t.prop?.state?.takeIf { it.isNotEmpty() },
        when (t.prop?.block) {
            PropBlock.Move -> "挡路"
            PropBlock.Sight -> "挡住路和视线"
            else -> null
        },
        if ((t.light ?: 0) > 0) "照亮 ${t.light} 格" else null,
    ).joinToString("，")

    fun sees(grid: MapGrid, a: MapToken, b: MapToken): Boolean = a.cells.filter(grid::inside).any { x -> b.cells.filter(grid::inside).any { grid.sees(x, it) } }

    /** 检查长度与取值。来自文件、模型或界面的地图必须先过这里。 */
    fun checked(m: BattleMap): BattleMap {
        fun need(ok: Boolean, what: String) {
            if (!ok) throw CocException("地图的${what}不合要求")
        }
        need(m.width in 3..BattleMap.MAX_SIDE && m.height in 3..BattleMap.MAX_SIDE, "大小")
        need(m.title.trim().length in 1..60 && m.unit.length <= 6 && m.cellSize > 0 && m.cellSize <= 1000, "名称或比例")
        need(m.rows.size == m.height && m.rows.all { r -> r.length == m.width && r.all { it == BattleMap.FLOOR || it == BattleMap.ROUGH || it == BattleMap.OBSTACLE || it == BattleMap.SOLID } }, "地形")
        need(m.edges.size <= 8000 && m.edges.all { it.x in 0..m.width && it.y in 0..m.height && (it.side == "n" || it.side == "w") }, "墙和门")
        need(m.labels.size <= 200 && m.labels.all { it.x in 0 until m.width && it.y in 0 until m.height && it.text.length in 1..80 }, "标注")
        need(m.areas.size <= 100 && m.areas.all { it.name.length <= 60 }, "区域")
        return m
    }
}

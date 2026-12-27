package com.aicoc.app

import android.graphics.Bitmap
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import com.aicoc.core.Backpack
import com.aicoc.core.BattleMap
import com.aicoc.core.Cell
import com.aicoc.core.EdgeKind
import com.aicoc.core.FogMode
import com.aicoc.core.MapEdge
import com.aicoc.core.MapLabel
import com.aicoc.core.MapRules
import com.aicoc.core.MapState
import com.aicoc.core.PlanRoom
import com.aicoc.core.json
import com.aicoc.core.play.HostTable
import kotlinx.coroutines.CompletableDeferred
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.encodeToJsonElement
import kotlin.math.roundToInt

/**
 * 填几项内容的小页面。对话框里放输入框会不停重排，所以单独成页。
 * @param submit 点确定后、关闭前执行；出错时留在这一页，填好的内容不丢
 */
class FormScreen(app: AppModel, override val title: String, private val hint: String, private val ok: String, private val submit: suspend () -> Unit = {}, private val body: @Composable () -> Unit) : Screen(app) {
    private val answer = CompletableDeferred<Boolean>()

    /** @return 用户点了确定；直接返回时为 false */
    suspend fun ask(): Boolean {
        app.open(this)
        return answer.await()
    }

    override fun closed() {
        answer.complete(false)
    }

    @Composable
    override fun Actions(row: RowScope) = Btn(ok, Look.Primary) {
        submit()
        answer.complete(true)
        app.close(this)
    }

    @Composable
    override fun Content(pad: PaddingValues) = Body(pad, 12.dp) {
        if (hint.isNotEmpty()) item("hint") { Muted(hint) }
        item("body") { Column(verticalArrangement = Arrangement.spacedBy(12.dp)) { body() } }
    }
}

/** 新建、导入和编辑地图。保存之前不影响正在玩的地图。 */
class MapEditorScreen(app: AppModel, private val host: HostTable, private val old: MapState?) : Screen(app) {
    private var map by mutableStateOf(
        old?.map ?: MapRules.scale(host.system).let { (size, unit) ->
            blank(20, 15).copy(title = host.view.state.scene?.title?.take(60)?.ifBlank { null } ?: "新地图", cellSize = size, unit = unit, fog = FogMode.Sight)
        },
    )
    private var tiles by mutableStateOf((old?.tileHead ?: "") to (old?.tiles ?: emptyMap()))
    private var image: Bitmap? by mutableStateOf(null)
    private val undo = mutableStateListOf<BattleMap>()
    private var notes by mutableStateOf<List<String>?>(null)
    private var page by mutableStateOf(if (old == null) "setup" else "draw")
    private var tool by mutableStateOf("wall")
    private var columns by mutableIntStateOf(map.width)
    private var rows by mutableIntStateOf(map.height)
    private var cell by mutableStateOf(Backpack.number(map.cellSize))
    private var picture = false
    private var dirty = false
    private val stage = MapStage()
    private val preview = MapStage()
    private var edge: Triple<Int, Int, String>? = null
    private var from: Cell? = null

    override val title get() = if (old == null) "新建地图" else "编辑地图"
    override suspend fun canLeave() = !dirty || app.confirm("放弃对地图的修改？", ok = "放弃", danger = true)

    private fun blank(w: Int, h: Int) = BattleMap(width = w, height = h, rows = List(h) { BattleMap.FLOOR.toString().repeat(w) })
    private fun set(next: BattleMap) {
        map = next
        dirty = true
    }

    private fun change(next: BattleMap) {
        if (next == map) return
        undo += map
        set(next)
    }

    @Composable
    override fun Actions(row: RowScope) = Btn("保存", Look.Primary, Icons.Save, busy = "保存中…") { save() }

    private suspend fun save() {
        val args = buildMap<String, JsonElement> {
            put("map", json.encodeToJsonElement(map.copy(title = map.title.trim())))
            if (picture) {
                put("tiles", json.encodeToJsonElement(tiles.second))
                put("tile_head", JsonPrimitive(tiles.first))
            }
        }
        host.session.act("edit_map", JsonObject(args))
        app.close(this)
    }

    @Composable
    override fun Content(pad: PaddingValues) = Column(Modifier.fillMaxSize().padding(pad)) {
        Segments(listOf("setup" to "设置", "draw" to "画图"), page, Modifier.padding(16.dp, 8.dp)) { page = it }
        if (page == "setup") Setup() else Draw()
    }

    private val state get() = MapState(map, old?.tokens.orEmpty(), tileHead = tiles.first, tiles = tiles.second)

    // ---------- 设置 ----------

    @Composable
    private fun Setup() = Body(PaddingValues(), 12.dp) {
        item("name") { Field("名称（玩家可见）", map.title, max = 60) { set(map.copy(title = it)) } }
        item("image") {
            Panel("底图") {
                Muted("导入图片后先核对列数和行数，让网格与图对齐，再让 AI 整理或手动画墙。")
                if (tiles.second.isNotEmpty()) MapView(state, preview, "底图预览", Modifier.fillMaxWidth().height(260.dp), all = true)
                Buttons {
                    Btn("选择图片", icon = Icons.Image, busy = "处理中…") {
                        app.pickFiles(mime = "image/*").firstOrNull()?.let { import(it.data, it.name.substringBeforeLast('.')) }
                    }
                    if (tiles.second.isNotEmpty()) PlainBtn("去掉底图") {
                        image = null
                        tiles = "" to emptyMap()
                        picture = true
                        dirty = true
                    }
                }
                if (image != null) Btn("让 AI 读图", Look.Primary, Icons.Sparkle, busy = "正在看图…") { read() }
            }
        }
        item("grid") {
            Panel("网格") {
                Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Column(Modifier.weight(1f)) {
                        Muted("列数")
                        NumBox("列数", columns, Modifier.fillMaxWidth(), 3..BattleMap.MAX_SIDE) { columns = it }
                    }
                    Column(Modifier.weight(1f)) {
                        Muted("行数")
                        NumBox("行数", rows, Modifier.fillMaxWidth(), 3..BattleMap.MAX_SIDE) { rows = it }
                    }
                }
                Btn("应用大小", enabled = columns != map.width || rows != map.height) { resize(columns, rows) }
                Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Field("每格距离", cell, Modifier.weight(1f), max = 6, keyboard = KeyboardType.Decimal) { v ->
                        cell = v
                        v.toDoubleOrNull()?.takeIf { it > 0 && it <= 1000 }?.let { set(map.copy(cellSize = it)) }
                    }
                    Field("单位", map.unit, Modifier.weight(1f), max = 6) { set(map.copy(unit = it)) }
                }
            }
        }
        item("fog") { Pick("迷雾", listOf(FogMode.Sight.name to "按角色视线自动探索", FogMode.Manual.name to "由主持人揭开", FogMode.Off.name to "全部可见"), map.fog.name) { set(map.copy(fog = FogMode.valueOf(it))) } }
    }

    private suspend fun resize(w: Int, h: Int) {
        // 保留左上角重叠的部分
        change(
            map.copy(
                width = w, height = h, rows = List(h) { map.rows.getOrElse(it) { "" }.padEnd(w, BattleMap.FLOOR).take(w) },
                edges = map.edges.filter { it.x <= w && it.y <= h }, labels = map.labels.filter { it.x < w && it.y < h },
                areas = map.areas.filter { a -> BattleMap.box(a).second.let { it.x < w && it.y < h } },
            ),
        )
        recut()
    }

    /** 大小变过后重新切底图；图片不在手边时只能去掉。 */
    private suspend fun recut(src: Bitmap? = image) {
        columns = map.width
        rows = map.height
        tiles = when {
            src != null -> io { MapImages.cut(src, map.width, map.height) }
            old != null && old.map.width == map.width && old.map.height == map.height -> old.tileHead to old.tiles
            else -> "" to emptyMap()
        }
        picture = true
        preview.auto = true
        stage.auto = true
    }

    /** 换上底图，行数按图片比例推算。 */
    internal suspend fun import(data: ByteArray, name: String) {
        val src = io { MapImages.load(data) }
        val w = if (src.width >= src.height) maxOf(map.width, 20) else (20 * src.width / src.height).coerceIn(3, BattleMap.MAX_SIDE)
        val h = (w.toDouble() * src.height / src.width).roundToInt().coerceIn(3, BattleMap.MAX_SIDE)
        change(blank(w, h).copy(id = map.id, title = if (old == null) name.take(60).ifBlank { map.title } else map.title, cellSize = map.cellSize, unit = map.unit, fog = map.fog))
        recut(src)
        image = src
    }

    private suspend fun read() {
        val (w, h) = map.width to map.height
        val shown = image!!.let { io { MapImages.withGrid(it, w, h) } }
        val (draft, skipped) = host.readMap(shown, w, h)
        change(map.copy(rows = draft.rows, edges = draft.edges, labels = draft.labels, areas = draft.areas))
        notes = skipped
        page = "draw"
    }

    // ---------- 画图 ----------

    @Composable
    private fun ColumnScope.Draw() {
        Column(Modifier.fillMaxWidth().padding(12.dp, 0.dp, 12.dp, 8.dp), Arrangement.spacedBy(6.dp)) {
            Segments(
                listOf("wall" to "墙", "door" to "门", "window" to "窗", "erase" to "擦掉墙", "solid" to "实心", "obstacle" to "障碍", "rough" to "难走", "floor" to "地面", "room" to "房间", "label" to "标注"),
                tool, fill = false,
            ) { tool = it }
            notes?.let { list ->
                Note {
                    Strong("AI 整理好了草稿，请对照底图核对再保存")
                    Muted("墙、门和障碍画错的地方可以直接改，也可以撤销。")
                    for (n in list.take(5)) Muted("· 已跳过：$n")
                    PlainBtn("知道了", Look.Text) { notes = null }
                }
            }
        }
        MapView(state, stage, "地图画布", Modifier.weight(1f).fillMaxWidth(), all = true, grab = ::grab, onDrag = ::drag, onDrop = { finish() })
        Row(Modifier.fillMaxWidth().padding(16.dp, 6.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
            Muted(
                when (tool) {
                    "wall", "window" -> "点格子的边，或沿着边拖动，连续画出来"
                    "door" -> "点格子的边开一扇门；再点一次变成暗门，第三次打开"
                    "erase" -> "点或拖过格子的边，擦掉墙和门"
                    "room" -> "拖出一个矩形，四周自动砌墙并命名"
                    "label" -> "点一个格子写标注，点已有的可以修改或删除"
                    else -> "拖出一块区域，填上这种地形"
                },
                Modifier.weight(1f),
            )
            if (!stage.auto) PlainBtn("看全图", Look.Text) { stage.auto = true }
            Btn("撤销", enabled = undo.isNotEmpty()) {
                val last = undo.removeAt(undo.lastIndex)
                val resized = last.width != map.width || last.height != map.height
                map = last
                if (resized) recut()
            }
        }
    }

    private val edges get() = tool == "wall" || tool == "door" || tool == "window" || tool == "erase"

    /** 离这一点最近的格子边。 */
    private fun near(p: Offset): Triple<Int, Int, String> {
        val c = cellAt(p)
        val x = p.x - c.x
        val y = p.y - c.y
        return listOf(y to Triple(c.x, c.y, "n"), x to Triple(c.x, c.y, "w"), 1 - y to Triple(c.x, c.y + 1, "n"), 1 - x to Triple(c.x + 1, c.y, "w")).minBy { it.first }.second
    }

    private fun grab(p: Offset): Boolean {
        val c = cellAt(p)
        if (c.x < 0 || c.y < 0 || c.x >= map.width || c.y >= map.height) return false
        from = c
        edge = null
        if (edges) paint(p) else if (tool == "label") task { label(c) } else stage.box = c to c
        return true
    }

    private fun drag(p: Offset) {
        if (edges) {
            if (tool != "door") paint(p)
            return
        }
        val a = from ?: return
        if (tool != "label") stage.box = a to cellAt(p).let { Cell(it.x.coerceIn(0, map.width - 1), it.y.coerceIn(0, map.height - 1)) }
    }

    private fun finish() {
        val box = stage.box
        stage.clear()
        from = null
        edge = null
        val (p, q) = BattleMap.corners(box?.first ?: return, box.second)
        if (tool == "room") task { room(p, q) }
        else change(map.copy(rows = fill(p, q, when (tool) {
            "solid" -> BattleMap.SOLID
            "obstacle" -> BattleMap.OBSTACLE
            "rough" -> BattleMap.ROUGH
            else -> BattleMap.FLOOR
        })))
    }

    private fun fill(p: Cell, q: Cell, mark: Char) = map.rows.mapIndexed { y, r -> if (y !in p.y..q.y) r else r.mapIndexed { x, c -> if (x in p.x..q.x) mark else c }.joinToString("") }

    private fun paint(p: Offset) {
        val e = near(p)
        if (e == edge || e.first !in 0..map.width || e.second !in 0..map.height) return
        edge = e
        val had = map.edges.find { it.x == e.first && it.y == e.second && it.side == e.third }
        fun make(kind: EdgeKind, open: Boolean = false, secret: Boolean = false) = MapEdge(e.first, e.second, e.third, kind, open, secret)
        val next = when (tool) {
            "erase" -> null
            "window" -> make(EdgeKind.Window)
            "door" -> if (had?.kind != EdgeKind.Door) make(EdgeKind.Door) else if (had.secret) make(EdgeKind.Door, open = true) else make(EdgeKind.Door, secret = !had.open)
            else -> make(EdgeKind.Wall)
        }
        if (next != had) change(map.copy(edges = map.edges.filter { it != had } + listOfNotNull(next)))
    }

    private suspend fun room(p: Cell, q: Cell) {
        var name by mutableStateOf("")
        if (!FormScreen(app, "画一个房间", "名称玩家全部探索后能看到，可以不填。", "画出来") { Field("房间名称", name, max = 60) { name = it } }.ask()) return
        val walls = (p.x..q.x).flatMap { listOf(MapEdge(it, p.y, "n", EdgeKind.Wall), MapEdge(it, q.y + 1, "n", EdgeKind.Wall)) } +
            (p.y..q.y).flatMap { listOf(MapEdge(p.x, it, "w", EdgeKind.Wall), MapEdge(q.x + 1, it, "w", EdgeKind.Wall)) }
        // 与相邻房间共用的边上已有的门窗保留
        val taken = map.edges.mapTo(HashSet()) { Triple(it.x, it.y, it.side) }
        change(
            map.copy(
                rows = fill(p, q, BattleMap.FLOOR), edges = map.edges + walls.filter { Triple(it.x, it.y, it.side) !in taken },
                areas = if (name.isBlank()) map.areas else map.areas + PlanRoom(name.trim(), p.toString(), q.toString()),
            ),
        )
    }

    private suspend fun label(c: Cell) {
        val had = map.labels.find { it.x == c.x && it.y == c.y }
        var text by mutableStateOf(had?.text.orEmpty())
        var secret by mutableStateOf(had?.secret == true)
        val ok = FormScreen(app, "$c 的标注", "留空表示删除。", "确定") {
            Field("标注文字", text, max = 80) { text = it }
            CheckRow("只有主持人能看到", secret) { secret = it }
        }.ask()
        if (ok) change(map.copy(labels = map.labels.filter { it != had } + if (text.isBlank()) emptyList() else listOf(MapLabel(c.x, c.y, text.trim(), secret))))
    }
}

package com.aicoc.app

import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.unit.dp
import com.aicoc.core.Cell
import com.aicoc.core.CocException
import com.aicoc.core.FogMode
import com.aicoc.core.LifeState
import com.aicoc.core.MapGrid
import com.aicoc.core.MapRules
import com.aicoc.core.MapState
import com.aicoc.core.MapToken
import com.aicoc.core.engine.MapActions
import com.aicoc.core.play.HostTable
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** 跑团页的“地图”。玩家和 KP 共用，能做什么按身份决定。 */
class MapPanel(private val screen: PlayScreen) {
    private val t = screen.t
    private val host = screen.host
    private val stage = MapStage()
    private var mode by mutableStateOf("move")
    private var shape by mutableStateOf("circle")
    private var length by mutableIntStateOf(2)
    private var hide by mutableStateOf(false)
    private var found by mutableStateOf("")
    private var drag: String? = null
    private var from: Cell? = null
    private var last: Cell? = null
    private val faces = HashMap<String, android.graphics.Bitmap?>()

    init {
        screen.scope.launch {
            t.pointed.collect { (name, at) ->
                val now = name to Cell.parse(at)
                stage.ping = now
                launch {
                    delay(4000)
                    if (stage.ping === now) stage.ping = null
                }
            }
        }
    }

    private val board: MapState? get() = screen.view.state.board
    private fun mine(x: MapToken) = !t.isSpectator && (t.isKp || x.seatId in t.mine)

    private fun look(x: MapToken): TokenLook {
        val s = screen.view.state
        val now = s.combat?.let { c -> c.order.getOrNull(c.turn) }
        val seat = x.seatId?.let(s::seat)
        if (x.seatId != null) {
            val c = seat?.character
            val st = s.status[x.seatId]
            return TokenLook(
                Tint.Accent, now?.seatId == x.seatId, st != null && st.life != LifeState.Ok,
                if (c == null || st == null || c.derived.hpMax <= 0) null else st.hp.toFloat() / c.derived.hpMax, c?.avatar?.let { faces.getOrPut(it) { decodeAvatar(it) } },
            )
        }
        if (x.prop != null) return TokenLook(Tint.Muted)
        val foe = s.combat?.order?.find { it.seatId == null && it.name == x.name }
        val hp = foe?.hp
        val max = foe?.hpMax ?: 0
        return TokenLook(if (foe == null) Tint.Muted else Tint.Danger, now != null && now.seatId == null && now.name == x.name, hp == 0 || foe?.injury == "已倒下", if (t.isKp && hp != null && max > 0) hp.toFloat() / max else null)
    }

    private fun act(name: String, build: kotlinx.serialization.json.JsonObjectBuilder.() -> Unit = {}) = screen.task { host!!.session.act(name, buildJsonObject(build)) }

    @Composable
    fun View() {
        val b = board
        Column(Modifier.fillMaxSize()) {
            if (b == null) {
                Empty(if (host == null) "房主还没有展开地图。" else "还没有地图。可以导入图片或新建一张；AI 主持时，战斗和潜入场面它也会自己画。") { host?.let { Maps(it, null) } }
                return@Column
            }
            val modes = when {
                t.isSpectator -> listOf("measure" to "测距")
                t.isKp && b.map.fog != FogMode.Off -> listOf("move" to "移动", "measure" to "测距", "area" to "范围", "point" to "指一下", "fog" to "迷雾")
                else -> listOf("move" to "移动", "measure" to "测距", "area" to "范围", "point" to "指一下")
            }
            if (modes.none { it.first == mode }) mode = modes[0].first
            Column(Modifier.fillMaxWidth().padding(12.dp, 8.dp), Arrangement.spacedBy(4.dp)) {
                Segments(modes, mode) {
                    mode = it
                    found = ""
                    stage.clear()
                }
                when (mode) {
                    "area" -> Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                        Segments(listOf("circle" to "圆形", "square" to "方形", "cone" to "锥形", "line" to "直线"), shape, Modifier.weight(1f), fill = false) {
                            shape = it
                            stage.clear()
                        }
                        ChipPick("范围格数", ((0..12) + listOf(15, 20, 30)).map { "$it" to "$it 格" }, "$length") { length = it.toInt() }
                    }
                    "fog" -> Segments(listOf("0" to "揭开", "1" to "遮住"), if (hide) "1" else "0", fill = false) { hide = it == "1" }
                }
            }
            Box(Modifier.weight(1f).fillMaxWidth()) { MapView(b, stage, "地图", Modifier.fillMaxSize(), t.isKp, ::look, ::grab, { move(cellAt(it)) }, { drop(cellAt(it)) }) }
            Muted(hint(), Modifier.padding(16.dp, 6.dp, 16.dp, 0.dp))
            Tools(b)
        }
    }

    /** 选中物件时说明它现在怎样 */
    private fun about(): String? = board?.token(stage.selected.orEmpty())?.takeIf { it.prop != null }?.let { x -> MapRules.propText(x).ifEmpty { null }?.let { "${x.name}：$it" } }

    private fun hint(): String = found.ifEmpty {
        when (mode) {
            "move" -> about() ?: if (t.isKp) "拖动棋子移动。双指缩放，拖空白处平移" else "拖动自己的棋子移动。双指缩放，拖空白处平移"
            "measure" -> "从一格拖到另一格，查看距离和视线"
            "area" -> if (shape == "circle" || shape == "square") "点一下中心，查看范围里有谁" else "从起点拖向目标，查看范围里有谁"
            "point" -> "点一个格子，所有人都会看到几秒"
            else -> "在地图上拖出一块区域"
        }
    }

    /** 除了拖动，也可以选棋子再填坐标；读屏时用这一行。 */
    @Composable
    private fun Tools(b: MapState) = Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(12.dp, 4.dp, 12.dp, 8.dp), Arrangement.spacedBy(6.dp), Alignment.CenterVertically) {
        val movable = b.tokens.filter(::mine)
        val sel = movable.find { it.id == stage.selected } ?: movable.firstOrNull()
        if (sel != null && mode == "move") {
            ChipPick("选择棋子", movable.map { it.id to "${it.name} ${it.at}" }, sel.id) { stage.selected = it }
            Btn("移到") { goTo(sel) }
            if (t.isKp) {
                if (sel.prop != null && host != null) Btn("修改物件") { askProp(screen.app, host, sel) }
                if (sel.seatId == null) PlainBtn(if (sel.hidden) "现身" else "隐藏") { act("move_token") { put("token", sel.id); put("hidden", !sel.hidden) } }
                PlainBtn("移除棋子") { act("move_token") { put("token", sel.id); put("remove", true) } }
            }
        }
        if (!stage.auto) PlainBtn("看全图") { stage.auto = true }
        if (t.isKp && host != null) {
            Btn("放置棋子", icon = Icons.Add) { place(host) }
            Btn("放置物件", icon = Icons.Add) { askProp(screen.app, host, null) }
            PlainBtn(if (b.map.dark) "恢复明亮" else "全图变暗") { act("set_light") { put("dark", !b.map.dark) } }
        }
        host?.let { Maps(it, b) }
    }

    @Composable
    private fun Maps(h: HostTable, b: MapState?) {
        val all = h.session.state.maps.values
        if (all.isNotEmpty()) ChipPick("当前地图", listOf("" to if (b == null) "选择地图" else "收起地图") + all.map { it.map.id to it.map.title }, b?.map?.id.orEmpty()) { id -> act("switch_map") { put("title", id) } }
        PlainBtn("新建地图", icon = Icons.Add, enabled = !screen.busy) { screen.app.open(MapEditorScreen(screen.app, h, null)) }
        if (b != null) Btn("编辑地图", icon = Icons.Edit, enabled = !screen.busy) {
            if (!t.isKp && !screen.app.confirm("可能包含剧透", "编辑时会看到整张地图，包括没探索的区域、暗门和隐藏的敌人。确定要打开吗？", "仍要打开")) return@Btn
            screen.app.open(MapEditorScreen(screen.app, h, h.session.state.board))
        }
    }

    private suspend fun goTo(x: MapToken) {
        var to by mutableStateOf("")
        if (FormScreen(screen.app, "移动${x.name}", "现在在 ${x.at}。填写要去的格子。", "确定") { Field("目标格子", to, placeholder = "例如 C5", max = 4) { to = it } }.ask()) go(x.id, Cell.parse(to))
    }

    private suspend fun place(h: HostTable) {
        var name by mutableStateOf("")
        var at by mutableStateOf("")
        var size by mutableStateOf("1")
        var hidden by mutableStateOf(false)
        val foes = h.session.state.combat?.order.orEmpty().filter { it.seatId == null }.map { it.name }.distinct()
        val ok = FormScreen(screen.app, "放置棋子", if (foes.isEmpty()) "" else "战斗中的敌人：${foes.joinToString("、")}。名字相同时会显示伤势和轮次。", "放置") {
            Field("名字", name, placeholder = "例如：食尸鬼", max = 60) { name = it }
            Field("格子", at, placeholder = "例如 C5", max = 4) { at = it }
            Muted("占地大小（格）")
            Segments((1..4).map { "$it" to "$it×$it" }, size) { size = it }
            CheckRow("先隐藏，玩家看不到", hidden) { hidden = it }
        }.ask()
        if (ok) h.session.act("move_token", buildJsonObject {
            put("token", name)
            put("to", at)
            put("size", size.toInt())
            put("hidden", hidden)
        })
    }

    // ---------- 手势 ----------

    private fun MapState.has(c: Cell) = c.x >= 0 && c.y >= 0 && c.x < map.width && c.y < map.height

    private fun grab(p: Offset): Boolean {
        val b = board ?: return false
        val c = cellAt(p)
        if (!b.has(c)) return false
        from = c
        last = null
        when (mode) {
            "point" -> screen.task { t.point(c.toString()) }
            "move" -> {
                val x = b.tokens.lastOrNull { c in it.cells } ?: return false
                stage.selected = x.id
                drag = x.id.takeIf { mine(x) }
                return drag != null
            }
            else -> move(c)
        }
        return true
    }

    private fun move(c: Cell) {
        val b = board ?: return
        val a = from ?: return
        if (c == last || !b.has(c)) return
        last = c
        val grid = b.grid()
        when (mode) {
            "move" -> {
                val x = drag?.let(b::token) ?: return
                stage.route = if (c == x.at) null else try {
                    val s = screen.view.state
                    val path = MapActions.planMove(s, b, x, c, !t.isKp).second
                    val left = MapRules.left(x, x.seatId?.let(s::seat)?.character, b.map, s.combat)
                    Route(x.at, path.cells, MapRules.length(b.map, path.cost) + if (left == null) "" else "，剩 ${maxOf(0, left - path.cost)} 格", left == null || path.cost <= left)
                } catch (_: CocException) {
                    Route(x.at, listOf(c), if (t.isKp) "走不到，松手直接放下" else "走不到", t.isKp)
                }
            }
            "measure" -> {
                val sees = grid.sees(a, c)
                stage.route = Route(a, listOf(c), MapRules.length(b.map, MapGrid.distance(a, c)) + if (sees) "" else "，视线被挡", sees)
            }
            "area" -> try {
                val cells = grid.area(shape, if (shape == "circle" || shape == "square") c else a, length, c).toSet()
                stage.highlight = cells
                found = "范围共 ${cells.size} 格：${b.tokens.filter { x -> x.cells.any { it in cells } }.joinToString("、") { it.name }.ifEmpty { "没有棋子" }}"
            } catch (_: CocException) {
                stage.highlight = emptySet()
            }
            "fog" -> stage.box = a to c
        }
    }

    private fun drop(c: Cell) {
        val box = stage.box
        // 测距和范围的结果留在图上，下次操作时再清掉
        if (mode == "measure" || mode == "area") return
        stage.clear()
        if (mode == "fog" && box != null) act("reveal_map") {
            put("from", box.first.toString())
            put("to", box.second.toString())
            put("hide", hide)
        }
        val x = drag?.let { board?.token(it) }
        drag = null
        if (mode == "move" && x != null && last != null && x.at != c) screen.task { go(x.id, c) }
    }

    private suspend fun go(id: String, to: Cell) {
        val b = board ?: return
        if (!t.isKp || host == null) return t.stepToken(id, to.toString())
        // KP 拖到走不到的地方时直接放下；只是移动力不够则提示
        val x = b.token(id)
        val force = x != null && screen.view.state.combat != null && try {
            MapActions.planMove(screen.view.state, b, x, to, false)
            false
        } catch (_: CocException) {
            true
        }
        host.session.act("move_token", JsonObject(buildJsonObject {
            put("token", id)
            put("to", to.toString())
            put("force", force)
        }))
    }
}

package com.aicoc.app

import android.graphics.Bitmap
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextMeasurer
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import com.aicoc.core.Desk
import com.aicoc.core.GameEvent
import com.aicoc.core.PinKind
import com.aicoc.core.Seat
import com.aicoc.core.Visibility
import com.aicoc.core.WallEvent
import com.aicoc.core.WallPin
import com.aicoc.core.data.WorldDirectory
import com.aicoc.core.net.WallMsg
import kotlin.math.roundToInt

/** 卡片大小。画布以这个单位计，缩放为 1 时一个单位等于 1 dp。 */
private const val CARD_WIDTH = 190f
private const val CARD_HEIGHT = 120f

private fun rect(x: Float, y: Float) = Rect(Offset(x, y), Size(CARD_WIDTH, CARD_HEIGHT))

private fun kindName(k: PinKind) = when (k) {
    PinKind.Clue -> "线索"
    PinKind.Handout -> "手书"
    PinKind.Person -> "人物"
    PinKind.Place -> "地点"
    PinKind.Note -> "便签"
}

/** 线索墙的缩放位置和正在进行的拖动。 */
class WallStage : ZoomStage(0.1f, 3f) {
    /** 正在拖动的卡和它的临时位置 */
    var moving by mutableStateOf<Pair<String, Offset>?>(null)

    /** 正在拉出的连线 */
    var linking by mutableStateOf<Pair<String, Offset>?>(null)

    override fun clear() {
        moving = null
        linking = null
    }

    fun fit(size: Size, pins: List<WallPin>, density: Float) {
        if (size.width <= 0 || size.height <= 0 || pins.isEmpty()) return
        val box = pins.map { rect(it.x.toFloat(), it.y.toFloat()) }.reduce { a, b -> Rect(minOf(a.left, b.left), minOf(a.top, b.top), maxOf(a.right, b.right), maxOf(a.bottom, b.bottom)) }.inflate(16f)
        scale = minOf(size.width / box.width, size.height / box.height, 1.1f * density)
        origin = Offset(size.width / 2, size.height / 2) - box.center * scale
        auto = true
    }
}

/** 跑团页的“线索墙”，全队共用。每个人只看到自己该看到的卡。 */
class WallPanel(private val screen: PlayScreen) {
    private val t = screen.t
    private val app = screen.app
    private val stage = WallStage()
    private var mode by mutableStateOf("move")
    private var grabbed = Offset.Zero
    private var wide = false
    private val images = HashMap<String, Bitmap?>()

    private val state get() = screen.view.state
    private val me: String get() = if (t.isKp) Seat.KP else t.mine.firstOrNull().orEmpty()

    /** 几名玩家共用屏幕时，私人内容不直接显示 */
    private val shared get() = !t.isKp && t.mine.size > 1
    private fun hidden(e: WallEvent) = shared && e.vis != Visibility.Public
    private fun label(e: WallEvent): String = if (hidden(e)) "私人内容" else e.pin!!.let { p -> p.title.ifEmpty { if (p.text.length > 14) p.text.take(14) + "…" else p.text } }

    /** 私密的卡由能看到它们的那个本机座位来操作。 */
    private fun seatFor(vararg vis: Visibility) = if (t.isKp) Seat.KP else t.mine.firstOrNull { id -> vis.all { it.canSee(id) } } ?: me

    @Composable
    fun View() {
        val s = state
        val pins = s.pins
        Column(Modifier.fillMaxSize()) {
            if (!t.isSpectator) {
                if (pins.isNotEmpty()) Segments(listOf("move" to "移动", "link" to "连线"), mode, Modifier.padding(12.dp, 8.dp, 12.dp, 0.dp)) { mode = it }
                Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(12.dp, 4.dp), Arrangement.spacedBy(6.dp), Alignment.CenterVertically) {
                    Btn("写便签", icon = Icons.Edit) { write(null) }
                    val sources = sources()
                    if (sources.isNotEmpty()) ChipPick("钉上线索墙", sources, "") { v -> screen.task { pinUp(v) } }
                    if (!stage.auto) PlainBtn("看全图", Look.Text) { stage.auto = true }
                }
            }
            Box(Modifier.weight(1f).fillMaxWidth()) {
                if (pins.isEmpty()) Empty("线索墙还是空的。把线索、人物和便签钉上来，连上线，写下你们的推理。") else Wall(pins, Modifier.fillMaxSize())
            }
            if (pins.isNotEmpty()) {
                Muted(if (mode == "link" && !t.isSpectator) "从一张卡拖到另一张，把它们连起来" else if (t.isSpectator) "双指缩放，拖动可以平移" else "拖动卡片移动。双指缩放，拖空白处平移", Modifier.padding(16.dp, 6.dp, 16.dp, 0.dp))
                Tools(pins)
            }
        }
    }

    private fun sources(): List<Option> {
        val s = state
        val had = s.pins.mapNotNullTo(HashSet()) { it.pin!!.ref }
        val names = s.pins.mapTo(HashSet()) { it.pin!!.title }
        // 共用屏幕时，私人的线索和手书不列出标题
        fun shown(e: GameEvent) = !shared || e.vis == Visibility.Public
        return s.clueList.filter { it.clueId !in had && shown(it) }.map { "Clue:${it.clueId}" to "线索 · ${it.title}" } +
            s.handoutList.filter { it.handoutId !in had && shown(it) }.map { "Handout:${it.handoutId}" to "手书 · ${it.title}" } +
            WorldDirectory.build(if (shared) screen.common else s, t.worldNotes).filter { !it.custom && it.name !in names }.take(60).map { w -> if (w.kind == "npc") "Person:${w.name}" to "人物 · ${w.name}" else "Place:${w.name}" to "地点 · ${w.name}" }
    }

    /** 除了在画布上点选，也可以从列表里选；读屏时用这一行。 */
    @Composable
    private fun Tools(pins: List<WallEvent>) = Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(12.dp, 4.dp, 12.dp, 8.dp), Arrangement.spacedBy(6.dp), Alignment.CenterVertically) {
        if (t.isSpectator) return@Row
        ChipPick("选择卡片", pins.map { it.pin!!.id to "${kindName(it.pin!!.kind)} · ${label(it)}" }, stage.selected.orEmpty()) { stage.selected = it }
        val sel = pins.find { it.pin!!.id == stage.selected } ?: return@Row
        val pin = sel.pin!!
        if (pin.kind != PinKind.Clue && pin.kind != PinKind.Handout) Btn("编辑") { write(sel) }
        Btn("拿下来") { t.wall(seatFor(sel.vis), WallMsg("remove", pin.id)) }
        val linked = state.links.filter { it.link!!.from == pin.id || it.link!!.to == pin.id }
        val ends = linked.flatMapTo(hashSetOf(pin.id)) { listOf(it.link!!.from, it.link!!.to) }
        val others = pins.filter { it.pin!!.id !in ends }
        if (others.isNotEmpty()) ChipPick("连到", others.map { it.pin!!.id to label(it) }, "") { id -> screen.task { link(pin.id, id) } }
        for (l in linked) {
            val other = pins.find { it.pin!!.id == if (l.link!!.from == pin.id) l.link!!.to else l.link!!.from }
            Btn("与“${other?.let(::label).orEmpty()}”的连线") { editLink(l) }
        }
    }

    // ---------- 操作 ----------

    /** 从左上角起找一块没被占的位置。手机上排窄一些，免得缩得太小。 */
    private fun spot(): Pair<Int, Int> {
        val columns = if (wide) 6 else 2
        for (i in 0..Int.MAX_VALUE) {
            val x = i % columns * 220 + 20
            val y = i / columns * 150 + 20
            if (y > Desk.WALL_HEIGHT - 150) break
            val r = rect(x.toFloat(), y.toFloat())
            if (state.pins.none { r.overlaps(rect(it.pin!!.x.toFloat(), it.pin!!.y.toFloat())) }) return x to y
        }
        return 20 to 20
    }

    private suspend fun pinUp(source: String) {
        val kind = PinKind.valueOf(source.substringBefore(':'))
        val value = source.substringAfter(':')
        val (x, y) = spot()
        val vis = when (kind) {
            PinKind.Clue -> state.clueList.find { it.clueId == value }?.vis
            PinKind.Handout -> state.handoutList.find { it.handoutId == value }?.vis
            else -> return t.wall(me, WallMsg("pin", kind = kind, title = value, x = x, y = y))
        }
        t.wall(seatFor(vis ?: Visibility.Public), WallMsg("pin", kind = kind, ref = value, x = x, y = y))
    }

    private suspend fun write(old: WallEvent?) {
        var title by mutableStateOf(old?.pin?.title.orEmpty())
        var text by mutableStateOf(old?.pin?.text.orEmpty())
        var secret by mutableStateOf(false)
        FormScreen(app, if (old == null) "写便签" else "编辑", "", if (old == null) "钉上去" else "保存", submit = {
            if (old != null) t.wall(seatFor(old.vis), WallMsg("edit", old.pin!!.id, title = title, text = text))
            else {
                val (x, y) = spot()
                t.wall(me, WallMsg("pin", kind = PinKind.Note, title = title, text = text, x = x, y = y, secret = secret))
            }
        }) {
            Field("便签标题", title, placeholder = "可以不填", max = 80) { title = it }
            Field("便签内容", text, placeholder = "例如：管家说他整晚没出门，可鞋上有新泥", max = 500, lines = 4) { text = it }
            if (old == null) CheckRow(if (t.isKp) "只有我能看到" else "只有我和 KP 能看到", secret) { secret = it }
        }.ask()
    }

    private suspend fun link(from: String, to: String) {
        var text by mutableStateOf("")
        FormScreen(app, "连线", "", "连起来", submit = {
            // 一端是私密的，就由看得见两端的座位来连
            val vis = state.pins.filter { it.pin!!.id == from || it.pin!!.id == to }.map { it.vis }
            t.wall(seatFor(*vis.toTypedArray()), WallMsg("link", from = from, to = to, text = text))
        }) { Field("推理", text, hint = "可以不填", placeholder = "例如：笔迹相同", max = 200, lines = 2) { text = it } }.ask()
    }

    private suspend fun editLink(l: WallEvent) {
        val old = l.link!!
        var text by mutableStateOf(old.text)
        lateinit var form: FormScreen
        form = FormScreen(app, "连线", "", "保存", submit = { t.wall(seatFor(l.vis), WallMsg("edit", old.id, text = text)) }) {
            Field("推理", text, max = 200, lines = 2) { text = it }
            Btn("去掉这条线", Look.Danger, Icons.Delete) {
                t.wall(seatFor(l.vis), WallMsg("remove", old.id))
                app.close(form)
            }
        }
        form.ask()
    }

    // ---------- 拖动 ----------

    private fun at(p: Offset) = state.pins.lastOrNull { rect(it.pin!!.x.toFloat(), it.pin!!.y.toFloat()).contains(p) }?.pin

    private fun grab(p: Offset): Boolean {
        val c = at(p)
        stage.selected = c?.id
        if (c == null || t.isSpectator) return false
        val corner = Offset(c.x.toFloat(), c.y.toFloat())
        grabbed = p - corner
        if (mode == "link") stage.linking = c.id to p else stage.moving = c.id to corner
        return true
    }

    private fun drag(p: Offset) {
        stage.moving?.let { (id, _) -> stage.moving = id to (p - grabbed).let { Offset(it.x.coerceIn(0f, Desk.WALL_WIDTH.toFloat()), it.y.coerceIn(0f, Desk.WALL_HEIGHT.toFloat())) } }
        stage.linking?.let { (id, _) -> stage.linking = id to p }
    }

    private fun drop(p: Offset) {
        val moving = stage.moving
        val linking = stage.linking
        stage.linking = null
        if (linking != null) {
            val to = at(p)
            if (to != null && to.id != linking.first) screen.task { link(linking.first, to.id) }
        }
        if (moving == null) return
        val e = state.pins.find { it.pin!!.id == moving.first }
        val x = moving.second.x.roundToInt()
        val y = moving.second.y.roundToInt()
        screen.task {
            try {
                if (e != null && (x != e.pin!!.x || y != e.pin!!.y)) t.wall(seatFor(e.vis), WallMsg("move", moving.first, x = x, y = y))
            } finally {
                // 写好之前停在松手的地方，不来回跳
                if (stage.moving === moving) stage.moving = null
            }
        }
    }

    // ---------- 绘制 ----------

    @Composable
    private fun Wall(pins: List<WallEvent>, modifier: Modifier) {
        val s = state
        val measure = rememberTextMeasurer(256)
        val scheme = MaterialTheme.colorScheme
        val coc = LocalCoc.current
        val base = MaterialTheme.typography.bodyMedium
        val density = androidx.compose.ui.platform.LocalDensity.current.density
        var size by remember { mutableStateOf(Size.Zero) }
        // 新钉的卡要看得见；用户自己缩放过之后不再打断
        LaunchedEffect(size, pins.size, stage.auto) { if (stage.auto) stage.fit(size, pins.map { it.pin!! }, density) }
        Canvas(modifier.clipToBounds().onSizeChanged {
            size = Size(it.width.toFloat(), it.height.toFloat())
            wide = it.width >= 600 * density
        }.semantics { contentDescription = "线索墙画布" }.zoomable(stage, ::grab, ::drag, ::drop)) {
            if (stage.scale <= 0f) return@Canvas
            fun corner(p: WallPin) = stage.moving?.takeIf { it.first == p.id }?.second ?: Offset(p.x.toFloat(), p.y.toFloat())
            fun center(id: String) = pins.find { it.pin!!.id == id }?.let { rect(corner(it.pin!!).x, corner(it.pin!!).y).center * density }
            // 文字按 1 dp 一个单位排好，再随画布缩放，缩放时不必重排
            withTransform({
                translate(stage.origin.x, stage.origin.y)
                scale(stage.scale / density, stage.scale / density, Offset.Zero)
            }) {
                val pen = 2.5f * density
                val lines = s.links.mapNotNull { l -> center(l.link!!.from)?.let { a -> center(l.link!!.to)?.let { b -> Triple(a, b, if (hidden(l)) "" else l.link!!.text) } } }
                for ((a, b, _) in lines) drawLine(coc.danger, a, b, pen, StrokeCap.Round)
                stage.linking?.let { (id, to) -> center(id)?.let { drawLine(coc.danger, it, to * density, pen, pathEffect = PathEffect.dashPathEffect(floatArrayOf(pen * 3, pen * 2))) } }
                for (e in pins) {
                    val p = e.pin!!
                    val hide = hidden(e)
                    val mark = when (val v = e.vis) {
                        Visibility.Public -> ""
                        Visibility.Kp -> " · 仅 KP"
                        is Visibility.Seats -> " · 仅 ${v.seats.joinToString("、") { s.seat(it)?.displayName ?: it }}"
                    }
                    val hand = if (p.kind == PinKind.Handout) s.handoutList.find { it.handoutId == p.ref } else null
                    val text = when {
                        hide -> "私人内容，请在对话中由本人查看"
                        p.kind == PinKind.Clue -> s.clueList.find { it.clueId == p.ref }?.text.orEmpty()
                        p.kind == PinKind.Handout -> hand?.caption.orEmpty()
                        else -> p.text
                    }
                    val color = when (p.kind) {
                        PinKind.Clue -> coc.mark
                        PinKind.Handout -> scheme.primary
                        PinKind.Person -> coc.good
                        PinKind.Place -> scheme.onSurfaceVariant
                        PinKind.Note -> scheme.outlineVariant
                    }
                    val image = if (hide || hand == null) null else images.getOrPut(hand.handoutId) { decodeAvatar(hand.image) }
                    val selected = stage.selected == p.id
                    val paper = if (p.kind == PinKind.Note) lerp(scheme.surfaceContainerLow, scheme.primary, 0.16f) else scheme.surfaceContainerLow
                    card(corner(p) * density, paper, color, if (selected) scheme.primary else scheme.outlineVariant, selected, kindName(p.kind) + mark, if (hide) "私人内容" else p.title, text, image, scheme.onSurface, scheme.onSurfaceVariant, base, measure)
                }
                // 推理写在卡片之上，两张卡靠得近时也看得见
                for ((a, b, text) in lines) if (text.isNotEmpty()) {
                    val laid = measure.measure(if (text.length > 24) text.take(24) + "…" else text, base.copy(fontSize = (12 * density).toSp(), color = coc.danger), maxLines = 1)
                    val half = Offset(laid.size.width / 2f, laid.size.height / 2f)
                    val mid = (a + b) / 2f
                    val pad = Offset(5 * density, 2 * density)
                    drawRoundRect(scheme.surfaceContainerLow.copy(alpha = 0.9f), mid - half - pad, Size((half.x + pad.x) * 2, (half.y + pad.y) * 2), CornerRadius(4 * density))
                    drawText(laid, topLeft = mid - half)
                }
            }
        }
    }

    private fun DrawScope.card(at: Offset, paper: Color, mark: Color, line: Color, selected: Boolean, kind: String, title: String, text: String, image: Bitmap?, ink: Color, muted: Color, base: TextStyle, measure: TextMeasurer) {
        val size = Size(CARD_WIDTH, CARD_HEIGHT) * density
        val round = CornerRadius(6 * density)
        drawRoundRect(paper, at, size, round)
        drawRoundRect(line, at, size, round, Stroke((if (selected) 3 else 1) * density))
        drawRoundRect(mark, at, Size(5 * density, size.height), CornerRadius(2 * density))
        val left = at.x + 13 * density
        val width = (size.width - 22 * density).toInt()
        var y = at.y + 7 * density
        fun write(s: String, px: Float, color: Color, bold: Boolean, lines: Int) {
            val laid = measure.measure(s, base.copy(fontSize = (px * density).toSp(), lineHeight = (px * 1.35f * density).toSp(), color = color, fontWeight = if (bold) FontWeight.SemiBold else null), TextOverflow.Ellipsis, maxLines = lines, constraints = Constraints(maxWidth = width))
            drawText(laid, topLeft = Offset(left, y))
            y += laid.size.height
        }
        write(kind, 10.5f, muted, false, 1)
        if (title.isNotEmpty()) write(title, 13.5f, ink, true, 2)
        y += 2 * density
        val room = at.y + size.height - 8 * density - y
        if (image != null) {
            val k = minOf(width.toFloat() / image.width, room / image.height)
            drawImage(image.asImageBitmap(), dstOffset = IntOffset(left.roundToInt(), y.roundToInt()), dstSize = IntSize((image.width * k).roundToInt(), (image.height * k).roundToInt()))
        } else if (text.isNotEmpty()) {
            val lines = (room / (12 * 1.35f * density)).toInt()
            if (lines > 0) write(text, 12f, ink, false, lines)
        }
    }
}

package com.aicoc.app

import android.graphics.Bitmap
import android.graphics.Paint
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculateCentroid
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aicoc.core.BattleMap
import com.aicoc.core.Cell
import com.aicoc.core.EdgeKind
import com.aicoc.core.MapState
import com.aicoc.core.MapToken
import com.aicoc.core.PropBlock
import kotlin.math.floor
import kotlin.math.roundToInt

/** 地图上用到的颜色，与 Windows 端的名称对应。 */
enum class Tint { Accent, Danger, Mark, Muted }

/**
 * 棋子怎样画。由使用者按战斗和角色状态算好。
 * @param life 生命比例；不该知道时为空
 */
class TokenLook(val color: Tint, val current: Boolean = false, val down: Boolean = false, val life: Float? = null, val face: Bitmap? = null)

class Route(val from: Cell, val cells: List<Cell>, val text: String, val good: Boolean)

/**
 * 可缩放画布的位置，地图和线索墙共用。
 * @param least 最小与最大缩放，按每单位几个 dp 计
 */
abstract class ZoomStage(private val least: Float, private val most: Float) {
    /** 每单位几个像素，与左上角的位置 */
    var scale by mutableStateOf(0f)
    var origin by mutableStateOf(Offset.Zero)

    /** 用户还没有自己缩放或平移，画布变化时继续显示整张地图 */
    var auto by mutableStateOf(true)
    var selected by mutableStateOf<String?>(null)

    /** 放弃正在进行的操作 */
    abstract fun clear()

    fun zoom(by: Float, at: Offset, density: Float) {
        val next = (scale * by).coerceIn(least * density, most * density)
        origin = at - (at - origin) * (next / scale)
        scale = next
        auto = false
    }

    fun toMap(p: Offset): Offset = (p - origin) / scale
}

/** 地图的缩放位置和正在进行的操作，每格为一个单位。 */
class MapStage : ZoomStage(4f, 120f) {
    var highlight by mutableStateOf<Set<Cell>>(emptySet())
    var route by mutableStateOf<Route?>(null)

    /** 正在画的矩形 */
    var box by mutableStateOf<Pair<Cell, Cell>?>(null)
    var ping by mutableStateOf<Pair<String, Cell>?>(null)

    override fun clear() {
        highlight = emptySet()
        route = null
        box = null
    }

    fun fit(size: Size, m: BattleMap) {
        if (size.width <= 0 || size.height <= 0 || m.width == 0) return
        scale = minOf(size.width / (m.width + 0.6f), size.height / (m.height + 0.6f))
        origin = Offset((size.width - m.width * scale) / 2, (size.height - m.height * scale) / 2)
        auto = true
    }

    /** 格子中心在画布上的位置 */
    fun center(c: Cell): Offset = origin + Offset(c.x + 0.5f, c.y + 0.5f) * scale
}

fun cellAt(p: Offset) = Cell(floor(p.x).toInt(), floor(p.y).toInt())

/**
 * 处理画布的手势。单指操作交给使用者，没有接手时平移；双指缩放和平移。坐标已换算成画布里的单位。
 * @param grab 手指按下并开始操作时调用，返回 true 表示接手
 */
@Composable
fun Modifier.zoomable(stage: ZoomStage, grab: (Offset) -> Boolean, onDrag: (Offset) -> Unit, onDrop: (Offset) -> Unit): Modifier {
    val onGrab by rememberUpdatedState(grab)
    val dragged by rememberUpdatedState(onDrag)
    val dropped by rememberUpdatedState(onDrop)
    return pointerInput(stage) {
        awaitEachGesture {
            val down = awaitFirstDown()
            val start = down.position
            var last = start
            // 先等一等：第二根手指落下说明要缩放，这时不能误画一笔
            var held: Boolean? = null
            var pinch = false
            while (true) {
                val e = awaitPointerEvent()
                val fingers = e.changes.count { it.pressed }
                if (fingers >= 2) {
                    if (held == true) {
                        stage.clear()
                        held = false
                    }
                    pinch = true
                    stage.zoom(e.calculateZoom(), e.calculateCentroid(false).takeIf { it != Offset.Unspecified } ?: last, density)
                    stage.origin += e.calculatePan()
                } else {
                    val c = e.changes.first()
                    last = c.position
                    if (!pinch) {
                        if (held == null && (fingers == 0 || (last - start).getDistance() > viewConfiguration.touchSlop)) held = onGrab(stage.toMap(start))
                        if (held == true && fingers > 0) dragged(stage.toMap(last))
                    }
                    if ((held == false || pinch) && fingers > 0) {
                        stage.origin += e.calculatePan()
                        stage.auto = false
                    }
                }
                e.changes.forEach { if (it.positionChanged()) it.consume() }
                if (fingers == 0) break
            }
            if (held == true && !pinch) dropped(stage.toMap(last))
        }
    }
}

/**
 * 画出地图。坐标以格为单位，可以带小数，用来判断靠近哪条边。
 * @param all 不按玩家视角：没探索的地方只蒙一层，仍看得见内容
 */
@Composable
fun MapView(
    s: MapState, stage: MapStage, label: String, modifier: Modifier = Modifier, all: Boolean = false, look: (MapToken) -> TokenLook = { TokenLook(Tint.Accent) },
    grab: (Offset) -> Boolean = { false }, onDrag: (Offset) -> Unit = {}, onDrop: (Offset) -> Unit = {},
) {
    val sheet = remember { TileSheet() }
    var painted by remember { mutableIntStateOf(0) }
    LaunchedEffect(s.tileHead, s.tiles, s.map.width, s.map.height) { if (sheet.update(s)) painted++ }
    var size by remember { mutableStateOf(Size.Zero) }
    LaunchedEffect(size, s.map.id, s.map.width, s.map.height, stage.auto) { if (stage.auto) stage.fit(size, s.map) }

    val scheme = MaterialTheme.colorScheme
    val coc = LocalCoc.current
    fun tint(t: Tint) = when (t) {
        Tint.Accent -> scheme.primary
        Tint.Danger -> coc.danger
        Tint.Mark -> coc.mark
        Tint.Muted -> scheme.onSurfaceVariant
    }
    val text = remember { Paint(Paint.ANTI_ALIAS_FLAG).apply { textAlign = Paint.Align.CENTER } }

    Canvas(
        modifier.clipToBounds().onSizeChanged { size = Size(it.width.toFloat(), it.height.toFloat()) }.semantics { contentDescription = label }.zoomable(stage, grab, onDrag, onDrop),
    ) {
        val k = stage.scale
        if (k <= 0f) return@Canvas
        val m = s.map
        val o = stage.origin
        fun at(x: Float, y: Float) = Offset(o.x + x * k, o.y + y * k)
        fun rect(c: Cell, side: Int = 1) = Rect(at(c.x.toFloat(), c.y.toFloat()), Size(side * k, side * k))
        val dp = density

        fun sign(t: String, center: Offset, color: Color, size: Float = 12.sp.toPx()) {
            text.textSize = size
            text.color = color.toArgb()
            val w = text.measureText(t)
            drawRoundRect(scheme.surfaceContainerLow.copy(alpha = 0.85f), Offset(center.x - w / 2 - 4 * dp, center.y - size * 0.7f), Size(w + 8 * dp, size * 1.4f), CornerRadius(4 * dp))
            drawContext.canvas.nativeCanvas.drawText(t, center.x, center.y + size * 0.36f, text)
        }

        /** 同一行相邻的格子合成一条画，几千格时才不卡 */
        fun fill(color: Color, has: (Int, Int) -> Boolean) {
            for (y in 0 until m.height) {
                var from = -1
                for (x in 0..m.width) {
                    val on = x < m.width && has(x, y)
                    if (on && from < 0) from = x
                    if (!on && from >= 0) {
                        drawRect(color, at(from.toFloat(), y.toFloat()), Size((x - from) * k, k))
                        from = -1
                    }
                }
            }
        }

        val whole = Size(m.width * k, m.height * k)
        drawRect(scheme.surfaceContainerLow, o, whole)
        painted.let { sheet.bitmap }?.let { b ->
            drawImage(b.asImageBitmap(), dstOffset = IntOffset(o.x.roundToInt(), o.y.roundToInt()), dstSize = IntSize(whole.width.roundToInt(), whole.height.roundToInt()), filterQuality = FilterQuality.Medium)
        }
        val picture = s.tiles.isNotEmpty()
        val line = scheme.outlineVariant.copy(alpha = if (picture) 0.6f else 0.9f)
        for (x in 0..m.width) drawLine(line, at(x.toFloat(), 0f), at(x.toFloat(), m.height.toFloat()), dp)
        for (y in 0..m.height) drawLine(line, at(0f, y.toFloat()), at(m.width.toFloat(), y.toFloat()), dp)
        fill(scheme.onSurface.copy(alpha = if (picture) 0.12f else 0.55f)) { x, y -> m.rows[y][x] == BattleMap.SOLID }
        fill(coc.mark.copy(alpha = if (picture) 0.18f else 0.28f)) { x, y -> m.rows[y][x] == BattleMap.ROUGH }
        val block = scheme.onSurfaceVariant.copy(alpha = if (picture) 0.3f else 0.5f)
        for (y in 0 until m.height) for (x in 0 until m.width) if (m.rows[y][x] == BattleMap.OBSTACLE) {
            drawRoundRect(block, at(x + 0.15f, y + 0.15f), Size(k * 0.7f, k * 0.7f), CornerRadius(k * 0.12f))
        }
        val thick = (k * 0.12f).coerceIn(2 * dp, 6 * dp)
        for (e in m.edges) {
            val a = at(e.x.toFloat(), e.y.toFloat())
            val b = if (e.side == "n") at(e.x + 1f, e.y.toFloat()) else at(e.x.toFloat(), e.y + 1f)
            val door = if (e.secret) coc.danger else coc.mark
            val dots = if (e.secret) PathEffect.dashPathEffect(floatArrayOf(thick, thick)) else null
            when {
                e.kind == EdgeKind.Wall -> drawLine(scheme.onSurface, a, b, thick, StrokeCap.Round)
                e.kind == EdgeKind.Window -> drawLine(scheme.primary, a, b, thick, pathEffect = PathEffect.dashPathEffect(floatArrayOf(k * 0.2f, k * 0.1f)))
                // 开着的门画成向一侧转开
                e.open -> drawLine(door, a, a + (if (e.side == "n") Offset(0.35f, 0.75f) else Offset(0.75f, 0.35f)) * k, thick * 1.4f, pathEffect = dots)
                else -> drawLine(door, a, b, thick * 1.6f, pathEffect = dots)
            }
        }
        // 迷雾：没探索的地方对玩家全黑，对 KP 半透明；探索过但现在看不见的略暗
        val shade = Color(0xFF0C0C10)
        fill(shade.copy(alpha = if (all) 0.5f else 0.92f)) { x, y -> !s.isExplored(Cell(x, y)) }
        fill(shade.copy(alpha = if (all) 0.16f else 0.35f)) { x, y -> Cell(x, y).let { s.isExplored(it) && !s.isVisible(it) } }

        // 太小时不写字，免得糊成一片
        val readable = k >= 18 * dp
        if (readable) {
            for (l in m.labels) sign(l.text, stage.center(Cell(l.x, l.y)), if (l.secret) coc.danger else scheme.onSurface)
            for (a in m.areas) BattleMap.box(a).let { (p, q) -> sign(a.name, at((p.x + q.x + 1) / 2f, p.y.toFloat()) + Offset(0f, 9 * dp), scheme.onSurfaceVariant) }
        }
        for (c in stage.highlight) drawRect(coc.danger.copy(alpha = 0.3f), rect(c).topLeft, Size(k, k))
        stage.box?.let { (a, b) ->
            val (p, q) = BattleMap.corners(a, b)
            val area = Size((q.x - p.x + 1) * k, (q.y - p.y + 1) * k)
            drawRect(scheme.primary.copy(alpha = 0.25f), rect(p).topLeft, area)
            drawRect(scheme.primary, rect(p).topLeft, area, style = Stroke(2 * dp))
        }
        for (t in s.tokens) token(t, look(t), rect(t.at, t.side), ::tint, scheme.surfaceContainerLow, text)
        for (t in s.tokens) {
            val r = rect(t.at, t.side)
            if (stage.selected == t.id) drawRect(scheme.primary, r.topLeft, r.size, style = Stroke(2 * dp, pathEffect = PathEffect.dashPathEffect(floatArrayOf(6 * dp, 4 * dp))))
            if (stage.selected == t.id || k >= 30 * dp) sign(t.name, Offset(r.center.x, r.bottom + 7 * dp), scheme.onSurface, 11.sp.toPx())
        }
        stage.route?.let { r ->
            val color = if (r.good) scheme.primary else coc.danger
            var last = stage.center(r.from)
            for (c in r.cells) {
                val next = stage.center(c)
                drawLine(color, last, next, 4 * dp, StrokeCap.Round)
                last = next
            }
            drawCircle(color, 6 * dp, last)
            // 说明写在手指上方，不被挡住
            text.textSize = 13.sp.toPx()
            val half = text.measureText(r.text) / 2 + 6 * dp
            sign(r.text, Offset(if (half * 2 > this.size.width) this.size.width / 2 else last.x.coerceIn(half, this.size.width - half), (last.y - 44 * dp).coerceAtLeast(14 * dp)), color, 13.sp.toPx())
        }
        stage.ping?.let { (name, c) ->
            val p = stage.center(c)
            for (n in 1..2) drawCircle(coc.danger, maxOf(k, 24 * dp) * 0.6f * n, p, style = Stroke(3 * dp))
            sign(name, p - Offset(0f, maxOf(k, 24 * dp) * 1.2f + 10 * dp), coc.danger)
        }
    }
}

private fun DrawScope.token(t: MapToken, look: TokenLook, r: Rect, tint: (Tint) -> Color, paper: Color, text: Paint) {
    val alpha = if (t.hidden) 0.5f else if (look.down) 0.55f else 1f
    val radius = r.width / 2 * 0.86f
    val color = tint(look.color)
    val pen = (r.width * 0.09f).coerceAtLeast(1.5f * density)
    if (look.current) {
        drawCircle(tint(Tint.Mark).copy(alpha = 0.35f), radius * 1.18f, r.center)
        drawCircle(tint(Tint.Mark), radius * 1.18f, r.center, style = Stroke(pen * 0.7f))
    }
    // 物件画成方块，和人物一眼分得开
    val prop = t.prop
    val corner = r.center - Offset(radius, radius)
    val box = Size(radius * 2, radius * 2)
    val round = CornerRadius(radius * 0.25f)
    if (prop == null) drawCircle(paper, radius, r.center, alpha) else drawRoundRect(paper, corner, box, round, alpha = if (prop.block == PropBlock.None) alpha * 0.7f else alpha)
    val face = look.face
    if (face != null) {
        val ring = Path().apply { addOval(Rect(r.center, radius)) }
        clipPath(ring) {
            drawImage(
                face.asImageBitmap(), dstOffset = IntOffset((r.center.x - radius).roundToInt(), (r.center.y - radius).roundToInt()),
                dstSize = IntSize((radius * 2).roundToInt(), (radius * 2).roundToInt()), alpha = alpha,
            )
        }
    } else {
        text.textSize = radius
        text.color = color.copy(alpha = alpha).toArgb()
        drawContext.canvas.nativeCanvas.drawText(t.name.take(1), r.center.x, r.center.y + radius * 0.36f, text)
    }
    val edge = Stroke(pen, pathEffect = if (t.hidden) PathEffect.dashPathEffect(floatArrayOf(pen * 2, pen * 2)) else null)
    if (prop == null) drawCircle(color, radius, r.center, alpha, edge) else drawRoundRect(color, corner, box, round, edge, alpha)
    if ((t.light ?: 0) > 0) drawCircle(tint(Tint.Mark), radius * 1.12f, r.center, style = Stroke(pen * 0.6f, pathEffect = PathEffect.dashPathEffect(floatArrayOf(pen, pen))))
    if (look.down) {
        val d = radius * 0.6f
        drawLine(tint(Tint.Danger), r.center - Offset(d, d), r.center + Offset(d, d), pen)
        drawLine(tint(Tint.Danger), r.center + Offset(d, -d), r.center + Offset(-d, d), pen)
    }
    look.life?.let { life ->
        val h = (r.height * 0.12f).coerceAtLeast(2 * density)
        val at = Offset(r.left + r.width * 0.1f, r.bottom - h)
        drawRect(Color(0x8C0C0C10), at, Size(r.width * 0.8f, h))
        drawRect(if (life > 0.5f) Color(0xFF4E9A55) else tint(Tint.Danger), at, Size(r.width * 0.8f * life.coerceIn(0f, 1f), h))
    }
}

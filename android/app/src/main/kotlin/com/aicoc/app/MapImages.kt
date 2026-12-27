package com.aicoc.app

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.util.Base64
import com.aicoc.core.Cell
import com.aicoc.core.MapState
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream

/** 底图的切片、拼合与坐标网格。 */
object MapImages {
    private const val MAX_SOURCE = 3000

    /** 底图编码后的总长度上限。太大时存档和联机都会变慢 */
    private const val MAX_TOTAL = 2_000_000

    fun load(data: ByteArray): Bitmap = decodeImage(data) { w, h -> maxOf(w, h) / MAX_SOURCE }

    private fun jpeg(b: Bitmap, quality: Int) = ByteArrayOutputStream().also { b.compress(Bitmap.CompressFormat.JPEG, quality, it) }.toByteArray()
    private fun b64(data: ByteArray, from: Int = 0, to: Int = data.size) = Base64.encodeToString(data, from, to - from, Base64.NO_WRAP)

    /** 按格切成小图，总量超过上限时缩小每格的图。 */
    fun cut(src: Bitmap, columns: Int, rows: Int): Pair<String, Map<String, String>> {
        var side = (src.width / columns).coerceIn(16, 48)
        while (true) {
            val made = cut(src, columns, rows, side)
            if (side <= 12 || made.second.values.sumOf { it.length } <= MAX_TOTAL) return made
            side = side * 3 / 4
        }
    }

    /** 各小图开头相同的部分只存一次。 */
    private fun cut(src: Bitmap, columns: Int, rows: Int, side: Int): Pair<String, Map<String, String>> {
        val whole = Bitmap.createBitmap(side * columns, side * rows, Bitmap.Config.ARGB_8888)
        Canvas(whole).apply {
            drawColor(Color.WHITE)
            drawBitmap(src, null, Rect(0, 0, whole.width, whole.height), Paint(Paint.FILTER_BITMAP_FLAG))
        }
        val all = LinkedHashMap<String, ByteArray>()
        for (y in 0 until rows) for (x in 0 until columns) all[Cell(x, y).toString()] = jpeg(Bitmap.createBitmap(whole, x * side, y * side, side, side), 75)
        val first = all.values.first()
        // 三个字节一组才能直接拼接 base64
        val same = all.values.minOf { t ->
            var i = 0
            while (i < t.size && i < first.size && t[i] == first[i]) i++
            i
        } / 3 * 3
        return b64(first, 0, same) to all.mapValues { b64(it.value, same) }
    }

    /** 在图上叠加坐标网格，供模型读图。长边不超过 1568 像素。 */
    fun withGrid(image: Bitmap, columns: Int, rows: Int): String {
        val side = (1520 / maxOf(columns, rows)).coerceIn(24, 80)
        val edge = 24
        val out = Bitmap.createBitmap(edge + side * columns, edge + side * rows, Bitmap.Config.ARGB_8888)
        Canvas(out).apply {
            drawColor(Color.WHITE)
            drawBitmap(image, null, Rect(edge, edge, out.width, out.height), Paint(Paint.FILTER_BITMAP_FLAG))
            val line = Paint().apply {
                color = Color.argb(150, 255, 0, 80)
                strokeWidth = 1f
            }
            for (x in 0..columns) drawLine((edge + x * side).toFloat(), 0f, (edge + x * side).toFloat(), out.height.toFloat(), line)
            for (y in 0..rows) drawLine(0f, (edge + y * side).toFloat(), out.width.toFloat(), (edge + y * side).toFloat(), line)
            val text = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = Color.BLACK
                textSize = 14f
                textAlign = Paint.Align.CENTER
            }
            for (x in 0 until columns) drawText(Cell(x, 0).toString().dropLast(1), edge + (x + 0.5f) * side, 17f, text)
            for (y in 0 until rows) drawText("${y + 1}", edge / 2f, edge + (y + 0.5f) * side + 5f, text)
        }
        return "data:image/jpeg;base64,${b64(jpeg(out, 85))}"
    }

    /** 当前地图带坐标的底图，没有底图时为空。 */
    suspend fun picture(s: MapState): String? = if (s.tiles.isEmpty()) null else withContext(Dispatchers.Default) {
        TileSheet().run {
            update(s)
            bitmap?.let { withGrid(it, s.map.width, s.map.height) }
        }
    }
}

/** 把小图拼成一整张来画，几千格时才不会卡。新揭开的和换过图的格子补画上去，不重新拼。 */
class TileSheet {
    private val lock = Mutex()
    private var head = ""
    private var size = 0 to 0
    private val drawn = HashMap<String, String>()
    var bitmap: Bitmap? = null
        private set

    /** @return 是否有变化 */
    suspend fun update(s: MapState): Boolean = lock.withLock {
        withContext(Dispatchers.Default) {
            val now = s.map.width to s.map.height
            var changed = false
            if (s.tileHead != head || now != size || drawn.keys.any { it !in s.tiles }) {
                head = s.tileHead
                size = now
                drawn.clear()
                changed = bitmap != null
                bitmap = null
            }
            val fresh = s.tiles.filter { (k, v) -> drawn[k] != v }
            if (fresh.isEmpty()) return@withContext changed
            // 每格最多 48 像素；地图大时缩小，整张不超过 1920
            val side = minOf(48, 1920 / maxOf(now.first, now.second))
            val sheet = bitmap ?: Bitmap.createBitmap(side * now.first, side * now.second, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(sheet)
            val paint = Paint(Paint.FILTER_BITMAP_FLAG)
            for ((key, rest) in fresh) {
                drawn[key] = rest
                val c = Cell.parse(key)
                val t = try {
                    Base64.decode(head + rest, Base64.DEFAULT).let { BitmapFactory.decodeByteArray(it, 0, it.size) }
                } catch (_: IllegalArgumentException) {
                    null
                } ?: continue
                canvas.drawBitmap(t, null, Rect(c.x * side, c.y * side, (c.x + 1) * side, (c.y + 1) * side), paint)
            }
            bitmap = sheet
            true
        }
    }
}

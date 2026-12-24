package com.aicoc.app

import android.content.Context
import android.graphics.Typeface
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.Typography
import androidx.compose.runtime.Composable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextAlign
import com.aicoc.core.CocException
import com.aicoc.core.FontFile
import java.io.File
import java.io.IOException

/** 玩家自选的字体：系统自带的两种，加上自己导入的字体文件。 */
object Fonts {
    private const val FILE = "file:"
    val system: List<Option> = listOf("sans" to "系统黑体", "serif" to "系统衬线体（宋体）")

    private fun dir(c: Context) = File(c.filesDir, "fonts")

    /** 已导入的字体，写法与设置里保存的一致。 */
    fun imported(c: Context): List<Option> = dir(c).listFiles { f -> f.isFile }.orEmpty().sortedBy { it.name }.map { "$FILE${it.name}" to it.nameWithoutExtension }

    /** 设置里的字体。文件已不在或系统读不了时返回 null，由调用者换成默认字体。 */
    fun family(c: Context, id: String): FontFamily? = when {
        id == "sans" -> FontFamily.SansSerif
        id == "serif" -> FontFamily.Serif
        id.startsWith(FILE) -> file(c, id).takeIf(::works)?.let { FontFamily(Font(it)) }
        else -> null
    }

    private fun file(c: Context, id: String) = File(dir(c), File(id.removePrefix(FILE)).name)

    private fun works(f: File) = f.isFile && try {
        Typeface.Builder(f).build() != null
    } catch (_: RuntimeException) {
        false
    }

    /** @return 设置里使用的写法 */
    fun add(c: Context, fileName: String, data: ByteArray): String {
        val name = FontFile.name(data) ?: throw CocException("这不是可用的字体文件。支持 ttf、otf 和 ttc")
        val clean = name.ifEmpty { fileName.substringBeforeLast('.') }.replace(Regex("[\\\\/:*?\"<>|\\p{Cntrl}]"), " ").trim().trim('.').take(40).ifEmpty { "字体" }
        val dir = dir(c).apply { mkdirs() }
        // 已有的文件可能正在使用，不能覆盖：内容相同就直接用，否则另取名字
        val target = generateSequence(1) { it + 1 }.map { File(dir, if (it == 1) "$clean.ttf" else "$clean $it.ttf") }
            .first { !it.exists() || it.length() == data.size.toLong() && it.readBytes().contentEquals(data) }
        if (target.exists()) return FILE + target.name
        try {
            target.writeBytes(data)
        } catch (_: IOException) {
            target.delete()
            throw CocException("保存字体失败，可能是空间不足")
        }
        if (!works(target)) {
            target.delete()
            throw CocException("系统读不了这个字体文件")
        }
        return FILE + target.name
    }

    fun remove(c: Context, id: String) {
        file(c, id).delete()
    }
}

/** 故事内容的字体。为 null 时与界面相同。 */
val LocalStory = staticCompositionLocalOf<FontFamily?> { null }

@Composable
fun TextStyle.story(): TextStyle = LocalStory.current?.let { copy(fontFamily = it) } ?: this

/** 故事内容：线索、背景、模组正文等。 */
@Composable
fun Story(text: String, modifier: Modifier = Modifier, style: TextStyle = MaterialTheme.typography.bodyLarge, align: TextAlign? = null) = Text(text, modifier, textAlign = align, style = style.story())

/** @param ui 玩家选的界面字体，用于全部文字 @param head 没有选时，主题给标题用的字体 */
fun typography(ui: FontFamily?, head: FontFamily?): Typography {
    val t = Typography()
    fun TextStyle.h() = (ui ?: head)?.let { copy(fontFamily = it) } ?: this
    fun TextStyle.b() = ui?.let { copy(fontFamily = it) } ?: this
    return t.copy(
        displayLarge = t.displayLarge.b(), displayMedium = t.displayMedium.b(), displaySmall = t.displaySmall.b(),
        headlineLarge = t.headlineLarge.h(), headlineMedium = t.headlineMedium.h(), headlineSmall = t.headlineSmall.h(),
        titleLarge = t.titleLarge.h(), titleMedium = t.titleMedium.h(), titleSmall = t.titleSmall.b(),
        bodyLarge = t.bodyLarge.b(), bodyMedium = t.bodyMedium.b(), bodySmall = t.bodySmall.b(),
        labelLarge = t.labelLarge.b(), labelMedium = t.labelMedium.b(), labelSmall = t.labelSmall.b(),
        displayLargeEmphasized = t.displayLargeEmphasized.b(), displayMediumEmphasized = t.displayMediumEmphasized.b(), displaySmallEmphasized = t.displaySmallEmphasized.b(),
        headlineLargeEmphasized = t.headlineLargeEmphasized.b(), headlineMediumEmphasized = t.headlineMediumEmphasized.b(), headlineSmallEmphasized = t.headlineSmallEmphasized.b(),
        titleLargeEmphasized = t.titleLargeEmphasized.h(), titleMediumEmphasized = t.titleMediumEmphasized.h(), titleSmallEmphasized = t.titleSmallEmphasized.b(),
        bodyLargeEmphasized = t.bodyLargeEmphasized.b(), bodyMediumEmphasized = t.bodyMediumEmphasized.b(), bodySmallEmphasized = t.bodySmallEmphasized.b(),
        labelLargeEmphasized = t.labelLargeEmphasized.b(), labelMediumEmphasized = t.labelMediumEmphasized.b(), labelSmallEmphasized = t.labelSmallEmphasized.b(),
    )
}

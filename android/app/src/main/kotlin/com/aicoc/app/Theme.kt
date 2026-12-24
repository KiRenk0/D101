package com.aicoc.app

import android.os.Build
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.MaterialExpressiveTheme
import androidx.compose.material3.MotionScheme

import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.material3.dynamicLightColorScheme
import androidx.compose.material3.expressiveLightColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.remember
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity

import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.Density
import com.aicoc.core.play.Prefs
import com.aicoc.core.play.ThemeMode
import com.aicoc.core.play.ThemeName

/** 三套主题的配色与 Windows 端一致；控件、形状和动效都用 Material 3 Expressive。 */
private class Palette(bg: Long, panel: Long, panel2: Long, ink: Long, muted: Long, line: Long, accent: Long, danger: Long, good: Long, mark: Long) {
    val bg = Color(bg)
    val panel = Color(panel)
    val panel2 = Color(panel2)
    val ink = Color(ink)
    val muted = Color(muted)
    val line = Color(line)
    val accent = Color(accent)
    val danger = Color(danger)
    val good = Color(good)
    val mark = Color(mark)
}

private val archiveLight = Palette(0xFFE6DAC0, 0xFFF8F2E4, 0xFFEDE2CA, 0xFF2A2520, 0xFF665943, 0xFFCDBD98, 0xFF1F4A52, 0xFF9B2A1F, 0xFF35603A, 0xFF9B2A1F)
private val archiveDark = Palette(0xFF1B1713, 0xFF2A241D, 0xFF352D23, 0xFFE6D9BD, 0xFFB0A284, 0xFF55483A, 0xFF86B3B5, 0xFFE58273, 0xFF8FB887, 0xFFE58273)
private val mythos = Palette(0xFF07100E, 0xFF0F1C18, 0xFF172822, 0xFFCBDBD0, 0xFF8CA699, 0xFF2A463D, 0xFF6FC29A, 0xFFE07A6B, 0xFF8ED08A, 0xFFB8D46A)

/** Material 配色里没有的语义色。 */
@Immutable
class CocColors(val good: Color, val danger: Color, val mark: Color, val tilt: Boolean)

val LocalCoc = staticCompositionLocalOf { CocColors(Color.Green, Color.Red, Color.Red, false) }

private fun on(c: Color) = if (c.luminance() > 0.35f) Color(0xFF14110D) else Color.White

private fun scheme(p: Palette, dark: Boolean): ColorScheme = (if (dark) darkColorScheme() else lightColorScheme()).copy(
    primary = p.accent, onPrimary = on(p.accent), primaryContainer = lerp(p.panel, p.accent, 0.22f), onPrimaryContainer = p.ink,
    secondary = p.muted, onSecondary = on(p.muted), secondaryContainer = lerp(p.panel2, p.accent, 0.2f), onSecondaryContainer = p.ink,
    tertiary = p.mark, onTertiary = on(p.mark), tertiaryContainer = lerp(p.panel, p.mark, 0.18f), onTertiaryContainer = p.ink,
    background = p.bg, onBackground = p.ink, surface = p.bg, onSurface = p.ink, surfaceVariant = p.panel2, onSurfaceVariant = p.muted, surfaceTint = p.accent,
    surfaceDim = p.bg, surfaceBright = p.panel, surfaceContainerLowest = p.panel, surfaceContainerLow = p.panel, surfaceContainer = p.panel,
    surfaceContainerHigh = p.panel2, surfaceContainerHighest = lerp(p.panel2, p.ink, 0.06f),
    outline = lerp(p.line, p.muted, 0.6f), outlineVariant = p.line, inverseSurface = p.ink, inverseOnSurface = p.bg, inversePrimary = lerp(p.accent, p.bg, 0.5f),
    error = p.danger, onError = on(p.danger), errorContainer = lerp(p.panel, p.danger, 0.18f), onErrorContainer = p.ink,
)


@Composable
fun isDark(p: Prefs): Boolean = p.theme == ThemeName.Mythos || p.mode == ThemeMode.Dark || (p.mode == ThemeMode.Auto && isSystemInDarkTheme())

@Composable
fun CocTheme(prefs: Prefs, content: @Composable () -> Unit) {
    val dark = isDark(prefs)
    val context = LocalContext.current
    val palette = when (prefs.theme) {
        ThemeName.Archive -> if (dark) archiveDark else archiveLight
        ThemeName.Mythos -> mythos
        ThemeName.Plain -> null
    }
    val colors = remember(palette, dark) {
        when {
            palette != null -> scheme(palette, dark)
            Build.VERSION.SDK_INT >= 31 -> if (dark) dynamicDarkColorScheme(context) else dynamicLightColorScheme(context)
            else -> if (dark) darkColorScheme() else expressiveLightColorScheme()
        }
    }
    val extra = remember(palette, colors) {
        if (palette != null) CocColors(palette.good, palette.danger, palette.mark, prefs.theme == ThemeName.Archive)
        else CocColors(if (dark) Color(0xFF8BD48A) else Color(0xFF2E6B33), colors.error, colors.primary, false)
    }
    // 手机没有仿宋和楷体，档案与克苏鲁主题的标题默认用系统衬线体（思源宋体）
    val ui = remember(prefs.uiFont) { Fonts.family(context, prefs.uiFont) }
    val type = remember(palette == null, ui) { typography(ui, if (palette == null) null else FontFamily.Serif) }
    val story = remember(prefs.textFont) { Fonts.family(context, prefs.textFont) }
    val d = LocalDensity.current
    CompositionLocalProvider(LocalCoc provides extra, LocalStory provides story, LocalDensity provides Density(d.density * prefs.scale.toFloat(), d.fontScale)) {
        MaterialExpressiveTheme(colorScheme = colors, typography = type, motionScheme = MotionScheme.expressive(), content = content)
    }
}

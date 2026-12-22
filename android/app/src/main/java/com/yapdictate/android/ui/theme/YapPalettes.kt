package com.yapdictate.android.ui.theme

import android.content.Context
import android.os.Build
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.material3.dynamicLightColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.lerp
import com.yapdictate.android.core.YapLook
import com.yapdictate.android.core.YapThemeMode
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.pow
import kotlin.math.sin

/**
 * The one place Yap's colours come from: the app, the keyboard and the widgets all call this, so
 * they can't drift apart.
 */
fun yapColorScheme(context: Context, look: YapLook, dark: Boolean): ColorScheme {
    val scheme = when {
        look.mode == YapThemeMode.DYNAMIC && Build.VERSION.SDK_INT >= 31 ->
            if (dark) dynamicDarkColorScheme(context) else dynamicLightColorScheme(context)
        else -> fixedScheme(look.mode, dark)
    }
    return if (dark && look.trueBlack) scheme.onTrueBlack() else scheme
}

/** Every theme that doesn't depend on the wallpaper. */
internal fun fixedScheme(mode: YapThemeMode, dark: Boolean): ColorScheme {
    val hues = palettes[mode] ?: return if (dark) SignatureDark else SignatureLight
    return schemes.getOrPut(mode to dark) { if (dark) hues.dark() else hues.light() }
}

private val schemes = HashMap<Pair<YapThemeMode, Boolean>, ColorScheme>()

/**
 * Pure black behind everything, so those AMOLED pixels switch off. Cards and keys keep a trace of
 * the theme's tint, just darker, so they still read as separate from the black.
 */
internal fun ColorScheme.onTrueBlack(): ColorScheme {
    fun dim(c: Color, keep: Float) = lerp(Color.Black, c, keep)
    return copy(
        background = Color.Black,
        surface = Color.Black,
        surfaceDim = Color.Black,
        surfaceContainerLowest = Color.Black,
        // The keyboard's backdrop and the app's bottom bar.
        surfaceContainer = Color.Black,
        surfaceContainerLow = dim(surfaceContainerLow, 0.9f),
        surfaceContainerHigh = dim(surfaceContainerHigh, 0.88f),
        surfaceContainerHighest = dim(surfaceContainerHighest, 0.9f),
        surfaceBright = dim(surfaceBright, 0.85f),
    )
}

/** A theme described by its hues (degrees in OKLCH) and how colourful it is. */
private class Hues(
    val main: Double,
    val chroma: Double,
    val accent: Double,
    val accentChroma: Double = 0.10,
    val neutral: Double = 0.012,
    val mainDark: Double = 0.77,
    val mainLight: Double = 0.50,
) {
    fun dark() = darkColorScheme(
        primary = oklch(mainDark, chroma, main),
        onPrimary = oklch(0.20, chroma * 0.4, main),
        primaryContainer = oklch(0.34, chroma * 0.55, main),
        onPrimaryContainer = oklch(0.93, chroma * 0.3, main),
        secondary = oklch(0.83, chroma * 0.3, main),
        onSecondary = oklch(0.28, chroma * 0.25, main),
        secondaryContainer = oklch(0.33, chroma * 0.22, main),
        onSecondaryContainer = oklch(0.92, chroma * 0.15, main),
        tertiary = oklch(0.83, accentChroma, accent),
        onTertiary = oklch(0.28, accentChroma * 0.6, accent),
        tertiaryContainer = oklch(0.36, accentChroma * 0.7, accent),
        onTertiaryContainer = oklch(0.93, accentChroma * 0.5, accent),
        background = oklch(0.165, neutral, main),
        onBackground = oklch(0.93, neutral, main),
        surface = oklch(0.165, neutral, main),
        onSurface = oklch(0.93, neutral, main),
        surfaceVariant = oklch(0.37, neutral * 1.6, main),
        onSurfaceVariant = oklch(0.81, neutral * 1.8, main),
        surfaceDim = oklch(0.165, neutral, main),
        surfaceBright = oklch(0.34, neutral * 1.4, main),
        surfaceContainerLowest = oklch(0.13, neutral, main),
        surfaceContainerLow = oklch(0.20, neutral * 1.1, main),
        surfaceContainer = oklch(0.225, neutral * 1.2, main),
        surfaceContainerHigh = oklch(0.265, neutral * 1.3, main),
        surfaceContainerHighest = oklch(0.305, neutral * 1.4, main),
        outline = oklch(0.66, neutral * 1.8, main),
        outlineVariant = oklch(0.38, neutral * 1.8, main),
        error = Color(0xFFFFB4AB),
        onError = Color(0xFF690005),
    )

    fun light() = lightColorScheme(
        primary = oklch(mainLight, chroma, main),
        onPrimary = Color.White,
        primaryContainer = oklch(0.91, chroma * 0.35, main),
        onPrimaryContainer = oklch(0.27, chroma * 0.5, main),
        secondary = oklch(0.48, chroma * 0.3, main),
        onSecondary = Color.White,
        secondaryContainer = oklch(0.92, chroma * 0.18, main),
        onSecondaryContainer = oklch(0.27, chroma * 0.2, main),
        tertiary = oklch(0.48, accentChroma, accent),
        onTertiary = Color.White,
        tertiaryContainer = oklch(0.92, accentChroma * 0.5, accent),
        onTertiaryContainer = oklch(0.27, accentChroma * 0.6, accent),
        background = oklch(0.985, neutral * 0.4, main),
        onBackground = oklch(0.22, neutral, main),
        surface = oklch(0.985, neutral * 0.4, main),
        onSurface = oklch(0.22, neutral, main),
        surfaceVariant = oklch(0.90, neutral * 1.2, main),
        onSurfaceVariant = oklch(0.40, neutral * 1.6, main),
        surfaceDim = oklch(0.89, neutral * 0.8, main),
        surfaceBright = oklch(0.985, neutral * 0.4, main),
        surfaceContainerLowest = Color.White,
        surfaceContainerLow = oklch(0.968, neutral * 0.6, main),
        surfaceContainer = oklch(0.952, neutral * 0.8, main),
        surfaceContainerHigh = oklch(0.932, neutral, main),
        surfaceContainerHighest = oklch(0.912, neutral * 1.1, main),
        outline = oklch(0.58, neutral * 1.8, main),
        outlineVariant = oklch(0.84, neutral * 1.4, main),
    )
}

private val palettes = mapOf(
    YapThemeMode.OCEAN to Hues(main = 245.0, chroma = 0.14, accent = 190.0),
    YapThemeMode.MINT to Hues(main = 165.0, chroma = 0.14, accent = 230.0, mainDark = 0.80),
    YapThemeMode.GRAPE to Hues(main = 300.0, chroma = 0.16, accent = 350.0),
    YapThemeMode.ROSE to Hues(main = 5.0, chroma = 0.17, accent = 60.0),
    YapThemeMode.CITRUS to Hues(main = 105.0, chroma = 0.16, accent = 145.0, mainDark = 0.87),
    YapThemeMode.MONO to Hues(main = 0.0, chroma = 0.0, accent = 0.0, accentChroma = 0.0, neutral = 0.0, mainDark = 0.95, mainLight = 0.25),
)

/** OKLCH to sRGB, easing off the chroma until the colour fits the screen's gamut. */
internal fun oklch(l: Double, chroma: Double, hueDegrees: Double): Color {
    val h = hueDegrees * PI / 180
    var c = chroma
    while (true) {
        val a = c * cos(h)
        val b = c * sin(h)
        val lc = (l + 0.3963377774 * a + 0.2158037573 * b).pow(3)
        val mc = (l - 0.1055613458 * a - 0.0638541728 * b).pow(3)
        val sc = (l - 0.0894841775 * a - 1.2914855480 * b).pow(3)
        val r = 4.0767416621 * lc - 3.3077115913 * mc + 0.2309699292 * sc
        val g = -1.2684380046 * lc + 2.6097574011 * mc - 0.3413193965 * sc
        val bl = -0.0041960863 * lc - 0.7034186147 * mc + 1.7076147010 * sc
        val fits = listOf(r, g, bl).all { it in -0.0005..1.0005 }
        if (fits || c <= 0.0) return Color(gamma(r), gamma(g), gamma(bl))
        c = (c - 0.004).coerceAtLeast(0.0)
    }
}

private fun gamma(x: Double): Float {
    val v = x.coerceIn(0.0, 1.0)
    return (if (v <= 0.0031308) 12.92 * v else 1.055 * v.pow(1 / 2.4) - 0.055).toFloat().coerceIn(0f, 1f)
}

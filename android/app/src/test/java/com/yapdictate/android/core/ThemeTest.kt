package com.yapdictate.android.core

import androidx.compose.material3.ColorScheme
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import com.yapdictate.android.ui.theme.fixedScheme
import com.yapdictate.android.ui.theme.onTrueBlack
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class ThemeTest {
    private fun contrast(a: Color, b: Color): Float {
        val x = a.luminance() + 0.05f; val y = b.luminance() + 0.05f
        return maxOf(x, y) / minOf(x, y)
    }

    private val all: List<Pair<String, ColorScheme>> = YapThemeMode.entries.filter { it != YapThemeMode.DYNAMIC }.flatMap { m ->
        listOf("$m light" to fixedScheme(m, false), "$m dark" to fixedScheme(m, true), "$m black" to fixedScheme(m, true).onTrueBlack())
    }

    /** Text people read on the app, keys and widgets, in every theme. */
    @Test fun everyThemeIsReadable() {
        val bad = all.flatMap { (name, c) ->
            listOf(
                Triple("onSurface/surface", c.onSurface, c.surface),
                Triple("key label", c.onSurface, c.surfaceContainerHighest),
                Triple("onSurfaceVariant/card", c.onSurfaceVariant, c.surfaceContainerHigh),
                Triple("onSurfaceVariant/surface", c.onSurfaceVariant, c.surface),
                Triple("primary button", c.onPrimary, c.primary),
                Triple("pill widget", c.onPrimaryContainer, c.primaryContainer),
                Triple("widget card", c.onSecondaryContainer, c.secondaryContainer),
                Triple("widget catch-up", c.onTertiaryContainer, c.tertiaryContainer),
            ).filter { contrast(it.second, it.third) < 4.5f }.map { "$name ${it.first} ${"%.1f".format(contrast(it.second, it.third))}" } +
                listOf("accent" to c.primary).filter { contrast(it.second, c.surface) < 3f }.map { "$name accent ${contrast(it.second, c.surface)}" }
        }
        assertTrue("hard to read: $bad", bad.isEmpty())
    }

    @Test fun trueBlackIsExactlyBlackWithKeysStillVisible() {
        all.filter { it.first.endsWith("black") }.forEach { (name, c) ->
            listOf(c.background, c.surface, c.surfaceContainer, c.surfaceContainerLowest).forEach { assertEquals(name, Color.Black, it) }
            assertTrue("$name keys vanish", contrast(c.surfaceContainerHighest, Color.Black) >= 1.25f)
            assertTrue("$name cards vanish", contrast(c.surfaceContainerLow, Color.Black) >= 1.08f)
        }
    }

    @Test fun trueBlackKeepsYourColours() {
        val normal = fixedScheme(YapThemeMode.YAP_ORANGE, true)
        val black = normal.onTrueBlack()
        assertEquals(normal.primary, black.primary)
        assertEquals(normal.primaryContainer, black.primaryContainer)
        assertEquals(Color(0xFFFF7A42), black.primary)
    }

    @Test fun existingSettingsKeepTheirThemeAndUnknownOnesDontWipeEverything() {
        val json = Json { ignoreUnknownKeys = true; coerceInputValues = true }
        val old = json.decodeFromString<YapSettings>("""{"themeMode":"YAP_ORANGE","ownerName":"Sam"}""")
        assertEquals(YapLook(YapThemeMode.YAP_ORANGE), old.look)
        val future = json.decodeFromString<YapSettings>("""{"themeMode":"PLAID","ownerName":"Sam"}""")
        assertEquals("Sam", future.ownerName)
    }
}

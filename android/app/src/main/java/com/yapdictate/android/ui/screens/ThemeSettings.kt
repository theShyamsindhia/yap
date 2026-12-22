package com.yapdictate.android.ui.screens

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material3.ButtonGroupDefaults
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.ExperimentalMaterial3ExpressiveApi
import androidx.compose.material3.Icon
import androidx.compose.material3.ListItem
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.MaterialShapes
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.ToggleButton
import androidx.compose.material3.toShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import com.yapdictate.android.MainActivity
import com.yapdictate.android.core.YapBrightness
import com.yapdictate.android.core.YapThemeMode
import com.yapdictate.android.ui.theme.isDark
import com.yapdictate.android.ui.theme.yapColorScheme
import com.yapdictate.android.yap

/** Settings → Themes. Each card is drawn in the theme it stands for. */
@OptIn(ExperimentalMaterial3ExpressiveApi::class)
@Composable
fun ThemeSettings(activity: MainActivity) {
    val app = activity.yap
    val repo = app.repository
    val settings by repo.settings.collectAsState()
    val look = settings.look
    val dark = look.isDark()
    val context = LocalContext.current

    YapThemeMode.entries.chunked(2).forEach { pair ->
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            pair.forEach { mode ->
                val scheme = remember(mode, look.trueBlack, dark) { yapColorScheme(context, look.copy(mode = mode), dark) }
                ThemeCard(mode.label, scheme, selected = look.mode == mode, modifier = Modifier.weight(1f)) {
                    app.haptics.lightClick()
                    repo.updateSettings { it.copy(themeMode = mode) }
                }
            }
            if (pair.size == 1) Spacer(Modifier.weight(1f))
        }
    }

    Surface(shape = RoundedCornerShape(32.dp), color = MaterialTheme.colorScheme.surfaceContainerLow) {
        Column(Modifier.fillMaxWidth().padding(vertical = 12.dp)) {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
                horizontalArrangement = Arrangement.spacedBy(ButtonGroupDefaults.ConnectedSpaceBetween)
            ) {
                YapBrightness.entries.forEachIndexed { i, b ->
                    ToggleButton(
                        checked = look.brightness == b,
                        onCheckedChange = {
                            app.haptics.lightClick()
                            repo.updateSettings { it.copy(brightness = b) }
                        },
                        shapes = when (i) {
                            0 -> ButtonGroupDefaults.connectedLeadingButtonShapes()
                            YapBrightness.entries.lastIndex -> ButtonGroupDefaults.connectedTrailingButtonShapes()
                            else -> ButtonGroupDefaults.connectedMiddleButtonShapes()
                        },
                        modifier = Modifier.weight(1f)
                    ) { Text(b.label) }
                }
            }
            ListItem(
                headlineContent = { Text("True black") },
                supportingContent = {
                    Text(
                        if (look.brightness == YapBrightness.LIGHT) "Works with dark themes"
                        else "Black areas switch off on your AMOLED screen. Works with every theme"
                    )
                },
                trailingContent = { Switch(look.trueBlack, onCheckedChange = null, enabled = look.brightness != YapBrightness.LIGHT) },
                colors = ListItemDefaults.colors(containerColor = Color.Transparent),
                modifier = Modifier.toggleable(
                    value = look.trueBlack, enabled = look.brightness != YapBrightness.LIGHT, role = Role.Switch
                ) { v ->
                    app.haptics.lightClick()
                    repo.updateSettings { it.copy(trueBlack = v) }
                }
            )
        }
    }
    Text(
        "Changes Yap, Yap Keyboard and your widgets together.",
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = Modifier.padding(horizontal = 8.dp)
    )
}

/** A tiny Yap: background, orb and a row of keys, in [c]. */
@OptIn(ExperimentalMaterial3ExpressiveApi::class)
@Composable
private fun ThemeCard(label: String, c: ColorScheme, selected: Boolean, modifier: Modifier, onClick: () -> Unit) {
    val ring by animateDpAsState(if (selected) 3.dp else 1.dp, label = "ring")
    val ringColor by animateColorAsState(
        if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.outlineVariant, label = "ringColor"
    )
    Column(
        modifier
            .clip(RoundedCornerShape(24.dp))
            .border(ring, ringColor, RoundedCornerShape(24.dp))
            .background(c.surface)
            .selectable(selected = selected, role = Role.RadioButton, onClick = onClick)
    ) {
        Row(Modifier.fillMaxWidth().padding(14.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(
                Modifier.size(40.dp).clip(MaterialShapes.Cookie9Sided.toShape()).background(c.primary),
                contentAlignment = Alignment.Center
            ) {
                if (selected) Icon(Icons.Rounded.Check, null, Modifier.size(20.dp), tint = c.onPrimary)
            }
            Spacer(Modifier.width(10.dp))
            Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
                Box(Modifier.size(width = 46.dp, height = 7.dp).clip(CircleShape).background(c.onSurface))
                Box(Modifier.size(width = 30.dp, height = 7.dp).clip(CircleShape).background(c.tertiary))
            }
        }
        Row(
            Modifier.fillMaxWidth().background(c.surfaceContainer).padding(horizontal = 12.dp, vertical = 9.dp),
            horizontalArrangement = Arrangement.spacedBy(5.dp)
        ) {
            repeat(4) { Box(Modifier.weight(1f).height(20.dp).clip(RoundedCornerShape(6.dp)).background(c.surfaceContainerHighest)) }
            Box(Modifier.weight(1.4f).height(20.dp).clip(RoundedCornerShape(6.dp)).background(c.primary))
        }
        Text(
            label,
            style = MaterialTheme.typography.titleSmall,
            color = c.onSurface,
            maxLines = 1,
            modifier = Modifier.padding(horizontal = 14.dp, vertical = 11.dp)
        )
    }
}

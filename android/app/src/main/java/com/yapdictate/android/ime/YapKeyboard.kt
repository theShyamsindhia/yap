package com.yapdictate.android.ime

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.AnimationVector1D
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Backspace
import androidx.compose.material.icons.automirrored.rounded.ArrowForward
import androidx.compose.material.icons.automirrored.rounded.KeyboardReturn
import androidx.compose.material.icons.automirrored.rounded.Send
import androidx.compose.material.icons.rounded.ArrowUpward
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.Bolt
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.ChevronRight
import androidx.compose.material.icons.rounded.ChevronLeft
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.ContentPaste
import androidx.compose.material.icons.rounded.Key
import androidx.compose.material.icons.rounded.Keyboard
import androidx.compose.material.icons.rounded.KeyboardCapslock
import androidx.compose.material.icons.rounded.KeyboardHide
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.Mood
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material3.ExperimentalMaterial3ExpressiveApi
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.SnapshotStateList
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.PointerId
import androidx.compose.ui.input.pointer.PointerInputChange
import androidx.compose.ui.input.pointer.PointerInputScope
import androidx.compose.ui.input.pointer.changedToDownIgnoreConsumed
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.zIndex
import com.yapdictate.android.core.AdaptiveKeyMode
import com.yapdictate.android.service.YapHaptic
import com.yapdictate.android.speech.DictationState
import com.yapdictate.android.ui.components.OrbMode
import com.yapdictate.android.ui.components.YapOrb
import com.yapdictate.android.ui.components.YapWaveform
import com.yapdictate.android.ui.components.orbMode
import com.yapdictate.android.yap
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlin.math.sqrt

internal const val PopupHeadroomDp = 24f

private val PopupHeadroom = PopupHeadroomDp.dp
private val KeyHeight = 52.dp
private val KeyHGap = 4.5.dp
private val KeyVGap = 8.dp
private val ToolbarHeight = 48.dp
private val KeysAreaHeight = KeyHeight * 4 + KeyVGap * 3 + 14.dp

private val lettersRows = listOf("qwertyuiop", "asdfghjkl", "zxcvbnm")
private val topRowDigits = mapOf(
    'q' to "1", 'w' to "2", 'e' to "3", 'r' to "4", 't' to "5",
    'y' to "6", 'u' to "7", 'i' to "8", 'o' to "9", 'p' to "0"
)
private val periodAlternatives = listOf("?", "!", "'", "\"", "-", "/", "@")
private val symbolRows = listOf("1234567890", "@#\$_&-+()/", "*\"':;!?")
private val moreSymbolRows = listOf("~`|•√π÷×¶∆", "£¢€¥^°={}\\", "%©®™✓[]")

private enum class KeyboardDeckMode { Keys, Voice, Emoji, Clipboard, Snippets, CatchUp }

@Composable
fun YapKeyboard(ime: YapInputMethodService) {
    val colors = MaterialTheme.colorScheme
    val deckMode = when {
        ime.voiceMode -> KeyboardDeckMode.Voice
        // Looking for an emoji by name needs the letters.
        ime.drawer == KeyboardDrawer.Emoji -> if (ime.emojiQuery == null) KeyboardDeckMode.Emoji else KeyboardDeckMode.Keys
        ime.drawer == KeyboardDrawer.Clipboard -> KeyboardDeckMode.Clipboard
        ime.drawer == KeyboardDrawer.Snippets -> KeyboardDeckMode.Snippets
        ime.drawer == KeyboardDrawer.CatchUp -> KeyboardDeckMode.CatchUp
        else -> KeyboardDeckMode.Keys
    }

    var rootOrigin by remember { mutableStateOf(Offset.Zero) }
    var rootWidthPx by remember { mutableIntStateOf(0) }
    var keyPopup by remember { mutableStateOf<KeyPopupState?>(null) }
    var periodPopup by remember { mutableStateOf<PeriodPopupState?>(null) }
    var tonePopup by remember { mutableStateOf<TonePopupState?>(null) }

    LaunchedEffect(deckMode) {
        if (deckMode != KeyboardDeckMode.Keys) {
            keyPopup = null
            periodPopup = null
        }
        if (deckMode != KeyboardDeckMode.Emoji) tonePopup = null
    }

    // Outer unclipped Box includes transparent PopupHeadroom at the top so top-row key popups
    // rise cleanly past the keyboard's rounded edge without getting sheared off.
    Box(
        Modifier
            .fillMaxWidth()
            .onGloballyPositioned {
                rootOrigin = it.positionInRoot()
                rootWidthPx = it.size.width
            }
    ) {
        Column(
            Modifier
                .fillMaxWidth()
                .padding(top = PopupHeadroom)
                .clip(RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp))
                .background(colors.surfaceContainer)
                .padding(bottom = with(LocalDensity.current) { ime.bottomInsetPx.toDp() })
        ) {
            KeyboardToolbar(ime, deckMode)
            AnimatedContent(
                targetState = deckMode,
                transitionSpec = {
                    val enter = fadeIn(tween(150)) + slideInVertically(
                        spring(dampingRatio = 0.8f, stiffness = Spring.StiffnessMediumLow)
                    ) { it / 6 }
                    val exit = fadeOut(tween(110))
                    enter.togetherWith(exit)
                },
                label = "kbDeck"
            ) { mode ->
                Box(Modifier.fillMaxWidth().height(KeysAreaHeight)) {
                    when (mode) {
                        KeyboardDeckMode.Keys -> KeyGrid(
                            ime = ime,
                            onKeyPopup = { keyPopup = it },
                            onPeriodPopup = { periodPopup = it },
                        )
                        KeyboardDeckMode.Voice -> VoicePanel(ime)
                        KeyboardDeckMode.Emoji -> EmojiDrawer(ime, onTones = { tonePopup = it })
                        KeyboardDeckMode.Clipboard -> ClipboardDrawer(ime)
                        KeyboardDeckMode.Snippets -> SnippetsDrawer(ime)
                        KeyboardDeckMode.CatchUp -> CatchUpDrawer(ime)
                    }
                }
            }
        }

        // Rendered above the clipped keyboard Column so popups float freely into headroom.
        keyPopup?.let { popup ->
            KeyPreviewBubble(popup = popup, origin = rootOrigin, maxWidthPx = rootWidthPx)
        }
        periodPopup?.let { tray ->
            PeriodQuickTray(tray = tray, origin = rootOrigin, maxWidthPx = rootWidthPx)
        }
        tonePopup?.let { ToneTray(tray = it, origin = rootOrigin, widthPx = rootWidthPx) }
    }
}

@OptIn(ExperimentalMaterial3ExpressiveApi::class)
@Composable
private fun KeyboardToolbar(ime: YapInputMethodService, deckMode: KeyboardDeckMode) {
    val colors = MaterialTheme.colorScheme
    val settings by ime.yap.repository.settings.collectAsState()
    val freshClip by ime.yap.clipboard.fresh.collectAsState()
    val speechState by ime.speech.state.collectAsState()
    var dragDown by remember { mutableStateOf(0f) }

    // Elapsed listening timer for live voice mode confidence.
    var listenSeconds by remember { mutableIntStateOf(0) }
    val isListening = speechState is DictationState.Listening
    LaunchedEffect(isListening) {
        listenSeconds = 0
        while (isListening) {
            delay(1_000)
            listenSeconds++
        }
    }

    // What you just copied gets a moment on top, then clears to show the controls. It comes back
    // each time the keyboard opens while it's fresh, and gives way as soon as you type.
    var clipShowing by remember { mutableStateOf(false) }
    var clipSeen by remember { mutableStateOf<Pair<Long, Int>?>(null) }
    val clipKey = freshClip?.takeIf { settings.keyboardClipboardStrip }?.let { it.capturedAtMillis to ime.timesShown }
    val typing = ime.strip.let { it != null && it.kind != StripKind.Prediction }
    val emojiQuery = ime.emojiQuery
    val clipHasRoom = !typing && emojiQuery == null && deckMode == KeyboardDeckMode.Keys && !ime.field.isPassword
    LaunchedEffect(clipKey, clipHasRoom) {
        clipShowing = false
        if (clipKey == null || !clipHasRoom || clipSeen == clipKey) return@LaunchedEffect
        clipSeen = clipKey
        clipShowing = true
        delay(if (freshClip?.otpCode != null) CODE_SHOWN_MS else CLIP_SHOWN_MS)
        clipShowing = false
    }

    Row(
        Modifier
            .fillMaxWidth()
            .height(ToolbarHeight)
            .pointerInput(Unit) {
                detectVerticalDragGestures(
                    onDragStart = { dragDown = 0f },
                    onDragEnd = { if (dragDown > 44.dp.toPx()) ime.hideKeyboard() },
                    onVerticalDrag = { change, amount ->
                        dragDown += amount
                        change.consume()
                    }
                )
            }
            .padding(horizontal = 8.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Box(Modifier.weight(1f), contentAlignment = Alignment.CenterStart) {
            when {
                ime.field.isPassword -> Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier.padding(start = 6.dp)
                ) {
                    Icon(Icons.Rounded.Lock, null, Modifier.size(15.dp), tint = colors.onSurfaceVariant)
                    Spacer(Modifier.width(6.dp))
                    Text(
                        "Private field · voice & learning paused",
                        style = MaterialTheme.typography.labelMedium,
                        color = colors.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }

                deckMode == KeyboardDeckMode.Voice -> {
                    val livePreview = when (val s = speechState) {
                        is DictationState.Listening -> s.text.takeLast(48)
                        is DictationState.Finishing -> s.text.takeLast(48)
                        else -> ""
                    }
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier.fillMaxWidth().padding(start = 4.dp)
                    ) {
                        Box(
                            Modifier
                                .size(8.dp)
                                .clip(CircleShape)
                                .background(if (isListening) colors.primary else colors.onSurfaceVariant.copy(alpha = 0.4f))
                        )
                        Spacer(Modifier.width(8.dp))
                        Text(
                            text = livePreview.ifBlank {
                                if (isListening) "Listening…" else "Voice mode"
                            },
                            style = MaterialTheme.typography.bodyMedium,
                            color = if (livePreview.isBlank()) colors.onSurfaceVariant else colors.onSurface,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f)
                        )
                        if (isListening) {
                            Spacer(Modifier.width(8.dp))
                            Text(
                                "%d:%02d".format(listenSeconds / 60, listenSeconds % 60),
                                style = MaterialTheme.typography.labelMedium,
                                color = colors.onSurfaceVariant
                            )
                        }
                    }
                }

                emojiQuery != null -> EmojiSearchRow(ime, emojiQuery)

                deckMode == KeyboardDeckMode.Emoji -> EmojiSearchPill(ime)

                deckMode != KeyboardDeckMode.Keys -> {
                    Row(
                        Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        ToolbarIconPill(
                            icon = Icons.Rounded.Keyboard,
                            contentDescription = "Back to keys",
                            selected = false,
                            onClick = { ime.closeDrawer() }
                        )
                        Spacer(Modifier.width(2.dp))
                        Text(
                            when (deckMode) {
                                KeyboardDeckMode.Clipboard -> "Clipboard"
                                KeyboardDeckMode.Snippets -> "Snippets"
                                KeyboardDeckMode.CatchUp -> "Catch-Up"
                                else -> ""
                            },
                            style = MaterialTheme.typography.titleSmall,
                            color = colors.onSurface,
                            modifier = Modifier.weight(1f)
                        )
                        if (deckMode == KeyboardDeckMode.Clipboard) {
                            val hasUnpinned = ime.yap.repository.clipboardHistory.collectAsState().value.any { !it.pinned }
                            if (hasUnpinned) {
                                Text(
                                    "Clear",
                                    style = MaterialTheme.typography.labelMedium,
                                    color = colors.primary,
                                    modifier = Modifier
                                        .clip(RoundedCornerShape(10.dp))
                                        .clickable {
                                            ime.yap.haptics.keyTick()
                                            ime.yap.repository.clearUnpinnedClipboard()
                                        }
                                        .padding(horizontal = 10.dp, vertical = 6.dp)
                                )
                            }
                        }
                    }
                }

                else -> {
                    val strip = ime.strip
                    // Suggestions cover the controls; this brings them back until the next word.
                    var showControls by remember(strip) { mutableStateOf(false) }
                    val fadeMs = if (typing) 80 else CLIP_FADE_MS
                    // What's underneath waits for the copied text to clear, so the two never tangle.
                    val under by animateFloatAsState(
                        if (clipShowing) 0f else 1f,
                        if (clipShowing || typing) tween(80) else tween(CLIP_FADE_MS, delayMillis = CLIP_FADE_MS * 2 / 3),
                        label = "under"
                    )
                    if (strip != null && !showControls) {
                        Box(Modifier.fillMaxSize().graphicsLayer { alpha = under }) {
                            SuggestionRow(ime, strip, onShowControls = {
                                ime.yap.haptics.lightClick()
                                showControls = true
                            })
                        }
                    } else Row(
                        // Clean, confident utility strip — zero junk text, zero loud orange logo.
                        Modifier.fillMaxWidth().graphicsLayer { alpha = under },
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        if (strip != null) {
                            ToolbarIconPill(
                                icon = Icons.Rounded.ChevronLeft,
                                contentDescription = "Back to suggestions",
                                selected = false,
                                onClick = {
                                    ime.yap.haptics.lightClick()
                                    showControls = false
                                }
                            )
                        }
                        ToolbarIconPill(
                            icon = Icons.Rounded.Mood,
                            contentDescription = "Emoji",
                            selected = false,
                            onClick = { ime.toggleDrawer(KeyboardDrawer.Emoji) }
                        )
                        ToolbarIconPill(
                            icon = Icons.Rounded.ContentPaste,
                            contentDescription = "Clipboard",
                            selected = ime.drawer == KeyboardDrawer.Clipboard,
                            onClick = { ime.toggleDrawer(KeyboardDrawer.Clipboard) }
                        )
                        ToolbarIconPill(
                            icon = Icons.Rounded.Bolt,
                            contentDescription = "Snippets",
                            selected = ime.drawer == KeyboardDrawer.Snippets,
                            onClick = { ime.toggleDrawer(KeyboardDrawer.Snippets) }
                        )
                        ToolbarIconPill(
                            icon = Icons.Rounded.AutoAwesome,
                            contentDescription = "Catch-Up",
                            selected = ime.drawer == KeyboardDrawer.CatchUp,
                            onClick = { ime.toggleDrawer(KeyboardDrawer.CatchUp) }
                        )
                        Spacer(Modifier.weight(1f))
                        ToolbarIconPill(
                            icon = Icons.Rounded.Tune,
                            contentDescription = "Yap settings",
                            selected = false,
                            onClick = {
                                ime.yap.haptics.lightClick()
                                ime.openApp()
                            }
                        )
                    }
                    ClipFlash(clip = freshClip, visible = clipShowing, fadeMs = fadeMs, onPaste = { ime.pasteClip(it.pasteValue) })
                }
            }
        }

        Spacer(Modifier.width(6.dp))

        if (emojiQuery != null) {
            // Its results need the width.
        } else if (!ime.field.isPassword && !ime.voiceMode) {
            MicActionButton(ime = ime)
        } else if (ime.voiceMode) {
            if (isListening) {
                FilledIconButton(
                    onClick = { ime.stopVoice() },
                    shapes = IconButtonDefaults.shapes(),
                    modifier = Modifier.size(38.dp)
                ) {
                    Icon(Icons.Rounded.Check, "Finish and insert", Modifier.size(20.dp))
                }
            } else {
                IconButton(
                    onClick = { ime.exitVoiceMode() },
                    modifier = Modifier.size(38.dp)
                ) {
                    Icon(Icons.Rounded.KeyboardHide, "Back to keys", tint = colors.onSurfaceVariant)
                }
            }
        }
    }
}

private const val CLIP_SHOWN_MS = 1_300L
/** One-time codes stay up longer: you need to read them. */
private const val CODE_SHOWN_MS = 4_000L
private const val CLIP_FADE_MS = 320

/** The latest copy, over the toolbar. It fades back towards the clipboard button, where it lives on. */
@Composable
private fun ClipFlash(clip: FreshClip?, visible: Boolean, fadeMs: Int, onPaste: (FreshClip) -> Unit) {
    val colors = MaterialTheme.colorScheme
    var last by remember { mutableStateOf(clip) }
    if (clip != null) last = clip
    AnimatedVisibility(
        visible = visible && clip != null,
        enter = fadeIn(tween(120)) + scaleIn(tween(160), initialScale = 0.96f, transformOrigin = TransformOrigin(0f, 0.5f)),
        exit = fadeOut(tween(fadeMs)) + scaleOut(tween(fadeMs), targetScale = 0.9f, transformOrigin = TransformOrigin(0f, 0.5f)),
    ) {
        val shown = last ?: return@AnimatedVisibility
        val code = shown.otpCode != null
        Surface(
            onClick = { onPaste(shown) },
            enabled = visible,
            shape = RoundedCornerShape(14.dp),
            color = if (code) colors.primaryContainer else colors.surfaceContainerHighest,
            modifier = Modifier.fillMaxWidth().height(36.dp)
        ) {
            Row(Modifier.padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(
                    if (code) Icons.Rounded.Key else Icons.Rounded.ContentPaste, "Paste",
                    Modifier.size(16.dp),
                    tint = if (code) colors.onPrimaryContainer else colors.primary
                )
                Spacer(Modifier.width(8.dp))
                Text(
                    text = if (code) "Code · ${shown.otpCode}" else shown.displayPreview,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    style = MaterialTheme.typography.labelLarge,
                    color = if (code) colors.onPrimaryContainer else colors.onSurface,
                )
            }
        }
    }
}

@Composable
private fun ToolbarIconPill(
    icon: ImageVector,
    contentDescription: String,
    selected: Boolean,
    onClick: () -> Unit,
) {
    val colors = MaterialTheme.colorScheme
    Box(
        Modifier
            .size(36.dp)
            .clip(RoundedCornerShape(12.dp))
            .background(if (selected) colors.secondaryContainer else Color.Transparent)
            .clickable(onClick = onClick),
        contentAlignment = Alignment.Center
    ) {
        Icon(
            icon,
            contentDescription,
            modifier = Modifier.size(20.dp),
            tint = if (selected) colors.onSecondaryContainer else colors.onSurfaceVariant
        )
    }
}

/**
 * Mic trigger supporting both:
 *  - Quick tap → hands-free voice mode
 *  - Hold (> 320ms) → push-to-talk (release to auto-finish & insert)
 */
@Composable
private fun MicActionButton(ime: YapInputMethodService) {
    val colors = MaterialTheme.colorScheme
    val scope = rememberCoroutineScope()
    var pressed by remember { mutableStateOf(false) }
    val scale by animateFloatAsState(
        if (pressed) 1.12f else 1f,
        spring(dampingRatio = 0.55f, stiffness = 2_400f),
        label = "micScale"
    )
    Box(
        Modifier
            .size(38.dp)
            .graphicsLayer {
                scaleX = scale
                scaleY = scale
            }
            .clip(CircleShape)
            .background(if (pressed) colors.primary else colors.secondaryContainer)
            .pointerInput(ime) {
                awaitEachGesture {
                    awaitFirstDown(requireUnconsumed = false)
                    pressed = true
                    var holdStarted = false
                    val holdJob = scope.launch {
                        delay(320)
                        holdStarted = true
                        ime.startVoice()
                    }
                    val up = waitForUpOrCancellation()
                    pressed = false
                    holdJob.cancel()
                    if (holdStarted) {
                        ime.stopVoice()
                    } else if (up != null) {
                        ime.startVoice()
                    }
                }
            },
        contentAlignment = Alignment.Center
    ) {
        Icon(
            Icons.Rounded.Mic,
            "Dictate (tap or hold)",
            modifier = Modifier.size(20.dp),
            tint = if (pressed) colors.onPrimary else colors.onSecondaryContainer
        )
    }
}

@Composable
private fun VoicePanel(ime: YapInputMethodService) {
    val colors = MaterialTheme.colorScheme
    val state by ime.speech.state.collectAsState()
    val level by ime.speech.level.collectAsState()
    val onDevice by ime.speech.onDevice.collectAsState()
    val onMac by ime.speech.onMac.collectAsState()
    val mode = state.orbMode()

    Row(
        Modifier.fillMaxSize().padding(horizontal = 12.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Column(Modifier.weight(1f), horizontalAlignment = Alignment.CenterHorizontally) {
            FilledTonalIconButton(onClick = { ime.cancelVoice() }, modifier = Modifier.size(54.dp)) {
                Icon(Icons.Rounded.Close, "Cancel")
            }
            Spacer(Modifier.size(6.dp))
            Text("Cancel", style = MaterialTheme.typography.labelMedium, color = colors.onSurfaceVariant)
        }
        Column(Modifier.weight(2.2f), horizontalAlignment = Alignment.CenterHorizontally) {
            YapOrb(
                mode = mode,
                level = level,
                size = 110.dp,
                onClick = {
                    when (mode) {
                        OrbMode.Listening -> ime.stopVoice()
                        OrbMode.Idle, OrbMode.Error, OrbMode.Done -> ime.startVoice()
                        OrbMode.Thinking -> Unit
                    }
                }
            )
            YapWaveform(
                level = level,
                active = mode == OrbMode.Listening,
                color = colors.primary,
                modifier = Modifier.fillMaxWidth().height(20.dp)
            )
            Spacer(Modifier.size(4.dp))
            Text(
                text = when (val s = state) {
                    is DictationState.Listening -> when {
                        !s.ready -> "Starting mic…"
                        s.text.isBlank() -> if (onMac) "Listening · on your Mac" else if (onDevice) "Listening · on-device" else "Listening…"
                        else -> "Tap to insert"
                    }
                    is DictationState.Finishing -> "Polishing…"
                    is DictationState.Done -> "Inserted ✓"
                    is DictationState.Error -> s.message
                    DictationState.Idle -> "Tap to talk"
                },
                style = MaterialTheme.typography.labelLarge,
                color = if (state is DictationState.Error) colors.error else colors.onSurfaceVariant,
                textAlign = TextAlign.Center,
                maxLines = 1
            )
        }
        Column(Modifier.weight(1f), horizontalAlignment = Alignment.CenterHorizontally) {
            FilledIconButton(
                onClick = { ime.stopVoice() },
                enabled = mode == OrbMode.Listening,
                modifier = Modifier.size(54.dp)
            ) {
                Icon(Icons.Rounded.Check, "Insert")
            }
            Spacer(Modifier.size(6.dp))
            Text("Insert", style = MaterialTheme.typography.labelMedium, color = colors.onSurfaceVariant)
        }
    }
}

/** What a key does. */
sealed interface KeyAction {
    data class Type(val text: String, val altText: String? = null) : KeyAction
    data object Shift : KeyAction
    data object Backspace : KeyAction
    data object Space : KeyAction
    data object Enter : KeyAction
    data class Page(val to: KeyboardPage) : KeyAction
}

/** Floating key-press preview shown above the thumb so typing feels crisp and certain. */
data class KeyPopupState(
    val label: String,
    val bounds: Rect,
    val isAlt: Boolean = false,
)

/** Compact punctuation picker when long-pressing the period key. */
data class PeriodPopupState(
    val anchor: Rect,
    val selectedIndex: Int = 0,
)

/** Live state for one key: where it sits, whether it's held, and where its ripple starts. */
@Stable
class KeyState(initialAction: KeyAction) {
    var action: KeyAction = initialAction
    var bounds: Rect = Rect.Zero
    var pressed by mutableStateOf(false)
    /** Secondary mode: space-bar cursor drag, delete-key word selection. */
    var active by mutableStateOf(false)
    /** Normalized horizontal cursor drag indicator (-1..+1) while sliding on Space. */
    var dragBias by mutableStateOf(0f)
    var rippleOrigin = Offset.Zero
    var rippleTick by mutableIntStateOf(0)
    val letterChar: Char? get() = (action as? KeyAction.Type)?.text?.singleOrNull()?.takeIf { it in 'a'..'z' }
    val isLetter: Boolean get() = letterChar != null

    fun press(root: Offset) {
        rippleOrigin = root - bounds.topLeft
        rippleTick++
        pressed = true
    }
}

/**
 * Every key on screen, hit-tested as one surface: a touch anywhere — including gaps and edges —
 * goes to the best key, factoring in learned thumb reachability when enabled.
 */
class KeyRegistry {
    val keys = LinkedHashMap<String, KeyState>()
    var origin = Offset.Zero

    fun hit(p: Offset, adaptive: Boolean): KeyState? {
        var best: KeyState? = null
        var bestD = Float.MAX_VALUE
        for (k in keys.values) {
            val r = k.bounds
            if (r.isEmpty) continue
            val letter = k.letterChar
            val d = if (adaptive && letter != null) {
                YapKeyReachability.effectiveDistanceSq(letter, p, r)
            } else {
                val dx = maxOf(r.left - p.x, 0f, p.x - r.right)
                val dy = maxOf(r.top - p.y, 0f, p.y - r.bottom)
                dx * dx + dy * dy
            }
            if (d < bestD) {
                bestD = d
                best = k
            }
        }
        return best
    }

    fun letterCenters(): Map<Char, Offset> =
        keys.values.filter { it.isLetter }.associate { (it.action as KeyAction.Type).text[0] to it.bounds.center }

    fun letterSize(): Size = keys.values.firstOrNull { it.isLetter }?.bounds?.size ?: Size.Zero
}

private class Touch(val key: KeyState, val down: Offset, val downRoot: Offset) {
    var done = false
    var moved = false
    var gliding = false
    var repeating = false
    /** Set once a drag on delete starts choosing how much to remove. */
    var scrub: DeleteScrubber? = null
    var scrubRefused = false
    var lastPosition = down
    var lastTime = 0L
    var altTriggered = false
    var periodPopupOpen = false
    var periodSelected = 0
    var steps = 0
    var job: Job? = null
    var lastGlideKey: KeyState? = null
    val trail = ArrayList<Offset>()
}

@Composable
private fun KeyGrid(
    ime: YapInputMethodService,
    onKeyPopup: (KeyPopupState?) -> Unit,
    onPeriodPopup: (PeriodPopupState?) -> Unit,
) {
    val colors = MaterialTheme.colorScheme
    val settings by ime.yap.repository.settings.collectAsState()
    val reachWeights by YapKeyReachability.displayWeights.collectAsState()
    val organicSizing = settings.keyboardAdaptiveMode == AdaptiveKeyMode.ORGANIC
    val adaptiveHitboxes = settings.keyboardAdaptiveMode != AdaptiveKeyMode.OFF
    val showKeyPreview = settings.keyboardKeyPreview

    val page = ime.page
    val rows = when (page) {
        KeyboardPage.Letters -> lettersRows
        KeyboardPage.Symbols -> symbolRows
        KeyboardPage.MoreSymbols -> moreSymbolRows
    }
    val letters = page == KeyboardPage.Letters
    val upper = ime.shift != ShiftState.Off && letters
    val registry = remember { KeyRegistry() }
    val trail = remember { mutableStateListOf<Offset>() }
    val trailAlpha = remember { Animatable(0f) }
    val scope = rememberCoroutineScope()

    // Read live, never used as pointerInput keys: a changed key restarts the handler, which would
    // drop every finger currently down (shift flips mid-gesture whenever auto-caps kicks in).
    val currentAdaptive by rememberUpdatedState(adaptiveHitboxes)
    val currentPreview by rememberUpdatedState(showKeyPreview)
    val currentUpper by rememberUpdatedState(upper)
    val currentKeyPopup by rememberUpdatedState(onKeyPopup)
    val currentPeriodPopup by rememberUpdatedState(onPeriodPopup)

    Box(
        Modifier
            .fillMaxSize()
            .onGloballyPositioned { registry.origin = it.positionInRoot() }
            .pointerInput(ime, registry) {
                handleKeyTouches(
                    ime = ime,
                    registry = registry,
                    scope = scope,
                    trail = trail,
                    trailAlpha = trailAlpha,
                    adaptiveHitboxes = { currentAdaptive },
                    showKeyPreview = { currentPreview },
                    upper = { currentUpper },
                    onKeyPopup = { currentKeyPopup(it) },
                    onPeriodPopup = { currentPeriodPopup(it) },
                )
            }
    ) {
        Column(
            Modifier.fillMaxSize().padding(horizontal = 4.dp, vertical = 7.dp),
            verticalArrangement = Arrangement.spacedBy(KeyVGap)
        ) {
            // Row 1: q-p (with subtle top-right digit hints in Letters mode)
            KeyRow {
                rows[0].forEach { ch ->
                    val w = if (letters && organicSizing) reachWeights[ch] ?: 1f else 1f
                    val animatedW by animateFloatAsState(
                        w,
                        spring(dampingRatio = 0.85f, stiffness = Spring.StiffnessMediumLow),
                        label = "w-$ch"
                    )
                    CharKey(
                        registry = registry,
                        page = page,
                        char = ch,
                        upper = upper,
                        weight = animatedW,
                        altHint = if (letters) topRowDigits[ch] else null,
                    )
                }
            }
            // Row 2: a-l
            KeyRow {
                if (letters) Spacer(Modifier.weight(0.45f))
                rows[1].forEach { ch ->
                    val w = if (letters && organicSizing) reachWeights[ch] ?: 1f else 1f
                    val animatedW by animateFloatAsState(
                        w,
                        spring(dampingRatio = 0.85f, stiffness = Spring.StiffnessMediumLow),
                        label = "w-$ch"
                    )
                    CharKey(
                        registry = registry,
                        page = page,
                        char = ch,
                        upper = upper,
                        weight = animatedW,
                    )
                }
                if (letters) Spacer(Modifier.weight(0.45f))
            }
            // Row 3: Shift + z-m + Backspace
            KeyRow {
                when (page) {
                    KeyboardPage.Letters -> ShiftKey(registry, ime.shift)
                    KeyboardPage.Symbols -> LabelKey(registry, "page-more", KeyAction.Page(KeyboardPage.MoreSymbols), "=\\<", 1.45f)
                    KeyboardPage.MoreSymbols -> LabelKey(registry, "page-sym", KeyAction.Page(KeyboardPage.Symbols), "?123", 1.45f)
                }
                rows[2].forEach { ch ->
                    val w = if (letters && organicSizing) reachWeights[ch] ?: 1f else 1f
                    val animatedW by animateFloatAsState(
                        w,
                        spring(dampingRatio = 0.85f, stiffness = Spring.StiffnessMediumLow),
                        label = "w-$ch"
                    )
                    CharKey(
                        registry = registry,
                        page = page,
                        char = ch,
                        upper = upper,
                        weight = animatedW,
                    )
                }
                BackspaceKey(registry)
            }
            // Row 4: No duplicate globe! Wide confident spacebar centered between thumbs.
            KeyRow {
                LabelKey(
                    registry, "page-toggle",
                    KeyAction.Page(if (letters) KeyboardPage.Symbols else KeyboardPage.Letters),
                    if (letters) "?123" else "ABC", 1.45f
                )
                CharKey(registry, page, ',', false, weight = 0.95f, functional = true, hintIcon = Icons.Rounded.Mood)
                SpaceKey(registry)
                CharKey(registry, page, '.', false, weight = 0.95f, functional = true, altHint = "?")
                EnterKey(registry, if (ime.emojiQuery != null) EnterAction.Done else ime.field.actionLabel)
            }
        }

        // Glide trail: tapered ribbon that fades out on lift.
        Canvas(Modifier.fillMaxSize()) {
            val n = trail.size
            val a = trailAlpha.value
            if (n < 2 || a <= 0f) return@Canvas
            for (i in 1 until n) {
                val t = i.toFloat() / n
                drawLine(
                    color = colors.primary.copy(alpha = a * (0.25f + 0.75f * t)),
                    start = trail[i - 1],
                    end = trail[i],
                    strokeWidth = 3.dp.toPx() + 5.5.dp.toPx() * t,
                    cap = StrokeCap.Round
                )
            }
        }
    }
}

@Composable
private fun KeyPreviewBubble(popup: KeyPopupState, origin: Offset, maxWidthPx: Int) {
    val colors = MaterialTheme.colorScheme
    val density = LocalDensity.current
    val bubbleW = 44.dp
    val bubbleH = 50.dp
    val marginPx = with(density) { 6.dp.toPx() }
    val bubbleWPx = with(density) { bubbleW.toPx() }
    val bubbleHPx = with(density) { bubbleH.toPx() }
    val rawX = popup.bounds.center.x - origin.x - bubbleWPx / 2f
    val clampedX = if (maxWidthPx > 0) {
        rawX.coerceIn(marginPx, (maxWidthPx - bubbleWPx - marginPx).coerceAtLeast(marginPx))
    } else rawX
    val xPx = clampedX.roundToInt()
    val yPx = (popup.bounds.top - origin.y - bubbleHPx - with(density) { 6.dp.toPx() })
        .coerceAtLeast(with(density) { 4.dp.toPx() })
        .roundToInt()

    Box(
        Modifier
            .offset { IntOffset(xPx, yPx) }
            .size(bubbleW, bubbleH)
            .zIndex(10f)
            .shadow(8.dp, RoundedCornerShape(16.dp))
            .clip(RoundedCornerShape(16.dp))
            .background(if (popup.isAlt) colors.primary else colors.primaryContainer),
        contentAlignment = Alignment.Center
    ) {
        Text(
            popup.label,
            fontSize = 24.sp,
            fontWeight = FontWeight.SemiBold,
            color = if (popup.isAlt) colors.onPrimary else colors.onPrimaryContainer
        )
    }
}

@Composable
private fun PeriodQuickTray(tray: PeriodPopupState, origin: Offset, maxWidthPx: Int) {
    val colors = MaterialTheme.colorScheme
    val density = LocalDensity.current
    val itemW = 38.dp
    val trayW = itemW * periodAlternatives.size + 12.dp
    val trayH = 48.dp
    val marginPx = with(density) { 6.dp.toPx() }
    val trayWPx = with(density) { trayW.toPx() }
    val rawX = tray.anchor.right - origin.x - trayWPx
    val clampedX = if (maxWidthPx > 0) {
        rawX.coerceIn(marginPx, (maxWidthPx - trayWPx - marginPx).coerceAtLeast(marginPx))
    } else rawX.coerceAtLeast(marginPx)
    val xPx = clampedX.roundToInt()
    val yPx = (tray.anchor.top - origin.y - with(density) { (trayH + 8.dp).toPx() })
        .coerceAtLeast(with(density) { 4.dp.toPx() })
        .roundToInt()

    Row(
        Modifier
            .offset { IntOffset(xPx, yPx) }
            .height(trayH)
            .zIndex(12f)
            .shadow(10.dp, RoundedCornerShape(18.dp))
            .clip(RoundedCornerShape(18.dp))
            .background(colors.surfaceContainerHighest)
            .padding(horizontal = 6.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        periodAlternatives.forEachIndexed { i, mark ->
            val selected = i == tray.selectedIndex
            Box(
                Modifier
                    .size(width = itemW, height = 38.dp)
                    .clip(RoundedCornerShape(12.dp))
                    .background(if (selected) colors.primary else Color.Transparent),
                contentAlignment = Alignment.Center
            ) {
                Text(
                    mark,
                    fontSize = 20.sp,
                    fontWeight = FontWeight.Medium,
                    color = if (selected) colors.onPrimary else colors.onSurface
                )
            }
        }
    }
}

/**
 * Single multi-touch handler for the entire key grid:
 *  - Instant haptic + ripple + floating key preview on touch-down;
 *  - Rollover commits prior held letter keys in exact touch order;
 *  - Long-press top-row letters → digits; long-press `.` → quick punctuation tray;
 *  - Letters glide, Space drags cursor (and long-presses to switch IME);
 *  - Delete taps, repeats while held, and scrubs when dragged (see [DeleteScrubber]).
 */
private suspend fun PointerInputScope.handleKeyTouches(
    ime: YapInputMethodService,
    registry: KeyRegistry,
    scope: CoroutineScope,
    trail: SnapshotStateList<Offset>,
    trailAlpha: Animatable<Float, AnimationVector1D>,
    adaptiveHitboxes: () -> Boolean,
    showKeyPreview: () -> Boolean,
    upper: () -> Boolean,
    onKeyPopup: (KeyPopupState?) -> Unit,
    onPeriodPopup: (PeriodPopupState?) -> Unit,
) {
    val touches = HashMap<PointerId, Touch>()
    val slop = viewConfiguration.touchSlop
    val cursorStep = 12.dp.toPx()
    val periodItemW = 38.dp.toPx()

    fun release(t: Touch) {
        t.key.pressed = false
        t.key.active = false
        t.key.dragBias = 0f
        t.job?.cancel()
    }

    /** Dragging on delete, straight away or after holding, picks exactly how much to remove. */
    fun scrubDelete(t: Touch, change: PointerInputChange) {
        val scrub = t.scrub ?: run {
            // While auto-repeat is running, react to a smaller nudge so it stops sooner.
            val threshold = if (t.repeating) slop / 2 else slop
            if (t.scrubRefused || t.down.x - change.position.x < threshold) return
            val before = ime.beginDeleteScrub()
            if (before == null) {
                t.scrubRefused = true
                return
            }
            t.job?.cancel()
            t.key.active = true
            t.lastPosition = change.position
            t.lastTime = change.uptimeMillis
            DeleteScrubber(before, density).also { t.scrub = it }
        }
        val step = scrub.move(change.position.x - t.lastPosition.x, change.uptimeMillis - t.lastTime)
        t.lastPosition = change.position
        t.lastTime = change.uptimeMillis
        if (step == DeleteScrubber.Step.None) return
        ime.previewDeleteScrub(scrub.length)
        ime.yap.haptics.play(if (step == DeleteScrubber.Step.Word) YapHaptic.THOCK else YapHaptic.DETENT)
    }

    fun fire(t: Touch) {
        if (t.done) return
        t.done = true
        when (val a = t.key.action) {
            is KeyAction.Type -> {
                val out = if (t.altTriggered && a.altText != null) a.altText else a.text
                val letter = t.key.letterChar
                if (!t.altTriggered && letter != null) {
                    ime.recordKeyTouch(letter, t.downRoot, t.key.bounds)
                }
                ime.typeChar(out)
            }
            KeyAction.Shift -> ime.toggleShift()
            KeyAction.Backspace -> ime.backspace()
            KeyAction.Space -> ime.space()
            KeyAction.Enter -> ime.enter()
            is KeyAction.Page -> ime.page = a.to
        }
    }

    try {
        awaitPointerEventScope {
            while (true) {
                val event = awaitPointerEvent()
                for (change in event.changes) {
                    val id = change.id
                    when {
                        change.changedToDownIgnoreConsumed() -> {
                            touches.values.forEach { o ->
                                if (!o.done && !o.gliding && !o.periodPopupOpen && o.key.action is KeyAction.Type) {
                                    fire(o)
                                    o.key.pressed = false
                                    o.job?.cancel()
                                }
                            }
                            onPeriodPopup(null)
                            val root = change.position + registry.origin
                            val key = registry.hit(root, adaptive = adaptiveHitboxes()) ?: continue
                            ime.haptic()
                            key.press(root)
                            val t = Touch(key, change.position, root)
                            touches[id] = t

                            val action = key.action
                            if (showKeyPreview() && action is KeyAction.Type && action.text != "," && action.text != ".") {
                                val label = if (upper() && key.isLetter) action.text.uppercase() else action.text
                                onKeyPopup(KeyPopupState(label, key.bounds, isAlt = false))
                            } else {
                                onKeyPopup(null)
                            }

                            when (action) {
                                is KeyAction.Type -> {
                                    if (action.text == ".") {
                                        t.job = scope.launch {
                                            delay(300)
                                            if (!t.done && !t.gliding) {
                                                t.periodPopupOpen = true
                                                t.periodSelected = periodAlternatives.lastIndex
                                                onKeyPopup(null)
                                                onPeriodPopup(PeriodPopupState(key.bounds, t.periodSelected))
                                                ime.tick()
                                            }
                                        }
                                    } else if (action.text == "," && !ime.field.isPassword && ime.emojiQuery == null) {
                                        t.job = scope.launch {
                                            delay(300)
                                            if (!t.done) {
                                                t.done = true
                                                ime.toggleDrawer(KeyboardDrawer.Emoji)
                                            }
                                        }
                                    } else if (action.altText != null) {
                                        t.job = scope.launch {
                                            delay(340)
                                            if (!t.done && !t.gliding) {
                                                t.altTriggered = true
                                                ime.tick()
                                                onKeyPopup(KeyPopupState(action.altText, key.bounds, isAlt = true))
                                            }
                                        }
                                    }
                                }
                                KeyAction.Backspace -> t.job = scope.launch {
                                    delay(380)
                                    t.repeating = true
                                    var n = 0
                                    while (isActive) {
                                        if (n > 18) ime.deleteWord(held = n) else ime.backspace(held = n)
                                        ime.tick()
                                        n++
                                        delay(if (n > 18) 150 else 55)
                                    }
                                }
                                KeyAction.Space -> t.job = scope.launch {
                                    delay(550)
                                    if (!t.moved && !t.done) {
                                        t.done = true
                                        ime.switchKeyboard()
                                    }
                                }
                                else -> Unit
                            }
                            change.consume()
                        }

                        change.pressed -> {
                            val t = touches[id] ?: continue
                            val delta = change.position - t.down
                            when (t.key.action) {
                                is KeyAction.Type -> {
                                    if (t.periodPopupOpen) {
                                        // Map finger x offset across the 7 punctuation slots (anchored on the right).
                                        val stepsLeft = ((-delta.x) / periodItemW).roundToInt()
                                        val idx = (periodAlternatives.lastIndex - stepsLeft).coerceIn(0, periodAlternatives.lastIndex)
                                        if (idx != t.periodSelected) {
                                            t.periodSelected = idx
                                            onPeriodPopup(PeriodPopupState(t.key.bounds, idx))
                                            ime.tick()
                                        }
                                    } else if (t.gliding) {
                                        // The screen reports faster than it draws: corners live in between.
                                        for (h in change.historical) t.trail += h.position
                                        t.trail += change.position
                                        trail += change.position
                                        val over = registry.hit(change.position + registry.origin, adaptive = false)
                                        if (over != null && over.isLetter && over !== t.lastGlideKey) {
                                            t.lastGlideKey = over
                                            ime.yap.haptics.play(YapHaptic.GLIDE_KEY)
                                        }
                                    } else if (!t.done && !t.altTriggered && t.key.isLetter && touches.size == 1 && ime.glideEnabled &&
                                        delta.getDistance() > registry.letterSize().width * 0.8f
                                    ) {
                                        t.job?.cancel()
                                        onKeyPopup(null)
                                        t.gliding = true
                                        t.key.pressed = false
                                        t.trail += t.down
                                        t.trail += change.position
                                        trail.clear()
                                        trail.addAll(t.trail)
                                        scope.launch { trailAlpha.snapTo(1f) }
                                        ime.tick()
                                    }
                                }
                                KeyAction.Space -> {
                                    if (!t.moved && abs(delta.x) > slop) {
                                        t.moved = true
                                        t.key.active = true
                                        t.job?.cancel()
                                    }
                                    if (t.moved) {
                                        t.key.dragBias = (delta.x / (t.key.bounds.width.coerceAtLeast(1f) * 0.45f)).coerceIn(-1f, 1f)
                                        val target = (delta.x / cursorStep).toInt()
                                        if (target != t.steps) {
                                            ime.moveCursor(target - t.steps)
                                            ime.yap.haptics.cursorDetent(target)
                                            t.steps = target
                                        }
                                    }
                                }
                                KeyAction.Backspace -> scrubDelete(t, change)
                                else -> Unit
                            }
                            change.consume()
                        }

                        else -> {
                            val t = touches.remove(id) ?: continue
                            release(t)
                            if (touches.isEmpty()) onKeyPopup(null)
                            when {
                                t.periodPopupOpen -> {
                                    onPeriodPopup(null)
                                    ime.typeChar(periodAlternatives[t.periodSelected])
                                }
                                t.gliding -> {
                                    ime.commitGlide(t.trail.map { it + registry.origin }, registry.letterCenters())
                                    scope.launch {
                                        trailAlpha.animateTo(0f, tween(220))
                                        trail.clear()
                                    }
                                }
                                t.key.action == KeyAction.Backspace -> {
                                    val scrub = t.scrub
                                    when {
                                        // Compose reports a cancelled gesture as an already-consumed lift.
                                        scrub != null && change.isConsumed -> ime.cancelDeleteScrub()
                                        scrub != null && scrub.engaged -> ime.commitDeleteScrub(scrub.length)
                                        else -> {
                                            ime.cancelDeleteScrub()
                                            if (!t.repeating && !change.isConsumed) fire(t)
                                        }
                                    }
                                }
                                t.key.action == KeyAction.Space -> if (!t.moved) fire(t)
                                else -> fire(t)
                            }
                            change.consume()
                        }
                    }
                }
            }
        }
    } finally {
        // Torn down with fingers still down (drawer opened, keyboard hidden): leave nothing running.
        touches.values.forEach(::release)
        ime.cancelDeleteScrub()
        onKeyPopup(null)
        onPeriodPopup(null)
    }
}

@Composable
private fun SuggestionRow(ime: YapInputMethodService, strip: SuggestionStrip, onShowControls: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    if (strip.kind == StripKind.Polish) {
        val s = strip.slots.firstOrNull() ?: return
        Row(
            Modifier
                .fillMaxSize()
                .padding(vertical = 5.dp)
                .clip(RoundedCornerShape(14.dp))
                .background(colors.tertiaryContainer)
                .pointerInput(s) { detectTapGestures { ime.pickSuggestion(s) } }
                .padding(horizontal = 12.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                "\u2728 " + s.text,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                style = MaterialTheme.typography.labelLarge,
                color = colors.onTertiaryContainer,
                modifier = Modifier.weight(1f)
            )
        }
        return
    }
    // About to autocorrect to it, sure of it, or just guessing: the main word's weight says which.
    val correcting = strip.slots.firstOrNull()?.literal == true
    Row(Modifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
        Box(
            Modifier
                .fillMaxHeight()
                .width(30.dp)
                .clip(RoundedCornerShape(14.dp))
                .clickable(onClickLabel = "Show clipboard, snippets and settings", onClick = onShowControls),
            contentAlignment = Alignment.Center
        ) {
            Icon(Icons.Rounded.ChevronRight, "Keyboard controls", Modifier.size(20.dp), tint = colors.onSurfaceVariant)
        }
        strip.slots.forEachIndexed { i, slot ->
            if (i > 0) {
                Box(Modifier.size(width = 1.dp, height = 18.dp).background(colors.outlineVariant.copy(alpha = 0.6f)))
            }
            val main = i == 1
            val current by rememberUpdatedState(slot)
            val pill by animateColorAsState(
                if (slot?.emphasized == true) colors.secondaryContainer else colors.secondaryContainer.copy(alpha = 0f),
                tween(180), label = "pill"
            )
            Box(
                Modifier
                    .weight(if (main) 1.2f else 1f)
                    .fillMaxHeight()
                    .padding(horizontal = 2.dp, vertical = 5.dp)
                    .clip(RoundedCornerShape(12.dp))
                    .pointerInput(ime) { detectTapGestures { current?.let(ime::pickSuggestion) } }
                    .background(pill),
                contentAlignment = Alignment.Center
            ) {
                if (main) {
                    MorphingWord(
                        text = slot?.text.orEmpty(),
                        weight = if (slot?.emphasized != true) 560f else if (correcting) 860f else 700f,
                        color = if (slot?.emphasized == true) colors.onSecondaryContainer else colors.onSurface,
                        modifier = Modifier.padding(horizontal = 6.dp)
                    )
                } else if (slot != null) {
                    Text(
                        if (slot.literal) "\u201C${slot.text}\u201D" else slot.text,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        style = MaterialTheme.typography.titleSmall,
                        fontWeight = if (slot.emphasized) FontWeight.Bold else FontWeight.Medium,
                        color = if (slot.emphasized) colors.onSecondaryContainer else colors.onSurface,
                        modifier = Modifier.padding(horizontal = 6.dp)
                    )
                }
            }
        }
    }
}

@Composable
private fun KeyRow(content: @Composable RowScope.() -> Unit) {
    Row(
        Modifier.fillMaxWidth().height(KeyHeight),
        horizontalArrangement = Arrangement.spacedBy(KeyHGap),
        content = content
    )
}

@Composable
private fun RowScope.Key(
    registry: KeyRegistry,
    id: String,
    action: KeyAction,
    weight: Float,
    container: Color,
    pressedContainer: Color,
    rippleColor: Color,
    content: @Composable (pressed: Boolean) -> Unit,
) {
    val state = remember(id) { KeyState(action) }
    SideEffect { state.action = action }
    DisposableEffect(state) {
        registry.keys[id] = state
        onDispose { if (registry.keys[id] === state) registry.keys.remove(id) }
    }
    val pressed = state.pressed || state.active
    val scale by animateFloatAsState(
        if (pressed) 1.05f else 1f,
        spring(dampingRatio = 0.6f, stiffness = 4_200f),
        label = "keyScale"
    )
    val corner by animateDpAsState(
        if (pressed) 18.dp else 11.dp,
        spring(dampingRatio = 0.65f, stiffness = 3_200f),
        label = "keyCorner"
    )
    val bg by animateColorAsState(
        if (pressed) pressedContainer else container,
        if (pressed) snap() else tween(140),
        label = "keyBg"
    )
    val ripple = remember(id) { Animatable(1f) }
    LaunchedEffect(state.rippleTick) {
        if (state.rippleTick > 0) {
            try {
                ripple.snapTo(0f)
                ripple.animateTo(1f, tween(340, easing = FastOutSlowInEasing))
            } finally {
                ripple.snapTo(1f)
            }
        } else {
            ripple.snapTo(1f)
        }
    }
    Box(
        Modifier
            .weight(weight.coerceAtLeast(0.5f))
            .fillMaxHeight()
            .onGloballyPositioned { state.bounds = it.boundsInRoot() }
            .zIndex(if (pressed) 1f else 0f)
            .graphicsLayer {
                scaleX = scale
                scaleY = scale
                shape = RoundedCornerShape(corner)
                clip = true
            }
            .background(bg)
            .drawBehind {
                val p = ripple.value
                if (p < 1f) {
                    val maxR = sqrt(size.width * size.width + size.height * size.height)
                    drawCircle(
                        color = rippleColor.copy(alpha = 0.30f * (1f - p)),
                        radius = maxR * (0.15f + 0.85f * p),
                        center = state.rippleOrigin
                    )
                }
            },
        contentAlignment = Alignment.Center
    ) { content(pressed) }
}

@Composable
private fun RowScope.CharKey(
    registry: KeyRegistry,
    page: KeyboardPage,
    char: Char,
    upper: Boolean,
    weight: Float = 1f,
    functional: Boolean = false,
    altHint: String? = null,
    hintIcon: ImageVector? = null,
) {
    val colors = MaterialTheme.colorScheme
    Key(
        registry = registry,
        id = if (functional) "f-$char" else "${page.name}-$char",
        action = KeyAction.Type(char.toString(), altText = altHint),
        weight = weight,
        container = if (functional) colors.secondaryContainer else colors.surfaceContainerHighest,
        pressedContainer = colors.primaryContainer,
        rippleColor = colors.primary,
    ) { pressed ->
        Box(Modifier.fillMaxSize()) {
            if (altHint != null) {
                Text(
                    altHint,
                    fontSize = 9.5.sp,
                    fontWeight = FontWeight.Medium,
                    color = (if (pressed) colors.onPrimaryContainer else colors.onSurfaceVariant).copy(alpha = 0.6f),
                    modifier = Modifier.align(Alignment.TopEnd).padding(top = 3.dp, end = 4.dp)
                )
            }
            if (hintIcon != null) {
                Icon(
                    hintIcon, null,
                    tint = (if (pressed) colors.onPrimaryContainer else colors.onSurfaceVariant).copy(alpha = 0.6f),
                    modifier = Modifier.align(Alignment.TopEnd).padding(top = 5.dp, end = 5.dp).size(11.dp)
                )
            }
            Text(
                if (upper) char.uppercaseChar().toString() else char.toString(),
                fontSize = 21.sp,
                fontWeight = FontWeight.Medium,
                color = if (pressed) colors.onPrimaryContainer else colors.onSurface,
                modifier = Modifier.align(Alignment.Center)
            )
        }
    }
}

@Composable
private fun RowScope.LabelKey(registry: KeyRegistry, id: String, action: KeyAction, label: String, weight: Float) {
    val colors = MaterialTheme.colorScheme
    Key(registry, id, action, weight, colors.secondaryContainer, colors.primaryContainer, colors.primary) { pressed ->
        Text(
            label,
            style = MaterialTheme.typography.labelLarge,
            fontWeight = FontWeight.SemiBold,
            color = if (pressed) colors.onPrimaryContainer else colors.onSecondaryContainer
        )
    }
}

@Composable
private fun RowScope.ShiftKey(registry: KeyRegistry, shift: ShiftState) {
    val colors = MaterialTheme.colorScheme
    val on = shift != ShiftState.Off
    Key(
        registry, "shift", KeyAction.Shift, 1.45f,
        container = if (on) colors.primaryContainer else colors.secondaryContainer,
        pressedContainer = colors.primary,
        rippleColor = colors.onPrimaryContainer,
    ) { pressed ->
        Icon(
            if (shift == ShiftState.Locked) Icons.Rounded.KeyboardCapslock else Icons.Rounded.ArrowUpward,
            "Shift",
            modifier = Modifier.size(21.dp),
            tint = when {
                pressed -> colors.onPrimary
                on -> colors.onPrimaryContainer
                else -> colors.onSecondaryContainer
            }
        )
    }
}

@Composable
private fun RowScope.BackspaceKey(registry: KeyRegistry) {
    val colors = MaterialTheme.colorScheme
    Key(registry, "backspace", KeyAction.Backspace, 1.45f, colors.secondaryContainer, colors.errorContainer, colors.error) { pressed ->
        Icon(
            Icons.AutoMirrored.Outlined.Backspace, "Delete",
            modifier = Modifier.size(20.dp),
            tint = if (pressed) colors.onErrorContainer else colors.onSecondaryContainer
        )
    }
}

@Composable
private fun RowScope.SpaceKey(registry: KeyRegistry) {
    val colors = MaterialTheme.colorScheme
    Key(registry, "space", KeyAction.Space, 5.15f, colors.surfaceContainerHighest, colors.primaryContainer, colors.primary) { pressed ->
        val state = registry.keys["space"]
        val dragging = state?.active == true
        val bias = state?.dragBias ?: 0f
        if (dragging) {
            Box(Modifier.fillMaxSize().padding(horizontal = 16.dp), contentAlignment = Alignment.Center) {
                Box(
                    Modifier
                        .fillMaxWidth()
                        .height(3.dp)
                        .clip(CircleShape)
                        .background(colors.onPrimaryContainer.copy(alpha = 0.22f))
                )
                Box(
                    Modifier
                        .graphicsLayer { translationX = bias * 52.dp.toPx() }
                        .size(width = 28.dp, height = 8.dp)
                        .clip(CircleShape)
                        .background(colors.primary)
                )
            }
        } else {
            Text(
                "Yap",
                style = MaterialTheme.typography.labelLarge,
                fontWeight = FontWeight.Medium,
                color = (if (pressed) colors.onPrimaryContainer else colors.onSurfaceVariant).copy(alpha = 0.55f)
            )
        }
    }
}

@Composable
private fun RowScope.EnterKey(registry: KeyRegistry, action: EnterAction) {
    val colors = MaterialTheme.colorScheme
    val icon = when (action) {
        EnterAction.Newline -> Icons.AutoMirrored.Rounded.KeyboardReturn
        EnterAction.Search -> Icons.Rounded.Search
        EnterAction.Send -> Icons.AutoMirrored.Rounded.Send
        EnterAction.Go, EnterAction.Next -> Icons.AutoMirrored.Rounded.ArrowForward
        EnterAction.Done -> Icons.Rounded.Check
    }
    Key(registry, "enter", KeyAction.Enter, 1.5f, colors.primary, colors.primaryContainer, colors.onPrimary) { pressed ->
        Icon(
            icon,
            "Enter",
            modifier = Modifier.size(21.dp),
            tint = if (pressed) colors.onPrimaryContainer else colors.onPrimary
        )
    }
}

package com.yapdictate.android.ime

import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.os.Build
import com.yapdictate.android.core.YapRepository
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

data class FreshClip(
    val text: String,
    /** Extracted OTP code if the clip looks like a one-time verification code, else null. */
    val otpCode: String? = null,
    val capturedAtMillis: Long = System.currentTimeMillis(),
) {
    val pasteValue: String get() = otpCode ?: text
    val displayPreview: String
        get() = otpCode ?: text.replace('\n', ' ').replace(Regex("\\s+"), " ").trim()
}

/**
 * Watches the system clipboard for recent copies and surfaces a one-tap paste pill inside
 * the Yap keyboard toolbar (automatically hiding sensitive/password clips and auto-detecting OTPs).
 */
class YapClipboardMonitor(
    context: Context,
    private val repository: YapRepository,
) {
    companion object {
        private const val FRESH_WINDOW_MS = 3 * 60_000L
        private val otpRegex = Regex("""(?<!\d)(\d{4,8})(?!\d)""")
        private val otpHintWords = listOf("code", "otp", "verify", "verification", "pin", "passcode", "login", "sign in", "2fa")
    }

    private val cm = context.applicationContext.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
    private var lastSeenText: String? = null

    private val _fresh = MutableStateFlow<FreshClip?>(null)
    val fresh: StateFlow<FreshClip?> = _fresh.asStateFlow()

    private val listener = ClipboardManager.OnPrimaryClipChangedListener {
        refreshFromSystem(isNewEvent = true)
    }

    fun start() {
        runCatching { cm.addPrimaryClipChangedListener(listener) }
        refreshFromSystem(isNewEvent = false)
    }

    /** Re-check current clipboard (Android only lets the active IME or foreground app read it). */
    fun refreshFromSystem(isNewEvent: Boolean = false) {
        val clip = runCatching { cm.primaryClip }.getOrNull() ?: return
        val desc = clip.description
        if (isSensitive(desc)) {
            _fresh.value = null
            return
        }
        if (clip.itemCount <= 0) return
        val raw = clip.getItemAt(0)?.text?.toString()?.trim().orEmpty()
        if (raw.isEmpty() || raw.length > 4_000) return

        val changed = raw != lastSeenText
        if (changed || isNewEvent) {
            lastSeenText = raw
            repository.recordClipboard(raw)
            // After a restart everything looks new, so go by when it was really copied.
            val now = System.currentTimeMillis()
            val copiedAt = desc?.timestamp?.takeIf { it in 1..now } ?: now
            _fresh.value = if (now - copiedAt <= FRESH_WINDOW_MS) FreshClip(raw, extractOtp(raw), copiedAt) else null
        } else {
            // Expire stale pill after 3 minutes so the toolbar stays uncluttered.
            val cur = _fresh.value
            if (cur != null && System.currentTimeMillis() - cur.capturedAtMillis > FRESH_WINDOW_MS) {
                _fresh.value = null
            }
        }
    }

    fun consumeFresh() {
        _fresh.value = null
    }

    fun activeFreshClip(): FreshClip? {
        val cur = _fresh.value ?: return null
        if (System.currentTimeMillis() - cur.capturedAtMillis > FRESH_WINDOW_MS) {
            _fresh.value = null
            return null
        }
        return cur
    }

    private fun isSensitive(desc: ClipDescription?): Boolean {
        if (desc == null) return false
        return if (Build.VERSION.SDK_INT >= 33) {
            desc.extras?.getBoolean(ClipDescription.EXTRA_IS_SENSITIVE, false) == true
        } else {
            desc.extras?.getBoolean("android.content.extra.IS_SENSITIVE", false) == true
        }
    }

    internal fun extractOtp(text: String): String? {
        val trimmed = text.trim()
        if (trimmed.length <= 8 && trimmed.all { it.isDigit() } && trimmed.length >= 4) {
            return trimmed
        }
        if (trimmed.length > 180) return null
        val lower = trimmed.lowercase()
        if (otpHintWords.none { it in lower }) return null
        return otpRegex.find(trimmed)?.groupValues?.getOrNull(1)
    }
}

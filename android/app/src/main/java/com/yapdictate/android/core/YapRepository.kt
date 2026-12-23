package com.yapdictate.android.core

import android.content.Context
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.File

/**
 * Shared local JSON repository accessed directly by the main Compose app, YapKeyboard IME,
 * Ambient foreground service, and Glance widgets — all running inside one process on Android!
 */
class YapRepository(context: Context) {

    private val dir = File(context.applicationContext.filesDir, "yap_store").apply { mkdirs() }
    private val json = Json {
        prettyPrint = false
        ignoreUnknownKeys = true
        // An unknown theme or mode falls back to its default instead of discarding every setting.
        coerceInputValues = true
        encodeDefaults = true
    }

    private val historyFile = File(dir, "history.json")
    private val turnsFile = File(dir, "turns.json")
    private val bookmarksFile = File(dir, "bookmarks.json")
    private val settingsFile = File(dir, "settings.json")
    private val syncFile = File(dir, "sync.json")
    private val clipboardFile = File(dir, "clipboard.json")

    private val _history = MutableStateFlow(readJson<List<YapDictationItem>>(historyFile) ?: emptyList())
    val history: StateFlow<List<YapDictationItem>> = _history.asStateFlow()

    private val _clipboardHistory = MutableStateFlow(readJson<List<YapClipboardItem>>(clipboardFile) ?: emptyList())
    val clipboardHistory: StateFlow<List<YapClipboardItem>> = _clipboardHistory.asStateFlow()

    private val _turns = MutableStateFlow(readJson<List<YapTranscriptTurn>>(turnsFile) ?: emptyList())
    val turns: StateFlow<List<YapTranscriptTurn>> = _turns.asStateFlow()

    private val _bookmarks = MutableStateFlow(readJson<List<YapMomentBookmark>>(bookmarksFile) ?: emptyList())
    val bookmarks: StateFlow<List<YapMomentBookmark>> = _bookmarks.asStateFlow()

    private val _settings = MutableStateFlow(readJson<YapSettings>(settingsFile) ?: YapSettings())
    val settings: StateFlow<YapSettings> = _settings.asStateFlow()

    private val _syncState = MutableStateFlow(readJson<YapSyncState>(syncFile) ?: YapSyncState())
    val syncState: StateFlow<YapSyncState> = _syncState.asStateFlow()

    private val _isAmbientListening = MutableStateFlow(false)
    val isAmbientListening: StateFlow<Boolean> = _isAmbientListening.asStateFlow()

    private val _isAmbientPaused = MutableStateFlow(false)
    /** Capture is on but the phone is face down, so the mic is off. */
    val isAmbientPaused: StateFlow<Boolean> = _isAmbientPaused.asStateFlow()

    fun setAmbientPaused(paused: Boolean) {
        _isAmbientPaused.value = paused
    }

    private val _activeMeetingStartedAt = MutableStateFlow<Long?>(null)
    val activeMeetingStartedAt: StateFlow<Long?> = _activeMeetingStartedAt.asStateFlow()

    private val _ambientLiveText = MutableStateFlow("")
    val ambientLiveText: StateFlow<String> = _ambientLiveText.asStateFlow()

    private val _ambientAudioLevel = MutableStateFlow(0f)
    val ambientAudioLevel: StateFlow<Float> = _ambientAudioLevel.asStateFlow()

    fun setAmbientState(listening: Boolean, meetingStartedAt: Long? = _activeMeetingStartedAt.value) {
        _isAmbientListening.value = listening
        _activeMeetingStartedAt.value = meetingStartedAt
    }

    fun updateAmbientLive(partial: String, level: Float) {
        _ambientLiveText.value = partial
        _ambientAudioLevel.value = level
    }

    fun formatDictation(raw: String): String {
        val s = _settings.value
        return YapTextFormatter.format(
            rawText = raw,
            config = s.formatting,
            vocabulary = s.activeVocabulary,
            snippets = s.activeSnippets
        )
    }

    fun addDictation(rawText: String, formattedText: String, source: YapDictationSource): YapDictationItem {
        val item = YapDictationItem(
            formattedText = formattedText,
            rawText = rawText,
            source = source
        )
        val updated = (listOf(item) + _history.value).take(200)
        _history.value = updated
        writeJson(historyFile, updated)
        return item
    }

    fun updateDictation(id: String, transform: (YapDictationItem) -> YapDictationItem): YapDictationItem? {
        var updatedItem: YapDictationItem? = null
        val updated = _history.value.map {
            if (it.id == id) transform(it).also { n -> updatedItem = n } else it
        }
        _history.value = updated
        writeJson(historyFile, updated)
        return updatedItem
    }

    fun deleteDictation(id: String) {
        val updated = _history.value.filterNot { it.id == id }
        _history.value = updated
        writeJson(historyFile, updated)

        updateSyncState { it.copy(deletedDictationIds = (it.deletedDictationIds + id).distinct().takeLast(500)) }
    }

    fun restoreDictation(item: YapDictationItem) {
        if (_history.value.any { it.id == item.id }) return
        val updated = (_history.value + item).sortedByDescending { it.createdAtMillis }.take(200)
        _history.value = updated
        writeJson(historyFile, updated)

        if (item.id in _syncState.value.deletedDictationIds) {
            updateSyncState { it.copy(deletedDictationIds = it.deletedDictationIds - item.id) }
        }
    }

    fun recordClipboard(rawText: String): YapClipboardItem? {
        val text = rawText.trim()
        if (text.isEmpty() || text.length > 4_000) return null
        val existing = _clipboardHistory.value.firstOrNull { it.text == text }
        val item = existing?.copy(createdAtMillis = System.currentTimeMillis())
            ?: YapClipboardItem(text = text)
        val rest = _clipboardHistory.value.filterNot { it.text == text }
        val pinned = (listOf(item) + rest).filter { it.pinned }.sortedByDescending { it.createdAtMillis }
        val unpinned = (listOf(item) + rest).filter { !it.pinned }.sortedByDescending { it.createdAtMillis }.take(24)
        val merged = (pinned + unpinned)
        _clipboardHistory.value = merged
        writeJson(clipboardFile, merged)
        return item
    }

    fun togglePinClipboard(id: String) {
        val updated = _clipboardHistory.value
            .map { if (it.id == id) it.copy(pinned = !it.pinned) else it }
            .sortedWith(compareByDescending<YapClipboardItem> { it.pinned }.thenByDescending { it.createdAtMillis })
        _clipboardHistory.value = updated
        writeJson(clipboardFile, updated)
    }

    fun deleteClipboard(id: String) {
        val updated = _clipboardHistory.value.filterNot { it.id == id }
        _clipboardHistory.value = updated
        writeJson(clipboardFile, updated)
    }

    fun clearUnpinnedClipboard() {
        val updated = _clipboardHistory.value.filter { it.pinned }
        _clipboardHistory.value = updated
        writeJson(clipboardFile, updated)
    }

    fun addTurn(
        text: String,
        speaker: String = "You",
        source: YapTurnSource = if (_activeMeetingStartedAt.value != null) YapTurnSource.MEETING else YapTurnSource.AMBIENT,
        tags: List<YapSoundTag> = inferTags(text),
        timestampMillis: Long = System.currentTimeMillis(),
        speakerKey: String? = null,
    ): YapTranscriptTurn {
        val turn = YapTranscriptTurn(
            speaker = speaker,
            text = text,
            source = source,
            soundTags = tags,
            timestampMillis = timestampMillis,
            speakerKey = speakerKey,
        )
        val updated = (_turns.value + turn).sortedBy { it.timestampMillis }.takeLast(500)
        _turns.value = updated
        writeJson(turnsFile, updated)
        return turn
    }

    fun updateTurn(id: String, transform: (YapTranscriptTurn) -> YapTranscriptTurn) {
        val updated = _turns.value.map { if (it.id == id) transform(it) else it }
        _turns.value = updated
        writeJson(turnsFile, updated)
    }

    fun addBookmark(note: String = ""): YapMomentBookmark {
        val meetingStart = _activeMeetingStartedAt.value
        val now = System.currentTimeMillis()
        val offsetSec = if (meetingStart != null) ((now - meetingStart) / 1000L).toInt().coerceAtLeast(0) else 0
        val source = if (meetingStart != null) YapTurnSource.MEETING else YapTurnSource.AMBIENT
        val bm = YapMomentBookmark(
            timestampMillis = now,
            offsetSeconds = offsetSec,
            source = source,
            note = note
        )
        val updated = (_bookmarks.value + bm).takeLast(200)
        _bookmarks.value = updated
        writeJson(bookmarksFile, updated)
        return bm
    }

    /** Rename a voice everywhere it appears (by cluster key, or by its old label for older turns). */
    fun renameSpeaker(key: String?, oldName: String, newName: String) {
        val updated = _turns.value.map {
            if ((key != null && it.speakerKey == key) || (key == null && it.speaker == oldName)) it.copy(speaker = newName) else it
        }
        _turns.value = updated
        writeJson(turnsFile, updated)
    }

    /** Two voice clusters turned out to be one person: relabel the absorbed one's turns. */
    fun mergeSpeakers(fromKeys: List<String>, toKey: String, toName: String) {
        if (fromKeys.isEmpty()) return
        val keys = fromKeys.toSet()
        val updated = _turns.value.map {
            if (it.speakerKey in keys || it.speakerKey == toKey) it.copy(speakerKey = toKey, speaker = toName) else it
        }
        _turns.value = updated
        writeJson(turnsFile, updated)
    }

    fun clearTimeline() {
        _turns.value = emptyList()
        _bookmarks.value = emptyList()
        writeJson(turnsFile, emptyList<YapTranscriptTurn>())
        writeJson(bookmarksFile, emptyList<YapMomentBookmark>())
    }

    fun seedSampleConversation() {
        val now = System.currentTimeMillis()
        val sample = listOf(
            YapTranscriptTurn(
                speaker = "Alex",
                text = "Should we ship the Material 3 Expressive keyboard and Glance widgets together for Android?",
                timestampMillis = now - 360_000L,
                source = YapTurnSource.MEETING,
                soundTags = listOf(YapSoundTag.QUESTION)
            ),
            YapTranscriptTurn(
                speaker = "Sam",
                text = "Yes, let's build both natively on the Pixel 9 Pro and hook straight into the Mac Sync protocol.",
                timestampMillis = now - 280_000L,
                source = YapTurnSource.MEETING,
                soundTags = listOf(YapSoundTag.DECISION)
            ),
            YapTranscriptTurn(
                speaker = "Alex",
                text = "Awesome — make sure Auto-Paste to Mac works from the Quick Dictate widget and the keyboard too.",
                timestampMillis = now - 160_000L,
                source = YapTurnSource.MEETING,
                soundTags = listOf(YapSoundTag.ACTION_ITEM)
            ),
            YapTranscriptTurn(
                speaker = "Sam",
                text = "Done, we'll also add a Quick Settings tile and real-time audio waveform feedback.",
                timestampMillis = now - 60_000L,
                source = YapTurnSource.MEETING,
                soundTags = listOf(YapSoundTag.FOCUS)
            )
        )
        val merged = (_turns.value + sample).sortedBy { it.timestampMillis }.takeLast(500)
        _turns.value = merged
        writeJson(turnsFile, merged)
    }

    fun updateSettings(transform: (YapSettings) -> YapSettings) {
        val updated = transform(_settings.value)
        _settings.value = updated
        writeJson(settingsFile, updated)
    }

    @Synchronized
    fun updateSyncState(transform: (YapSyncState) -> YapSyncState) {
        val updated = transform(_syncState.value)
        _syncState.value = updated
        writeJson(syncFile, updated)
    }

    /** The pairing with [token] is encrypted from now on. False if that couldn't be written down. */
    fun keepSealed(token: String, keyName: String): Boolean {
        updateSyncState { if (it.token == token) it.copy(sealedKey = keyName) else it }
        val saved = readJson<YapSyncState>(syncFile) ?: return false
        return saved.token != token || saved.sealedKey == keyName
    }

    fun mergeSyncResponse(response: YapSyncResponse) {
        val deletedIds = _syncState.value.deletedDictationIds.toSet()

        // 1. Union dictations by ID
        val dictMap = _history.value.associateBy { it.id }.toMutableMap()
        for (remote in response.dictations) {
            if (remote.id in deletedIds) continue
            if (!dictMap.containsKey(remote.id)) {
                dictMap[remote.id] = YapDictationItem(
                    id = remote.id,
                    formattedText = remote.text,
                    rawText = remote.rawText.ifBlank { remote.text },
                    createdAtMillis = (remote.createdAt * 1000.0).toLong(),
                    source = YapDictationSource.fromWire(remote.source),
                    wordCount = remote.wordCount.takeIf { it > 0 } ?: YapDictationItem.countWords(remote.text)
                )
            }
        }
        val mergedHistory = dictMap.values.sortedByDescending { it.createdAtMillis }.take(200)
        _history.value = mergedHistory
        writeJson(historyFile, mergedHistory)

        // 2. Union ambient turns by ID
        val turnMap = _turns.value.associateBy { it.id }.toMutableMap()
        for (remote in response.ambientTurns) {
            if (!turnMap.containsKey(remote.id)) {
                turnMap[remote.id] = YapTranscriptTurn(
                    id = remote.id,
                    speaker = remote.speaker,
                    text = remote.text,
                    timestampMillis = (remote.timestamp * 1000.0).toLong(),
                    source = YapTurnSource.fromWire(remote.source),
                    soundTags = inferTags(remote.text)
                )
            }
        }
        val mergedTurns = turnMap.values.sortedBy { it.timestampMillis }.takeLast(500)
        _turns.value = mergedTurns
        writeJson(turnsFile, mergedTurns)

        // 3. Last-write-wins vocabulary & snippets
        updateSettings { current ->
            val vocabMap = current.vocabulary.associateBy { it.id }.toMutableMap()
            for (rv in response.vocabulary) {
                val local = vocabMap[rv.id]
                if (local == null || rv.updatedAt >= local.updatedAtSeconds) {
                    vocabMap[rv.id] = YapVocabularyEntry(
                        id = rv.id,
                        spokenForm = rv.spoken,
                        replacement = rv.replacement,
                        updatedAtSeconds = rv.updatedAt,
                        isDeleted = rv.deleted
                    )
                }
            }

            val snipMap = current.snippets.associateBy { it.id }.toMutableMap()
            for (rs in response.snippets) {
                val local = snipMap[rs.id]
                if (local == null || rs.updatedAt >= local.updatedAtSeconds) {
                    snipMap[rs.id] = YapSnippet(
                        id = rs.id,
                        trigger = rs.trigger,
                        expansion = rs.expansion,
                        updatedAtSeconds = rs.updatedAt,
                        isDeleted = rs.deleted
                    )
                }
            }

            current.copy(
                vocabulary = vocabMap.values.toList(),
                snippets = snipMap.values.toList()
            )
        }

        updateSyncState {
            it.copy(
                macName = response.macName.ifBlank { it.macName },
                lastSyncedAtSeconds = if (response.serverTime > 0) response.serverTime else System.currentTimeMillis() / 1000.0,
                lastErrorMessage = null
            )
        }
    }

    private fun inferTags(text: String): List<YapSoundTag> {
        val lower = text.lowercase()
        val tags = mutableListOf<YapSoundTag>()
        if (lower.contains("decided") || lower.contains("let's go with") || lower.contains("agreed")) {
            tags.add(YapSoundTag.DECISION)
        }
        if (lower.contains("todo") || lower.contains("need to") || lower.contains("make sure") || lower.contains("action")) {
            tags.add(YapSoundTag.ACTION_ITEM)
        }
        if (text.contains("?")) {
            tags.add(YapSoundTag.QUESTION)
        }
        return tags
    }

    private inline fun <reified T> readJson(file: File): T? {
        if (!file.exists()) return null
        return runCatching { json.decodeFromString<T>(file.readText()) }.getOrNull()
    }

    private inline fun <reified T> writeJson(file: File, value: T) {
        runCatching {
            val tmp = File(file.parentFile, "${file.name}.tmp")
            tmp.writeText(json.encodeToString(value))
            tmp.renameTo(file)
        }
    }
}

package com.yapdictate.android.ime

import android.content.Context
import android.util.Log
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import kotlin.math.abs
import kotlin.math.ln
import kotlin.math.min

/** One dictionary word. [path] is the key path a finger traces when gliding it. */
class WordEntry(val word: String, val lower: String, val freq: Int, val offensive: Boolean) {
    /** Acronyms like "SGP" are valid but never offered as suggestions. */
    val acronym: Boolean = word.length >= 2 && word.count { it.isUpperCase() } >= 2

    val path: String = buildString {
        for (ch in lower) if (ch in 'a'..'z' && (isEmpty() || last() != ch)) append(ch)
    }
}

data class Scored(val word: String, val distance: Float, val score: Float)

data class SuggestResult(
    val typed: String,
    val valid: Boolean,
    /** What the word becomes when the user hits space, or null to leave it alone. */
    val autocorrect: String?,
    val candidates: List<String>,
)

@Serializable
private data class LearnedWords(
    val unigrams: Map<String, Int> = emptyMap(),
    val bigrams: Map<String, Map<String, Int>> = emptyMap(),
)

/** The built-in next-word table, searched in place: the file is sorted, so nothing is unpacked. */
internal class NextWords(private val bytes: ByteArray) {
    /** Likely next words for [context] with their chances (0–1), best first; null if unknown. */
    operator fun get(context: String): List<Pair<String, Float>>? {
        var lo = 0
        var hi = bytes.size
        while (lo < hi) {
            var line = (lo + hi) ushr 1
            while (line > lo && bytes[line - 1] != NEWLINE) line--
            var at = line
            var i = 0
            while (i < context.length && bytes[at].toInt() == context[i].code) { i++; at++ }
            val order = when {
                i < context.length -> context[i].code - bytes[at]
                bytes[at] == TAB -> 0
                else -> -1
            }
            if (order < 0) { hi = line; continue }
            var end = at
            while (end < bytes.size && bytes[end] != NEWLINE) end++
            if (order == 0) {
                val cells = String(bytes, at + 1, end - at - 1, Charsets.US_ASCII).split(' ')
                return (0 until cells.size / 2).map { cells[it * 2] to cells[it * 2 + 1].toInt() / 1000f }
            }
            lo = end + 1
        }
        return null
    }

    private companion object {
        const val NEWLINE = '\n'.code.toByte()
        const val TAB = '\t'.code.toByte()
    }
}

/**
 * On-device English word model for the keyboard: completions, keyboard-aware typo
 * correction, next-word prediction that adapts to what you type and dictate, and the
 * candidate index used by glide typing.
 *
 * Word list: AOSP LatinIME en_US (Apache 2.0), see assets/dict/ATTRIBUTION.txt.
 */
object YapWords {
    private const val TAG = "YapWords"

    private class Data(
        val byLower: Map<String, WordEntry>,
        val sorted: Array<WordEntry>,
        val byFirst: Array<List<WordEntry>>,
        val shortcuts: Map<String, String>,
    )

    @Volatile private var data: Data? = null
    @Volatile private var nextWords: NextWords? = null
    private val loadLock = Mutex()
    private val json = Json { ignoreUnknownKeys = true }

    private val userFreq = ConcurrentHashMap<String, Int>()
    private val bigrams = ConcurrentHashMap<String, ConcurrentHashMap<String, Int>>()
    @Volatile private var userDirty = false

    val isReady: Boolean get() = data != null

    // ---------- loading ----------

    suspend fun load(context: Context) = loadLock.withLock {
        if (data != null) return@withLock
        withContext(Dispatchers.IO) {
            val started = System.currentTimeMillis()
            build(
                context.assets.open("dict/en_words.tsv").bufferedReader().readLines(),
                context.assets.open("dict/en_shortcuts.tsv").bufferedReader().readLines(),
            )
            useNextWords(context.assets.open("dict/en_next.tsv").use { it.readBytes() })
            loadUser(context)
            Log.d(TAG, "loaded ${data?.byLower?.size} words in ${System.currentTimeMillis() - started}ms")
        }
    }

    /** Build the index from the raw asset lines (also used directly by unit tests). */
    internal fun build(wordLines: List<String>, shortcutLines: List<String>) {
        val entries = ArrayList<WordEntry>(wordLines.size)
        for (line in wordLines) {
            val parts = line.split('\t')
            if (parts.size >= 2) {
                val w = parts[0]
                entries += WordEntry(w, w.lowercase(), parts[1].toIntOrNull() ?: 0, parts.getOrNull(2) == "o")
            }
        }
        val shortcuts = HashMap<String, String>()
        for (line in shortcutLines) {
            val parts = line.split('\t')
            if (parts.size == 2) shortcuts[parts[0]] = parts[1]
        }
        // Highest-frequency spelling wins for each lowercase form ("may" over "May").
        val byLower = HashMap<String, WordEntry>(entries.size)
        for (e in entries) {
            val existing = byLower[e.lower]
            if (existing == null || e.freq > existing.freq) byLower[e.lower] = e
        }
        val sorted = byLower.values.sortedBy { it.lower }.toTypedArray()
        val buckets = Array(26) { ArrayList<WordEntry>() }
        byLower.values.sortedByDescending { it.freq }.forEach { e ->
            val first = e.path.firstOrNull() ?: return@forEach
            buckets[first - 'a'] += e
        }
        data = Data(byLower, sorted, Array(26) { buckets[it] }, shortcuts)
    }

    internal fun useNextWords(table: ByteArray) { nextWords = NextWords(table) }

    private fun userFile(context: Context) = File(context.filesDir, "yap_store/keyboard_learned.json")

    private fun loadUser(context: Context) {
        val f = userFile(context)
        if (!f.exists()) return
        runCatching {
            val learned = json.decodeFromString<LearnedWords>(f.readText())
            userFreq.putAll(learned.unigrams)
            learned.bigrams.forEach { (k, v) -> bigrams[k] = ConcurrentHashMap(v) }
        }
    }

    fun saveUser(context: Context) {
        if (!userDirty) return
        userDirty = false
        runCatching {
            val uni = userFreq.entries.sortedByDescending { it.value }.take(6_000).associate { it.key to it.value }
            val bi = bigrams.entries
                .sortedByDescending { e -> e.value.values.sum() }
                .take(4_000)
                .associate { (k, v) -> k to v.entries.sortedByDescending { it.value }.take(12).associate { it.key to it.value } }
            val f = userFile(context)
            f.parentFile?.mkdirs()
            val tmp = File(f.parentFile, f.name + ".tmp")
            tmp.writeText(json.encodeToString(LearnedWords.serializer(), LearnedWords(uni, bi)))
            tmp.renameTo(f)
        }
    }

    // ---------- learning ----------

    /** Record that [word] was used, optionally after [prev]. [boost] > 1 for deliberate choices. */
    fun learn(word: String, prev: String?, boost: Int = 1) {
        val w = word.trim().trim('\'', '-')
        if (w.isEmpty() || w.any { !it.isLetter() && it != '\'' && it != '-' }) return
        val lower = w.lowercase()
        userFreq.merge(lower, boost, Int::plus)
        if (!prev.isNullOrBlank()) {
            val p = prev.lowercase()
            bigrams.getOrPut(p) { ConcurrentHashMap() }.merge(w, 1, Int::plus)
        }
        userDirty = true
    }

    /** Learn every word in a sentence (used for dictations so the keyboard picks up your vocabulary). */
    fun learnText(text: String) {
        var prev: String? = null
        for (raw in text.split(Regex("\\s+"))) {
            val endsSentence = raw.endsWith('.') || raw.endsWith('!') || raw.endsWith('?')
            val w = raw.trim { !it.isLetter() && it != '\'' }
            if (w.isEmpty()) {
                prev = null
                continue
            }
            learn(w, prev)
            prev = if (endsSentence) null else w
        }
    }

    // ---------- lookups ----------

    fun isWord(word: String): Boolean {
        val lower = word.lowercase()
        return data?.byLower?.containsKey(lower) == true || (userFreq[lower] ?: 0) >= 2
    }

    private fun userBoost(lower: String): Float = (userFreq[lower] ?: 0).let { if (it == 0) 0f else ln(1f + it) * 1.4f }

    private fun freqScore(e: WordEntry): Float = e.freq / 32f + userBoost(e.lower)

    fun completions(prefix: String, limit: Int = 6): List<String> {
        val d = data ?: return emptyList()
        val p = prefix.lowercase()
        if (p.isEmpty()) return emptyList()
        // Lower bound binary search for the prefix range.
        var lo = 0
        var hi = d.sorted.size
        while (lo < hi) {
            val mid = (lo + hi) ushr 1
            if (d.sorted[mid].lower < p) lo = mid + 1 else hi = mid
        }
        val best = ArrayList<Pair<String, Float>>()
        var i = lo
        while (i < d.sorted.size && d.sorted[i].lower.startsWith(p)) {
            val e = d.sorted[i]
            if (!e.offensive && !e.acronym && e.lower != p) best += e.word to freqScore(e)
            i++
        }
        // Words you've taught it that aren't in the dictionary.
        userFreq.forEach { (w, c) ->
            if (c >= 2 && w.startsWith(p) && w != p && !d.byLower.containsKey(w)) best += w to (ln(1f + c) * 1.4f + 2f)
        }
        return best.sortedByDescending { it.second }.take(limit).map { it.first }
    }

    fun corrections(typed: String, limit: Int = 5): List<Scored> {
        val d = data ?: return emptyList()
        val lower = typed.lowercase()
        if (lower.length < 2) return emptyList()
        val first = lower.first()
        val maxDist = maxDistanceFor(lower.length) + 0.5f
        val firstLetters = buildSet {
            if (first in 'a'..'z') {
                add(first)
                addAll(Keys.neighbors(first))
            }
        }
        val out = ArrayList<Scored>()
        for (c in firstLetters) {
            for (e in d.byFirst[c - 'a']) {
                if (e.offensive || e.acronym || abs(e.lower.length - lower.length) > 2) continue
                val dist = Keys.distance(lower, e.lower, maxDist)
                if (dist > maxDist) continue
                val penalty = if (e.lower.firstOrNull() != first) 0.8f else 0f
                out += Scored(e.word, dist, freqScore(e) - dist * 2.8f - penalty)
            }
        }
        return out.sortedByDescending { it.score }.take(limit)
    }

    private fun maxDistanceFor(len: Int): Float = when {
        len <= 2 -> 0f
        len <= 4 -> 1.0f
        len <= 7 -> 1.6f
        else -> 2.0f
    }

    private val contractionShortcutsForRealWords = setOf("cant", "wont", "ill", "id", "whats", "hows", "whys", "hel", "shel")

    fun suggest(typed: String): SuggestResult {
        val d = data ?: return SuggestResult(typed, true, null, emptyList())
        val lower = typed.lowercase()
        val entry = d.byLower[lower]
        val valid = entry != null || (userFreq[lower] ?: 0) >= 2
        val allLower = typed == lower
        val hasDigits = typed.any { it.isDigit() }
        val mixedCase = typed.drop(1).any { it.isUpperCase() } && typed.any { it.isLowerCase() }

        var auto: String? = null
        if (allLower && !hasDigits) {
            val shortcut = d.shortcuts[lower]
            when {
                lower == "i" -> auto = "I"
                shortcut != null && (!valid || lower in contractionShortcutsForRealWords) -> auto = shortcut
                // Proper nouns and "I'm"-style words you typed in lowercase.
                entry != null && entry.word != typed && entry.word.lowercase() == lower && entry.word.any { it.isUpperCase() } ->
                    auto = entry.word
            }
        }

        val comps = completions(lower, 6)
        var corr: List<Scored> = emptyList()
        if (!valid && !hasDigits && lower.length >= 2) {
            corr = corrections(lower, 5)
            if (auto == null && !mixedCase) {
                val best = corr.firstOrNull()
                val second = corr.getOrNull(1)
                if (best != null && best.distance <= maxDistanceFor(lower.length) &&
                    (second == null || best.distance < 0.5f || best.score - second.score > 0.3f)
                ) {
                    auto = best.word
                }
            }
        }

        val autoCased = auto?.let { matchCase(typed, it) }
        val ordered = LinkedHashSet<String>()
        autoCased?.let { ordered += it }
        corr.forEach { ordered += matchCase(typed, it.word) }
        comps.forEach { ordered += matchCase(typed, it) }
        ordered.remove(typed)
        return SuggestResult(typed, valid, autoCased, ordered.toList())
    }

    /**
     * What probably comes after [prev] (and the word before it, [earlier]): everyday English to
     * start with, bent towards your own habits. A pairing you've used once barely counts; from
     * the second time on it moves up fast.
     */
    fun predict(prev: String?, earlier: String? = null, limit: Int = 3): List<String> {
        if (prev.isNullOrBlank()) return emptyList()
        val p = prev.lowercase()
        val table = nextWords
        val common = table?.let { t -> earlier?.let { t["${it.lowercase()} $p"] } ?: t[p] ?: t["*"] }.orEmpty()
        val yours = bigrams[p]?.entries?.map { it.key to it.value }.orEmpty()
        val total = yours.sumOf { it.second }

        class Guess(val word: String, var score: Float)
        val guesses = LinkedHashMap<String, Guess>()
        for ((w, chance) in common) guesses[w.lowercase()] = Guess(w, COMMON_WEIGHT * chance / (total + COMMON_WEIGHT))
        for ((w, n) in yours.sortedByDescending { it.second }) {
            guesses.getOrPut(w.lowercase()) { Guess(w, 0f) }.score += (n - ONCE_DISCOUNT) / (total + COMMON_WEIGHT)
        }
        return guesses.values.sortedByDescending { it.score }.take(limit).map { it.word }
    }

    private const val COMMON_WEIGHT = 6f
    private const val ONCE_DISCOUNT = 0.95f

    /** Candidates for glide typing: words starting near [firsts] and ending near [lasts]. */
    fun glideCandidates(firsts: Collection<Char>, lasts: Set<Char>, perFirst: Int = 6_000): Sequence<WordEntry> {
        val d = data ?: return emptySequence()
        return firsts.asSequence().flatMap { c ->
            if (c !in 'a'..'z') emptySequence()
            else d.byFirst[c - 'a'].asSequence().take(perFirst)
                .filter { !it.offensive && !it.acronym && it.path.length >= 2 && it.path.last() in lasts }
        }
    }

    fun glideScoreBonus(e: WordEntry): Float = freqScore(e)

    /** Make a suggestion match how the user is typing: "Hello", "HELLO", or as-is for proper nouns. */
    fun matchCase(typed: String, word: String): String {
        if (typed.isEmpty() || word.any { it.isUpperCase() }) return word
        return when {
            typed.length > 1 && typed.all { !it.isLetter() || it.isUpperCase() } -> word.uppercase()
            typed.first().isUpperCase() -> word.replaceFirstChar { it.uppercase() }
            else -> word
        }
    }
}

/** QWERTY geometry used for typo costs. */
object Keys {
    private val rows = listOf("qwertyuiop", "asdfghjkl", "zxcvbnm")
    private val offsets = floatArrayOf(0f, 0.5f, 1.5f)
    private val pos: Map<Char, Pair<Float, Float>> = buildMap {
        rows.forEachIndexed { r, row -> row.forEachIndexed { i, c -> put(c, (i + offsets[r]) to r.toFloat()) } }
    }
    private val neighborMap: Map<Char, Set<Char>> = pos.keys.associateWith { c ->
        val (x, y) = pos.getValue(c)
        pos.filter { (o, p) -> o != c && abs(p.second - y) <= 1f && abs(p.first - x) <= 1.1f }.keys
    }

    fun neighbors(c: Char): Set<Char> = neighborMap[c] ?: emptySet()

    private fun subCost(a: Char, b: Char): Float = if (b in neighbors(a)) 0.5f else 1f

    private fun indelCost(s: String, i: Int): Float {
        val c = s[i]
        return when {
            c == '\'' -> 0.15f
            c == '-' -> 0.3f
            i > 0 && s[i - 1] == c -> 0.15f // dropped/extra doubled letter ("helo" ↔ "hello")
            else -> 0.9f
        }
    }

    /** Keyboard-weighted Damerau-Levenshtein distance; returns a value > [max] as soon as it can't win. */
    fun distance(a: String, b: String, max: Float): Float {
        val n = a.length
        val m = b.length
        var prev2 = FloatArray(m + 1)
        var prev = FloatArray(m + 1)
        var cur = FloatArray(m + 1)
        for (j in 1..m) prev[j] = prev[j - 1] + indelCost(b, j - 1)
        for (i in 1..n) {
            cur[0] = prev[0] + indelCost(a, i - 1)
            var rowMin = cur[0]
            for (j in 1..m) {
                val ca = a[i - 1]
                val cb = b[j - 1]
                var v = min(
                    prev[j - 1] + if (ca == cb) 0f else subCost(ca, cb),
                    min(prev[j] + indelCost(a, i - 1), cur[j - 1] + indelCost(b, j - 1))
                )
                if (i > 1 && j > 1 && ca == b[j - 2] && a[i - 2] == cb && ca != cb) v = min(v, prev2[j - 2] + 0.7f)
                cur[j] = v
                if (v < rowMin) rowMin = v
            }
            if (rowMin > max) return max + 1f
            val t = prev2
            prev2 = prev
            prev = cur
            cur = t
        }
        return prev[m]
    }
}

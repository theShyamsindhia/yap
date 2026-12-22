package com.yapdictate.android.ime

import androidx.compose.ui.geometry.Offset
import kotlin.math.abs
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min

/**
 * Turns a glide trail over the letter keys into ranked words.
 *
 * Coordinates are normalised to key units so a miss by "half a key" costs the same horizontally
 * and vertically. Each candidate's key path is aligned to the trail with a monotonic DP (letters
 * must be visited in order), then combined with a shape distance, a length check, and the word's
 * frequency.
 */
object GlideDecoder {
    private const val N = 48

    fun decode(
        trail: List<Offset>,
        centers: Map<Char, Offset>,
        keyW: Float,
        keyH: Float,
        limit: Int = 4,
    ): List<String> {
        if (trail.size < 2 || centers.isEmpty() || keyW <= 0f || keyH <= 0f) return emptyList()
        val norm = { o: Offset -> Offset(o.x / keyW, o.y / keyH) }
        val pts = resample(trail.map(norm), N) ?: return emptyList()
        val keys = centers.mapValues { norm(it.value) }
        val pathLen = length(pts)
        if (pathLen < 0.6f) return emptyList()

        // Per-letter distance to every trail point, and the closest approach overall.
        val letters = ('a'..'z').filter { it in keys }
        val dist = Array(26) { FloatArray(N) { Float.MAX_VALUE } }
        val closest = FloatArray(26) { Float.MAX_VALUE }
        for (c in letters) {
            val k = keys.getValue(c)
            val row = dist[c - 'a']
            for (j in 0 until N) {
                val d = (pts[j] - k).getDistance()
                row[j] = d
                if (d < closest[c - 'a']) closest[c - 'a'] = d
            }
        }

        val starts = letters.sortedBy { dist[it - 'a'][0] }.filterIndexed { i, c -> i == 0 || dist[c - 'a'][0] < 1.1f }.take(3)
        val ends = letters.sortedBy { dist[it - 'a'][N - 1] }.filterIndexed { i, c -> i == 0 || dist[c - 'a'][N - 1] < 1.1f }.take(3).toSet()

        val scored = ArrayList<Pair<WordEntry, Float>>()
        val prevRow = FloatArray(N)
        val curRow = FloatArray(N)
        for (e in YapWords.glideCandidates(starts, ends)) {
            val p = e.path
            // Every letter must pass reasonably close to the trail.
            if (p.any { closest[it - 'a'] > 0.85f }) continue

            // Monotonic alignment: letter i sits at trail index j_i, with j non-decreasing.
            val first = dist[p[0] - 'a']
            for (j in 0 until N) prevRow[j] = if (j <= 3) first[j] + j * 0.05f else Float.MAX_VALUE
            for (i in 1 until p.length) {
                val row = dist[p[i] - 'a']
                var best = Float.MAX_VALUE
                for (j in 0 until N) {
                    if (prevRow[j] < best) best = prevRow[j]
                    curRow[j] = if (best == Float.MAX_VALUE) Float.MAX_VALUE else best + row[j]
                }
                System.arraycopy(curRow, 0, prevRow, 0, N)
            }
            var end = Float.MAX_VALUE
            for (j in N - 4 until N) end = min(end, prevRow[j])
            if (end == Float.MAX_VALUE) continue
            val align = end / p.length

            // Shape: how far the trail strays from the ideal key-to-key polyline.
            val ideal = resample(p.map { keys.getValue(it) }, N) ?: continue
            var shape = 0f
            for (j in 0 until N) shape += (ideal[j] - pts[j]).getDistance()
            shape /= N

            val idealLen = max(length(ideal), 0.3f)
            val lenPenalty = abs(ln(pathLen / idealLen))

            val score = -align * 4f - shape * 2.5f - lenPenalty * 1.2f + YapWords.glideScoreBonus(e) * 0.35f
            scored += e to score
        }
        return scored.sortedByDescending { it.second }
            .map { it.first.word }
            .distinctBy { it.lowercase() }
            .take(limit)
    }

    private fun length(pts: List<Offset>): Float {
        var l = 0f
        for (i in 1 until pts.size) l += (pts[i] - pts[i - 1]).getDistance()
        return l
    }

    /** Evenly spaced points along the polyline; a single point repeats. */
    private fun resample(pts: List<Offset>, n: Int): List<Offset>? {
        if (pts.isEmpty()) return null
        val total = length(pts)
        if (total == 0f) return List(n) { pts.first() }
        val step = total / (n - 1)
        val out = ArrayList<Offset>(n)
        out += pts.first()
        var acc = 0f
        var i = 1
        var prev = pts.first()
        while (i < pts.size && out.size < n) {
            val cur = pts[i]
            val seg = (cur - prev).getDistance()
            if (acc + seg >= step && seg > 0f) {
                val t = (step - acc) / seg
                val q = prev + (cur - prev) * t
                out += q
                prev = q
                acc = 0f
            } else {
                acc += seg
                prev = cur
                i++
            }
        }
        while (out.size < n) out += pts.last()
        return out
    }
}

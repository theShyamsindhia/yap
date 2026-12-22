package com.yapdictate.android.speech

import android.annotation.SuppressLint
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.ParcelFileDescriptor
import android.util.Log
import java.io.IOException
import java.io.OutputStream
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import kotlin.math.log10
import kotlin.math.sqrt

/**
 * Yap owns the microphone: 16 kHz mono PCM from AudioRecord is
 *  1) streamed into the speech recognizer through a pipe (RecognizerIntent.EXTRA_AUDIO_SOURCE),
 *  2) kept in a rolling buffer so we can work out *who* said each utterance,
 *  3) watched by a voice-activity detector that marks utterance boundaries (the pauses where
 *     people hand over), so each recognized utterance maps to exactly one stretch of audio.
 *
 * The pipe is written from its own thread, so a slow recognizer can never stall capture; on a
 * boundary the next pipe is opened immediately and audio queues in it until the recognizer's next
 * session starts reading.
 */
class YapAudioFeed(private val stereo: Boolean = false) {
    companion object {
        const val SAMPLE_RATE = 16_000
        private const val FRAME = 320 // 20 ms
        private const val BUFFER_SECONDS = 90
        private const val TAG = "YapAudioFeed"

        // Utterance segmentation (frames of 20 ms)
        private const val START_FRAMES = 3         // 60 ms of speech starts an utterance
        private const val END_SILENCE_FRAMES = 17  // ~340 ms pause ends it
        private const val MIN_UTTERANCE_FRAMES = 30 // ≥ 0.6 s, else keep going
        private const val MAX_UTTERANCE_FRAMES = 600 // 12 s hard cut
    }

    private val ring = ShortArray(SAMPLE_RATE * BUFFER_SECONDS)
    /** The second microphone, kept only for working out where a voice came from. */
    private val ring2: ShortArray? = if (stereo) ShortArray(SAMPLE_RATE * BUFFER_SECONDS) else null
    @Volatile private var channels = 1
    /** Total samples ever captured; ring index = written % ring.size. */
    @Volatile var written = 0L
        private set

    @Volatile private var running = false
    private var record: AudioRecord? = null
    private var captureThread: Thread? = null
    private var writerThread: Thread? = null

    private sealed interface Item
    private class Chunk(val bytes: ByteArray) : Item
    private class SwitchTo(val out: OutputStream?) : Item
    private val queue = LinkedBlockingQueue<Item>(SAMPLE_RATE / FRAME * 8) // ≤ 8 s queued
    private var pendingRead: ParcelFileDescriptor? = null

    /** Latest frame level on the recognizer's familiar ~[-2, 10] dB scale. */
    @Volatile var levelDb = -2f
        private set
    var onLevel: ((Float) -> Unit)? = null
    /** Called (capture thread) when an utterance ends: sample range [start, end). */
    var onUtterance: ((LongRange) -> Unit)? = null

    val isRunning: Boolean get() = running

    @SuppressLint("MissingPermission")
    fun start(): Boolean {
        if (running) return true
        val r = (if (stereo) open(AudioFormat.CHANNEL_IN_STEREO) else null) ?: open(AudioFormat.CHANNEL_IN_MONO)
        if (r == null) {
            Log.w(TAG, "AudioRecord init failed")
            return false
        }
        channels = r.channelCount
        record = r
        running = true
        queue.clear()
        r.startRecording()
        captureThread = Thread({ captureLoop(r) }, "yap-audio").apply { priority = Thread.MAX_PRIORITY; start() }
        writerThread = Thread({ writerLoop() }, "yap-audio-pipe").apply { start() }
        Log.d(TAG, "capturing channels=$channels")
        return true
    }

    @SuppressLint("MissingPermission")
    private fun open(mask: Int): AudioRecord? {
        val minBuf = AudioRecord.getMinBufferSize(SAMPLE_RATE, mask, AudioFormat.ENCODING_PCM_16BIT)
        if (minBuf <= 0) return null
        val r = runCatching {
            AudioRecord(
                MediaRecorder.AudioSource.VOICE_RECOGNITION, SAMPLE_RATE, mask,
                AudioFormat.ENCODING_PCM_16BIT, maxOf(minBuf, FRAME * 4 * 16)
            )
        }.getOrNull() ?: return null
        if (r.state == AudioRecord.STATE_INITIALIZED) return r
        r.release()
        return null
    }

    // ---- capture + VAD ----

    private var noiseDb = 60f
    private var speechRun = 0
    private var silenceRun = 0
    private var inUtterance = false
    private var utteranceStart = 0L
    private var utteranceFrames = 0

    private fun captureLoop(r: AudioRecord) {
        val ch = channels
        val raw = ShortArray(FRAME * ch)
        while (running) {
            val n = r.read(raw, 0, raw.size) / ch
            if (n <= 0) continue
            var sum = 0.0
            val bytes = ByteArray(n * 2)
            for (i in 0 until n) {
                val s = raw[i * ch]
                val at = ((written + i) % ring.size).toInt()
                ring[at] = s
                if (ch == 2) ring2?.set(at, raw[i * 2 + 1])
                sum += s.toDouble() * s
                bytes[i * 2] = (s.toInt() and 0xff).toByte()
                bytes[i * 2 + 1] = ((s.toInt() shr 8) and 0xff).toByte()
            }
            val frameStart = written
            written += n
            val db = (20 * log10(sqrt(sum / n).coerceAtLeast(1.0))).toFloat()
            levelDb = ((db - 30) / 4).coerceIn(-2f, 10f)
            onLevel?.invoke(levelDb)
            if (!queue.offer(Chunk(bytes))) {
                queue.poll() // recognizer fell far behind: drop the oldest audio rather than stall
                queue.offer(Chunk(bytes))
            }
            vad(db, frameStart)
        }
    }

    private fun vad(db: Float, frameStart: Long) {
        // Noise floor: falls fast, rises slowly.
        noiseDb += (db - noiseDb) * (if (db < noiseDb) 0.3f else 0.005f)
        val speech = db > noiseDb + 9f && db > 38f
        if (speech) {
            speechRun++
            silenceRun = 0
        } else {
            silenceRun++
            speechRun = 0
        }
        if (!inUtterance) {
            if (speechRun >= START_FRAMES) {
                inUtterance = true
                utteranceStart = (frameStart - FRAME * (START_FRAMES + 5)).coerceAtLeast(0) // a little lead-in
                utteranceFrames = START_FRAMES
            }
            return
        }
        utteranceFrames++
        val ended = (silenceRun >= END_SILENCE_FRAMES && utteranceFrames >= MIN_UTTERANCE_FRAMES) ||
            utteranceFrames >= MAX_UTTERANCE_FRAMES
        if (ended) {
            inUtterance = false
            val end = written - FRAME * (silenceRun / 2) // keep a bit of the trailing pause
            onUtterance?.invoke(utteranceStart until end)
        }
    }

    // ---- pipe to the recognizer ----

    private fun writerLoop() {
        var out: OutputStream? = null
        while (running || queue.isNotEmpty()) {
            val item = queue.poll(200, TimeUnit.MILLISECONDS) ?: continue
            when (item) {
                is SwitchTo -> {
                    runCatching { out?.close() }
                    out = item.out
                }
                is Chunk -> {
                    val o = out ?: continue
                    try {
                        o.write(item.bytes)
                    } catch (_: IOException) {
                        runCatching { o.close() }
                        out = null
                    }
                }
            }
        }
        runCatching { out?.close() }
    }

    /**
     * The read end for the next recognizer session. If a boundary already opened the next pipe,
     * that one is returned (it may already hold queued audio), so nothing is lost between sessions.
     */
    @Synchronized
    fun newSession(): ParcelFileDescriptor {
        pendingRead?.let {
            pendingRead = null
            return it
        }
        val (read, write) = ParcelFileDescriptor.createPipe()
        queue.offer(SwitchTo(ParcelFileDescriptor.AutoCloseOutputStream(write)))
        return read
    }

    /**
     * End the current recognizer session at this point in the stream (it sees end-of-audio and
     * finalizes), and start filling the next session's pipe right away.
     */
    @Synchronized
    fun rotate() {
        runCatching { pendingRead?.close() }
        val (read, write) = ParcelFileDescriptor.createPipe()
        pendingRead = read
        queue.offer(SwitchTo(ParcelFileDescriptor.AutoCloseOutputStream(write)))
    }

    /** Copy captured audio between two absolute sample positions (clamped to what's buffered). */
    fun slice(from: Long, to: Long): ShortArray = slice(ring, from, to)

    /** The same stretch from the second microphone, or null when only one is available. */
    fun sliceSecond(from: Long, to: Long): ShortArray? = if (channels == 2) ring2?.let { slice(it, from, to) } else null

    private fun slice(ring: ShortArray, from: Long, to: Long): ShortArray {
        val end = minOf(to, written)
        val start = maxOf(from, end - ring.size + FRAME, 0L)
        if (end <= start) return ShortArray(0)
        val out = ShortArray((end - start).toInt())
        for (i in out.indices) out[i] = ring[((start + i) % ring.size).toInt()]
        return out
    }

    fun stop() {
        if (!running) return
        running = false
        queue.offer(SwitchTo(null))
        captureThread?.join(300)
        writerThread?.join(500)
        captureThread = null
        writerThread = null
        synchronized(this) {
            runCatching { pendingRead?.close() }
            pendingRead = null
        }
        record?.let { runCatching { it.stop() }; it.release() }
        record = null
        inUtterance = false
        Log.d(TAG, "stopped")
    }

    /** Absolute sample position for "now". */
    fun now(): Long = written
}

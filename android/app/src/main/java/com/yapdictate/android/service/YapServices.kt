package com.yapdictate.android.service

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.service.quicksettings.TileService
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import com.yapdictate.android.MainActivity
import com.yapdictate.android.QuickDictateActivity
import com.yapdictate.android.R
import com.yapdictate.android.speech.DictationState
import com.yapdictate.android.speech.YapSpeechEngine
import com.yapdictate.android.speech.YapMic
import com.yapdictate.android.speech.YapAudioFeed
import com.yapdictate.android.speech.YapSpeakers
import com.yapdictate.android.speech.MicDirection
import com.yapdictate.android.gestures.YapGestures
import com.yapdictate.android.meeting.Heard
import android.util.Log
import java.util.UUID
import com.yapdictate.android.widget.YapWidgets
import kotlinx.coroutines.flow.first
import com.yapdictate.android.yap
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch

/** Quick Settings tile → Quick Dictate overlay. */
class YapQuickTileService : TileService() {
    @SuppressLint("StartActivityAndCollapseDeprecated")
    override fun onClick() {
        super.onClick()
        val intent = Intent(this, QuickDictateActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (Build.VERSION.SDK_INT >= 34) {
            val pi = PendingIntent.getActivity(this, 0, intent, PendingIntent.FLAG_IMMUTABLE)
            startActivityAndCollapse(pi)
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(intent)
        }
    }
}

/**
 * Ambient capture: keeps a speech session open in a microphone foreground service and writes
 * each finished utterance into the Catch-Up timeline.
 */
class YapAmbientService : Service() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var engine: YapSpeechEngine? = null
    /** One utterance at a time, in order. */
    private val speakerThread = Dispatchers.Default.limitedParallelism(1)
    private var paused = false
    private var meeting = false

    private val gestures = object : YapGestures.Target {
        override fun onFaceDown() = setPaused(true)
        override fun onFaceUp() = setPaused(false)
        override fun onMoved() { scope.launch(speakerThread) { YapSpeakers.forgetDirections() } }
    }

    /** Face down: mic off until the phone is turned back over. */
    private fun setPaused(pause: Boolean) {
        val e = engine ?: return
        if (pause == paused) return
        paused = pause
        yap.repository.setAmbientPaused(pause)
        yap.haptics.play(if (pause) YapHaptic.SETTLE else YapHaptic.LIFT_OFF)
        getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, buildNotification(meeting, ""))
        if (pause) {
            e.stop()
        } else scope.launch {
            e.state.first { it !is DictationState.Listening && it !is DictationState.Finishing }
            if (!paused && YapMic.isFree) {
                e.reset()
                e.start()
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopSelf()
            return START_NOT_STICKY
        }
        meeting = intent?.getBooleanExtra(EXTRA_MEETING, false) == true
        ensureChannel()
        ServiceCompat.startForeground(
            this, NOTIFICATION_ID, buildNotification(meeting, ""),
            if (Build.VERSION.SDK_INT >= 30) ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE else 0
        )
        if (engine == null) startCapture(meeting)
        return START_NOT_STICKY
    }

    private fun startCapture(meeting: Boolean) {
        val repo = yap.repository
        repo.setAmbientState(true, if (meeting) System.currentTimeMillis() else null)
        scope.launch { YapWidgets.refresh(this@YapAmbientService) }
        // Who said it: Yap records the audio itself, and each recognized utterance is matched to a
        // voice on a background thread before it lands in the timeline.
        val feed = YapAudioFeed(stereo = repo.settings.value.speakerDirection)
        YapSpeakers.init(this)
        YapSpeakers.newSession()
        var lastCut = -1L
        val e = YapSpeechEngine(
            context = this,
            preferOnDevice = { repo.settings.value.preferOnDeviceRecognition },
            onSegment = { text, range ->
                val at = System.currentTimeMillis()
                if (!feed.isRunning) {
                    repo.addTurn(text, timestampMillis = at)
                } else {
                    val now = feed.now()
                    // Exact utterance audio when our VAD cut it; otherwise "since the last result".
                    val from = range?.first ?: if (lastCut < 0) now - YapAudioFeed.SAMPLE_RATE * 6L else maxOf(lastCut, now - YapAudioFeed.SAMPLE_RATE * 20L)
                    val to = range?.let { it.last + 1 } ?: now
                    lastCut = to
                    val pcm = feed.slice(from, to)
                    val second = feed.sliceSecond(from, to)
                    val endMs = at - (now - to) * 1000 / YapAudioFeed.SAMPLE_RATE
                    val startMs = endMs - (to - from) * 1000 / YapAudioFeed.SAMPLE_RATE
                    scope.launch(speakerThread) {
                        val bearing = second?.let { MicDirection.estimate(pcm, it) }
                        Log.d("YapDirection", "lag=${bearing?.lag} confidence=${bearing?.confidence} second=${second != null}")
                        val result = YapSpeakers.identify(pcm, bearing)
                        val loudness = YapSpeakers.loudness(pcm)
                        launch(Dispatchers.Main) {
                            val who = result?.match
                            val label = who?.label ?: YapSpeakers.OWNER
                            if (yap.meetingLink.isConnected) {
                                val owner = who?.label == YapSpeakers.OWNER
                                val heard = Heard(
                                    id = UUID.randomUUID().toString(), text = text, startMs = startMs, endMs = endMs, loudness = loudness,
                                    speaker = label.takeUnless { owner || it.startsWith("Speaker ") || who == null }, owner = owner,
                                )
                                yap.meetingLink.localTurn(heard, label, who?.key)
                            } else {
                                repo.addTurn(text, speaker = label, timestampMillis = at, speakerKey = who?.key)
                            }
                            if (who != null && result.merged.isNotEmpty()) repo.mergeSpeakers(result.merged, who.key, who.label)
                        }
                    }
                }
            },
            tag = "ambient",
            audioFeed = feed,
            streamToRecognizer = true,
        )
        engine = e
        e.start()
        yap.gestures.attach(gestures, YapGestures.PRIORITY_CAPTURE)
        scope.launch {
            e.state.collectLatest { st ->
                when (st) {
                    is DictationState.Listening -> {
                        repo.updateAmbientLive(st.text.takeLast(160), e.level.value)
                    }
                    is DictationState.Error, is DictationState.Done, DictationState.Idle -> {
                        if (st == DictationState.Idle && !e.wasPreempted) return@collectLatest
                        // Someone is dictating: wait until they're done with the mic, then resume.
                        YapMic.owner.first { it == null }
                        kotlinx.coroutines.delay(1_200)
                        if (YapMic.isFree && !paused) {
                            e.reset()
                            e.start()
                        }
                    }
                    else -> Unit
                }
            }
        }
        scope.launch {
            e.level.collectLatest { lvl -> repo.updateAmbientLive(repo.ambientLiveText.value, lvl) }
        }
    }

    override fun onDestroy() {
        yap.gestures.detach(gestures)
        engine?.destroy()
        engine = null
        yap.repository.setAmbientPaused(false)
        yap.repository.setAmbientState(false, null)
        yap.repository.updateAmbientLive("", 0f)
        yap.scope.launch { YapWidgets.refresh(applicationContext) }
        scope.cancel()
        super.onDestroy()
    }

    private fun ensureChannel() {
        val nm = getSystemService(NotificationManager::class.java)
        if (nm.getNotificationChannel(CHANNEL) == null) {
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL, "Ambient capture", NotificationManager.IMPORTANCE_LOW)
            )
        }
    }

    private fun buildNotification(meeting: Boolean, text: String): Notification {
        val open = PendingIntent.getActivity(
            this, 1,
            Intent(this, MainActivity::class.java).putExtra(MainActivity.TabKey.name, MainActivity.TAB_CATCH_UP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val stop = PendingIntent.getService(
            this, 2, Intent(this, YapAmbientService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_IMMUTABLE
        )
        return NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_yap_wave)
            .setContentTitle(if (paused) "Paused" else if (meeting) "Yap is capturing this meeting" else "Yap is listening")
            .setContentText(if (paused) "Turn the phone face up to keep listening" else text.ifBlank { "Catch-Up builds as people talk" })
            .setOngoing(true)
            .setContentIntent(open)
            .addAction(0, "Stop", stop)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .build()
    }

    companion object {
        private const val CHANNEL = "yap_ambient"
        private const val NOTIFICATION_ID = 42
        private const val ACTION_STOP = "com.yapdictate.android.STOP_AMBIENT"
        private const val EXTRA_MEETING = "meeting"

        fun start(context: Context, meeting: Boolean) {
            ContextCompat.startForegroundService(
                context,
                Intent(context, YapAmbientService::class.java).putExtra(EXTRA_MEETING, meeting)
            )
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, YapAmbientService::class.java))
        }
    }
}

package com.yapdictate.android

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Bundle
import android.provider.Settings
import android.view.inputmethod.InputMethodManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.SystemBarStyle
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.spring
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.AutoAwesome
import androidx.compose.material.icons.outlined.History
import androidx.compose.material.icons.outlined.Mic
import androidx.compose.material.icons.outlined.Tune
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.History
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material3.ExperimentalMaterial3ExpressiveApi
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.ShortNavigationBar
import androidx.compose.material3.ShortNavigationBarItem
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.core.content.ContextCompat
import androidx.glance.action.ActionParameters
import com.yapdictate.android.speech.YapSpeechEngine
import com.yapdictate.android.speech.DictationState
import com.yapdictate.android.core.LOCAL_NETWORK_PERMISSION
import com.yapdictate.android.core.YapMacCompute
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import androidx.lifecycle.repeatOnLifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.Lifecycle
import com.yapdictate.android.gestures.YapGestures
import kotlinx.coroutines.CompletableDeferred
import com.yapdictate.android.ui.screens.CatchUpScreen
import com.yapdictate.android.ui.screens.DictateScreen
import com.yapdictate.android.ui.screens.HistoryScreen
import com.yapdictate.android.ui.screens.SettingsScreen
import com.yapdictate.android.ui.theme.YapTheme
import com.yapdictate.android.ui.theme.isDark

enum class YapTab(val label: String, val icon: ImageVector, val selectedIcon: ImageVector) {
    Dictate("Yap", Icons.Outlined.Mic, Icons.Rounded.Mic),
    History("History", Icons.Outlined.History, Icons.Rounded.History),
    CatchUp("Catch-Up", Icons.Outlined.AutoAwesome, Icons.Rounded.AutoAwesome),
    Settings("Settings", Icons.Outlined.Tune, Icons.Rounded.Tune),
}

/** Snapshot of the one-time setup steps, refreshed every time the app resumes. */
data class SetupStatus(
    val micGranted: Boolean,
    val keyboardEnabled: Boolean,
    val keyboardSelected: Boolean,
) {
    val complete: Boolean get() = micGranted && keyboardEnabled
}

class MainActivity : ComponentActivity() {

    companion object {
        val TabKey = ActionParameters.Key<String>("yap.tab")
        const val TAB_CATCH_UP = "catchup"
        const val EXTRA_REQUEST_MIC = "yap.requestMic"
    }

    lateinit var engine: YapSpeechEngine
        private set

    private var tab by mutableStateOf(YapTab.Dictate)
    private var setup by mutableStateOf(SetupStatus(false, false, false))
    private var resumeTick by mutableIntStateOf(0)

    private val micPermission = registerForActivityResult(ActivityResultContracts.RequestPermission()) {
        refreshSetup()
    }
    private val notificationPermission = registerForActivityResult(ActivityResultContracts.RequestPermission()) {}

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        engine = YapSpeechEngine(this, preferOnDevice = { yap.repository.settings.value.preferOnDeviceRecognition }, tag = "app", mac = yap.macCompute)
        handleIntent(intent)
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.RESUMED) {
                while (true) {
                    yap.macCompute.check()
                    delay(YapMacCompute.KEEP_FRESH_MS)
                }
            }
        }

        setContent {
            val settings by yap.repository.settings.collectAsState()
            YapTheme(settings.look) {
                val dark = settings.look.isDark()
                val backdrop = MaterialTheme.colorScheme.surface
                // Status and navigation icons follow Yap's brightness, not just the system's.
                LaunchedEffect(dark, backdrop) {
                    val style = if (dark) SystemBarStyle.dark(android.graphics.Color.TRANSPARENT)
                    else SystemBarStyle.light(android.graphics.Color.TRANSPARENT, android.graphics.Color.TRANSPARENT)
                    enableEdgeToEdge(style, style)
                    window.setBackgroundDrawable(android.graphics.drawable.ColorDrawable(backdrop.toArgb()))
                }
                YapRoot(
                    tab = tab,
                    onTab = {
                        if (it != tab) yap.haptics.lightClick()
                        tab = it
                    },
                    setup = setup,
                    resumeTick = resumeTick,
                    activity = this
                )
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleIntent(intent)
    }

    /** Raise to talk while Yap is open: dictate on the Yap tab, finish when lowered. */
    private val gestures = object : YapGestures.Target {
        override fun onRaised(): Boolean {
            if (!setup.micGranted || engine.isActive) return false
            tab = YapTab.Dictate
            yap.haptics.startListening()
            engine.reset()
            engine.start()
            return true
        }
        override fun onLowered(heardNothing: Boolean) { if (heardNothing) engine.cancel() else engine.stop() }
        override fun heardAnything(): Boolean = (engine.state.value as? DictationState.Listening)?.text?.isNotBlank() ?: true
        override fun onFaceDown() { if (engine.isActive) engine.stop() }
    }

    private var pendingPermissions: CompletableDeferred<Boolean>? = null
    private val permissionRequest = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { result ->
        pendingPermissions?.complete(result.values.all { it })
    }

    /** Ask for whatever is missing from [permissions]; true once they're all granted. */
    suspend fun ensurePermissions(permissions: List<String>): Boolean {
        val missing = permissions.filter { ContextCompat.checkSelfPermission(this, it) != PackageManager.PERMISSION_GRANTED }
        if (missing.isEmpty()) return true
        val answer = CompletableDeferred<Boolean>()
        pendingPermissions = answer
        permissionRequest.launch(missing.toTypedArray())
        return answer.await()
    }

    suspend fun ensureLocalNetwork(): Boolean =
        android.os.Build.VERSION.SDK_INT < 37 || ensurePermissions(listOf(LOCAL_NETWORK_PERMISSION))

    fun openAppSettings() {
        startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, android.net.Uri.fromParts("package", packageName, null)))
    }

    override fun onPause() {
        yap.gestures.detach(gestures)
        super.onPause()
    }

    override fun onResume() {
        super.onResume()
        yap.gestures.attach(gestures, YapGestures.PRIORITY_APP)
        refreshSetup()
        resumeTick++
    }

    override fun onStop() {
        super.onStop()
        if (engine.isActive) engine.stop()
    }

    override fun onDestroy() {
        engine.destroy()
        super.onDestroy()
    }

    private fun handleIntent(intent: Intent?) {
        if (intent?.getStringExtra(TabKey.name) == TAB_CATCH_UP) tab = YapTab.CatchUp
        if (intent?.data?.host == "catchup") tab = YapTab.CatchUp
        if (intent?.getBooleanExtra(EXTRA_REQUEST_MIC, false) == true) requestMic()
    }

    fun refreshSetup() {
        val imm = getSystemService(InputMethodManager::class.java)
        val enabled = imm.enabledInputMethodList.any { it.packageName == packageName }
        val current = Settings.Secure.getString(contentResolver, Settings.Secure.DEFAULT_INPUT_METHOD).orEmpty()
        setup = SetupStatus(
            micGranted = ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED,
            keyboardEnabled = enabled,
            keyboardSelected = current.startsWith("$packageName/"),
        )
    }

    fun requestMic() = micPermission.launch(Manifest.permission.RECORD_AUDIO)

    fun requestNotifications() {
        if (android.os.Build.VERSION.SDK_INT >= 33 &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            notificationPermission.launch(Manifest.permission.POST_NOTIFICATIONS)
        }
    }

    fun openKeyboardSettings() {
        startActivity(Intent(Settings.ACTION_INPUT_METHOD_SETTINGS))
    }

    fun showKeyboardPicker() {
        getSystemService(InputMethodManager::class.java).showInputMethodPicker()
    }
}

@OptIn(ExperimentalMaterial3ExpressiveApi::class)
@Composable
private fun YapRoot(
    tab: YapTab,
    onTab: (YapTab) -> Unit,
    setup: SetupStatus,
    resumeTick: Int,
    activity: MainActivity,
) {
    val snackbar = remember { SnackbarHostState() }
    LaunchedEffect(Unit) {
        activity.yap.events.collect { snackbar.showSnackbar(it) }
    }

    Scaffold(
        containerColor = MaterialTheme.colorScheme.surface,
        snackbarHost = { SnackbarHost(snackbar) },
        bottomBar = {
            ShortNavigationBar(containerColor = MaterialTheme.colorScheme.surfaceContainer) {
                YapTab.entries.forEach { t ->
                    ShortNavigationBarItem(
                        selected = t == tab,
                        onClick = { onTab(t) },
                        icon = { Icon(if (t == tab) t.selectedIcon else t.icon, null) },
                        label = { Text(t.label) }
                    )
                }
            }
        }
    ) { padding ->
        Box(Modifier.fillMaxSize().padding(padding).consumeWindowInsets(padding).imePadding()) {
            AnimatedContent(
                targetState = tab,
                transitionSpec = {
                    (fadeIn(spring(stiffness = Spring.StiffnessMediumLow)) +
                        scaleIn(spring(dampingRatio = 0.8f, stiffness = Spring.StiffnessMediumLow), initialScale = 0.94f))
                        .togetherWith(fadeOut(spring(stiffness = Spring.StiffnessHigh)))
                },
                label = "tab"
            ) { t ->
                when (t) {
                    YapTab.Dictate -> DictateScreen(activity, setup, onOpenHistory = { onTab(YapTab.History) })
                    YapTab.History -> HistoryScreen(activity, snackbar)
                    YapTab.CatchUp -> CatchUpScreen(activity)
                    YapTab.Settings -> SettingsScreen(activity, setup, resumeTick)
                }
            }
        }
    }
}

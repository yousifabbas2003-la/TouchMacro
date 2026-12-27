#!/usr/bin/env bash
set -euo pipefail
mkdir -p "TouchMacro/app"
cat > "TouchMacro/app/build.gradle.kts" <<'TM_EOF'
plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}
android {
    namespace = "com.example.touchmacro"
    compileSdk = 35
    defaultConfig {
        applicationId = "com.example.touchmacro"
        minSdk = 26
        targetSdk = 35
        versionCode = 1
        versionName = "1.0"
    }
    buildFeatures { compose = true }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
}
dependencies {
    implementation(platform("androidx.compose:compose-bom:2024.12.01"))
    implementation("androidx.compose.material3:material3")
    implementation("androidx.activity:activity-compose:1.9.3")
    implementation("androidx.core:core-ktx:1.15.0")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.8.7")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.8.7")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")
}
TM_EOF
mkdir -p "TouchMacro/app/src/main"
cat > "TouchMacro/app/src/main/AndroidManifest.xml" <<'TM_EOF'
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <uses-permission android:name="android.permission.SYSTEM_ALERT_WINDOW" />
    <uses-permission android:name="android.permission.FOREGROUND_SERVICE" />
    <uses-permission android:name="android.permission.FOREGROUND_SERVICE_SPECIAL_USE" />
    <uses-permission android:name="android.permission.POST_NOTIFICATIONS" />
    <application android:name=".App" android:label="@string/app_name"
        android:icon="@drawable/ic_macro" android:theme="@style/Theme.TouchMacro">
        <activity android:name=".MainActivity" android:exported="true">
            <intent-filter>
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.LAUNCHER" />
            </intent-filter>
        </activity>
        <service android:name=".OverlayService" android:exported="false"
            android:foregroundServiceType="specialUse">
            <property android:name="android.app.PROPERTY_SPECIAL_USE_FGS_SUBTYPE"
                android:value="User-controlled floating macro record and playback controls" />
        </service>
        <service android:name=".MacroAccessibilityService" android:exported="true"
            android:label="@string/app_name"
            android:permission="android.permission.BIND_ACCESSIBILITY_SERVICE">
            <intent-filter>
                <action android:name="android.accessibilityservice.AccessibilityService" />
            </intent-filter>
            <meta-data android:name="android.accessibilityservice"
                android:resource="@xml/accessibility_service_config" />
        </service>
    </application>
</manifest>
TM_EOF
mkdir -p "TouchMacro/app/src/main/java/com/example/touchmacro"
cat > "TouchMacro/app/src/main/java/com/example/touchmacro/Data.kt" <<'TM_EOF'
package com.example.touchmacro

import android.app.Application
import android.content.Context
import android.util.AtomicFile
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.UUID

enum class StepType { TAP, LONG_PRESS, SWIPE }

data class MacroStep(
    val id: String = UUID.randomUUID().toString(), val type: StepType,
    val startX: Float, val startY: Float, val endX: Float, val endY: Float,
    val startTimeMs: Long, val durationMs: Long
)

data class Macro(
    val id: String = UUID.randomUUID().toString(), val name: String,
    val createdAt: Long = System.currentTimeMillis(),
    val repeatUntilPaused: Boolean = true, val delayBetweenLoopsMs: Long = 1000,
    val steps: List<MacroStep>, val screenW: Int, val screenH: Int
)

class App : Application() {
    override fun onCreate() { super.onCreate(); Repo.init(this) }
}

object Repo {
    private lateinit var file: AtomicFile
    private val prefs by lazy { app.getSharedPreferences("prefs", Context.MODE_PRIVATE) }
    private lateinit var app: Context
    private val _macros = MutableStateFlow<List<Macro>>(emptyList())
    val macros = _macros.asStateFlow()
    private val _selected = MutableStateFlow<String?>(null)
    val selected = _selected.asStateFlow()

    fun init(context: Context) {
        app = context.applicationContext
        file = AtomicFile(File(app.filesDir, "macros.json"))
        _macros.value = runCatching { decode(String(file.readFully())) }.getOrDefault(emptyList())
        _selected.value = prefs.getString("selected", null)
    }

    fun selectedMacro() = _macros.value.find { it.id == _selected.value }

    fun select(id: String) {
        _selected.value = id
        prefs.edit().putString("selected", id).apply()
    }

    @Synchronized fun change(block: (List<Macro>) -> List<Macro>) {
        val next = block(_macros.value)
        val out = file.startWrite()
        try {
            out.write(encode(next).toByteArray())
            file.finishWrite(out)
            _macros.value = next
        } catch (e: Exception) {
            file.failWrite(out)
        }
    }

    fun update(id: String, f: (Macro) -> Macro) = change { l -> l.map { if (it.id == id) f(it) else it } }

    private fun encode(list: List<Macro>) = JSONArray(list.map { m ->
        JSONObject().put("id", m.id).put("name", m.name).put("createdAt", m.createdAt)
            .put("repeat", m.repeatUntilPaused).put("delay", m.delayBetweenLoopsMs)
            .put("w", m.screenW).put("h", m.screenH)
            .put("steps", JSONArray(m.steps.map { s ->
                JSONObject().put("id", s.id).put("type", s.type.name)
                    .put("sx", s.startX.toDouble()).put("sy", s.startY.toDouble())
                    .put("ex", s.endX.toDouble()).put("ey", s.endY.toDouble())
                    .put("t", s.startTimeMs).put("d", s.durationMs)
            }))
    }).toString()

    private fun JSONArray.objects() = List(length()) { getJSONObject(it) }
    private fun JSONObject.float(k: String) = getDouble(k).toFloat()

    private fun decode(text: String) = JSONArray(text).objects().map { m ->
        Macro(m.getString("id"), m.getString("name"), m.getLong("createdAt"),
            m.getBoolean("repeat"), m.getLong("delay"),
            m.getJSONArray("steps").objects().map { s ->
                MacroStep(s.getString("id"), StepType.valueOf(s.getString("type")),
                    s.float("sx"), s.float("sy"), s.float("ex"), s.float("ey"),
                    s.getLong("t"), s.getLong("d"))
            }, m.getInt("w"), m.getInt("h"))
    }
}
TM_EOF
mkdir -p "TouchMacro/app/src/main/java/com/example/touchmacro"
cat > "TouchMacro/app/src/main/java/com/example/touchmacro/MacroAccessibilityService.kt" <<'TM_EOF'
package com.example.touchmacro

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.Intent
import android.graphics.Path
import android.view.accessibility.AccessibilityEvent
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume

class MacroAccessibilityService : AccessibilityService() {
    companion object {
        @Volatile var instance: MacroAccessibilityService? = null
            private set
    }

    override fun onServiceConnected() { instance = this }
    override fun onUnbind(intent: Intent?): Boolean { instance = null; return super.onUnbind(intent) }
    override fun onDestroy() { instance = null; super.onDestroy() }
    override fun onAccessibilityEvent(event: AccessibilityEvent?) = Unit
    override fun onInterrupt() = Unit

    /** Call on the main thread. Returns false if the gesture was rejected or cancelled. */
    suspend fun perform(s: MacroStep, scaleX: Float, scaleY: Float): Boolean =
        suspendCancellableCoroutine { c ->
            val path = Path().apply {
                moveTo((s.startX * scaleX).coerceAtLeast(0f), (s.startY * scaleY).coerceAtLeast(0f))
                if (s.type == StepType.SWIPE)
                    lineTo((s.endX * scaleX).coerceAtLeast(0f), (s.endY * scaleY).coerceAtLeast(0f))
            }
            val duration = s.durationMs.coerceIn(1, GestureDescription.getMaxGestureDuration())
            val gesture = GestureDescription.Builder()
                .addStroke(GestureDescription.StrokeDescription(path, 0, duration)).build()
            val accepted = dispatchGesture(gesture, object : GestureResultCallback() {
                override fun onCompleted(g: GestureDescription?) { if (c.isActive) c.resume(true) }
                override fun onCancelled(g: GestureDescription?) { if (c.isActive) c.resume(false) }
            }, null)
            if (!accepted && c.isActive) c.resume(false)
        }
}
TM_EOF
mkdir -p "TouchMacro/app/src/main/java/com/example/touchmacro"
cat > "TouchMacro/app/src/main/java/com/example/touchmacro/MainActivity.kt" <<'TM_EOF'
package com.example.touchmacro

import android.Manifest
import android.content.ComponentName
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.core.app.NotificationManagerCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent { MaterialTheme { Surface(Modifier.fillMaxSize()) { Dashboard() } } }
    }

    private fun accessibilityEnabled(): Boolean {
        val mine = ComponentName(this, MacroAccessibilityService::class.java)
        return Settings.Secure.getString(contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES)
            .orEmpty().split(':').any { ComponentName.unflattenFromString(it) == mine }
    }

    @Composable
    private fun Dashboard(vm: MainViewModel = viewModel()) {
        val macros by vm.macros.collectAsStateWithLifecycle()
        val selected by vm.selected.collectAsStateWithLifecycle()
        var refresh by remember { mutableIntStateOf(0) }
        LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { refresh++ }
        val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { refresh++ }
        val (overlay, access, notify) = remember(refresh) {
            Triple(Settings.canDrawOverlays(this), accessibilityEnabled(),
                NotificationManagerCompat.from(this).areNotificationsEnabled())
        }
        var editing by remember { mutableStateOf<Macro?>(null) }

        LazyColumn(Modifier.safeDrawingPadding().padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            item {
                Permission("Display over other apps", overlay) {
                    startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:$packageName")))
                }
                Permission("Accessibility service", access) {
                    startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
                }
                Permission("Notifications", notify) {
                    if (Build.VERSION.SDK_INT >= 33 && !shouldShowRequestPermissionRationale(Manifest.permission.POST_NOTIFICATIONS)
                        && refresh < 2) ask.launch(Manifest.permission.POST_NOTIFICATIONS)
                    else startActivity(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                        .putExtra(Settings.EXTRA_APP_PACKAGE, packageName))
                }
                Button(enabled = overlay && access, modifier = Modifier.fillMaxWidth(), onClick = {
                    startForegroundService(Intent(this@MainActivity, OverlayService::class.java))
                }) { Text("Start floating controls") }
                if (macros.isEmpty()) Text("No macros yet. Start the controls and tap ● to record.")
            }
            items(macros, key = { it.id }) { m ->
                Card(onClick = { vm.select(m.id) }, modifier = Modifier.fillMaxWidth()) {
                    Row(Modifier.padding(8.dp), verticalAlignment = Alignment.CenterVertically) {
                        RadioButton(m.id == selected, onClick = { vm.select(m.id) })
                        Column(Modifier.weight(1f)) {
                            Text(m.name)
                            Text("${m.steps.size} steps, ${m.delayBetweenLoopsMs} ms loop delay",
                                style = MaterialTheme.typography.bodySmall)
                        }
                        TextButton({ editing = m }) { Text("Edit") }
                        TextButton({ vm.delete(m.id) }) { Text("Delete") }
                    }
                }
            }
        }

        editing?.let { m ->
            var name by remember(m.id) { mutableStateOf(m.name) }
            var wait by remember(m.id) { mutableStateOf(m.delayBetweenLoopsMs.toString()) }
            AlertDialog(onDismissRequest = { editing = null }, title = { Text("Edit macro") },
                text = {
                    Column {
                        OutlinedTextField(name, { name = it }, label = { Text("Name") })
                        OutlinedTextField(wait, { v -> wait = v.filter(Char::isDigit).take(7) },
                            label = { Text("Loop delay (ms)") },
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number))
                    }
                },
                confirmButton = {
                    TextButton({ vm.edit(m.id, name, wait.toLongOrNull() ?: 1000); editing = null }) { Text("Save") }
                },
                dismissButton = { TextButton({ editing = null }) { Text("Cancel") } })
        }
    }

    @Composable
    private fun Permission(title: String, granted: Boolean, open: () -> Unit) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text((if (granted) "✅ " else "❌ ") + title, Modifier.weight(1f))
            TextButton(open) { Text(if (granted) "Settings" else "Grant") }
        }
    }
}
TM_EOF
mkdir -p "TouchMacro/app/src/main/java/com/example/touchmacro"
cat > "TouchMacro/app/src/main/java/com/example/touchmacro/MainViewModel.kt" <<'TM_EOF'
package com.example.touchmacro

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch

class MainViewModel : ViewModel() {
    val macros = Repo.macros
    val selected = Repo.selected
    fun select(id: String) = Repo.select(id)
    fun delete(id: String) = io { Repo.change { l -> l.filterNot { it.id == id } } }
    fun edit(id: String, name: String, delayMs: Long) = io {
        Repo.update(id) { it.copy(name = name.ifBlank { it.name }, delayBetweenLoopsMs = delayMs) }
    }
    private fun io(block: () -> Unit) { viewModelScope.launch(Dispatchers.IO) { block() } }
}
TM_EOF
mkdir -p "TouchMacro/app/src/main/java/com/example/touchmacro"
cat > "TouchMacro/app/src/main/java/com/example/touchmacro/OverlayService.kt" <<'TM_EOF'
package com.example.touchmacro

import android.annotation.SuppressLint
import android.app.*
import android.content.Intent
import android.content.pm.ServiceInfo
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.IBinder
import android.os.SystemClock
import android.provider.Settings
import android.view.*
import android.widget.*
import kotlinx.coroutines.*
import kotlin.math.hypot

class OverlayService : Service() {
    private enum class State(val color: Int) {
        Idle(Color.LTGRAY), Recording(Color.RED), Playing(Color.GREEN), Paused(Color.YELLOW)
    }

    private val wm by lazy { getSystemService(WindowManager::class.java) }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var state = State.Idle
    private var pill: LinearLayout? = null
    private var capture: View? = null
    private var playJob: Job? = null
    private var forwardJob: Job? = null
    private var nextStep = 0
    private var playingId: String? = null
    private var repeat = true
    private val steps = mutableListOf<MacroStep>()
    private var recordStart = 0L
    private lateinit var label: TextView
    private lateinit var recordButton: Button
    private lateinit var playButton: Button
    private lateinit var repeatButton: Button

    private val pillParams = params(WindowManager.LayoutParams.WRAP_CONTENT, 0).apply { x = 20; y = 200 }

    private fun params(size: Int, extra: Int) = WindowManager.LayoutParams(
        size, size, WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
        WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or extra, PixelFormat.TRANSLUCENT
    ).apply { gravity = Gravity.TOP or Gravity.START }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        foreground()
        if (intent?.action == "STOP" || !Settings.canDrawOverlays(this)) stopSelf()
        else if (pill == null) showPill()
        return START_NOT_STICKY
    }

    private fun foreground() {
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel("overlay", "Overlay", NotificationManager.IMPORTANCE_LOW))
        val stop = PendingIntent.getService(this, 0,
            Intent(this, OverlayService::class.java).setAction("STOP"), PendingIntent.FLAG_IMMUTABLE)
        val n = Notification.Builder(this, "overlay").setSmallIcon(R.drawable.ic_macro)
            .setContentTitle("Macro controls active").setOngoing(true)
            .addAction(Notification.Action.Builder(null, "Stop", stop).build()).build()
        if (Build.VERSION.SDK_INT >= 34)
            startForeground(1, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        else startForeground(1, n)
    }

    @SuppressLint("ClickableViewAccessibility")
    private fun showPill() {
        val box = LinearLayout(this).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(20, 8, 12, 8)
            background = GradientDrawable().apply { setColor(0xEE222222.toInt()); cornerRadius = 60f }
        }
        label = TextView(this).apply { setPadding(8, 24, 20, 24) }
        var downX = 0f; var downY = 0f; var originX = 0; var originY = 0
        label.setOnTouchListener { _, e ->
            if (e.actionMasked == MotionEvent.ACTION_DOWN) {
                downX = e.rawX; downY = e.rawY; originX = pillParams.x; originY = pillParams.y
            } else if (e.actionMasked == MotionEvent.ACTION_MOVE) {
                pillParams.x = originX + (e.rawX - downX).toInt()
                pillParams.y = originY + (e.rawY - downY).toInt()
                refreshPill()
            }
            true
        }
        box.addView(label)
        fun button(text: String, action: () -> Unit) = Button(this).apply {
            this.text = text; minWidth = 0; minimumWidth = 0
            setTextColor(Color.WHITE); setBackgroundColor(Color.TRANSPARENT)
            val size = (44 * resources.displayMetrics.density).toInt()
            box.addView(this, LinearLayout.LayoutParams(size, size))
            setOnClickListener { action() }
        }
        recordButton = button("●") { if (state == State.Recording) finishRecording() else startRecording() }
        playButton = button("▶") { if (state == State.Playing) pause() else play() }
        repeatButton = button("↻") {
            repeat = !repeat
            Repo.selectedMacro()?.let { m -> Repo.update(m.id) { it.copy(repeatUntilPaused = repeat) } }
            render()
        }
        button("■") { if (state == State.Recording) finishRecording() else stopPlayback() }
        button("✕") { stopSelf() }
        repeat = Repo.selectedMacro()?.repeatUntilPaused ?: true
        runCatching { wm.addView(box, pillParams); pill = box; render() }
            .onFailure { toast("Overlay permission unavailable"); stopSelf() }
    }

    private fun render() {
        label.text = "● ${state.name}"
        label.setTextColor(state.color)
        recordButton.text = if (state == State.Recording) "◼" else "●"
        recordButton.setTextColor(Color.RED)
        playButton.text = if (state == State.Playing) "❚❚" else "▶"
        playButton.isEnabled = state != State.Recording
        repeatButton.alpha = if (repeat) 1f else 0.3f
    }

    private fun refreshPill() { pill?.let { runCatching { wm.updateViewLayout(it, pillParams) } } }

    private fun passThrough(view: View?, lp: WindowManager.LayoutParams, on: Boolean, alpha: Float) {
        val flag = WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE
        lp.flags = if (on) lp.flags or flag else lp.flags and flag.inv()
        lp.alpha = if (on) alpha else 1f
        view?.let { runCatching { wm.updateViewLayout(it, lp) } }
    }

    @Suppress("DEPRECATION")
    private fun screen(): Pair<Int, Int> =
        if (Build.VERSION.SDK_INT >= 30) wm.maximumWindowMetrics.bounds.let { it.width() to it.height() }
        else android.graphics.Point().also { wm.defaultDisplay.getRealSize(it) }.let { it.x to it.y }

    @SuppressLint("ClickableViewAccessibility")
    private fun startRecording() {
        val service = MacroAccessibilityService.instance ?: return toast("Enable the accessibility service")
        stopPlayback()
        steps.clear()
        val view = View(this).apply { setBackgroundColor(0x22FF0000) }
        val lp = params(WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS)
        if (Build.VERSION.SDK_INT >= 28)
            lp.layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
        var x = 0f; var y = 0f; var start = 0L; var travel = 0f
        val slop = ViewConfiguration.get(this).scaledTouchSlop
        view.setOnTouchListener { _, e ->
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> { x = e.rawX; y = e.rawY; start = e.eventTime; travel = 0f }
                MotionEvent.ACTION_MOVE -> travel = maxOf(travel, hypot(e.rawX - x, e.rawY - y))
                MotionEvent.ACTION_UP -> {
                    val duration = e.eventTime - start
                    val type = when {
                        maxOf(travel, hypot(e.rawX - x, e.rawY - y)) > slop -> StepType.SWIPE
                        duration >= ViewConfiguration.getLongPressTimeout() -> StepType.LONG_PRESS
                        else -> StepType.TAP
                    }
                    val step = MacroStep(type = type, startX = x, startY = y, endX = e.rawX, endY = e.rawY,
                        startTimeMs = start - recordStart, durationMs = duration)
                    steps += step
                    // Forward the gesture to the app underneath, then resume capturing.
                    forwardJob = scope.launch {
                        passThrough(view, lp, true, 0f)
                        passThrough(pill, pillParams, true, 0.5f)
                        delay(100)
                        service.perform(step, 1f, 1f)
                        passThrough(view, lp, false, 1f)
                        passThrough(pill, pillParams, false, 1f)
                    }
                }
            }
            true
        }
        runCatching {
            wm.addView(view, lp)
            capture = view
            // Re-add the pill so it sits above the capture layer.
            pill?.let { wm.removeViewImmediate(it); wm.addView(it, pillParams) }
            recordStart = SystemClock.uptimeMillis()
            state = State.Recording
            render()
        }.onFailure { removeCapture(); toast("Cannot record: overlay unavailable"); stopSelf() }
    }

    private fun removeCapture() {
        forwardJob?.cancel()
        capture?.let { runCatching { wm.removeViewImmediate(it) } }
        capture = null
        passThrough(pill, pillParams, false, 1f)
    }

    private fun finishRecording() {
        removeCapture()
        state = State.Idle
        if (steps.isEmpty()) toast("Nothing recorded") else {
            val (w, h) = screen()
            val macro = Macro(name = "Macro ${Repo.macros.value.size + 1}", repeatUntilPaused = repeat,
                steps = steps.toList(), screenW = w, screenH = h)
            Repo.change { it + macro }
            Repo.select(macro.id)
            toast("Saved ${macro.name}")
        }
        render()
    }

    private fun play() {
        val macro = Repo.selectedMacro()
        if (macro == null || macro.steps.isEmpty()) return toast("Select a non-empty macro")
        val service = MacroAccessibilityService.instance ?: return toast("Enable the accessibility service")
        val (w, h) = screen()
        if ((w > h) != (macro.screenW > macro.screenH)) return toast("Rotate to the recorded orientation")
        if (state != State.Paused || playingId != macro.id) { nextStep = 0; repeat = macro.repeatUntilPaused }
        playingId = macro.id
        state = State.Playing
        render()
        playJob = scope.launch {
            do {
                while (nextStep < macro.steps.size) {
                    val s = macro.steps[nextStep]
                    val previousEnd = macro.steps.getOrNull(nextStep - 1)?.let { it.startTimeMs + it.durationMs } ?: 0
                    delay((s.startTimeMs - previousEnd).coerceAtLeast(50))
                    if (MacroAccessibilityService.instance !== service) return@launch halt("Accessibility was turned off")
                    passThrough(pill, pillParams, true, 0.6f)
                    val ok = try {
                        service.perform(s, w.toFloat() / macro.screenW, h.toFloat() / macro.screenH)
                    } finally { passThrough(pill, pillParams, false, 1f) }
                    if (!ok) return@launch halt("Gesture was cancelled")
                    nextStep++
                }
                nextStep = 0
                if (repeat) delay(macro.delayBetweenLoopsMs.coerceAtLeast(100))
            } while (repeat)
            state = State.Idle
            render()
        }
    }

    private fun halt(message: String) { toast(message); pause() }
    private fun pause() { playJob?.cancel(); state = State.Paused; render() }
    private fun stopPlayback() { playJob?.cancel(); nextStep = 0; state = State.Idle; render() }
    private fun toast(message: String) { Toast.makeText(this, message, Toast.LENGTH_SHORT).show() }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        if (pill == null) return
        if (state == State.Recording) finishRecording() else if (state == State.Playing) pause()
        val (w, h) = screen()
        pillParams.x = pillParams.x.coerceIn(0, w / 2)
        pillParams.y = pillParams.y.coerceIn(0, h / 2)
        refreshPill()
    }

    override fun onDestroy() {
        scope.cancel()
        removeCapture()
        pill?.let { runCatching { wm.removeViewImmediate(it) } }
        pill = null
        super.onDestroy()
    }
}
TM_EOF
mkdir -p "TouchMacro/app/src/main/res/drawable"
cat > "TouchMacro/app/src/main/res/drawable/ic_macro.xml" <<'TM_EOF'
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="24dp" android:height="24dp" android:viewportWidth="24" android:viewportHeight="24">
    <path android:fillColor="#6750A4" android:pathData="M12,2a10,10 0,1 0,0.1 0zM9,7l8,5 -8,5z" />
</vector>
TM_EOF
mkdir -p "TouchMacro/app/src/main/res/values"
cat > "TouchMacro/app/src/main/res/values/strings.xml" <<'TM_EOF'
<resources>
    <string name="app_name">Touch Macro</string>
    <string name="a11y_description">Replays the taps and swipes you record. It does not read screen content.</string>
</resources>
TM_EOF
mkdir -p "TouchMacro/app/src/main/res/values"
cat > "TouchMacro/app/src/main/res/values/themes.xml" <<'TM_EOF'
<resources>
    <style name="Theme.TouchMacro" parent="android:Theme.Material.Light.NoActionBar" />
</resources>
TM_EOF
mkdir -p "TouchMacro/app/src/main/res/xml"
cat > "TouchMacro/app/src/main/res/xml/accessibility_service_config.xml" <<'TM_EOF'
<accessibility-service xmlns:android="http://schemas.android.com/apk/res/android"
    android:accessibilityEventTypes="typeWindowStateChanged"
    android:accessibilityFeedbackType="feedbackGeneric"
    android:canPerformGestures="true"
    android:canRetrieveWindowContent="false"
    android:description="@string/a11y_description" />
TM_EOF
mkdir -p "TouchMacro/."
cat > "TouchMacro/build.gradle.kts" <<'TM_EOF'
plugins {
    id("com.android.application") version "8.7.3" apply false
    id("org.jetbrains.kotlin.android") version "2.0.21" apply false
    id("org.jetbrains.kotlin.plugin.compose") version "2.0.21" apply false
}
TM_EOF
mkdir -p "TouchMacro/."
cat > "TouchMacro/gradle.properties" <<'TM_EOF'
android.useAndroidX=true
org.gradle.jvmargs=-Xmx2g
TM_EOF
mkdir -p "TouchMacro/."
cat > "TouchMacro/settings.gradle.kts" <<'TM_EOF'
pluginManagement { repositories { google(); mavenCentral(); gradlePluginPortal() } }
dependencyResolutionManagement { repositories { google(); mavenCentral() } }
rootProject.name = "TouchMacro"
include(":app")
TM_EOF
echo "Project created in ./TouchMacro"

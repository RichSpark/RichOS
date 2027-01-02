package dev.richos.android.app

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Build
import android.os.Bundle
import android.view.ViewTreeObserver
import dev.richos.android.design.FieldStore
import dev.richos.android.design.Speckle
import androidx.activity.compose.BackHandler
import androidx.activity.compose.ReportDrawnWhen
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.draw.drawWithContent
import dev.richos.android.ui.composer.DraftLink
import dev.richos.android.ui.composer.LocalDraftLink
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.LifecycleResumeEffect
import dev.richos.android.ui.model.ScannerCamera
import dev.richos.android.ui.pairing.CameraFeed
import dev.richos.android.ui.pairing.pairingEntry
import android.graphics.Color as AndroidColor
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.view.WindowCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.richos.android.BuildConfig
import dev.richos.android.core.AppState
import dev.richos.android.core.Echoes
import dev.richos.android.core.Session
import dev.richos.android.core.Theme
import dev.richos.android.design.phoneTheme
import dev.richos.android.platform.NotificationTaps
import dev.richos.android.platform.ReadReplies
import dev.richos.android.platform.StagedPhotos
import dev.richos.android.ui.attach.LocalPhotoPixels
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.repeatOnLifecycle
import kotlinx.coroutines.launch
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.collectLatest
import dev.richos.android.ui.RichApp
import dev.richos.android.ui.model.ScreenModel
import dev.richos.android.ui.toAction

/** Counts from the cold-start files. The live connection must belong to that same pairing. */
internal fun labState(saved: Session, live: AppState): org.json.JSONObject {
    val origin = saved.pairing.apiBase.orEmpty().trimEnd('/')
    val paired = saved.paired && live.paired && origin.isNotBlank() &&
        origin == live.pairing.apiBase?.trimEnd('/') && !saved.pairing.deviceId.isNullOrBlank() &&
        saved.pairing.deviceId == live.pairing.deviceId
    return org.json.JSONObject()
        .put("paired", paired)
        .put("online", paired && live.online)
        .put("companies", saved.chats.companies.size)
        .put("chats", saved.threads.size)
        .put("cachedChats", saved.cache.size)
        .put("largestCachedRows", saved.cache.values.maxOfOrNull { it.size } ?: 0)
        .put("showingList", saved.chats.list && live.chats.enabled && live.chats.list)
        .put("originSha256", Echoes.sha256Hex(origin))
}

/** The single activity (build plan §3.3). Edge to edge; Compose draws everything. */
class MainActivity : ComponentActivity() {
    // Only a running test copy can answer the speed check. No work on launch or resume.
    override fun dump(prefix: String, fd: java.io.FileDescriptor?, writer: java.io.PrintWriter, args: Array<out String>?) {
        if ((BuildConfig.DEBUG || BuildConfig.APPLICATION_ID == "dev.richos.connect.perf") &&
            args?.contains("richconnect-lab-state") == true) {
            if (!hasWindowFocus() || lifecycle.currentState != Lifecycle.State.RESUMED) return
            val live = richStore.states.value ?: return
            val saved = try {
                kotlinx.coroutines.runBlocking { LocalSessionStore(java.io.File(filesDir, "core")).read() }
            } catch (_: java.io.IOException) { return }
            // Reply only to the supplied dumpsys descriptor, never to Android's log.
            writer.write("RICHCONNECT_LAB " + labState(saved, live) + "\n")
            return
        }
        super.dump(prefix, fd, writer, args)
    }

    private var resumeGeneration by mutableIntStateOf(0)
    override fun onResume() {
        super.onResume()
        resumeGeneration++
        PerformanceMarks.mark("foreground-requested")
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.dark(AndroidColor.TRANSPARENT),
            navigationBarStyle = SystemBarStyle.dark(AndroidColor.TRANSPARENT),
        )
        super.onCreate(savedInstanceState)
        val store = richStore
        val replyTap = savedInstanceState == null &&
            NotificationTaps.handle(intent, store, (application as RichApplication).appScope) != null
        prewarmSpeckle()
        setContent {
            val state by store.states.collectAsStateWithLifecycle()
            // Useful content, for the launch measurement (PRD 2026-09-24 §7, J1): the platform's own
            // "fully drawn" launch event fires on the first frame drawn after the saved state is read,
            // i.e. the conversation (or, on a first install, pairing) with its composer, never the
            // launch icon. One report per activity; it observes nothing after that.
            ReportDrawnWhen { state != null }
            // The app follows the phone's light/dark setting (the CEO, 2026-09-24: "Follow the
            // phone"); the system bar icons with it.
            val theme = phoneTheme()
            val dark = theme == Theme.DARK
            // Set on the window directly: re-calling enableEdgeToEdge from a composition effect did
            // not change the window's appearance (measured on the API 34 emulator: no
            // LIGHT_STATUS_BARS flag, white icons on the light ground).
            LaunchedEffect(dark) {
                WindowCompat.getInsetsController(window, window.decorView).apply {
                    isAppearanceLightStatusBars = !dark
                    isAppearanceLightNavigationBars = !dark
                }
            }
            val refusal by store.lastRefusal.collectAsStateWithLifecycle()
            // Pairing's platform half: the camera question, the scanner, the link sheet's answer.
            val entry = remember { pairingEntry }
            val pairing by entry.states.collectAsStateWithLifecycle()
            val askCamera = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { entry.cameraAnswer(it) }
            // Back from Settings with the camera now allowed: straight to the scanner.
            LifecycleResumeEffect(entry) {
                entry.resumed(cameraGranted())
                onPauseOrDispose { }
            }
            val current = state
            val drawn = remember { DrawnMarks() }
            if (current != null) {
                val model = ScreenModel(app = current.copy(theme = theme), refusal = refusal, pairingSurface = pairing.surface, scannerCamera = pairing.camera)
                BackHandler(enabled = entry.ownsBack(current)) { entry.back(current) }
                // The message field's own line to core's draft, so typing never waits on core.
                val drafts = remember(store) {
                    object : DraftLink {
                        override fun latest() = store.currentDraft
                        override fun write(text: String, done: () -> Unit) = store.composeDraft(text, done)
                    }
                }
                // The photos this phone still holds, drawn with their real pixels (decoded once, on demand).
                val photos = remember { StagedPhotos(AppPorts.stagedDir(this@MainActivity), lifecycleScope) }
                LaunchedEffect(current.pendingAttachments, current.outbox) {
                    photos.retain((current.pendingAttachments.map { it.id } +
                        current.outbox.flatMap { it.attachments.orEmpty().map { file -> file.id } }).toSet())
                }
                val generation = resumeGeneration
                Box(Modifier.drawWithContent {
                    drawContent()
                    if (drawn.resume != generation) {
                        PerformanceMarks.mark("foreground-useful")
                        drawn.resume = generation
                    }
                    if (drawn.messages !== current.messages) {
                        PerformanceMarks.mark("transcript-drawn")
                        drawn.messages = current.messages
                    }
                }) {
                CompositionLocalProvider(LocalDraftLink provides drafts, LocalPhotoPixels provides photos::pixels) {
                    RichApp(
                        model,
                        onEvent = { e ->
                            val handled = entry.handle(
                                e,
                                hasCamera = { packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY) },
                                cameraGranted = ::cameraGranted,
                                requestCamera = { askCamera.launch(Manifest.permission.CAMERA) },
                            )
                            if (!handled) e.toAction()?.let(store::dispatch)
                        },
                        // No camera to open (none on the phone, or it failed): nothing is left holding it.
                        camera = if (pairing.camera == ScannerCamera.UNAVAILABLE) null else ({ CameraFeed(onStatus = entry::cameraStatus, onCode = entry::scanned) }),
                    )
                }
                }
            } else if (refusal != null || (replyTap && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S)) {
                // The shade can launch with a plain window even when the theme requests an icon.
                // Let that transition finish while we read the chat, as in 1.0.1.
                AppRoot(null, theme, problem = refusal)
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                // Keep Android's own splash and icon mask until the local screen or read error
                // replaces this branch. The connection starts only after the first draw.
                DisposableEffect(Unit) {
                    val view = window.decorView
                    val hold = ViewTreeObserver.OnPreDrawListener { false }
                    view.viewTreeObserver.addOnPreDrawListener(hold)
                    onDispose { view.viewTreeObserver.removeOnPreDrawListener(hold) }
                }
            } else {
                // Android 10 and 11 only supply the window background.
                dev.richos.android.design.RichTheme(theme) {
                    val icon = remember { getDrawable(applicationInfo.icon)!! }
                    Box(Modifier.fillMaxSize().background(dev.richos.android.design.Rich.colors.ground),
                        contentAlignment = Alignment.Center) {
                        Canvas(Modifier.size(160.dp)) {
                            icon.setBounds(0, 0, size.width.toInt(), size.height.toInt())
                            drawIntoCanvas { icon.draw(it.nativeCanvas) }
                        }
                    }
                }
            }
        }
        // A reply read here leaves the shade, however the app was opened (D04, platform/ReadReplies.kt).
        // Only the visible chat's thumbnails. A new chat or a hidden activity cancels the work.
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                store.states.filterNotNull().map { Triple(it.pairing.deviceId, it.online, it.pictures) }
                    .distinctUntilChanged().collectLatest { (_, _, pictures) ->
                        for ((id, thread) in pictures) {
                            store.current?.dispatch(dev.richos.android.core.Action.Preview(id, thread))
                        }
                    }
            }
        }
        ReadReplies.follow(this, store.states) { read ->
            store.dispatch(dev.richos.android.core.Action.SeenReply(read.threadId, read.replyIds.last()))
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        NotificationTaps.handle(intent, richStore, (application as RichApplication).appScope)
    }
}

/**
 * The speckled ground (design/Speckle.kt) for this window, in the phone's theme, started once on a
 * background thread so the first screen finds it ready. Edge to edge, the app's ground is the whole
 * window. A size or theme this misses is computed when first drawn instead. The splash (the launch
 * window and [AppRoot]'s bare ground) never draws it: the CEO's rule, 2026-09-29.
 */
private fun ComponentActivity.prewarmSpeckle() {
    val (w, h) = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
        windowManager.currentWindowMetrics.bounds.let { it.width() to it.height() }
    } else {
        val size = android.graphics.Point()
        @Suppress("DEPRECATION") windowManager.defaultDisplay.getRealSize(size)
        size.x to size.y
    }
    val night = (resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES
    // Kept between launches for this build of the app: its APK's path, size and time change with
    // every install and update (design/Speckle.kt FieldStore), so an old field is never drawn.
    val apk = java.io.File(applicationInfo.sourceDir)
    val store = FieldStore(java.io.File(cacheDir, "speckle"), "${apk.path}:${apk.length()}:${apk.lastModified()}")
    Speckle.prewarm(if (night) Theme.DARK else Theme.LIGHT, w, h, resources.displayMetrics.density, store)
}

private fun ComponentActivity.cameraGranted(): Boolean =
    ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED

/**
 * PLACEHOLDER ROOT, owned by A1 until the screens stream (A2, the `ui/` and `design/` packages)
 * replaces its body with the round-12 screens. It shows only the draft, so the development
 * loop can see a bridge action reach the screen. Colors are the ruled ink on the ruled ground
 * of each theme (design/system/tokens.css §14/§15): 14.55:1 dark, 14.90:1 light, 18 sp.
 */
@Composable
fun AppRoot(state: AppState?, theme: Theme, problem: String? = null) {
    val dark = theme == Theme.DARK
    val ground = if (dark) Color(0xFF0C1322) else Color(0xFFEAE6DD)
    val ink = if (dark) Color(0xFFDFE4EE) else Color(0xFF0C1322)
    Box(Modifier.fillMaxSize().background(ground).safeDrawingPadding(), contentAlignment = Alignment.Center) {
        if (problem != null) {
            BasicText(problem, Modifier.padding(24.dp), style = TextStyle(color = ink, fontSize = 18.sp))
        } else if (state != null) {
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                val text = state.draft.ifEmpty { "Message Rich" }
                BasicText(
                    text = text,
                    modifier = Modifier.padding(24.dp).semantics { contentDescription = "draft" },
                    style = TextStyle(color = ink, fontSize = 18.sp),
                )
            }
        }
    }
}

private class DrawnMarks { var resume = -1; var messages: Any? = null }

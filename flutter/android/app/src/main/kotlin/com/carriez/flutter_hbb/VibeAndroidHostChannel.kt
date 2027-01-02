package com.carriez.flutter_hbb

import android.app.Activity
import android.content.ClipData
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * Android native bridge for `VibeMobileHostChannel` (`spec.md` §3.3).
 *
 * Registers `viberemote/android_host` (MethodChannel) and `viberemote/android_events`
 * (EventChannel), orchestrating all 5 Android client native modules + multi-form-factor
 * display/posture capabilities:
 *   1. HostChannel & Browser Launcher: `viberemote://` cold/warm deep links,
 *      `FileProvider` file sharing, Chrome Custom Tabs (with Partial Sheet &
 *      non-Chrome fallback) strictly gated by [VibeAndroidUrlAllowlist].
 *   2. [VibeAndroidNetworkMonitor]: `registerDefaultNetworkCallback` + VPN/Tailscale
 *      composite signature + 400ms debounce, driving client & host reconnect.
 *   3. [VibeAndroidInputObserver]: `InputManager` peripheral detection (filtering
 *      virtual devices) + `requestPointerCapture()` raw relative mouse + hidden cursor.
 *   4. [VibeAndroidClipboardBridge]: Sole clipboard bridge (zero-prompt
 *      `ClipDescription` peek + Text/URL/FileProvider PNG bidirectional sync +
 *      loopback prevention + `onWindowFocusChanged` compensation).
 *   5. [VibeAndroidPipController]: `PictureInPictureParams` auto-enter +
 *      `[0.4184, 2.39]` aspect clamp + `onStop()` user-dismissed detection reclaiming
 *      session & `VibeForegroundService` client role.
 *   6. [VibeAndroidDisplayController]: 120Hz `preferredDisplayModeId`, Edge-to-Edge /
 *      cutout, 200dp gesture exclusion zones, and Jetpack WindowManager foldable
 *      tabletop posture streaming (`postureChanged`).
 */
class VibeAndroidHostChannel(
    private val activity: Activity,
    messenger: BinaryMessenger,
    private val onRequestMediaProjection: () -> Unit,
) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    companion object {
        private const val TAG = "VibeAndroidHostChannel"
        const val HOST_CHANNEL = "viberemote/android_host"
        const val EVENTS_CHANNEL = "viberemote/android_events"

        @Volatile
        private var activeInstance: VibeAndroidHostChannel? = null

        fun emitHostStateChanged() {
            activeInstance?.sendEvent(
                mapOf(
                    "type" to "hostStateChanged",
                    "status" to VibeForegroundService.statusMap(),
                )
            )
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val methodChannel = MethodChannel(messenger, HOST_CHANNEL)
    private val eventChannel = EventChannel(messenger, EVENTS_CHANNEL)
    private var eventSink: EventChannel.EventSink? = null

    private val browserLauncher = VibeAndroidBrowserLauncher(activity)
    private val networkMonitor = VibeAndroidNetworkMonitor(activity) { sendEvent(it) }
    private val inputObserver = VibeAndroidInputObserver(activity) { sendEvent(it) }
    private val clipboardBridge = VibeAndroidClipboardBridge(activity) { sendEvent(it) }
    private val pipController = VibeAndroidPipController(
        activity = activity,
        onEmitEvent = { sendEvent(it) },
        onReleaseClientSession = {
            VibeForegroundService.releaseRole(VibeForegroundService.ROLE_CLIENT_SESSION)
        },
    )
    private val displayController = VibeAndroidDisplayController(activity) { sendEvent(it) }
    private val videoCanvasManager = VibeAndroidVideoCanvasManager(activity)

    @Volatile
    private var pendingLaunchUrl: String? = null

    init {
        activeInstance = this
        methodChannel.setMethodCallHandler(this)
        eventChannel.setStreamHandler(this)
        clipboardBridge.start()
        inputObserver.start()
        networkMonitor.start()
        displayController.applyEdgeToEdgeAndCutout()
        displayController.applyHighRefreshRate()
        displayController.startPostureMonitor()
    }

    fun dispose() {
        videoCanvasManager.dispose()
        displayController.dispose()
        pipController.dispose()
        clipboardBridge.dispose()
        inputObserver.stop()
        networkMonitor.stop()
        browserLauncher.dispose()
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        eventSink = null
        if (activeInstance === this) {
            activeInstance = null
        }
    }

    fun handleIncomingIntent(intent: Intent?, isWarmLaunch: Boolean) {
        val uri = intent?.data ?: return
        if (!uri.scheme.equals("viberemote", ignoreCase = true)) return
        val raw = uri.toString().trim()
        if (raw.isEmpty()) return
        if (isWarmLaunch) {
            mainHandler.post {
                methodChannel.invokeMethod("onOpenUrl", raw)
            }
        } else {
            pendingLaunchUrl = raw
        }
    }

    // -------------------------------------------------------------------------
    // Activity lifecycle hooks called from MainActivity
    // -------------------------------------------------------------------------

    fun onActivityStarted() {
        pipController.onActivityStarted()
    }

    fun onActivityResumed() {
        displayController.applyHighRefreshRate()
        networkMonitor.onAppForegrounded()
        pipController.onActivityResumed()
    }

    fun onActivityPaused() {
        inputObserver.onActivityPausedOrPip()
    }

    fun onActivityStopped() {
        if (!activity.isInPictureInPictureMode) {
            networkMonitor.onAppBackgrounded()
        }
        pipController.onActivityStopped()
    }

    fun onWindowFocusChanged(hasFocus: Boolean) {
        inputObserver.onWindowFocusChanged(hasFocus)
        if (hasFocus) {
            clipboardBridge.onWindowFocusGained()
        }
    }

    fun onUserLeaveHint() {
        pipController.onUserLeaveHint()
    }

    fun onPictureInPictureModeChanged(isInPictureInPictureMode: Boolean) {
        if (isInPictureInPictureMode) {
            inputObserver.onActivityPausedOrPip()
        }
        pipController.onPictureInPictureModeChanged(isInPictureInPictureMode)
    }

    // -------------------------------------------------------------------------
    // EventChannel multiplexing
    // -------------------------------------------------------------------------

    fun sendEvent(payload: Map<String, Any?>) {
        mainHandler.post {
            try {
                eventSink?.success(payload)
            } catch (_: Exception) {
            }
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
        // Immediately replay current peripheral & posture snapshots to new listener.
        sendEvent(inputObserver.currentSnapshotMap())
        sendEvent(displayController.getCurrentPostureMap())
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    // -------------------------------------------------------------------------
    // MethodChannel dispatch
    // -------------------------------------------------------------------------

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val args = call.arguments as? Map<*, *>
        when (call.method) {
            // 1. System, Deep Links, FileProvider Share & Chrome Custom Tabs
            "openAppSettings" -> result.success(openAppSettings())
            "consumePendingLaunchUrl" -> {
                val url = pendingLaunchUrl
                pendingLaunchUrl = null
                result.success(url)
            }
            "shareLocalFile" -> {
                val path = args?.get("path") as? String
                result.success(shareLocalFile(path))
            }
            "openInAppBrowser" -> {
                val url = args?.get("url") as? String
                val partialSheet = args?.get("partialSheet") as? Boolean
                result.success(browserLauncher.openUrl(url, partialSheet = partialSheet))
            }

            // 1b. Native Underlay SurfaceView + GLES 3.0 Video Canvas (AND-4)
            "createNativeCanvas" -> result.success(videoCanvasManager.createCanvas())
            "updateNativeCanvasLayout" -> result.success(videoCanvasManager.updateLayout(args))
            "setNativeCanvasShaderOptions" -> result.success(videoCanvasManager.setShaderOptions(args))
            "destroyNativeCanvas" -> {
                val outputPtr = (args?.get("outputPtr") as? Number)?.toLong() ?: 0L
                result.success(videoCanvasManager.destroyCanvas(outputPtr))
            }
            "setFlutterTextureViewFallback" -> {
                val enabled = (args?.get("enabled") as? Boolean)
                    ?: (call.arguments as? Boolean)
                    ?: false
                val prefs = activity.getSharedPreferences(KEY_SHARED_PREFERENCES, Activity.MODE_PRIVATE)
                prefs.edit().putBoolean(MainActivity.KEY_USE_FLUTTER_TEXTURE_VIEW, enabled).apply()
                result.success(true)
            }

            // 2. Sole Android Bidirectional Clipboard Bridge (Text / URL / FileProvider PNG)
            "peekClipboard" -> result.success(clipboardBridge.peekClipboard())
            "readClipboard" -> clipboardBridge.readClipboard { payload ->
                result.success(payload)
            }
            "writeClipboard" -> clipboardBridge.writeClipboard(args) { payload ->
                result.success(payload)
            }

            // 3. External Peripherals & PointerCapture
            "getInputPeripherals" -> result.success(inputObserver.currentSnapshotMap())
            "setPointerCapture" -> {
                val enabled = (args?.get("enabled") as? Boolean)
                    ?: (call.arguments as? Boolean)
                    ?: false
                result.success(inputObserver.setPointerCapture(enabled))
            }

            // 4. Activity Picture-in-Picture (PiP)
            "isPipSupported" -> result.success(pipController.isPipSupported())
            "getPipAutoStart" -> result.success(pipController.getAutoStart())
            "setPipAutoStart" -> {
                val enabled = args?.get("enabled") as? Boolean ?: false
                val sessionActive = args?.get("sessionActive") as? Boolean
                val width = (args?.get("aspectWidth") as? Number)?.toInt()
                val height = (args?.get("aspectHeight") as? Number)?.toInt()
                result.success(
                    pipController.setAutoStart(
                        enabled = enabled,
                        sessionActive = sessionActive,
                        width = width,
                        height = height,
                    )
                )
            }
            "startPip" -> {
                val autoStart = args?.get("autoStart") as? Boolean
                val width = (args?.get("aspectWidth") as? Number)?.toInt()
                val height = (args?.get("aspectHeight") as? Number)?.toInt()
                result.success(
                    pipController.startPip(
                        autoStart = autoStart,
                        width = width,
                        height = height,
                    )
                )
            }
            "stopPip" -> {
                val teardown = args?.get("teardown") as? Boolean ?: false
                result.success(pipController.stopPip(teardown = teardown))
            }
            "updatePipAspectRatio" -> {
                val width = (args?.get("width") as? Number)?.toInt() ?: 0
                val height = (args?.get("height") as? Number)?.toInt() ?: 0
                result.success(pipController.updateAspectRatio(width, height))
            }

            // 5. Multi-Form-Factor Display, Gesture Exclusion & Foldable Posture
            "setGestureExclusionZones" -> {
                val enabled = (args?.get("enabled") as? Boolean)
                    ?: (call.arguments as? Boolean)
                    ?: false
                val topRatio = (args?.get("topRatio") as? Number)?.toDouble() ?: 0.25
                val bottomRatio = (args?.get("bottomRatio") as? Number)?.toDouble() ?: 0.75
                result.success(
                    displayController.setGestureExclusionZones(
                        enabled = enabled,
                        topRatio = topRatio,
                        bottomRatio = bottomRatio,
                    )
                )
            }
            "getPosture" -> result.success(displayController.getCurrentPostureMap())

            // 6. Single VibeForegroundService lifecycle
            "setClientSessionActive" -> {
                val active = (args?.get("active") as? Boolean)
                    ?: (call.arguments as? Boolean)
                    ?: false
                if (active) {
                    val ok = VibeForegroundService.acquireRole(
                        activity,
                        VibeForegroundService.ROLE_CLIENT_SESSION
                    )
                    result.success(ok)
                } else {
                    VibeForegroundService.releaseRole(VibeForegroundService.ROLE_CLIENT_SESSION)
                    result.success(true)
                }
            }
            "hostGetStatus" -> result.success(VibeForegroundService.statusMap())
            "hostStartAssist" -> {
                val requestCapture = args?.get("requestMediaProjection") as? Boolean ?: false
                val ok = VibeForegroundService.acquireRole(
                    activity,
                    VibeForegroundService.ROLE_HOST_STANDBY
                )
                if (ok && requestCapture && !VibeForegroundService.isReady) {
                    onRequestMediaProjection()
                }
                result.success(ok)
            }
            "hostStopAssist" -> {
                VibeForegroundService.releaseRole(
                    VibeForegroundService.ROLE_HOST_STANDBY or VibeForegroundService.ROLE_HOST_CAPTURING
                )
                result.success(true)
            }
            "hostRequestMediaProjection" -> {
                if (!VibeForegroundService.isReady) {
                    VibeForegroundService.acquireRole(
                        activity,
                        VibeForegroundService.ROLE_HOST_STANDBY
                    )
                    onRequestMediaProjection()
                }
                result.success(true)
            }
            "hostStartCapture" -> {
                result.success(VibeForegroundService.instance?.startCapture() == true)
            }
            "hostStopInput" -> {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                    InputService.ctx?.disableSelf()
                } else {
                    InputService.ctx = null
                }
                result.success(true)
            }
            "hostCancelNotification" -> {
                val id = (args?.get("id") as? Int) ?: (call.arguments as? Int)
                if (id != null) {
                    VibeForegroundService.instance?.cancelNotification(id)
                }
                result.success(true)
            }
            "hostOpenAccessibilitySettings" -> {
                result.success(openSystemSettingsAction(Settings.ACTION_ACCESSIBILITY_SETTINGS, withPackage = false))
            }
            "hostOpenAppDetailsForRestrictedSettings" -> {
                result.success(openAppSettings())
            }
            "hostOpenBatteryOptimizationSettings" -> {
                result.success(
                    openSystemSettingsAction(
                        Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                        withPackage = true
                    )
                )
            }
            else -> result.notImplemented()
        }
    }

    private fun openAppSettings(): Boolean {
        return openSystemSettingsAction(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, withPackage = true)
    }

    private fun openSystemSettingsAction(action: String, withPackage: Boolean): Boolean {
        return try {
            val intent = Intent(action).apply {
                if (withPackage) {
                    data = Uri.parse("package:${activity.packageName}")
                }
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            activity.startActivity(intent)
            true
        } catch (e: Exception) {
            Log.w(TAG, "openSystemSettingsAction($action) failed: ${e.message}")
            false
        }
    }

    private fun canonicalAppFile(path: String): File? {
        val candidate = runCatching { File(path).canonicalFile }.getOrNull() ?: return null
        if (!candidate.isFile) return null
        val allowedRoots = listOfNotNull(
            activity.filesDir,
            activity.cacheDir,
            activity.getExternalFilesDir(null),
        ).mapNotNull { runCatching { it.canonicalFile }.getOrNull() }
        return candidate.takeIf { file ->
            allowedRoots.any { root ->
                file == root || file.path.startsWith(root.path + File.separator)
            }
        }
    }

    private fun resolveMimeType(file: File): String {
        val ext = file.extension.lowercase()
        if (ext.isNotEmpty()) {
            val guessed = MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)
            if (!guessed.isNullOrBlank()) return guessed
        }
        return "*/*"
    }

    private fun shareLocalFile(path: String?): Boolean {
        val trimmed = path?.trim().orEmpty()
        if (trimmed.isEmpty()) return false
        val file = canonicalAppFile(trimmed) ?: return false
        return try {
            val uri = FileProvider.getUriForFile(
                activity,
                "${activity.packageName}.fileprovider",
                file
            )
            val mimeType = resolveMimeType(file)
            val intent = Intent(Intent.ACTION_SEND).apply {
                type = mimeType
                putExtra(Intent.EXTRA_STREAM, uri)
                clipData = ClipData.newUri(activity.contentResolver, file.name, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            activity.startActivity(Intent.createChooser(intent, null))
            true
        } catch (e: Exception) {
            Log.w(TAG, "shareLocalFile failed: ${e.message}")
            false
        }
    }
}

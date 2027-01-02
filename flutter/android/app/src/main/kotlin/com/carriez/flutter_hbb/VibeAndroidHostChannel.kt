package com.carriez.flutter_hbb

import android.app.Activity
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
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
 * (EventChannel), mirroring iOS `viberemote/ios_host` / `viberemote/ios_events`.
 *
 * AND-2 delivers the minimal functional foundation:
 *   - Settings navigation (`openAppSettings`, accessibility & battery optimization settings)
 *   - Deep-link capture (`viberemote://` cold & warm launch via `consumePendingLaunchUrl` / `onOpenUrl`)
 *   - Safe allowlisted browser launch (`https://` and loopback `http://127.0.0.1:<port>`)
 *   - FileProvider local file sharing (`shareLocalFile`)
 *   - Plain-text clipboard bridge (`peekClipboard`, `readClipboard`, `writeClipboard`) preventing
 *     any clipboard regression in AND-2 before AND-3's full PNG/FileProvider/loopback bridge
 *   - Single state-machine `VibeForegroundService` role control (`setClientSessionActive`,
 *     `hostStartAssist`, `hostStopAssist`, `hostGetStatus`, etc.)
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
        private const val MAX_CLIPBOARD_TEXT_BYTES = 4 * 1024 * 1024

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

    private val clipboardManager: ClipboardManager? by lazy {
        activity.applicationContext.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
    }
    private val clipboardTracker = VibeAndroidClipboardTracker()
    private val clipboardListener = ClipboardManager.OnPrimaryClipChangedListener {
        val peek = peekClipboard(fromListener = true)
        sendEvent(
            buildMap {
                put("type", "clipboardChanged")
                putAll(peek)
            }
        )
    }
    private var clipboardListenerRegistered = false

    @Volatile
    private var pendingLaunchUrl: String? = null

    init {
        activeInstance = this
        methodChannel.setMethodCallHandler(this)
        eventChannel.setStreamHandler(this)
        registerClipboardListener()
    }

    fun dispose() {
        unregisterClipboardListener()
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

    private fun registerClipboardListener() {
        if (clipboardListenerRegistered) return
        try {
            clipboardManager?.addPrimaryClipChangedListener(clipboardListener)
            clipboardListenerRegistered = true
        } catch (e: Exception) {
            Log.w(TAG, "Failed to register clipboard listener: ${e.message}")
        }
    }

    private fun unregisterClipboardListener() {
        if (!clipboardListenerRegistered) return
        try {
            clipboardManager?.removePrimaryClipChangedListener(clipboardListener)
        } catch (_: Exception) {
        }
        clipboardListenerRegistered = false
    }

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
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            // System & links
            "openAppSettings" -> result.success(openAppSettings())
            "consumePendingLaunchUrl" -> {
                val url = pendingLaunchUrl
                pendingLaunchUrl = null
                result.success(url)
            }
            "shareLocalFile" -> {
                val path = (call.arguments as? Map<*, *>)?.get("path") as? String
                result.success(shareLocalFile(path))
            }
            "openInAppBrowser" -> {
                val url = (call.arguments as? Map<*, *>)?.get("url") as? String
                result.success(openInAppBrowser(url))
            }

            // Minimal plain-text clipboard bridge (prevents AND-2 clipboard regression)
            "peekClipboard" -> result.success(peekClipboard())
            "readClipboard" -> result.success(readClipboard())
            "writeClipboard" -> {
                val args = call.arguments as? Map<*, *>
                result.success(writeClipboard(args))
            }

            // Single VibeForegroundService lifecycle
            "setClientSessionActive" -> {
                val active = (call.arguments as? Map<*, *>)?.get("active") as? Boolean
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
                val requestCapture = (call.arguments as? Map<*, *>)?.get("requestMediaProjection") as? Boolean
                    ?: false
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
                val id = (call.arguments as? Map<*, *>)?.get("id") as? Int
                    ?: (call.arguments as? Int)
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

            // Safe AND-2 defaults for AND-3 / AND-4 capabilities so shared remote UI stays crash-free
            "isPipSupported",
            "getPipAutoStart",
            "setPipAutoStart",
            "setPointerCapture" -> result.success(false)
            "stopPip" -> result.success(true)
            "startPip" -> result.success(mapOf("ok" to false, "reason" to "unsupported"))
            "getInputPeripherals" -> result.success(
                mapOf(
                    "hasExternalKeyboard" to false,
                    "hasExternalMouse" to false,
                )
            )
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

    private fun isAllowedBrowserUri(uri: Uri): Boolean {
        val scheme = uri.scheme?.lowercase() ?: return false
        if (!uri.userInfo.isNullOrEmpty()) return false
        val host = uri.host?.lowercase() ?: return false
        if (host.isEmpty() || host.any { it.isWhitespace() }) return false
        return when (scheme) {
            "https" -> uri.port == -1 || uri.port in 1..65535
            "http" -> host == "127.0.0.1" && uri.port in 1..65535
            else -> false
        }
    }

    private fun openInAppBrowser(rawUrl: String?): Boolean {
        val trimmed = rawUrl?.trim().orEmpty()
        if (trimmed.isEmpty()) return false
        val uri = runCatching { Uri.parse(trimmed) }.getOrNull() ?: return false
        if (!isAllowedBrowserUri(uri)) {
            Log.w(TAG, "Rejected disallowed browser URI scheme/host")
            return false
        }
        return try {
            val intent = Intent(Intent.ACTION_VIEW, uri).apply {
                addCategory(Intent.CATEGORY_BROWSABLE)
            }
            activity.startActivity(intent)
            true
        } catch (e: Exception) {
            Log.w(TAG, "openInAppBrowser failed: ${e.message}")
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
            val intent = Intent(Intent.ACTION_SEND).apply {
                type = "*/*"
                putExtra(Intent.EXTRA_STREAM, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            activity.startActivity(Intent.createChooser(intent, null))
            true
        } catch (e: Exception) {
            Log.w(TAG, "shareLocalFile failed: ${e.message}")
            false
        }
    }

    private fun extractMimeTypes(desc: ClipDescription?): List<String> {
        if (desc == null) return emptyList()
        val count = desc.mimeTypeCount
        if (count <= 0) return emptyList()
        val mimeTypes = ArrayList<String>(count)
        for (i in 0 until count) {
            desc.getMimeType(i)?.let { mimeTypes.add(it) }
        }
        return mimeTypes
    }

    private fun peekClipboard(fromListener: Boolean = false): Map<String, Any> {
        val cm = clipboardManager
        val desc = try {
            cm?.primaryClipDescription
        } catch (_: Exception) {
            null
        }
        val mimeTypes = extractMimeTypes(desc)
        val flags = VibeAndroidClipboardGuard.classifyPeek(mimeTypes)
        val timestamp = desc?.timestamp
        val obs = clipboardTracker.observe(
            timestamp = timestamp,
            hasContent = flags.hasContent,
            fromListener = fromListener,
        )
        return mapOf(
            "changeCount" to obs.changeCount,
            "hasStrings" to flags.hasStrings,
            "hasImages" to flags.hasImages,
            "hasURLs" to false,
            "hasContent" to flags.hasContent,
            "isActive" to true,
            "isRemoteWrite" to obs.isRemoteWrite,
        )
    }

    private fun readClipboard(): Map<String, Any> {
        val cm = clipboardManager ?: return mapOf("status" to "inactive")
        val desc = try {
            cm.primaryClipDescription
        } catch (_: Exception) {
            null
        }
        val mimeTypes = extractMimeTypes(desc)
        val flags = VibeAndroidClipboardGuard.classifyPeek(mimeTypes)
        val obs = clipboardTracker.observe(
            timestamp = desc?.timestamp,
            hasContent = flags.hasContent,
            fromListener = false,
        )
        val count = obs.changeCount
        if (!flags.hasStrings) {
            // Skip primaryClip access for non-text/image-only/empty clips so we neither
            // trigger an Android 12+ paste toast nor coerce content:// URIs into text.
            return mapOf("status" to "empty", "changeCount" to count)
        }
        val clip = try {
            cm.primaryClip
        } catch (_: Exception) {
            return mapOf("status" to "denied", "changeCount" to count)
        }
        if (clip == null || clip.itemCount <= 0) {
            return mapOf("status" to "empty", "changeCount" to count)
        }
        val item = clip.getItemAt(0)
        val text = VibeAndroidClipboardGuard.extractPlainText(
            mimeTypes = mimeTypes,
            itemText = item?.text,
            itemHtmlText = item?.htmlText,
            hasUri = item?.uri != null,
            hasIntent = item?.intent != null,
            coercedText = { item?.coerceToText(activity) },
        ).orEmpty()
        if (text.isEmpty()) {
            return mapOf("status" to "empty", "changeCount" to count)
        }
        val byteLen = text.toByteArray(Charsets.UTF_8).size
        if (byteLen > MAX_CLIPBOARD_TEXT_BYTES) {
            return mapOf(
                "status" to "too_large",
                "format" to "text",
                "byteLength" to byteLen,
                "changeCount" to count,
            )
        }
        return mapOf(
            "status" to "ok",
            "format" to "text",
            "text" to text,
            "byteLength" to byteLen,
            "changeCount" to count,
        )
    }

    private fun writeClipboard(args: Map<*, *>?): Map<String, Any> {
        val cm = clipboardManager ?: return mapOf("ok" to false, "reason" to "not_ready")
        val format = args?.get("format")?.toString()?.lowercase().orEmpty()
        if (format != "text") {
            return mapOf("ok" to false, "reason" to "unsupported")
        }
        val text = args?.get("text")?.toString().orEmpty()
        if (text.isEmpty()) {
            return mapOf("ok" to false, "reason" to "empty")
        }
        if (text.toByteArray(Charsets.UTF_8).size > MAX_CLIPBOARD_TEXT_BYTES) {
            return mapOf("ok" to false, "reason" to "too_large")
        }
        return try {
            cm.setPrimaryClip(ClipData.newPlainText("VibeRemote", text))
            val afterTs = runCatching { cm.primaryClipDescription?.timestamp }.getOrNull()
            val newChangeCount = clipboardTracker.recordRemoteWrite(afterTs)
            mapOf("ok" to true, "changeCount" to newChangeCount)
        } catch (e: Exception) {
            Log.w(TAG, "writeClipboard failed: ${e.message}")
            mapOf("ok" to false, "reason" to "failed")
        }
    }
}

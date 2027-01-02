package com.carriez.flutter_hbb

import android.annotation.SuppressLint
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.PendingIntent.FLAG_IMMUTABLE
import android.app.PendingIntent.FLAG_UPDATE_CURRENT
import android.app.Service
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.content.res.Configuration
import android.content.res.Configuration.ORIENTATION_LANDSCAPE
import android.graphics.Color
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR
import android.hardware.display.VirtualDisplay
import android.media.ImageReader
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Binder
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.Process
import android.util.DisplayMetrics
import android.util.Log
import android.view.Surface
import android.view.WindowManager
import androidx.annotation.Keep
import androidx.annotation.RequiresApi
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import ffi.FFI
import io.flutter.embedding.android.FlutterActivity
import org.json.JSONException
import org.json.JSONObject
import kotlin.math.max
import kotlin.math.min

/**
 * Single state-machine Foreground Service for VibeRemote Android (`spec.md` §3.1).
 *
 * Unifies outgoing client session keep-alive and on-demand host remote assistance
 * under one foreground service (`specialUse|mediaProjection`) and one persistent
 * notification slot ([NOTIFY_ID] = 1), reconciled against a process-wide
 * [VibeRoleStateMachine] (`desiredRoleMask`):
 *   - [ROLE_CLIENT_SESSION]  (SPECIAL_USE): keeps outgoing remote/PiP/browser tunnel alive;
 *                             NEVER starts the host server or requests capture permissions.
 *   - [ROLE_HOST_STANDBY]    (SPECIAL_USE): refreshes `FFI.init(this)` and starts the Rust host
 *                             server (`FFI.startServer`) strictly once per process.
 *   - [ROLE_HOST_CAPTURING]  (SPECIAL_USE | MEDIA_PROJECTION): active screen/audio capture.
 *
 * All role acquisitions/releases mutate `stateMachine` atomically regardless of whether
 * `instance` has finished `onCreate()`, preventing orphaned notifications on rapid
 * start/cancel cycles and preventing duplicate Tokio runtimes across host toggle cycles.
 */
class VibeForegroundService : Service() {

    companion object {
        private const val TAG = "VibeForegroundService"

        const val NOTIFY_ID = 1
        private const val NOTIFY_ID_OFFSET = 100
        private const val CHANNEL_ID = "VibeRemote"
        private const val CHANNEL_NAME = "VibeRemote Service"

        const val MAX_SCREEN_SIZE = 1200

        // Three-bit role mask (`spec.md` §3.1 B)
        const val ROLE_CLIENT_SESSION = VibeRoleStateMachine.ROLE_CLIENT_SESSION
        const val ROLE_HOST_STANDBY = VibeRoleStateMachine.ROLE_HOST_STANDBY
        const val ROLE_HOST_CAPTURING = VibeRoleStateMachine.ROLE_HOST_CAPTURING

        // Service actions
        const val ACT_RECONCILE_ROLES = "com.carriez.flutter_hbb.action.RECONCILE_ROLES"
        const val ACT_STOP_HOST = "com.carriez.flutter_hbb.action.STOP_HOST"

        internal val stateMachine = VibeRoleStateMachine()

        @Volatile
        var instance: VibeForegroundService? = null
            private set

        @Volatile
        private var _isReady: Boolean = false

        @Volatile
        private var _isStart: Boolean = false

        @Volatile
        private var _isAudioStart: Boolean = false

        val roleMask: Int
            get() = stateMachine.currentActiveMask

        val desiredRoleMask: Int
            get() = stateMachine.currentDesiredMask

        val isReady: Boolean
            get() = _isReady

        val isStart: Boolean
            get() = _isStart

        val isAudioStart: Boolean
            get() = _isAudioStart

        val isHostStandby: Boolean
            get() = (stateMachine.currentDesiredMask and ROLE_HOST_STANDBY) != 0

        val isClientSessionActive: Boolean
            get() = (stateMachine.currentDesiredMask and ROLE_CLIENT_SESSION) != 0

        /**
         * Foreground-only role acquisition. Atomically sets [roleBit] in the process-wide
         * `desiredRoleMask` and either reconciles the live service or launches it via
         * `startForegroundService()`.
         */
        fun acquireRole(context: Context, roleBit: Int): Boolean {
            if (roleBit == 0) return false
            val plan = stateMachine.acquire(roleBit)
            if (plan.shouldReconcileLiveService) {
                val live = instance
                if (live != null) {
                    live.reconcileRoles()
                    return true
                }
            }
            if (plan.shouldStartService || instance == null) {
                val appCtx = context.applicationContext
                val intent = Intent(appCtx, VibeForegroundService::class.java).apply {
                    action = ACT_RECONCILE_ROLES
                }
                return try {
                    ContextCompat.startForegroundService(appCtx, intent)
                    true
                } catch (e: Exception) {
                    Log.w(TAG, "acquireRole($roleBit) failed to start foreground service: ${e.message}")
                    stateMachine.release(roleBit)
                    false
                }
            }
            return true
        }

        /**
         * Unconditionally clears [roleBit] from the process-wide `desiredRoleMask` even if
         * `instance == null` (before `onCreate()` completes). If the service is already live,
         * reconciles immediately without ever invoking `startForegroundService()`.
         */
        fun releaseRole(roleBit: Int) {
            val plan = stateMachine.release(roleBit)
            if (plan.shouldReconcileLiveService) {
                instance?.reconcileRoles()
            }
        }

        fun statusMap(): Map<String, Any> = mapOf(
            "running" to (instance != null),
            "roleMask" to stateMachine.currentActiveMask,
            "desiredRoleMask" to stateMachine.currentDesiredMask,
            "clientSessionActive" to isClientSessionActive,
            "hostStandby" to isHostStandby,
            "mediaReady" to _isReady,
            "capturing" to _isStart,
            "inputOpen" to InputService.isOpen,
        )
    }

    private val binder = LocalBinder()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var serviceLooper: Looper? = null
    private var serviceHandler: Handler? = null

    private val powerManager: PowerManager by lazy {
        applicationContext.getSystemService(Context.POWER_SERVICE) as PowerManager
    }

    @Suppress("DEPRECATION")
    private val wakeLock: PowerManager.WakeLock by lazy {
        powerManager.newWakeLock(
            PowerManager.ACQUIRE_CAUSES_WAKEUP or PowerManager.SCREEN_BRIGHT_WAKE_LOCK,
            "viberemote:wakelock"
        )
    }

    private val reuseVirtualDisplay = Build.VERSION.SDK_INT > 33

    // Screen & audio capture state
    private var mediaProjection: MediaProjection? = null
    private var mediaProjectionCallback: MediaProjection.Callback? = null
    private var mediaProjectionForegroundActive = false
    private var captureRestartPending = false
    private var surface: Surface? = null
    private var imageReader: ImageReader? = null
    private var virtualDisplay: VirtualDisplay? = null
    private var isHalfScale: Boolean? = null

    private val audioRecordHandle = AudioRecordHandle(this, { isStart }, { isAudioStart })
    private var hostNetworkMonitor: VibeAndroidNetworkMonitor? = null

    private lateinit var notificationManager: NotificationManager
    private var notificationChannelId: String = ""

    inner class LocalBinder : Binder() {
        fun getService(): VibeForegroundService = this@VibeForegroundService
    }

    // -------------------------------------------------------------------------
    // JNI callbacks invoked by Rust (`libs/scrap/src/android/ffi.rs`)
    // -------------------------------------------------------------------------

    @Keep
    @RequiresApi(Build.VERSION_CODES.N)
    fun rustPointerInput(kind: Int, mask: Int, x: Int, y: Int) {
        if (!powerManager.isInteractive && (kind == 0 || mask == LEFT_DOWN)) {
            if (wakeLock.isHeld) {
                wakeLock.release()
            }
            wakeLock.acquire(5000)
        } else {
            when (kind) {
                0 -> InputService.ctx?.onTouchInput(mask, x, y)
                1 -> InputService.ctx?.onMouseInput(mask, x, y)
            }
        }
    }

    @Keep
    @RequiresApi(Build.VERSION_CODES.N)
    fun rustKeyEventInput(
        down: Boolean,
        press: Boolean,
        mode: Int,
        unionKind: Int,
        code: Int,
        modifiersMask: Int,
        seq: String,
    ) {
        InputService.ctx?.onKeyEvent(down, press, mode, unionKind, code, modifiersMask, seq)
    }

    @Keep
    fun rustUpdateClipboardText(text: String) {
        mainHandler.post {
            try {
                val cm = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                cm?.setPrimaryClip(ClipData.newPlainText("VibeRemote", text))
            } catch (e: Exception) {
                Log.w(TAG, "rustUpdateClipboardText failed: ${e.message}")
            }
        }
    }

    @Keep
    fun rustGetByName(name: String): String {
        return when (name) {
            "screen_size" -> JSONObject().apply {
                put("width", SCREEN_INFO.width)
                put("height", SCREEN_INFO.height)
                put("scale", SCREEN_INFO.scale)
            }.toString()
            "is_start" -> isStart.toString()
            else -> ""
        }
    }

    @Keep
    fun rustSetByName(name: String, arg1: String, arg2: String) {
        when (name) {
            "add_connection" -> {
                try {
                    val jsonObject = JSONObject(arg1)
                    val id = jsonObject.getInt("id")
                    val username = jsonObject.optString("name", "")
                    val peerId = jsonObject.optString("peer_id", "")
                    val authorized = jsonObject.optBoolean("authorized", false)
                    val isFileTransfer = jsonObject.optBoolean("is_file_transfer", false)
                    val type = if (isFileTransfer) {
                        translate("Transfer file")
                    } else {
                        translate("Share screen")
                    }
                    if (authorized) {
                        if (!isFileTransfer && !isStart) {
                            startCapture()
                        }
                        onClientAuthorizedNotification(id, type, username, peerId)
                    } else {
                        loginRequestNotification(id, type, username, peerId)
                    }
                } catch (e: JSONException) {
                    Log.w(TAG, "Failed to parse add_connection payload: ${e.message}")
                }
            }
            "stop_capture" -> {
                Log.d(TAG, "from rust: stop_capture")
                stopCapture()
            }
            "half_scale" -> {
                val halfScale = arg1.toBoolean()
                if (isHalfScale != halfScale) {
                    isHalfScale = halfScale
                    updateScreenInfo(resources.configuration.orientation)
                }
            }
        }
    }

    // -------------------------------------------------------------------------
    // Android Service lifecycle
    // -------------------------------------------------------------------------

    override fun onCreate() {
        super.onCreate()
        instance = this
        stateMachine.onServiceCreated()
        Log.d(TAG, "onCreate sdk=${Build.VERSION.SDK_INT} reuseVirtualDisplay=$reuseVirtualDisplay")
        HandlerThread("VibeFgsWorker", Process.THREAD_PRIORITY_BACKGROUND).apply {
            start()
            serviceLooper = looper
            serviceHandler = Handler(looper)
        }
        updateScreenInfo(resources.configuration.orientation)
        initNotificationChannel()
        // Immediately satisfy Android's 5s startForeground() contract before onStartCommand().
        updateForegroundNotification(stateMachine.currentDesiredMask)
        // Drive Rust P2P & host signaling instant reconnect even when MainActivity is stopped.
        hostNetworkMonitor = VibeAndroidNetworkMonitor(this) {}.also { it.start() }
    }

    override fun onBind(intent: Intent): IBinder = binder

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        super.onStartCommand(intent, flags, startId)
        // If this Service instance was previously demoted by stopForegroundCompat() +
        // stopSelf() and receives a new startForegroundService() Intent before onDestroy()
        // runs, Android skips onCreate(). Satisfy the startForeground() contract BEFORE
        // reconcileRoles() can return early on shouldStopSelf.
        if (stateMachine.needsForegroundPromotionOnStartCommand()) {
            updateForegroundNotification(stateMachine.currentDesiredMask)
        }
        when (intent?.action) {
            ACT_STOP_HOST -> {
                stateMachine.release(ROLE_HOST_STANDBY or ROLE_HOST_CAPTURING)
                reconcileRoles()
                mainHandler.post {
                    MainActivity.flutterMethodChannel?.invokeMethod("stop_service", null)
                }
            }
            ACT_INIT_MEDIA_PROJECTION_AND_SERVICE -> {
                reconcileRoles()
                if (stateMachine.isHostStandbyDesired()) {
                    val resultIntent = getParcelableIntentExtra(intent, EXT_MEDIA_PROJECTION_RES_INTENT)
                    if (resultIntent != null) {
                        val mpm = getSystemService(MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
                        replaceMediaProjection(mpm, resultIntent)
                    }
                }
            }
            else -> {
                // Strict single-source-of-truth reconciliation against `desiredRoleMask`:
                // if all roles were already released before `onCreate()` completed, this
                // activates zero roles, skips `FFI.startServer()`, and immediately stops self.
                reconcileRoles()
            }
        }
        return START_NOT_STICKY
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        updateScreenInfo(newConfig.orientation)
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        Log.d(TAG, "onTaskRemoved: closing outgoing client sessions")
        FFI.closeAllSessions()
        releaseRole(ROLE_CLIENT_SESSION)
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        Log.d(TAG, "onDestroy")
        hostNetworkMonitor?.stop()
        hostNetworkMonitor = null
        stopCaptureResourcesOnly()
        virtualDisplay?.release()
        virtualDisplay = null
        releaseMediaProjection()
        _isReady = false
        _isStart = false
        _isAudioStart = false
        mediaProjectionForegroundActive = false
        serviceLooper?.quitSafely()
        serviceLooper = null
        serviceHandler = null
        val hadActiveHost = stateMachine.onServiceDestroyed()
        if (hadActiveHost) {
            FFI.stopService()
            mainHandler.post {
                MainActivity.flutterMethodChannel?.invokeMethod("stop_service", null)
            }
        }
        if (instance === this) {
            instance = null
        }
        emitMediaAndInputState()
        VibeAndroidHostChannel.emitHostStateChanged()
        super.onDestroy()
    }

    // -------------------------------------------------------------------------
    // 3-bit Role State Machine Reconciliation
    // -------------------------------------------------------------------------

    @Synchronized
    fun reconcileRoles() {
        val action = stateMachine.reconcileLiveService()
        if (action.shouldStopCapture) {
            stopCaptureResourcesOnly()
        }
        if (action.shouldReleaseMediaProjection) {
            virtualDisplay?.release()
            virtualDisplay = null
            releaseMediaProjection()
            _isReady = false
            mediaProjectionForegroundActive = false
            emitMediaAndInputState()
        }
        if (action.shouldStopHostService) {
            // Authoritatively disable the process-wide Rust host listener and close
            // active incoming connections directly via JNI — works even when MainActivity
            // / Flutter engine was swiped away from recents.
            FFI.stopService()
        }
        if (action.shouldStopSelf) {
            mediaProjectionForegroundActive = false
            stopForegroundCompat()
            stopSelf()
            VibeAndroidHostChannel.emitHostStateChanged()
            return
        }
        if (action.shouldStartHostServerOnce) {
            val prefs = applicationContext.getSharedPreferences(
                KEY_SHARED_PREFERENCES,
                FlutterActivity.MODE_PRIVATE
            )
            val configPath = prefs.getString(KEY_APP_DIR_CONFIG_PATH, "") ?: ""
            val homePath = applicationContext.getExternalFilesDir(null)?.absolutePath
                ?: applicationContext.filesDir.absolutePath
            FFI.startServer(configPath, homePath, "")
            Log.d(TAG, "Rust host server started once for process under ROLE_HOST_STANDBY")
        }
        if (action.shouldBindHostContext) {
            FFI.init(this)
            FFI.setInputServiceOpen(InputService.isOpen)
        }
        if (action.shouldEnableHostService) {
            FFI.startService()
        }
        if ((action.activeMask and ROLE_HOST_CAPTURING) == 0 && !_isReady) {
            mediaProjectionForegroundActive = false
        }
        updateForegroundNotification(action.activeMask)
        VibeAndroidHostChannel.emitHostStateChanged()
    }

    // -------------------------------------------------------------------------
    // Screen & Audio Capture
    // -------------------------------------------------------------------------

    private fun updateScreenInfo(orientation: Int) {
        var w: Int
        var h: Int
        var dpi: Int
        val windowManager = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val bounds = windowManager.maximumWindowMetrics.bounds
            w = bounds.width()
            h = bounds.height()
            dpi = resources.configuration.densityDpi
        } else {
            @Suppress("DEPRECATION")
            val dm = DisplayMetrics().also { windowManager.defaultDisplay.getRealMetrics(it) }
            w = dm.widthPixels
            h = dm.heightPixels
            dpi = dm.densityDpi
        }
        val maxDim = max(w, h)
        val minDim = min(w, h)
        if (orientation == ORIENTATION_LANDSCAPE) {
            w = maxDim
            h = minDim
        } else {
            w = minDim
            h = maxDim
        }
        var scale = 1
        if (w != 0 && h != 0) {
            if (isHalfScale == true && (w > MAX_SCREEN_SIZE || h > MAX_SCREEN_SIZE)) {
                scale = 2
                w /= scale
                h /= scale
                dpi /= scale
            }
            if (SCREEN_INFO.width != w || SCREEN_INFO.height != h) {
                SCREEN_INFO.width = w
                SCREEN_INFO.height = h
                SCREEN_INFO.scale = scale
                SCREEN_INFO.dpi = dpi
                if (isStart) {
                    stopCapture()
                    FFI.refreshScreen()
                    startCapture()
                } else {
                    FFI.refreshScreen()
                }
            }
        }
    }

    @SuppressLint("WrongConstant")
    private fun createCaptureSurface(): Surface? {
        imageReader = ImageReader.newInstance(
            SCREEN_INFO.width,
            SCREEN_INFO.height,
            PixelFormat.RGBA_8888,
            4
        ).apply {
            setOnImageAvailableListener({ reader: ImageReader ->
                try {
                    reader.acquireLatestImage()?.use { image ->
                        if (!isStart) return@setOnImageAvailableListener
                        val buffer = image.planes[0].buffer
                        buffer.rewind()
                        FFI.onVideoFrameUpdate(buffer)
                    }
                } catch (_: Exception) {
                }
            }, serviceHandler)
        }
        return imageReader?.surface
    }

    private fun releaseMediaProjection() {
        val projection = mediaProjection
        val callback = mediaProjectionCallback
        mediaProjection = null
        mediaProjectionCallback = null
        if (projection != null && callback != null) {
            try {
                projection.unregisterCallback(callback)
            } catch (_: Exception) {
            }
        }
        try {
            projection?.stop()
        } catch (_: Exception) {
        }
    }

    @Synchronized
    private fun handleMediaProjectionStopped(stoppedProjection: MediaProjection) {
        if (mediaProjection !== stoppedProjection) return
        Log.d(TAG, "MediaProjection stopped by system")
        stopCaptureResourcesOnly()
        virtualDisplay?.release()
        virtualDisplay = null
        mediaProjection = null
        mediaProjectionCallback = null
        _isReady = false
        mediaProjectionForegroundActive = false
        stateMachine.release(ROLE_HOST_CAPTURING)
        reconcileRoles()
        emitMediaAndInputState()
    }

    @Synchronized
    private fun replaceMediaProjection(
        mediaProjectionManager: MediaProjectionManager,
        resultIntent: Intent,
    ) {
        val wasCapturing = isStart
        val restartCapture = wasCapturing || captureRestartPending
        val hadProjection = mediaProjection != null
        if (!setMediaProjectionForeground(true)) {
            if (!hadProjection) {
                captureRestartPending = false
                _isReady = false
                emitMediaAndInputState()
            }
            return
        }
        val projection = try {
            mediaProjectionManager.getMediaProjection(Activity.RESULT_OK, resultIntent)
        } catch (e: Exception) {
            Log.e(TAG, "getMediaProjection failed: ${e.message}")
            null
        }
        if (projection == null) {
            if (!hadProjection) {
                captureRestartPending = false
                _isReady = false
                setMediaProjectionForeground(false)
                emitMediaAndInputState()
            }
            return
        }
        if (wasCapturing) {
            stopCapture()
        }
        captureRestartPending = restartCapture
        virtualDisplay?.release()
        virtualDisplay = null
        releaseMediaProjection()
        val callback = object : MediaProjection.Callback() {
            override fun onStop() {
                handleMediaProjectionStopped(projection)
            }
        }
        projection.registerCallback(callback, mainHandler)
        mediaProjection = projection
        mediaProjectionCallback = callback
        _isReady = true
        emitMediaAndInputState()
        VibeAndroidHostChannel.emitHostStateChanged()
        if (restartCapture) {
            captureRestartPending = false
            startCapture()
        }
    }

    @Synchronized
    fun startCapture(): Boolean {
        if (isStart) return true
        if (!stateMachine.isHostStandbyDesired()) {
            Log.w(TAG, "startCapture skipped: ROLE_HOST_STANDBY is not desired")
            return false
        }
        val mp = mediaProjection
        if (mp == null) {
            Log.w(TAG, "startCapture failed: mediaProjection is null")
            return false
        }
        if (!setMediaProjectionForeground(true)) {
            return false
        }
        updateScreenInfo(resources.configuration.orientation)
        val captureSurface = createCaptureSurface() ?: return false
        surface = captureSurface
        if (!createOrSetVirtualDisplay(mp, captureSurface)) {
            imageReader?.close()
            imageReader = null
            surface?.release()
            surface = null
            return false
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val audioStarted = audioRecordHandle.createAudioRecorder(mp) &&
                audioRecordHandle.startAudioRecorder()
            _isAudioStart = audioStarted
        }
        _isStart = true
        FFI.setFrameRawEnable("video", true)
        stateMachine.acquire(ROLE_HOST_CAPTURING)
        reconcileRoles()
        emitMediaAndInputState()
        return true
    }

    @Synchronized
    fun stopCapture() {
        stopCaptureResourcesOnly()
        stateMachine.release(ROLE_HOST_CAPTURING)
        reconcileRoles()
    }

    private fun stopCaptureResourcesOnly() {
        captureRestartPending = false
        FFI.setFrameRawEnable("video", false)
        _isStart = false
        if (reuseVirtualDisplay) {
            try {
                virtualDisplay?.setSurface(null)
            } catch (_: Exception) {
            }
        } else {
            virtualDisplay?.release()
            virtualDisplay = null
        }
        imageReader?.close()
        imageReader = null
        surface?.release()
        surface = null
        _isAudioStart = false
        audioRecordHandle.tryReleaseAudio()
    }

    private fun createOrSetVirtualDisplay(mp: MediaProjection, s: Surface): Boolean {
        return try {
            val existingDisplay = virtualDisplay
            if (existingDisplay != null) {
                existingDisplay.resize(SCREEN_INFO.width, SCREEN_INFO.height, SCREEN_INFO.dpi)
                existingDisplay.setSurface(s)
                true
            } else {
                val display = mp.createVirtualDisplay(
                    "VibeRemoteVD",
                    SCREEN_INFO.width,
                    SCREEN_INFO.height,
                    SCREEN_INFO.dpi,
                    VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                    s,
                    null,
                    null
                )
                if (display == null) {
                    Log.e(TAG, "createVirtualDisplay returned null")
                    handleVirtualDisplayFailure()
                } else {
                    virtualDisplay = display
                    true
                }
            }
        } catch (e: SecurityException) {
            Log.w(TAG, "createOrSetVirtualDisplay SecurityException", e)
            handleVirtualDisplayFailure()
        }
    }

    private fun handleVirtualDisplayFailure(): Boolean {
        // Strictly BAL-compliant: never launch an Activity from Service background.
        captureRestartPending = false
        virtualDisplay?.release()
        virtualDisplay = null
        releaseMediaProjection()
        _isReady = false
        mediaProjectionForegroundActive = false
        stateMachine.release(ROLE_HOST_CAPTURING)
        reconcileRoles()
        emitMediaAndInputState()
        return false
    }

    fun checkMediaPermission(): Boolean {
        emitMediaAndInputState()
        return isReady
    }

    private fun emitMediaAndInputState() {
        mainHandler.post {
            MainActivity.flutterMethodChannel?.invokeMethod(
                "on_state_changed",
                mapOf("name" to "media", "value" to isReady.toString())
            )
            MainActivity.flutterMethodChannel?.invokeMethod(
                "on_state_changed",
                mapOf("name" to "input", "value" to InputService.isOpen.toString())
            )
        }
    }

    // -------------------------------------------------------------------------
    // Single Notification Slot (NOTIFY_ID = 1) & FGS Type Promotion/Demotion
    // -------------------------------------------------------------------------

    private fun initNotificationChannel() {
        notificationManager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                CHANNEL_NAME,
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "VibeRemote active remote session and assistance status"
                lightColor = Color.BLUE
                lockscreenVisibility = Notification.VISIBILITY_PRIVATE
            }
            notificationManager.createNotificationChannel(channel)
            notificationChannelId = CHANNEL_ID
        }
    }

    private fun buildForegroundNotification(displayMask: Int): Notification {
        val launchIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED
            action = Intent.ACTION_MAIN
            addCategory(Intent.CATEGORY_LAUNCHER)
        }
        val contentIntent = PendingIntent.getActivity(
            this,
            0,
            launchIntent,
            FLAG_UPDATE_CURRENT or FLAG_IMMUTABLE
        )

        val contentText = when {
            (displayMask and ROLE_HOST_CAPTURING) != 0 -> translate("Sharing screen")
            (displayMask and ROLE_HOST_STANDBY) != 0 -> translate("Service is running")
            else -> "Remote session active"
        }

        val builder = NotificationCompat.Builder(this, notificationChannelId)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSmallIcon(R.mipmap.ic_stat_logo)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setContentTitle("VibeRemote")
            .setContentText(contentText)
            .setContentIntent(contentIntent)
            .setColor(ContextCompat.getColor(this, R.color.primary))

        if ((displayMask and (ROLE_HOST_STANDBY or ROLE_HOST_CAPTURING)) != 0) {
            val stopIntent = Intent(this, VibeForegroundService::class.java).apply {
                action = ACT_STOP_HOST
            }
            val stopPending = PendingIntent.getService(
                this,
                2,
                stopIntent,
                FLAG_UPDATE_CURRENT or FLAG_IMMUTABLE
            )
            builder.addAction(0, translate("Stop"), stopPending)
        }

        return builder.build()
    }

    private fun updateForegroundNotification(displayMask: Int) {
        val notification = buildForegroundNotification(displayMask)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTIFY_ID, notification, computeForegroundServiceType())
        } else {
            startForeground(NOTIFY_ID, notification)
        }
        stateMachine.onForegroundPromoted()
    }

    @RequiresApi(Build.VERSION_CODES.Q)
    private fun computeForegroundServiceType(): Int {
        var serviceType = ServiceInfo.FOREGROUND_SERVICE_TYPE_NONE
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            serviceType = serviceType or ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
        }
        if (mediaProjectionForegroundActive) {
            serviceType = serviceType or ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
        }
        return serviceType
    }

    private fun setMediaProjectionForeground(enabled: Boolean): Boolean {
        if (mediaProjectionForegroundActive == enabled) return true
        val previous = mediaProjectionForegroundActive
        mediaProjectionForegroundActive = enabled
        return try {
            updateForegroundNotification(stateMachine.currentActiveMask)
            true
        } catch (error: SecurityException) {
            mediaProjectionForegroundActive = previous
            Log.e(TAG, "Failed to update FGS type (SecurityException)", error)
            false
        } catch (error: IllegalStateException) {
            mediaProjectionForegroundActive = previous
            Log.e(TAG, "Failed to update FGS type (IllegalStateException)", error)
            false
        }
    }

    private fun stopForegroundCompat() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
        stateMachine.onForegroundDemoted()
    }

    private fun loginRequestNotification(
        clientID: Int,
        type: String,
        username: String,
        peerId: String,
    ) {
        val notification = NotificationCompat.Builder(this, notificationChannelId)
            .setOngoing(false)
            .setSmallIcon(R.mipmap.ic_stat_logo)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setContentTitle(translate("Do you accept?"))
            .setContentText("$type: $username ($peerId)")
            .build()
        notificationManager.notify(clientID + NOTIFY_ID_OFFSET, notification)
    }

    private fun onClientAuthorizedNotification(
        clientID: Int,
        type: String,
        username: String,
        peerId: String,
    ) {
        cancelNotification(clientID)
        val notification = NotificationCompat.Builder(this, notificationChannelId)
            .setOngoing(false)
            .setSmallIcon(R.mipmap.ic_stat_logo)
            .setPriority(NotificationCompat.PRIORITY_DEFAULT)
            .setContentTitle("$type ${translate("Established")}")
            .setContentText("$username - $peerId")
            .build()
        notificationManager.notify(clientID + NOTIFY_ID_OFFSET, notification)
    }

    fun cancelNotification(clientID: Int) {
        notificationManager.cancel(clientID + NOTIFY_ID_OFFSET)
    }

    @Suppress("DEPRECATION")
    private fun getParcelableIntentExtra(intent: Intent, key: String): Intent? {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(key, Intent::class.java)
        } else {
            intent.getParcelableExtra(key)
        }
    }
}

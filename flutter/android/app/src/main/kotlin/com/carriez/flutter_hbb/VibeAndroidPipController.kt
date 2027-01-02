package com.carriez.flutter_hbb

import android.app.Activity
import android.app.PictureInPictureParams
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.util.Log
import android.util.Rational

/**
 * Pure JVM PiP aspect-ratio clamper (`spec.md` §3.3).
 *
 * Android's `PictureInPictureParams.Builder.setAspectRatio()` throws
 * `IllegalArgumentException` outside `[1 / 2.39, 2.39]` (≈ `[0.4184, 2.39]`),
 * which crashes on 32:9 ultrawide Macs or narrow 9:21 mobile screens unless
 * clamped strictly beforehand.
 */
internal object VibeAndroidPipMath {
    const val MIN_ASPECT_RATIO = 0.41841004
    const val MAX_ASPECT_RATIO = 2.39
    private const val SCALE = 10_000

    fun clampAspectRatio(width: Int, height: Int): Pair<Int, Int> {
        if (width <= 0 || height <= 0) {
            return 16 to 9
        }
        val raw = width.toDouble() / height.toDouble()
        val clamped = raw.coerceIn(MIN_ASPECT_RATIO, MAX_ASPECT_RATIO)
        // Exact integer match when already within bounds and reasonable magnitude.
        if (raw >= MIN_ASPECT_RATIO && raw <= MAX_ASPECT_RATIO && width <= 10_000 && height <= 10_000) {
            return width to height
        }
        val num = (clamped * SCALE).toInt().coerceIn(4_185, 23_900)
        return num to SCALE
    }
}

/**
 * Pure JVM PiP lifecycle tracker that handles BOTH Android PiP dismissal
 * callback orderings:
 * 1. Standard Android API 28–36: `onStop()` runs first (Activity moves to
 *    `CREATED`), followed immediately by `onPictureInPictureModeChanged(false)`.
 * 2. Reverse-order ROMs: `onPictureInPictureModeChanged(false)` runs before
 *    `onStop()`.
 *
 * Also handles screen-off while in PiP (`onStop()` without leaving PiP,
 * followed by `onStart()` when screen wakes) without false dismissal, and
 * user expanding PiP back to full screen (`onPictureInPictureModeChanged(false)`
 * followed by `onResume()`).
 */
internal class VibeAndroidPipStateTracker {
    enum class Transition {
        NONE,
        ENTERED_PIP,
        RESTORED_FULLSCREEN,
        USER_DISMISSED_PIP,
    }

    var isInPip: Boolean = false
        private set
    private var isStopped: Boolean = false
    private var pendingExitFromPip: Boolean = false

    fun onActivityStarted() {
        isStopped = false
    }

    fun onPictureInPictureModeChanged(inPip: Boolean): Transition {
        return if (inPip) {
            isInPip = true
            pendingExitFromPip = false
            Transition.ENTERED_PIP
        } else {
            val wasInPip = isInPip
            isInPip = false
            if (!wasInPip) {
                return Transition.NONE
            }
            if (isStopped) {
                // Standard Android API 28–36 dismissal: onStop() already ran before
                // exiting PiP -> user closed/swiped away the PiP window.
                pendingExitFromPip = false
                Transition.USER_DISMISSED_PIP
            } else {
                pendingExitFromPip = true
                Transition.NONE
            }
        }
    }

    fun onActivityResumed(): Transition {
        isStopped = false
        if (pendingExitFromPip) {
            pendingExitFromPip = false
            return Transition.RESTORED_FULLSCREEN
        }
        return Transition.NONE
    }

    fun onActivityStopped(): Transition {
        isStopped = true
        if (pendingExitFromPip) {
            // Reverse-order dismissal: onPipModeChanged(false) ran before onStop().
            pendingExitFromPip = false
            return Transition.USER_DISMISSED_PIP
        }
        return Transition.NONE
    }

    fun reset() {
        isInPip = false
        isStopped = false
        pendingExitFromPip = false
    }
}

/**
 * Activity-level Android Picture-in-Picture controller (`spec.md` §3.3).
 *
 * - Supports API 31+ `setAutoEnterEnabled(true)` seamless auto-PiP and API 28–30
 *   `onUserLeaveHint()` fallback.
 * - Strictly clamps aspect ratio to `[0.4184, 2.39]` via [VibeAndroidPipMath].
 * - Emits `pipStateChanged` (`active | restored | stopped | dismissed | failed`)
 *   so Flutter hides all overlay Chrome during PiP and cleanly closes the remote
 *   session if the user manually swipes/closes the PiP window.
 * - Immediately releases `VibeForegroundService.ROLE_CLIENT_SESSION` in `onStop()`
 *   on manual PiP dismissal so no orphaned foreground notification ever remains.
 */
internal class VibeAndroidPipController(
    private val activity: Activity,
    private val onEmitEvent: (Map<String, Any?>) -> Unit,
    private val onReleaseClientSession: () -> Unit,
) {
    companion object {
        private const val TAG = "VibeAndroidPip"
        private const val PREFS_NAME = "vibe_android_pip_prefs"
        private const val KEY_AUTO_START = "pip_auto_start"
    }

    private val prefs = activity.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val tracker = VibeAndroidPipStateTracker()

    private var autoStartEnabled: Boolean = prefs.getBoolean(KEY_AUTO_START, false)
    private var sessionActive: Boolean = false
    private var aspectWidth: Int = 16
    private var aspectHeight: Int = 9

    fun isPipSupported(): Boolean {
        return try {
            activity.packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)
        } catch (_: Exception) {
            false
        }
    }

    fun getAutoStart(): Boolean = autoStartEnabled

    fun setAutoStart(
        enabled: Boolean,
        sessionActive: Boolean? = null,
        width: Int? = null,
        height: Int? = null,
    ): Boolean {
        if (enabled && !isPipSupported()) {
            autoStartEnabled = false
            prefs.edit().putBoolean(KEY_AUTO_START, false).apply()
            return false
        }
        autoStartEnabled = enabled
        prefs.edit().putBoolean(KEY_AUTO_START, enabled).apply()
        if (sessionActive != null) {
            this.sessionActive = sessionActive
        }
        if (width != null && height != null && width > 0 && height > 0) {
            aspectWidth = width
            aspectHeight = height
        }
        applyPictureInPictureParams()
        return true
    }

    fun updateAspectRatio(width: Int, height: Int): Boolean {
        if (width <= 0 || height <= 0) return false
        aspectWidth = width
        aspectHeight = height
        applyPictureInPictureParams()
        return true
    }

    fun startPip(
        autoStart: Boolean? = null,
        width: Int? = null,
        height: Int? = null,
    ): Map<String, Any> {
        if (!isPipSupported()) {
            emitPipState("failed", reason = "unsupported")
            return mapOf("ok" to false, "reason" to "unsupported")
        }
        sessionActive = true
        if (autoStart != null) {
            autoStartEnabled = autoStart
            prefs.edit().putBoolean(KEY_AUTO_START, autoStart).apply()
        }
        if (width != null && height != null && width > 0 && height > 0) {
            aspectWidth = width
            aspectHeight = height
        }
        if (activity.isInPictureInPictureMode) {
            emitPipState("active")
            return mapOf("ok" to true)
        }
        return try {
            val params = buildPipParams()
            val entered = activity.enterPictureInPictureMode(params)
            if (entered) {
                mapOf("ok" to true)
            } else {
                emitPipState("failed", reason = "not_ready")
                mapOf("ok" to false, "reason" to "not_ready")
            }
        } catch (e: Exception) {
            Log.w(TAG, "enterPictureInPictureMode failed: ${e.message}")
            emitPipState("failed", reason = "system_error")
            mapOf("ok" to false, "reason" to "system_error")
        }
    }

    fun stopPip(teardown: Boolean): Boolean {
        if (teardown) {
            sessionActive = false
            tracker.reset()
        }
        applyPictureInPictureParams()
        if (!activity.isInPictureInPictureMode) {
            emitPipState("stopped")
        }
        return true
    }

    fun onUserLeaveHint() {
        // API 31+ uses `setAutoEnterEnabled(true)` seamlessly; API 28–30 enters here.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) return
        if (!autoStartEnabled || !sessionActive || !isPipSupported()) return
        if (activity.isInPictureInPictureMode) return
        runCatching {
            activity.enterPictureInPictureMode(buildPipParams())
        }
    }

    fun onActivityStarted() {
        tracker.onActivityStarted()
    }

    fun onPictureInPictureModeChanged(isInPictureInPictureMode: Boolean) {
        when (tracker.onPictureInPictureModeChanged(isInPictureInPictureMode)) {
            VibeAndroidPipStateTracker.Transition.ENTERED_PIP -> {
                emitPipState("active")
            }
            VibeAndroidPipStateTracker.Transition.USER_DISMISSED_PIP -> {
                handleUserDismissedPip()
            }
            else -> {}
        }
    }

    fun onActivityResumed() {
        if (tracker.onActivityResumed() == VibeAndroidPipStateTracker.Transition.RESTORED_FULLSCREEN) {
            emitPipState("restored")
        }
    }

    fun onActivityStopped() {
        if (tracker.onActivityStopped() == VibeAndroidPipStateTracker.Transition.USER_DISMISSED_PIP) {
            handleUserDismissedPip()
        }
    }

    private fun handleUserDismissedPip() {
        // User swiped/closed the PiP window: reclaim session & FGS role immediately.
        sessionActive = false
        applyPictureInPictureParams()
        onReleaseClientSession()
        emitPipState("dismissed", reason = "user_closed")
    }

    fun dispose() {
        sessionActive = false
        tracker.reset()
        applyPictureInPictureParams()
    }

    private fun buildPipParams(): PictureInPictureParams {
        val (w, h) = VibeAndroidPipMath.clampAspectRatio(aspectWidth, aspectHeight)
        val builder = PictureInPictureParams.Builder()
            .setAspectRatio(Rational(w, h))
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setAutoEnterEnabled(autoStartEnabled && sessionActive)
            builder.setSeamlessResizeEnabled(true)
        }
        return builder.build()
    }

    private fun applyPictureInPictureParams() {
        if (!isPipSupported() || activity.isFinishing || activity.isDestroyed) return
        try {
            activity.setPictureInPictureParams(buildPipParams())
        } catch (e: Exception) {
            Log.w(TAG, "setPictureInPictureParams failed: ${e.message}")
        }
    }

    private fun emitPipState(state: String, reason: String? = null) {
        val payload = buildMap<String, Any?> {
            put("type", "pipStateChanged")
            put("state", state)
            if (reason != null) {
                put("reason", reason)
            }
        }
        onEmitEvent(payload)
    }
}

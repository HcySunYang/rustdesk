package com.carriez.flutter_hbb

import android.app.Activity
import android.graphics.Color
import android.graphics.Rect
import android.os.Build
import android.util.Log
import android.view.Display
import android.view.View
import android.view.WindowManager
import androidx.core.util.Consumer
import androidx.core.view.WindowCompat
import androidx.window.java.layout.WindowInfoTrackerCallbackAdapter
import androidx.window.layout.FoldingFeature
import androidx.window.layout.WindowInfoTracker
import androidx.window.layout.WindowLayoutInfo
import java.util.concurrent.Executor
import kotlin.math.roundToInt

/**
 * Pure JVM selector choosing the highest refresh-rate display mode matching the
 * active physical resolution (enables 90Hz / 120Hz LTPO high refresh rate).
 */
internal object VibeAndroidDisplayModeSelector {
    data class ModeCandidate(
        val modeId: Int,
        val physicalWidth: Int,
        val physicalHeight: Int,
        val refreshRate: Float,
    )

    fun selectHighestRefreshModeId(
        currentWidth: Int,
        currentHeight: Int,
        candidates: List<ModeCandidate>,
    ): Int? {
        return candidates
            .filter { it.physicalWidth == currentWidth && it.physicalHeight == currentHeight }
            .maxByOrNull { it.refreshRate }
            ?.modeId
    }
}

/**
 * Pure JVM helper clamping Android system-gesture exclusion rectangles to
 * Android's 200dp per-edge budget (`spec.md` §3.5 C).
 */
internal object VibeAndroidGestureExclusionPolicy {
    const val MAX_EXCLUSION_DP = 200.0

    data class ExclusionRect(
        val left: Int,
        val top: Int,
        val right: Int,
        val bottom: Int,
    )

    fun computeEdgeRects(
        viewWidthPx: Int,
        viewHeightPx: Int,
        density: Float,
        topRatio: Double = 0.25,
        bottomRatio: Double = 0.75,
        edgeStripDp: Double = 36.0,
    ): List<ExclusionRect> {
        if (viewWidthPx <= 0 || viewHeightPx <= 0 || density <= 0f) return emptyList()
        val maxHeightPx = (MAX_EXCLUSION_DP * density).roundToInt().coerceAtLeast(1)
        val stripWidthPx = (edgeStripDp * density).roundToInt().coerceIn(1, viewWidthPx / 4)

        val clampedTop = (viewHeightPx * topRatio.coerceIn(0.0, 1.0)).roundToInt()
        val clampedBottom = (viewHeightPx * bottomRatio.coerceIn(0.0, 1.0)).roundToInt()
        val center = ((clampedTop + clampedBottom) / 2).coerceIn(0, viewHeightPx)
        val desiredHeight = (clampedBottom - clampedTop).coerceIn(1, maxHeightPx)
        val half = desiredHeight / 2
        val top = (center - half).coerceIn(0, (viewHeightPx - desiredHeight).coerceAtLeast(0))
        val bottom = (top + desiredHeight).coerceAtMost(viewHeightPx)

        return listOf(
            ExclusionRect(0, top, stripWidthPx, bottom),
            ExclusionRect((viewWidthPx - stripWidthPx).coerceAtLeast(0), top, viewWidthPx, bottom),
        )
    }
}

/**
 * Multi-form-factor & display experience controller (`spec.md` §3.3 & §3.5 C):
 * - 120Hz high refresh rate via `WindowManager.LayoutParams.preferredDisplayModeId`
 * - Edge-to-Edge (`WindowCompat.setDecorFitsSystemWindows(window, false)`) & Display Cutout
 * - Dynamic 200dp per-edge system gesture exclusion zones during active remote sessions
 * - Jetpack WindowManager `FoldingFeature` posture stream (`postureChanged`) for
 *   Foldable Tabletop Mode (upper remote canvas + lower virtual keyboard/trackpad)
 */
internal class VibeAndroidDisplayController(
    private val activity: Activity,
    private val onEmitEvent: (Map<String, Any?>) -> Unit,
) {
    companion object {
        private const val TAG = "VibeAndroidDisplay"
    }

    private var windowTrackerAdapter: WindowInfoTrackerCallbackAdapter? = null
    private var postureListenerRegistered = false
    private var currentPostureMap: Map<String, Any> = flatPostureMap()

    private var gestureExclusionEnabled = false
    private var gestureTopRatio = 0.25
    private var gestureBottomRatio = 0.75
    private var lastExclusionWidthPx = -1
    private var lastExclusionHeightPx = -1
    private var gestureLayoutListenerAttachedView: View? = null

    private val gestureLayoutChangeListener =
        View.OnLayoutChangeListener { view, left, top, right, bottom, _, _, _, _ ->
            if (!gestureExclusionEnabled) return@OnLayoutChangeListener
            val w = right - left
            val h = bottom - top
            if (w > 0 && h > 0 && (w != lastExclusionWidthPx || h != lastExclusionHeightPx)) {
                applyGestureExclusionRects(view, w, h)
            }
        }

    private val mainExecutor = Executor { command ->
        activity.runOnUiThread(command)
    }

    private val layoutInfoConsumer = Consumer<WindowLayoutInfo> { info ->
        val next = extractPostureMap(info)
        if (next != currentPostureMap) {
            currentPostureMap = next
            onEmitEvent(next)
        }
    }

    fun applyEdgeToEdgeAndCutout() {
        try {
            val window = activity.window ?: return
            WindowCompat.setDecorFitsSystemWindows(window, false)
            @Suppress("DEPRECATION")
            run {
                window.statusBarColor = Color.TRANSPARENT
                window.navigationBarColor = Color.TRANSPARENT
            }
            val attrs = window.attributes
            attrs.layoutInDisplayCutoutMode =
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
                } else {
                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
                }
            window.attributes = attrs
        } catch (e: Exception) {
            Log.w(TAG, "applyEdgeToEdgeAndCutout failed: ${e.message}")
        }
    }

    fun applyHighRefreshRate() {
        try {
            val window = activity.window ?: return
            val display: Display? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                activity.display
            } else {
                @Suppress("DEPRECATION")
                activity.windowManager.defaultDisplay
            }
            val currentMode = display?.mode ?: return
            val supported = display.supportedModes ?: return
            val bestId = VibeAndroidDisplayModeSelector.selectHighestRefreshModeId(
                currentWidth = currentMode.physicalWidth,
                currentHeight = currentMode.physicalHeight,
                candidates = supported.map {
                    VibeAndroidDisplayModeSelector.ModeCandidate(
                        modeId = it.modeId,
                        physicalWidth = it.physicalWidth,
                        physicalHeight = it.physicalHeight,
                        refreshRate = it.refreshRate,
                    )
                },
            )
            if (bestId != null && window.attributes.preferredDisplayModeId != bestId) {
                val lp = window.attributes
                lp.preferredDisplayModeId = bestId
                window.attributes = lp
            }
        } catch (e: Exception) {
            Log.w(TAG, "applyHighRefreshRate failed: ${e.message}")
        }
    }

    fun setGestureExclusionZones(
        enabled: Boolean,
        topRatio: Double = 0.25,
        bottomRatio: Double = 0.75,
    ): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return false
        val decor = activity.window?.decorView ?: return false
        return try {
            gestureExclusionEnabled = enabled
            gestureTopRatio = topRatio
            gestureBottomRatio = bottomRatio
            if (!enabled) {
                detachGestureLayoutListener()
                lastExclusionWidthPx = -1
                lastExclusionHeightPx = -1
                decor.systemGestureExclusionRects = emptyList()
                return true
            }
            attachGestureLayoutListener(decor)
            if (decor.width > 0 && decor.height > 0) {
                applyGestureExclusionRects(decor, decor.width, decor.height)
            } else {
                decor.post {
                    if (gestureExclusionEnabled && decor.width > 0 && decor.height > 0) {
                        applyGestureExclusionRects(decor, decor.width, decor.height)
                    }
                }
            }
            true
        } catch (e: Exception) {
            Log.w(TAG, "setGestureExclusionZones failed: ${e.message}")
            false
        }
    }

    private fun applyGestureExclusionRects(view: View, widthPx: Int, heightPx: Int) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return
        val density = activity.resources.displayMetrics.density
        val rects = VibeAndroidGestureExclusionPolicy.computeEdgeRects(
            viewWidthPx = widthPx,
            viewHeightPx = heightPx,
            density = density,
            topRatio = gestureTopRatio,
            bottomRatio = gestureBottomRatio,
        ).map { Rect(it.left, it.top, it.right, it.bottom) }
        lastExclusionWidthPx = widthPx
        lastExclusionHeightPx = heightPx
        view.systemGestureExclusionRects = rects
    }

    private fun attachGestureLayoutListener(view: View) {
        if (gestureLayoutListenerAttachedView === view) return
        detachGestureLayoutListener()
        view.addOnLayoutChangeListener(gestureLayoutChangeListener)
        gestureLayoutListenerAttachedView = view
    }

    private fun detachGestureLayoutListener() {
        gestureLayoutListenerAttachedView?.removeOnLayoutChangeListener(gestureLayoutChangeListener)
        gestureLayoutListenerAttachedView = null
    }

    fun startPostureMonitor() {
        if (postureListenerRegistered) return
        try {
            val adapter = windowTrackerAdapter
                ?: WindowInfoTrackerCallbackAdapter(WindowInfoTracker.getOrCreate(activity)).also {
                    windowTrackerAdapter = it
                }
            adapter.addWindowLayoutInfoListener(activity, mainExecutor, layoutInfoConsumer)
            postureListenerRegistered = true
        } catch (e: Exception) {
            Log.w(TAG, "startPostureMonitor failed: ${e.message}")
        }
    }

    fun stopPostureMonitor() {
        if (!postureListenerRegistered) return
        try {
            windowTrackerAdapter?.removeWindowLayoutInfoListener(layoutInfoConsumer)
        } catch (_: Exception) {
        }
        postureListenerRegistered = false
    }

    fun getCurrentPostureMap(): Map<String, Any> = currentPostureMap

    fun dispose() {
        setGestureExclusionZones(false)
        detachGestureLayoutListener()
        stopPostureMonitor()
        windowTrackerAdapter = null
    }

    private fun extractPostureMap(info: WindowLayoutInfo): Map<String, Any> {
        val fold = info.displayFeatures
            .filterIsInstance<FoldingFeature>()
            .firstOrNull() ?: return flatPostureMap()

        val density = activity.resources.displayMetrics.density.takeIf { it > 0f } ?: 1f
        val posture = when (fold.state) {
            FoldingFeature.State.HALF_OPENED -> "halfOpened"
            else -> "flat"
        }
        val orientation = when (fold.orientation) {
            FoldingFeature.Orientation.HORIZONTAL -> "horizontal"
            else -> "vertical"
        }
        val bounds = fold.bounds
        return mapOf(
            "type" to "postureChanged",
            "posture" to posture,
            "orientation" to orientation,
            "isSeparating" to fold.isSeparating,
            "hingeLeft" to (bounds.left / density).toDouble(),
            "hingeTop" to (bounds.top / density).toDouble(),
            "hingeRight" to (bounds.right / density).toDouble(),
            "hingeBottom" to (bounds.bottom / density).toDouble(),
        )
    }

    private fun flatPostureMap(): Map<String, Any> = mapOf(
        "type" to "postureChanged",
        "posture" to "flat",
        "orientation" to "horizontal",
        "isSeparating" to false,
        "hingeLeft" to 0.0,
        "hingeTop" to 0.0,
        "hingeRight" to 0.0,
        "hingeBottom" to 0.0,
    )
}

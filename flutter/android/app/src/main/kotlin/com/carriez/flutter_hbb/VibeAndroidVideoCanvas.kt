package com.carriez.flutter_hbb

import android.app.Activity
import android.content.Context
import android.graphics.SurfaceTexture
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.Process
import android.util.Log
import android.view.MotionEvent
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.widget.FrameLayout
import androidx.annotation.Keep
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.roundToInt

/**
 * JNI bindings to `src/platform/android_gl_canvas.cpp` compiled into `libviberemote_core.so`.
 */
@Keep
object VibeAndroidGlNative {
    external fun nativeCreateCanvas(handleId: Long, callbackObj: Any): Long
    external fun nativeGetOesTextureId(nativePtr: Long): Int
    external fun nativeAttachSurface(
        nativePtr: Long,
        surface: Surface,
        width: Int,
        height: Int,
        wideColorGamut: Boolean,
    ): Boolean
    external fun nativeResizeSurface(nativePtr: Long, width: Int, height: Int)
    external fun nativeDetachSurface(nativePtr: Long)
    external fun nativeUpdateLayout(
        nativePtr: Long,
        visible: Boolean,
        viewportW: Float,
        viewportH: Float,
        contentOffsetX: Float,
        contentOffsetY: Float,
        contentW: Float,
        contentH: Float,
        physicalScale: Float,
        backingScale: Float,
    )
    external fun nativeSetShaderOptions(nativePtr: Long, filterMode: Int, casStrength: Float)
    external fun nativeOnOesFrameAvailable(
        nativePtr: Long,
        stMatrix: FloatArray,
        videoW: Int,
        videoH: Int,
        colorStandard: Int,
        colorRange: Int,
    )
    external fun nativeRenderMailboxFrame(nativePtr: Long)
    external fun nativeDestroyCanvas(handleId: Long, nativePtr: Long)
}

/**
 * Pure JVM handle generator & frame-rate selector for Android native GLES 3.0 canvas.
 */
internal object VibeAndroidCanvasHandle {
    const val HANDLE_BIT: Long = 1L shl 62
    private const val SEQ_MASK: Long = (1L shl 61) - 1L

    fun makeHandle(sequence: Long): Long {
        val masked = (sequence and SEQ_MASK).let { if (it == 0L) 1L else it }
        return HANDLE_BIT or masked
    }

    fun isNativeHandle(handleId: Long): Boolean = (handleId and HANDLE_BIT) != 0L

    fun resolveTargetFrameRate(maxDisplayRefreshHz: Float, active: Boolean): Float {
        if (!active) return 0f
        if (!maxDisplayRefreshHz.isFinite() || maxDisplayRefreshHz <= 0f) return 60f
        return maxDisplayRefreshHz.coerceIn(60f, 120f)
    }

    /**
     * Enforces the strict teardown sequence so GL `glFinish()` + `eglDestroySurface()`
     * + `ANativeWindow_release()` ALWAYS complete while the SurfaceView's `ANativeWindow`
     * is still alive, strictly BEFORE `View.GONE` triggers WindowManager teardown.
     */
    fun executeOrderedTeardown(
        stopIngress: () -> Unit,
        drainAndDestroyGlSync: () -> Unit,
        clearNativeRefs: () -> Unit,
        hideSurfaceView: () -> Unit,
    ) {
        stopIngress()
        try {
            drainAndDestroyGlSync()
        } finally {
            clearNativeRefs()
            hideSurfaceView()
        }
    }
}

/**
 * Underlay `SurfaceView` positioned behind transparent `FlutterSurfaceView` (`spec.md` §3.2).
 *
 * Hard invariants:
 * - Default `View.GONE` (zero layer/compositor overhead outside active remote sessions).
 * - 100% touch passthrough (`onTouchEvent` always returns `false`).
 * - Z-order is NEVER mutated at runtime.
 * - `surfaceDestroyed` synchronously drains `glFinish()` before returning to WindowManager.
 */
class VibeAndroidVideoSurfaceView(
    context: Context,
    private val onSurfaceReady: (Surface, Int, Int) -> Unit,
    private val onSurfaceResized: (Int, Int) -> Unit,
    private val onSurfaceDestroyedSync: (Surface) -> Unit,
) : SurfaceView(context), SurfaceHolder.Callback {

    init {
        visibility = View.GONE
        isClickable = false
        isFocusable = false
        isFocusableInTouchMode = false
        setWillNotDraw(true)
        holder.addCallback(this)
    }

    override fun onTouchEvent(event: MotionEvent?): Boolean = false

    override fun surfaceCreated(holder: SurfaceHolder) {
        val frame = holder.surfaceFrame
        val w = if (frame != null && frame.width() > 0) frame.width() else width.coerceAtLeast(1)
        val h = if (frame != null && frame.height() > 0) frame.height() else height.coerceAtLeast(1)
        onSurfaceReady(holder.surface, w, h)
    }

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
        onSurfaceResized(width.coerceAtLeast(1), height.coerceAtLeast(1))
    }

    override fun surfaceDestroyed(holder: SurfaceHolder) {
        onSurfaceDestroyedSync(holder.surface)
    }
}

/**
 * Manages the single active Android Underlay GLES 3.0 canvas, its dedicated EGL/GL
 * `HandlerThread`, `SurfaceTexture` (`GL_TEXTURE_EXTERNAL_OES`) bound to
 * [VibeAndroidHardwareDecoder], and C++ 3-Slot Mailbox rendering for VP9 I444/I420.
 */
class VibeAndroidVideoCanvasManager(
    private val activity: Activity,
) {
    companion object {
        private const val TAG = "VibeAndroidVideoCanvas"
        private val nextHandleSeq = AtomicLong(1L)

        @Volatile
        private var activeManager: VibeAndroidVideoCanvasManager? = null

        fun getActiveDecoderSurface(): Surface? = activeManager?.decoderSurface

        fun updateActiveVideoMetadata(
            width: Int,
            height: Int,
            colorStandard: Int,
            colorRange: Int,
        ) {
            activeManager?.updateOesVideoMetadata(width, height, colorStandard, colorRange)
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var glThread: HandlerThread? = null
    private var glHandler: Handler? = null

    private var surfaceView: VibeAndroidVideoSurfaceView? = null
    private var currentHandleId: Long = 0L
    private var nativePtr: Long = 0L
    private var surfaceTexture: SurfaceTexture? = null

    @Volatile
    private var decoderSurface: Surface? = null

    @Volatile
    private var oesVideoWidth: Int = 1920

    @Volatile
    private var oesVideoHeight: Int = 1080

    @Volatile
    private var oesColorStandard: Int = 1 // MediaFormat.COLOR_STANDARD_BT709

    @Volatile
    private var oesColorRange: Int = 2 // MediaFormat.COLOR_RANGE_LIMITED

    private val stMatrix = FloatArray(16)
    private var lastSurfaceRef: Surface? = null
    private var lastBoundsPx = IntArray(4) { -1 }

    // Pre-allocated runnables for zero-GC hot paths.
    private val renderMailboxRunnable = Runnable {
        val ptr = nativePtr
        if (ptr != 0L) {
            VibeAndroidGlNative.nativeRenderMailboxFrame(ptr)
        }
    }

    private val onOesFrameAvailableListener = SurfaceTexture.OnFrameAvailableListener { st ->
        val ptr = nativePtr
        if (ptr == 0L) return@OnFrameAvailableListener
        try {
            st.updateTexImage()
            st.getTransformMatrix(stMatrix)
            VibeAndroidGlNative.nativeOnOesFrameAvailable(
                ptr,
                stMatrix,
                oesVideoWidth,
                oesVideoHeight,
                oesColorStandard,
                oesColorRange,
            )
        } catch (e: Exception) {
            Log.w(TAG, "onOesFrameAvailable failed: ${e.message}")
        }
    }

    init {
        activeManager = this
    }

    /**
     * Called from C++ (`android_gl_canvas.cpp`) via JNI when Rust publishes a new
     * VP9 I444/I420 frame into the Triple-Buffered Mailbox Staging.
     */
    @Keep
    fun onNativeMailboxFrameReady() {
        glHandler?.post(renderMailboxRunnable)
    }

    fun updateOesVideoMetadata(width: Int, height: Int, colorStandard: Int, colorRange: Int) {
        if (width > 0 && height > 0) {
            oesVideoWidth = width
            oesVideoHeight = height
        }
        if (colorStandard > 0) {
            oesColorStandard = colorStandard
        }
        if (colorRange > 0) {
            oesColorRange = colorRange
        }
    }

    fun createCanvas(): Map<String, Any>? {
        ensureSurfaceViewAttached()
        if (currentHandleId != 0L) {
            destroyCanvas(currentHandleId)
        }

        val thread = HandlerThread("VibeAndroidGlCanvas", Process.THREAD_PRIORITY_DISPLAY).apply {
            start()
        }
        val handler = Handler(thread.looper)
        glThread = thread
        glHandler = handler

        val handleId = VibeAndroidCanvasHandle.makeHandle(nextHandleSeq.getAndIncrement())
        val latch = CountDownLatch(1)
        var createdPtr = 0L
        var createdSurfaceTexture: SurfaceTexture? = null
        var createdSurface: Surface? = null

        handler.post {
            try {
                val ptr = VibeAndroidGlNative.nativeCreateCanvas(handleId, this)
                if (ptr != 0L) {
                    val oesTexId = VibeAndroidGlNative.nativeGetOesTextureId(ptr)
                    if (oesTexId != 0) {
                        val st = SurfaceTexture(oesTexId)
                        st.setOnFrameAvailableListener(onOesFrameAvailableListener, handler)
                        createdSurfaceTexture = st
                        createdSurface = Surface(st)
                        createdPtr = ptr
                    } else {
                        VibeAndroidGlNative.nativeDestroyCanvas(handleId, ptr)
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "createCanvas GL init failed: ${e.message}", e)
            } finally {
                latch.countDown()
            }
        }

        latch.await(1500, TimeUnit.MILLISECONDS)
        if (createdPtr == 0L || createdSurface == null) {
            thread.quitSafely()
            glThread = null
            glHandler = null
            return null
        }

        currentHandleId = handleId
        nativePtr = createdPtr
        surfaceTexture = createdSurfaceTexture
        decoderSurface = createdSurface
        activeManager = this

        // If the SurfaceView already holds a valid Surface (rare re-create), attach now.
        val existingSurface = surfaceView?.holder?.surface
        if (existingSurface != null && existingSurface.isValid && surfaceView?.visibility == View.VISIBLE) {
            val w = surfaceView?.width?.coerceAtLeast(1) ?: 1
            val h = surfaceView?.height?.coerceAtLeast(1) ?: 1
            attachSurfaceOnGlThread(existingSurface, w, h)
        }

        return mapOf("outputPtr" to handleId)
    }

    fun updateLayout(args: Map<*, *>?): Boolean {
        val outputPtr = (args?.get("outputPtr") as? Number)?.toLong() ?: return false
        if (outputPtr == 0L || outputPtr != currentHandleId) {
            return false
        }
        val visible = args["visible"] as? Boolean ?: false
        val view = surfaceView ?: return false

        if (!visible) {
            glHandler?.post {
                val ptr = nativePtr
                if (ptr != 0L) {
                    VibeAndroidGlNative.nativeUpdateLayout(
                        ptr, false, 0f, 0f, 0f, 0f, 0f, 0f, 1f, 1f
                    )
                }
            }
            mainHandler.post {
                lastSurfaceRef?.let { applySurfaceFrameRate(it, active = false) }
                if (view.visibility != View.GONE) {
                    view.visibility = View.GONE
                }
            }
            return true
        }

        val x = (args["x"] as? Number)?.toFloat() ?: 0f
        val y = (args["y"] as? Number)?.toFloat() ?: 0f
        val width = (args["width"] as? Number)?.toFloat() ?: 0f
        val height = (args["height"] as? Number)?.toFloat() ?: 0f
        val viewportW = (args["viewportWidth"] as? Number)?.toFloat() ?: width
        val viewportH = (args["viewportHeight"] as? Number)?.toFloat() ?: height
        val contentOffsetX = (args["contentOffsetX"] as? Number)?.toFloat() ?: 0f
        val contentOffsetY = (args["contentOffsetY"] as? Number)?.toFloat() ?: 0f
        val contentW = (args["contentWidth"] as? Number)?.toFloat() ?: width
        val contentH = (args["contentHeight"] as? Number)?.toFloat() ?: height
        val physicalScale = (args["physicalScale"] as? Number)?.toFloat() ?: 1f

        val density = activity.resources.displayMetrics.density.coerceAtLeast(1f)
        val pxX = (x * density).roundToInt().coerceAtLeast(0)
        val pxY = (y * density).roundToInt().coerceAtLeast(0)
        val pxW = (width * density).roundToInt().coerceAtLeast(1)
        val pxH = (height * density).roundToInt().coerceAtLeast(1)

        mainHandler.post {
            if (currentHandleId != outputPtr) return@post
            if (lastBoundsPx[0] != pxX || lastBoundsPx[1] != pxY ||
                lastBoundsPx[2] != pxW || lastBoundsPx[3] != pxH
            ) {
                lastBoundsPx[0] = pxX
                lastBoundsPx[1] = pxY
                lastBoundsPx[2] = pxW
                lastBoundsPx[3] = pxH
                val lp = FrameLayout.LayoutParams(pxW, pxH).apply {
                    leftMargin = pxX
                    topMargin = pxY
                }
                view.layoutParams = lp
            }
            if (view.visibility != View.VISIBLE) {
                view.visibility = View.VISIBLE
            }
            lastSurfaceRef?.let { applySurfaceFrameRate(it, active = true) }
        }

        glHandler?.post {
            val ptr = nativePtr
            if (ptr != 0L) {
                VibeAndroidGlNative.nativeUpdateLayout(
                    ptr,
                    true,
                    viewportW,
                    viewportH,
                    contentOffsetX,
                    contentOffsetY,
                    contentW,
                    contentH,
                    physicalScale,
                    density,
                )
            }
        }
        return true
    }

    fun setShaderOptions(args: Map<*, *>?): Boolean {
        val outputPtr = (args?.get("outputPtr") as? Number)?.toLong() ?: return false
        if (outputPtr == 0L || outputPtr != currentHandleId) {
            return false
        }
        val filterStr = (args["filter"] as? String)?.trim()?.lowercase()
        val filterMode = if (filterStr == "bilinear") 0 else 1
        val casStrength = ((args["casStrength"] as? Number)?.toFloat() ?: 0f).coerceIn(0f, 0.5f)
        glHandler?.post {
            val ptr = nativePtr
            if (ptr != 0L) {
                VibeAndroidGlNative.nativeSetShaderOptions(ptr, filterMode, casStrength)
            }
        }
        return true
    }

    fun destroyCanvas(outputPtr: Long): Boolean {
        if (outputPtr == 0L || outputPtr != currentHandleId) {
            return false
        }
        val handleToDestroy = currentHandleId
        val ptrToDestroy = nativePtr
        val stToRelease = surfaceTexture
        val surfaceToRelease = decoderSurface
        val handler = glHandler
        val thread = glThread

        VibeAndroidCanvasHandle.executeOrderedTeardown(
            stopIngress = {
                // Stop new layout/decoder ingress immediately while keeping ANativeWindow alive.
                currentHandleId = 0L
                decoderSurface = null
            },
            drainAndDestroyGlSync = {
                // Synchronously finish GPU work (`glFinish`), detach EGLWindowSurface & release
                // ANativeWindow on the GL thread BEFORE hiding SurfaceView (`View.GONE`).
                if (handler != null && thread != null) {
                    val latch = CountDownLatch(1)
                    val posted = handler.post {
                        try {
                            stToRelease?.setOnFrameAvailableListener(null)
                            surfaceToRelease?.release()
                            stToRelease?.release()
                            if (ptrToDestroy != 0L) {
                                VibeAndroidGlNative.nativeDestroyCanvas(handleToDestroy, ptrToDestroy)
                            }
                        } catch (e: Exception) {
                            Log.w(TAG, "destroyCanvas cleanup warning: ${e.message}")
                        } finally {
                            latch.countDown()
                        }
                    }
                    if (posted) {
                        latch.await(1000, TimeUnit.MILLISECONDS)
                    }
                    thread.quitSafely()
                } else {
                    runCatching { surfaceToRelease?.release() }
                    runCatching { stToRelease?.release() }
                }
            },
            clearNativeRefs = {
                nativePtr = 0L
                surfaceTexture = null
                glHandler = null
                glThread = null
                lastBoundsPx.fill(-1)
            },
            hideSurfaceView = {
                // Surface is already cleanly detached after glFinish(); safe to set View.GONE.
                runOnUiThreadSafe {
                    lastSurfaceRef?.let { applySurfaceFrameRate(it, active = false) }
                    surfaceView?.visibility = View.GONE
                }
            },
        )
        return true
    }

    fun dispose() {
        val handle = currentHandleId
        if (handle != 0L) {
            destroyCanvas(handle)
        }
        val view = surfaceView
        surfaceView = null
        if (view != null) {
            runOnUiThreadSafe {
                (view.parent as? FrameLayout)?.removeView(view)
            }
        }
        if (activeManager === this) {
            activeManager = null
        }
    }

    private fun ensureSurfaceViewAttached() {
        if (surfaceView != null) return
        val latch = CountDownLatch(1)
        runOnUiThreadSafe {
            try {
                if (surfaceView == null) {
                    val content = activity.findViewById<FrameLayout>(android.R.id.content)
                    if (content != null) {
                        val view = VibeAndroidVideoSurfaceView(
                            context = activity,
                            onSurfaceReady = { surface, w, h ->
                                lastSurfaceRef = surface
                                applySurfaceFrameRate(surface, active = true)
                                attachSurfaceOnGlThread(surface, w, h)
                            },
                            onSurfaceResized = { w, h ->
                                glHandler?.post {
                                    val ptr = nativePtr
                                    if (ptr != 0L) {
                                        VibeAndroidGlNative.nativeResizeSurface(ptr, w, h)
                                    }
                                }
                            },
                            onSurfaceDestroyedSync = { surface ->
                                if (lastSurfaceRef === surface) {
                                    lastSurfaceRef = null
                                }
                                applySurfaceFrameRate(surface, active = false)
                                detachSurfaceSynchronously()
                            },
                        )
                        // Insert at index 0 strictly underneath FlutterSurfaceView / FlutterTextureView.
                        content.addView(
                            view,
                            0,
                            FrameLayout.LayoutParams(
                                FrameLayout.LayoutParams.MATCH_PARENT,
                                FrameLayout.LayoutParams.MATCH_PARENT,
                            ),
                        )
                        surfaceView = view
                    }
                }
            } finally {
                latch.countDown()
            }
        }
        if (Looper.myLooper() != Looper.getMainLooper()) {
            latch.await(500, TimeUnit.MILLISECONDS)
        }
    }

    private fun attachSurfaceOnGlThread(surface: Surface, width: Int, height: Int) {
        val wideGamut = isDisplayWideColorGamut()
        glHandler?.post {
            val ptr = nativePtr
            if (ptr != 0L && surface.isValid) {
                VibeAndroidGlNative.nativeAttachSurface(ptr, surface, width, height, wideGamut)
            }
        }
    }

    private fun detachSurfaceSynchronously() {
        val handler = glHandler ?: return
        val ptr = nativePtr
        if (ptr == 0L) return
        val latch = CountDownLatch(1)
        val posted = handler.post {
            try {
                VibeAndroidGlNative.nativeDetachSurface(ptr)
            } finally {
                latch.countDown()
            }
        }
        if (posted) {
            // Wait synchronously for glFinish() + eglDestroySurface before WindowManager frees ANativeWindow.
            latch.await(600, TimeUnit.MILLISECONDS)
        }
    }

    private fun isDisplayWideColorGamut(): Boolean {
        return try {
            val display = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                activity.display
            } else {
                @Suppress("DEPRECATION")
                activity.windowManager?.defaultDisplay
            }
            display?.isWideColorGamut == true
        } catch (_: Exception) {
            false
        }
    }

    private fun resolveMaxDisplayRefreshRate(): Float {
        return try {
            val display = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                activity.display
            } else {
                @Suppress("DEPRECATION")
                activity.windowManager?.defaultDisplay
            } ?: return 60f
            display.supportedModes.maxOfOrNull { it.refreshRate } ?: display.refreshRate
        } catch (_: Exception) {
            60f
        }
    }

    private fun applySurfaceFrameRate(surface: Surface, active: Boolean) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R || !surface.isValid) {
            return
        }
        val targetRate = VibeAndroidCanvasHandle.resolveTargetFrameRate(
            maxDisplayRefreshHz = resolveMaxDisplayRefreshRate(),
            active = active,
        )
        runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                surface.setFrameRate(
                    targetRate,
                    Surface.FRAME_RATE_COMPATIBILITY_DEFAULT,
                    Surface.CHANGE_FRAME_RATE_ONLY_IF_SEAMLESS,
                )
            } else {
                surface.setFrameRate(targetRate, Surface.FRAME_RATE_COMPATIBILITY_DEFAULT)
            }
        }
    }

    private fun runOnUiThreadSafe(action: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            action()
        } else {
            mainHandler.post(action)
        }
    }
}

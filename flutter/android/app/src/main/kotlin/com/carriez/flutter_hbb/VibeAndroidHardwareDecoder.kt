package com.carriez.flutter_hbb

import android.media.MediaCodec
import android.media.MediaFormat
import android.os.Handler
import android.os.HandlerThread
import android.os.Process
import android.util.Log
import android.view.Surface
import androidx.annotation.Keep
import java.nio.ByteBuffer
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/**
 * Pure JVM state tracker for `VibeAndroidHardwareDecoder` error classification
 * and recovery budget (enabling headless JUnit verification without Android MediaCodec).
 */
internal class VibeAndroidDecoderErrorPolicy(
    private val maxConsecutiveRecoverable: Int = 3,
    private val maxConsecutiveTransient: Int = 3,
) {
    enum class Action {
        RECOVER_RESET_AND_KEYFRAME,
        TRANSIENT_RETRY_KEYFRAME,
        FATAL_DEGRADE_SOFTWARE,
    }

    private var recoverableStreak = 0
    private var transientStreak = 0

    fun onFrameSuccess() {
        recoverableStreak = 0
        transientStreak = 0
    }

    fun classifyCodecException(isRecoverable: Boolean, isTransient: Boolean): Action {
        return when {
            isRecoverable -> {
                recoverableStreak++
                if (recoverableStreak <= maxConsecutiveRecoverable) {
                    Action.RECOVER_RESET_AND_KEYFRAME
                } else {
                    Action.FATAL_DEGRADE_SOFTWARE
                }
            }
            isTransient -> {
                transientStreak++
                if (transientStreak <= maxConsecutiveTransient) {
                    Action.TRANSIENT_RETRY_KEYFRAME
                } else {
                    Action.FATAL_DEGRADE_SOFTWARE
                }
            }
            else -> Action.FATAL_DEGRADE_SOFTWARE
        }
    }
}

/**
 * Single-track zero-copy Android hardware video decoder (`spec.md` §3.2):
 *
 *   Rust Annex-B pre-parser -> Reused DirectByteBuffer (single JNI)
 *     -> Async MediaCodec (Qualcomm/MediaTek/Kirin/Exynos low-latency params + isRecoverable self-heal)
 *     -> Surface(SurfaceTexture) -> GL_TEXTURE_EXTERNAL_OES (API 28-36 zero fork)
 */
class VibeAndroidHardwareDecoder(
    private val codecName: String,
    private val mimeType: String,
    private val supportsLowLatency: Boolean,
    private val supportsAdaptivePlayback: Boolean,
    private val maxWidth: Int,
    private val maxHeight: Int,
) {
    companion object {
        private const val TAG = "VibeAndroidHwDecoder"
        const val STATUS_NO_OUTPUT = 0
        const val STATUS_GOT_FRAME = 1
        const val STATUS_NEED_KEYFRAME = 2
        const val STATUS_HW_ERROR = -1

        private const val INPUT_QUEUE_CAPACITY = 32
        private const val INPUT_POLL_TIMEOUT_MS = 20L
        private const val FIRST_OUTPUT_WAIT_MS = 35L
    }

    private data class QueuedInput(val generation: Int, val index: Int)

    private val codecLock = ReentrantLock()
    private val callbackThread =
        HandlerThread("VibeAndroidHwDec-$codecName", Process.THREAD_PRIORITY_DISPLAY).apply {
            start()
        }
    private val callbackHandler = Handler(callbackThread.looper)

    private val availableInputs = ArrayBlockingQueue<QueuedInput>(INPUT_QUEUE_CAPACITY)
    private val outputFrameCount = AtomicLong(0L)
    private val generation = AtomicInteger(0)
    private val errorPolicy = VibeAndroidDecoderErrorPolicy()

    private var mediaCodec: MediaCodec? = null
    private var configuredSurface: Surface? = null
    private var configuredWidth: Int = 0
    private var configuredHeight: Int = 0
    private var cachedCsd0: ByteArray? = null
    private var cachedCsd1: ByteArray? = null
    private var isConfigured: Boolean = false
    private var released: Boolean = false

    @Volatile
    private var pendingAsyncAction: VibeAndroidDecoderErrorPolicy.Action? = null

    @Volatile
    private var firstOutputLatch: CountDownLatch? = null

    fun submitFrame(
        directBuf: ByteBuffer,
        frameLen: Int,
        csd0Len: Int,
        csd1Len: Int,
        width: Int,
        height: Int,
        ptsUs: Long,
        isKeyframe: Boolean,
    ): Int {
        if (released || frameLen <= 0 || width <= 0 || height <= 0) {
            return STATUS_HW_ERROR
        }

        val activeSurface = VibeAndroidVideoCanvasManager.getActiveDecoderSurface()
        if (activeSurface == null || !activeSurface.isValid) {
            // Native GL canvas not ready yet; request keyframe without blacklisting hw codec.
            return STATUS_NEED_KEYFRAME
        }

        // Check if an asynchronous MediaCodec.Callback error occurred since last packet.
        val asyncAction = pendingAsyncAction
        if (asyncAction != null) {
            pendingAsyncAction = null
            when (asyncAction) {
                VibeAndroidDecoderErrorPolicy.Action.RECOVER_RESET_AND_KEYFRAME,
                VibeAndroidDecoderErrorPolicy.Action.TRANSIENT_RETRY_KEYFRAME -> {
                    resetCodecLockedSafe()
                    return STATUS_NEED_KEYFRAME
                }
                VibeAndroidDecoderErrorPolicy.Action.FATAL_DEGRADE_SOFTWARE -> {
                    return STATUS_HW_ERROR
                }
            }
        }

        // Extract updated CSD slices (only present on first keyframe or resolution change).
        var csdUpdated = false
        if (csd0Len > 0) {
            val arr = ByteArray(csd0Len)
            val dup = directBuf.duplicate()
            dup.position(0)
            dup.limit(csd0Len)
            dup.get(arr)
            if (cachedCsd0 == null || !cachedCsd0.contentEquals(arr)) {
                cachedCsd0 = arr
                csdUpdated = true
            }
        }
        if (csd1Len > 0) {
            val arr = ByteArray(csd1Len)
            val dup = directBuf.duplicate()
            dup.position(csd0Len)
            dup.limit(csd0Len + csd1Len)
            dup.get(arr)
            if (cachedCsd1 == null || !cachedCsd1.contentEquals(arr)) {
                cachedCsd1 = arr
                csdUpdated = true
            }
        }

        // Ensure MediaCodec is configured and bound to the active Surface(SurfaceTexture).
        val prepStatus = ensureConfigured(
            surface = activeSurface,
            width = width,
            height = height,
            csdUpdated = csdUpdated,
            isKeyframe = isKeyframe,
        )
        if (prepStatus != 0) {
            return prepStatus
        }

        // Poll an available input buffer OUTSIDE codecLock so MediaCodec callbacks never block.
        val expectedGen = generation.get()
        var queued: QueuedInput? = null
        val deadlineNs = System.nanoTime() + INPUT_POLL_TIMEOUT_MS * 1_000_000L
        while (true) {
            val remainNs = deadlineNs - System.nanoTime()
            if (remainNs <= 0L) break
            val item = availableInputs.poll(remainNs, TimeUnit.NANOSECONDS) ?: break
            if (item.generation == expectedGen) {
                queued = item
                break
            }
        }
        if (queued == null) {
            // Decoder input queue temporarily saturated; do not count as fatal hardware error.
            return if (outputFrameCount.get() > 0L) STATUS_NO_OUTPUT else STATUS_NO_OUTPUT
        }

        val frameOffset = csd0Len + csd1Len
        val prevOutputs = outputFrameCount.get()
        val waitingFirstOutput = (prevOutputs == 0L)
        val latchForFirst = if (waitingFirstOutput) {
            CountDownLatch(1).also { firstOutputLatch = it }
        } else {
            null
        }

        val queueResult = codecLock.withLock {
            if (released || !isConfigured || generation.get() != expectedGen) {
                return@withLock STATUS_NEED_KEYFRAME
            }
            val codec = mediaCodec ?: return@withLock STATUS_HW_ERROR
            try {
                val inputBuf = codec.getInputBuffer(queued.index)
                    ?: return@withLock STATUS_NO_OUTPUT
                if (inputBuf.capacity() < frameLen) {
                    Log.w(TAG, "Input buffer capacity ${inputBuf.capacity()} < frameLen $frameLen")
                    codec.queueInputBuffer(queued.index, 0, 0, ptsUs, 0)
                    return@withLock STATUS_NO_OUTPUT
                }
                inputBuf.clear()
                val slice = directBuf.duplicate()
                slice.position(frameOffset)
                slice.limit(frameOffset + frameLen)
                inputBuf.put(slice)
                val flags = if (isKeyframe) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0
                codec.queueInputBuffer(queued.index, 0, frameLen, ptsUs, flags)
                STATUS_GOT_FRAME
            } catch (e: MediaCodec.CodecException) {
                handleCodecExceptionLocked(e)
            } catch (e: IllegalStateException) {
                Log.w(TAG, "queueInputBuffer IllegalStateException: ${e.message}")
                resetCodecLocked()
                STATUS_NEED_KEYFRAME
            } catch (e: Exception) {
                Log.e(TAG, "queueInputBuffer unexpected error: ${e.message}", e)
                STATUS_HW_ERROR
            }
        }

        if (queueResult != STATUS_GOT_FRAME) {
            firstOutputLatch = null
            return queueResult
        }

        if (latchForFirst != null) {
            latchForFirst.await(FIRST_OUTPUT_WAIT_MS, TimeUnit.MILLISECONDS)
            firstOutputLatch = null
            if (outputFrameCount.get() == 0L) {
                return STATUS_NO_OUTPUT
            }
        }
        errorPolicy.onFrameSuccess()
        return STATUS_GOT_FRAME
    }

    private fun ensureConfigured(
        surface: Surface,
        width: Int,
        height: Int,
        csdUpdated: Boolean,
        isKeyframe: Boolean,
    ): Int = codecLock.withLock {
        if (released) return STATUS_HW_ERROR

        if (isConfigured && mediaCodec != null) {
            val sizeChanged = (width != configuredWidth || height != configuredHeight)
            val surfaceChanged = (configuredSurface !== surface)

            if (surfaceChanged && !sizeChanged) {
                val swapped = runCatching {
                    mediaCodec?.setOutputSurface(surface)
                    configuredSurface = surface
                    true
                }.getOrDefault(false)
                if (swapped) {
                    return 0
                }
                // Fallback: reconfigure cleanly if setOutputSurface is unsupported on this SoC.
                resetCodecLocked()
                if (!isKeyframe) return STATUS_NEED_KEYFRAME
            } else if (sizeChanged || (csdUpdated && !supportsAdaptivePlayback)) {
                if (supportsAdaptivePlayback && !surfaceChanged) {
                    // AdaptivePlayback handles mid-stream SPS/PPS + resolution change seamlessly.
                    configuredWidth = width
                    configuredHeight = height
                    VibeAndroidVideoCanvasManager.updateActiveVideoMetadata(width, height, 0, 0)
                    return 0
                }
                resetCodecLocked()
                if (!isKeyframe) return STATUS_NEED_KEYFRAME
            } else {
                return 0
            }
        }

        if (!isKeyframe && (mimeType == "video/avc" || mimeType == "video/hevc")) {
            return STATUS_NEED_KEYFRAME
        }

        return configureAndStartLocked(surface, width, height)
    }

    private fun configureAndStartLocked(surface: Surface, width: Int, height: Int): Int {
        val gen = generation.incrementAndGet()
        availableInputs.clear()
        outputFrameCount.set(0L)

        var codec = mediaCodec
        if (codec == null) {
            codec = try {
                MediaCodec.createByCodecName(codecName)
            } catch (e: Exception) {
                Log.w(TAG, "createByCodecName($codecName) failed, trying createDecoderByType($mimeType): ${e.message}")
                try {
                    MediaCodec.createDecoderByType(mimeType)
                } catch (e2: Exception) {
                    Log.e(TAG, "createDecoderByType($mimeType) failed: ${e2.message}")
                    return STATUS_HW_ERROR
                }
            }
            mediaCodec = codec
        }

        val callback = object : MediaCodec.Callback() {
            override fun onInputBufferAvailable(mc: MediaCodec, index: Int) {
                if (released || generation.get() != gen) return
                availableInputs.offer(QueuedInput(gen, index))
            }

            override fun onOutputBufferAvailable(
                mc: MediaCodec,
                index: Int,
                info: MediaCodec.BufferInfo,
            ) {
                codecLock.withLock {
                    if (released || mc !== mediaCodec || generation.get() != gen) {
                        return
                    }
                    try {
                        val render = (info.size > 0) && ((info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0)
                        mc.releaseOutputBuffer(index, render)
                        if (render) {
                            outputFrameCount.incrementAndGet()
                            firstOutputLatch?.countDown()
                        }
                    } catch (e: MediaCodec.CodecException) {
                        pendingAsyncAction = errorPolicy.classifyCodecException(
                            isRecoverable = e.isRecoverable,
                            isTransient = e.isTransient,
                        )
                    } catch (_: IllegalStateException) {
                        // Codec stopped/reset concurrently.
                    }
                }
            }

            override fun onError(mc: MediaCodec, e: MediaCodec.CodecException) {
                Log.w(
                    TAG,
                    "MediaCodec onError codec=$codecName recoverable=${e.isRecoverable} transient=${e.isTransient} msg=${e.diagnosticInfo}"
                )
                pendingAsyncAction = errorPolicy.classifyCodecException(
                    isRecoverable = e.isRecoverable,
                    isTransient = e.isTransient,
                )
                firstOutputLatch?.countDown()
            }

            override fun onOutputFormatChanged(mc: MediaCodec, format: MediaFormat) {
                val outW = resolveCroppedWidth(format, configuredWidth)
                val outH = resolveCroppedHeight(format, configuredHeight)
                val colorStd = if (format.containsKey(MediaFormat.KEY_COLOR_STANDARD)) {
                    format.getInteger(MediaFormat.KEY_COLOR_STANDARD)
                } else {
                    1
                }
                val colorRange = if (format.containsKey(MediaFormat.KEY_COLOR_RANGE)) {
                    format.getInteger(MediaFormat.KEY_COLOR_RANGE)
                } else {
                    2
                }
                VibeAndroidVideoCanvasManager.updateActiveVideoMetadata(
                    width = outW,
                    height = outH,
                    colorStandard = colorStd,
                    colorRange = colorRange,
                )
            }
        }

        // Attempt 1: configure with vendor + Android 11+ low-latency extras.
        val vendorFormat = buildMediaFormat(width, height, withVendorExtras = true)
        val configuredWithVendor = tryConfigureAndStart(codec, vendorFormat, surface, callback)
        if (!configuredWithVendor) {
            // Attempt 2: clean baseline fallback in case an exotic ROM rejects vendor keys.
            runCatching { codec.reset() }
            val baselineFormat = buildMediaFormat(width, height, withVendorExtras = false)
            if (!tryConfigureAndStart(codec, baselineFormat, surface, callback)) {
                releaseCodecLocked()
                return STATUS_HW_ERROR
            }
        }

        configuredSurface = surface
        configuredWidth = width
        configuredHeight = height
        isConfigured = true
        VibeAndroidVideoCanvasManager.updateActiveVideoMetadata(width, height, 0, 0)
        Log.i(TAG, "Started MediaCodec($codecName, $mimeType) ${width}x${height} -> SurfaceTexture")
        return 0
    }

    private fun tryConfigureAndStart(
        codec: MediaCodec,
        format: MediaFormat,
        surface: Surface,
        callback: MediaCodec.Callback,
    ): Boolean {
        return try {
            codec.setCallback(callback, callbackHandler)
            codec.configure(format, surface, null, 0)
            codec.start()
            true
        } catch (e: Exception) {
            Log.w(TAG, "configure/start failed for $codecName: ${e.message}")
            false
        }
    }

    private fun buildMediaFormat(width: Int, height: Int, withVendorExtras: Boolean): MediaFormat {
        val format = MediaFormat.createVideoFormat(mimeType, width, height)
        cachedCsd0?.let { format.setByteBuffer("csd-0", ByteBuffer.wrap(it)) }
        cachedCsd1?.let { format.setByteBuffer("csd-1", ByteBuffer.wrap(it)) }
        if (withVendorExtras) {
            VibeAndroidCodecProber.applyLowLatencyExtras(
                format = format,
                codecName = codecName,
                supportsLowLatency = supportsLowLatency,
                supportsAdaptivePlayback = supportsAdaptivePlayback,
                maxWidth = maxWidth,
                maxHeight = maxHeight,
            )
        }
        return format
    }

    private fun handleCodecExceptionLocked(e: MediaCodec.CodecException): Int {
        val action = errorPolicy.classifyCodecException(
            isRecoverable = e.isRecoverable,
            isTransient = e.isTransient,
        )
        return when (action) {
            VibeAndroidDecoderErrorPolicy.Action.RECOVER_RESET_AND_KEYFRAME,
            VibeAndroidDecoderErrorPolicy.Action.TRANSIENT_RETRY_KEYFRAME -> {
                resetCodecLocked()
                STATUS_NEED_KEYFRAME
            }
            VibeAndroidDecoderErrorPolicy.Action.FATAL_DEGRADE_SOFTWARE -> {
                releaseCodecLocked()
                STATUS_HW_ERROR
            }
        }
    }

    private fun resetCodecLockedSafe() {
        codecLock.withLock {
            resetCodecLocked()
        }
    }

    private fun resetCodecLocked() {
        generation.incrementAndGet()
        availableInputs.clear()
        isConfigured = false
        outputFrameCount.set(0L)
        firstOutputLatch?.countDown()
        val codec = mediaCodec ?: return
        try {
            codec.reset()
        } catch (_: Exception) {
            releaseCodecLocked()
        }
    }

    private fun releaseCodecLocked() {
        generation.incrementAndGet()
        availableInputs.clear()
        isConfigured = false
        configuredSurface = null
        outputFrameCount.set(0L)
        firstOutputLatch?.countDown()
        val codec = mediaCodec
        mediaCodec = null
        if (codec != null) {
            runCatching { codec.stop() }
            runCatching { codec.release() }
        }
    }

    fun release() {
        codecLock.withLock {
            if (released) return
            released = true
            releaseCodecLocked()
        }
        callbackThread.quitSafely()
    }

    private fun resolveCroppedWidth(format: MediaFormat, fallback: Int): Int {
        if (format.containsKey("crop-left") && format.containsKey("crop-right")) {
            val w = format.getInteger("crop-right") - format.getInteger("crop-left") + 1
            if (w > 0) return w
        }
        if (format.containsKey(MediaFormat.KEY_WIDTH)) {
            val w = format.getInteger(MediaFormat.KEY_WIDTH)
            if (w > 0) return w
        }
        return fallback
    }

    private fun resolveCroppedHeight(format: MediaFormat, fallback: Int): Int {
        if (format.containsKey("crop-top") && format.containsKey("crop-bottom")) {
            val h = format.getInteger("crop-bottom") - format.getInteger("crop-top") + 1
            if (h > 0) return h
        }
        if (format.containsKey(MediaFormat.KEY_HEIGHT)) {
            val h = format.getInteger(MediaFormat.KEY_HEIGHT)
            if (h > 0) return h
        }
        return fallback
    }
}

/**
 * Static JNI bridge invoked by `libs/scrap/src/common/android_mc.rs`.
 * Class reference is cached at `FFI.onAppStart` on the app ClassLoader.
 */
@Keep
object VibeAndroidHardwareDecoderBridge {
    private val nextDecoderId = AtomicLong(1L)
    private val decoders = ConcurrentHashMap<Long, VibeAndroidHardwareDecoder>()

    @Keep
    @JvmStatic
    fun createDecoder(
        codecName: String,
        mimeType: String,
        lowLatency: Boolean,
        adaptivePlayback: Boolean,
        maxWidth: Int,
        maxHeight: Int,
    ): Long {
        val id = nextDecoderId.getAndIncrement()
        val decoder = VibeAndroidHardwareDecoder(
            codecName = codecName,
            mimeType = mimeType,
            supportsLowLatency = lowLatency,
            supportsAdaptivePlayback = adaptivePlayback,
            maxWidth = maxWidth,
            maxHeight = maxHeight,
        )
        decoders[id] = decoder
        return id
    }

    @Keep
    @JvmStatic
    fun submitFrame(
        decoderId: Long,
        directBuf: ByteBuffer,
        frameLen: Int,
        csd0Len: Int,
        csd1Len: Int,
        width: Int,
        height: Int,
        ptsUs: Long,
        isKeyframe: Boolean,
    ): Int {
        val decoder = decoders[decoderId] ?: return VibeAndroidHardwareDecoder.STATUS_HW_ERROR
        return decoder.submitFrame(
            directBuf = directBuf,
            frameLen = frameLen,
            csd0Len = csd0Len,
            csd1Len = csd1Len,
            width = width,
            height = height,
            ptsUs = ptsUs,
            isKeyframe = isKeyframe,
        )
    }

    @Keep
    @JvmStatic
    fun releaseDecoder(decoderId: Long) {
        decoders.remove(decoderId)?.release()
    }
}

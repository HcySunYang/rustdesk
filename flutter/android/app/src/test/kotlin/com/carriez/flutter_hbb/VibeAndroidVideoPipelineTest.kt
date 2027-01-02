package com.carriez.flutter_hbb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class VibeAndroidVideoPipelineTest {

    @Test
    fun hardwareCodecFilterRejectsSoftwareAndAliasesAndAcceptsVendorHardware() {
        // API 29+ relies on isHardwareAccelerated && !isSoftwareOnly && !isAlias && !softwareName
        assertTrue(
            VibeAndroidCodecFilter.isHardwareCodec(
                name = "c2.qti.hevc.decoder",
                sdkInt = 34,
                isHardwareAccelerated = true,
                isSoftwareOnly = false,
                isAlias = false,
            )
        )
        assertFalse(
            VibeAndroidCodecFilter.isHardwareCodec(
                name = "c2.android.avc.decoder",
                sdkInt = 34,
                isHardwareAccelerated = false,
                isSoftwareOnly = true,
                isAlias = false,
            )
        )
        assertFalse(
            VibeAndroidCodecFilter.isHardwareCodec(
                name = "c2.android.av1-dav1d.decoder",
                sdkInt = 35,
                isHardwareAccelerated = true, // even if misreported
                isSoftwareOnly = false,
                isAlias = false,
            )
        )
        assertFalse(
            VibeAndroidCodecFilter.isHardwareCodec(
                name = "OMX.qcom.video.decoder.avc",
                sdkInt = 34,
                isHardwareAccelerated = true,
                isSoftwareOnly = false,
                isAlias = true,
            )
        )

        // API 28 fallback prefix matching
        assertTrue(
            VibeAndroidCodecFilter.isHardwareCodec(
                name = "OMX.MTK.VIDEO.DECODER.HEVC",
                sdkInt = 28,
                isHardwareAccelerated = null,
                isSoftwareOnly = null,
            )
        )
        assertFalse(
            VibeAndroidCodecFilter.isHardwareCodec(
                name = "OMX.google.h264.decoder",
                sdkInt = 28,
                isHardwareAccelerated = null,
                isSoftwareOnly = null,
            )
        )
        assertFalse(
            VibeAndroidCodecFilter.isHardwareCodec(
                name = "OMX.SEC.avc.sw.dec",
                sdkInt = 28,
                isHardwareAccelerated = null,
                isSoftwareOnly = null,
            )
        )
    }

    @Test
    fun supportedDecoderMimesIncludeAvcHevcAndAv01() {
        assertTrue(VibeAndroidCodecFilter.SUPPORTED_DECODER_MIMES.contains("video/avc"))
        assertTrue(VibeAndroidCodecFilter.SUPPORTED_DECODER_MIMES.contains("video/hevc"))
        assertTrue(VibeAndroidCodecFilter.SUPPORTED_DECODER_MIMES.contains("video/av01"))
    }

    @Test
    fun vendorLowLatencyKeysCoverQualcommMediaTekKirinExynosAndApi30Standard() {
        val qti = VibeAndroidCodecFilter.buildVendorLowLatencyIntKeys(
            codecName = "c2.qti.hevc.decoder",
            sdkInt = 34,
            supportsLowLatency = true,
            supportsAdaptivePlayback = true,
            maxWidth = 3840,
            maxHeight = 2160,
        )
        assertEquals(1, qti["low-latency"])
        assertEquals(0, qti["priority"])
        assertEquals(1, qti["vendor.qti-ext-dec-low-latency.enable"])
        assertEquals(1, qti["vendor.qti-ext-dec-picture-order.enable"])
        assertEquals(3840, qti["max-width"])
        assertEquals(2160, qti["max-height"])

        val mtk = VibeAndroidCodecFilter.buildVendorLowLatencyIntKeys(
            codecName = "c2.mtk.avc.decoder",
            sdkInt = 29,
            supportsLowLatency = false,
            supportsAdaptivePlayback = true,
            maxWidth = 2560,
            maxHeight = 1440,
        )
        assertFalse(mtk.containsKey("low-latency"))
        assertEquals(1, mtk["vendor.low-latency.enable"])
        assertEquals(1, mtk["vdec-lowlatency"])

        val kirin = VibeAndroidCodecFilter.buildVendorLowLatencyIntKeys(
            codecName = "OMX.hisi.video.decoder.hevc",
            sdkInt = 30,
            supportsLowLatency = true,
            supportsAdaptivePlayback = false,
            maxWidth = 1920,
            maxHeight = 1080,
        )
        assertEquals(1, kirin["vendor.hisi-ext-low-latency-video-dec.video-scene-for-low-latency-req"])
        assertEquals(-1, kirin["vendor.hisi-ext-low-latency-video-dec.video-scene-for-low-latency-rdy"])

        val exynos = VibeAndroidCodecFilter.buildVendorLowLatencyIntKeys(
            codecName = "c2.exynos.h264.decoder",
            sdkInt = 33,
            supportsLowLatency = true,
            supportsAdaptivePlayback = true,
            maxWidth = 4096,
            maxHeight = 2160,
        )
        assertEquals(1, exynos["vendor.rtc-ext-dec-low-latency.enable"])
    }

    @Test
    fun decoderErrorPolicySelfHealsRecoverableAndDegradesOnUnrecoverableOrBudgetExceeded() {
        val policy = VibeAndroidDecoderErrorPolicy(
            maxConsecutiveRecoverable = 2,
            maxConsecutiveTransient = 2,
        )

        // Recoverable exceptions trigger reset + keyframe up to budget, then escalate to fatal.
        assertEquals(
            VibeAndroidDecoderErrorPolicy.Action.RECOVER_RESET_AND_KEYFRAME,
            policy.classifyCodecException(isRecoverable = true, isTransient = false),
        )
        assertEquals(
            VibeAndroidDecoderErrorPolicy.Action.RECOVER_RESET_AND_KEYFRAME,
            policy.classifyCodecException(isRecoverable = true, isTransient = false),
        )
        assertEquals(
            VibeAndroidDecoderErrorPolicy.Action.FATAL_DEGRADE_SOFTWARE,
            policy.classifyCodecException(isRecoverable = true, isTransient = false),
        )

        // Success resets streaks.
        policy.onFrameSuccess()
        assertEquals(
            VibeAndroidDecoderErrorPolicy.Action.RECOVER_RESET_AND_KEYFRAME,
            policy.classifyCodecException(isRecoverable = true, isTransient = false),
        )

        // Unrecoverable non-transient error degrades immediately.
        assertEquals(
            VibeAndroidDecoderErrorPolicy.Action.FATAL_DEGRADE_SOFTWARE,
            policy.classifyCodecException(isRecoverable = false, isTransient = false),
        )
    }

    @Test
    fun canvasHandleUsesPositiveBit62AndFrameRateResolves120HzOrIdleZero() {
        val h1 = VibeAndroidCanvasHandle.makeHandle(1L)
        assertTrue(h1 > 0L)
        assertTrue(VibeAndroidCanvasHandle.isNativeHandle(h1))
        assertFalse(VibeAndroidCanvasHandle.isNativeHandle(0L))
        assertFalse(VibeAndroidCanvasHandle.isNativeHandle(42L))

        assertEquals(120f, VibeAndroidCanvasHandle.resolveTargetFrameRate(120f, active = true), 0.01f)
        assertEquals(120f, VibeAndroidCanvasHandle.resolveTargetFrameRate(144f, active = true), 0.01f)
        assertEquals(60f, VibeAndroidCanvasHandle.resolveTargetFrameRate(60f, active = true), 0.01f)
        assertEquals(0f, VibeAndroidCanvasHandle.resolveTargetFrameRate(120f, active = false), 0.01f)
    }

    @Test
    fun orderedCanvasTeardownDrainsGlBeforeClearingRefsAndHidingSurfaceView() {
        val events = mutableListOf<String>()
        VibeAndroidCanvasHandle.executeOrderedTeardown(
            stopIngress = { events += "stopIngress" },
            drainAndDestroyGlSync = { events += "drainAndDestroyGlSync" },
            clearNativeRefs = { events += "clearNativeRefs" },
            hideSurfaceView = { events += "hideSurfaceView" },
        )
        assertEquals(
            listOf("stopIngress", "drainAndDestroyGlSync", "clearNativeRefs", "hideSurfaceView"),
            events,
        )
    }

    @Test
    fun proguardRulesAndKeepAnnotationsProtectAllNativeJniEntrypointsAndCallbacks() {
        // Verify JNI callback & static bridge methods exist with exact signatures invoked from C++/Rust.
        val mailboxCb = VibeAndroidVideoCanvasManager::class.java
            .getDeclaredMethod("onNativeMailboxFrameReady")
        assertEquals(Void.TYPE, mailboxCb.returnType)

        val createMethod = VibeAndroidHardwareDecoderBridge::class.java.getDeclaredMethod(
            "createDecoder",
            String::class.java,
            String::class.java,
            Boolean::class.javaPrimitiveType,
            Boolean::class.javaPrimitiveType,
            Int::class.javaPrimitiveType,
            Int::class.javaPrimitiveType,
        )
        assertEquals(Long::class.javaPrimitiveType, createMethod.returnType)

        // Verify proguard-rules explicitly keeps all native JNI entrypoints for Release R8 builds.
        val appRoot = listOf(
            File("."),
            File("app"),
            File("flutter/android/app"),
        ).firstOrNull { File(it, "proguard-rules").isFile }
            ?: error("Could not locate app/proguard-rules from ${File(".").absolutePath}")

        val rulesText = File(appRoot, "proguard-rules").readText()
        assertTrue(rulesText.contains("-keep class com.carriez.flutter_hbb.VibeAndroidHardwareDecoderBridge"))
        assertTrue(rulesText.contains("-keep class com.carriez.flutter_hbb.VibeAndroidGlNative"))
        assertTrue(rulesText.contains("onNativeMailboxFrameReady"))

        // Verify @Keep (CLASS retention) is applied in source alongside proguard-rules.
        val decoderSrc = File(
            appRoot,
            "src/main/kotlin/com/carriez/flutter_hbb/VibeAndroidHardwareDecoder.kt"
        ).readText()
        assertTrue(decoderSrc.contains("@Keep\nobject VibeAndroidHardwareDecoderBridge"))

        val canvasSrc = File(
            appRoot,
            "src/main/kotlin/com/carriez/flutter_hbb/VibeAndroidVideoCanvas.kt"
        ).readText()
        assertTrue(canvasSrc.contains("@Keep\nobject VibeAndroidGlNative"))
        assertTrue(canvasSrc.contains("@Keep\n    fun onNativeMailboxFrameReady()"))

        // Verify MainActivity overrides both SurfaceView and TextureView creation hooks.
        val mainActivitySrc = File(
            appRoot,
            "src/main/kotlin/com/carriez/flutter_hbb/MainActivity.kt"
        ).readText()
        assertTrue(mainActivitySrc.contains("override fun onFlutterSurfaceViewCreated("))
        assertTrue(mainActivitySrc.contains("override fun onFlutterTextureViewCreated("))
        assertTrue(mainActivitySrc.contains("flutterTextureView.isOpaque = false"))
    }
}

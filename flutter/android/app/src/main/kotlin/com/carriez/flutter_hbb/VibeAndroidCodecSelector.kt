package com.carriez.flutter_hbb

import android.media.MediaCodecInfo
import android.media.MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface
import android.media.MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420SemiPlanar
import android.media.MediaCodecList
import android.media.MediaFormat
import android.os.Build
import org.json.JSONArray
import org.json.JSONObject

/**
 * Pure JVM hardware codec filter and vendor low-latency key builder (`spec.md` §3.2).
 * Separated from Android framework types so JUnit tests exercise all SoC rules directly.
 */
internal object VibeAndroidCodecFilter {
    enum class Vendor {
        QUALCOMM,
        MEDIATEK,
        HISILICON,
        EXYNOS,
        GENERIC,
    }

    val SUPPORTED_DECODER_MIMES: List<String> = listOf(
        "video/avc",
        "video/hevc",
        "video/av01",
    )

    val SUPPORTED_ENCODER_MIMES: List<String> = listOf(
        "video/avc",
        "video/hevc",
    )

    private val SOFTWARE_PREFIXES = listOf(
        "omx.google.",
        "c2.android.",
        "omx.ffmpeg.",
        "c2.vda.",
    )

    private val SOFTWARE_SUBSTRINGS = listOf(
        ".sw.",
        "sw.decoder",
        "sw.encoder",
        "dav1d",
        "gav1",
    )

    private val HARDWARE_PREFIXES_API28 = listOf(
        "c2.qti.",
        "omx.qcom.",
        "c2.mtk.",
        "omx.mtk.",
        "c2.exynos.",
        "omx.exynos.",
        "c2.hisi.",
        "omx.hisi.",
        "c2.kirin.",
        "c2.sec.",
        "omx.sec.",
        "c2.rk.",
        "omx.rk.",
        "c2.unisoc.",
        "omx.sprd.",
        "omx.intel.",
        "omx.nvidia.",
    )

    fun isSoftwareCodecName(name: String): Boolean {
        val lower = name.lowercase()
        if (SOFTWARE_PREFIXES.any { lower.startsWith(it) }) return true
        if (lower.endsWith(".sw")) return true
        return SOFTWARE_SUBSTRINGS.any { lower.contains(it) }
    }

    fun isHardwareCodec(
        name: String,
        sdkInt: Int,
        isHardwareAccelerated: Boolean?,
        isSoftwareOnly: Boolean?,
        isAlias: Boolean = false,
    ): Boolean {
        if (name.isBlank() || isAlias) return false
        if (isSoftwareOnly == true || isSoftwareCodecName(name)) return false
        return if (sdkInt >= 29) {
            isHardwareAccelerated == true
        } else {
            val lower = name.lowercase()
            HARDWARE_PREFIXES_API28.any { lower.startsWith(it) }
        }
    }

    fun detectVendor(codecName: String): Vendor {
        val lower = codecName.lowercase()
        return when {
            lower.startsWith("c2.qti.") || lower.startsWith("omx.qcom.") -> Vendor.QUALCOMM
            lower.startsWith("c2.mtk.") || lower.startsWith("omx.mtk.") -> Vendor.MEDIATEK
            lower.startsWith("c2.hisi.") || lower.startsWith("omx.hisi.") || lower.startsWith("c2.kirin.") ->
                Vendor.HISILICON
            lower.startsWith("c2.exynos.") || lower.startsWith("omx.exynos.") ||
                lower.startsWith("c2.sec.") || lower.startsWith("omx.sec.") -> Vendor.EXYNOS
            else -> Vendor.GENERIC
        }
    }

    /**
     * Builds Android 11+ standard & SoC vendor low-latency integer keys for `MediaFormat`.
     * Applied optimistically with automatic fallback to clean baseline format if an exotic
     * ROM rejects vendor keys during `MediaCodec.configure()`.
     */
    fun buildVendorLowLatencyIntKeys(
        codecName: String,
        sdkInt: Int,
        supportsLowLatency: Boolean,
        supportsAdaptivePlayback: Boolean,
        maxWidth: Int,
        maxHeight: Int,
    ): Map<String, Int> {
        val keys = linkedMapOf<String, Int>()
        // Real-time priority (0 = realtime)
        keys["priority"] = 0
        if (sdkInt >= 30 && supportsLowLatency) {
            keys["low-latency"] = 1
        }
        if (supportsAdaptivePlayback) {
            val clampedMaxW = maxWidth.coerceIn(1920, 4096)
            val clampedMaxH = maxHeight.coerceIn(1080, 4096)
            keys["max-width"] = clampedMaxW
            keys["max-height"] = clampedMaxH
        }
        when (detectVendor(codecName)) {
            Vendor.QUALCOMM -> {
                keys["vendor.qti-ext-dec-low-latency.enable"] = 1
                keys["vendor.qti-ext-dec-picture-order.enable"] = 1
            }
            Vendor.MEDIATEK -> {
                keys["vendor.low-latency.enable"] = 1
                keys["vdec-lowlatency"] = 1
            }
            Vendor.HISILICON -> {
                keys["vendor.hisi-ext-low-latency-video-dec.video-scene-for-low-latency-req"] = 1
                keys["vendor.hisi-ext-low-latency-video-dec.video-scene-for-low-latency-rdy"] = -1
            }
            Vendor.EXYNOS -> {
                keys["vendor.rtc-ext-dec-low-latency.enable"] = 1
            }
            Vendor.GENERIC -> Unit
        }
        return keys
    }
}

/**
 * Probes real hardware video decoders & encoders via Android `MediaCodecList`
 * and serializes capabilities to JSON consumed by `libs/scrap/src/android/ffi.rs`.
 */
object VibeAndroidCodecProber {
    fun collectCodecInfoJson(screenWidth: Int, screenHeight: Int): String {
        val codecList = MediaCodecList(MediaCodecList.REGULAR_CODECS)
        val codecs = codecList.codecInfos
        val codecArray = JSONArray()

        val align = 64
        val alignedW = (screenWidth.coerceAtLeast(align) + align - 1) / align * align
        val alignedH = (screenHeight.coerceAtLeast(align) + align - 1) / align * align

        for (codec in codecs) {
            val isHwAccel = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                codec.isHardwareAccelerated
            } else {
                null
            }
            val isSwOnly = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                codec.isSoftwareOnly
            } else {
                null
            }
            val isAlias = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                codec.isAlias
            } else {
                false
            }
            val hw = VibeAndroidCodecFilter.isHardwareCodec(
                name = codec.name,
                sdkInt = Build.VERSION.SDK_INT,
                isHardwareAccelerated = isHwAccel,
                isSoftwareOnly = isSwOnly,
                isAlias = isAlias,
            )
            if (!hw) continue

            val allowedMimes = if (codec.isEncoder) {
                VibeAndroidCodecFilter.SUPPORTED_ENCODER_MIMES
            } else {
                VibeAndroidCodecFilter.SUPPORTED_DECODER_MIMES
            }

            for (mimeType in codec.supportedTypes) {
                val normalizedMime = allowedMimes.firstOrNull { it.equals(mimeType, ignoreCase = true) }
                    ?: continue
                val caps = runCatching { codec.getCapabilitiesForType(mimeType) }.getOrNull() ?: continue
                val videoCaps = caps.videoCapabilities ?: continue

                if (codec.isEncoder) {
                    if (!videoCaps.isSizeSupported(alignedW, alignedH) &&
                        !videoCaps.isSizeSupported(alignedH, alignedW)
                    ) {
                        continue
                    }
                }

                val surface = caps.colorFormats.contains(COLOR_FormatSurface)
                val nv12 = caps.colorFormats.contains(COLOR_FormatYUV420SemiPlanar)
                // Only encoders require explicit Surface/NV12 input color formats;
                // hardware decoders always support output to Surface(SurfaceTexture).
                if (codec.isEncoder && !(nv12 || surface)) {
                    continue
                }

                val codecObject = JSONObject()
                codecObject.put("name", codec.name)
                codecObject.put("is_encoder", codec.isEncoder)
                codecObject.put("hw", true)
                codecObject.put("mime_type", normalizedMime)
                codecObject.put("min_width", videoCaps.supportedWidths.lower)
                codecObject.put("max_width", videoCaps.supportedWidths.upper)
                codecObject.put("min_height", videoCaps.supportedHeights.lower)
                codecObject.put("max_height", videoCaps.supportedHeights.upper)
                codecObject.put("surface", if (codec.isEncoder) surface else true)
                codecObject.put("nv12", nv12)
                codecObject.put("min_bitrate", videoCaps.bitrateRange.lower / 1000)
                codecObject.put("max_bitrate", videoCaps.bitrateRange.upper / 1000)

                if (!codec.isEncoder) {
                    val lowLatency = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        caps.isFeatureSupported(MediaCodecInfo.CodecCapabilities.FEATURE_LowLatency)
                    } else {
                        false
                    }
                    val adaptivePlayback = caps.isFeatureSupported(
                        MediaCodecInfo.CodecCapabilities.FEATURE_AdaptivePlayback
                    )
                    codecObject.put("low_latency", lowLatency)
                    codecObject.put("adaptive_playback", adaptivePlayback)
                }

                codecArray.put(codecObject)
            }
        }

        val result = JSONObject()
        result.put("version", Build.VERSION.SDK_INT)
        result.put("w", alignedW)
        result.put("h", alignedH)
        result.put("codecs", codecArray)
        return result.toString()
    }

    fun applyLowLatencyExtras(
        format: MediaFormat,
        codecName: String,
        supportsLowLatency: Boolean,
        supportsAdaptivePlayback: Boolean,
        maxWidth: Int,
        maxHeight: Int,
    ) {
        val extras = VibeAndroidCodecFilter.buildVendorLowLatencyIntKeys(
            codecName = codecName,
            sdkInt = Build.VERSION.SDK_INT,
            supportsLowLatency = supportsLowLatency,
            supportsAdaptivePlayback = supportsAdaptivePlayback,
            maxWidth = maxWidth,
            maxHeight = maxHeight,
        )
        for ((k, v) in extras) {
            format.setInteger(k, v)
        }
    }
}

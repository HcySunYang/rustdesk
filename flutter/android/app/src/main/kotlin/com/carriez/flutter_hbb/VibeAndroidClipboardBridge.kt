package com.carriez.flutter_hbb

import android.app.Activity
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.PersistableBundle
import android.util.Base64
import android.util.Log
import androidx.core.content.FileProvider
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.Executors

/**
 * Sole Android bidirectional clipboard bridge (`spec.md` §3.3).
 *
 * Features:
 * 1. Zero-prompt `peekClipboard` inspecting strictly `primaryClipDescription`
 *    (zero Android 12+ paste notification banner).
 * 2. Controlled foreground `readClipboard` with priority:
 *    Text (4 MiB cap + SHA-256) -> Image (`content://` off main thread, raw PNG
 *    magic zero-reencode fast-path, JPEG/WebP decode->PNG fallback, 12 MiB cap +
 *    SHA-256 + Base64) -> URL fallback (`text/uri-list` / `http(s)://`).
 * 3. Loop-safe `writeClipboard` for Text and PNG (writes PNG into private
 *    `cacheDir/vibe_clipboard/` with bounded LRU cleanup, shares via
 *    `FileProvider`, tags `PersistableBundle` remote-write marker, and updates
 *    [VibeAndroidClipboardTracker]).
 * 4. `onWindowFocusGained()` post-frame compensation for Android 10–16 focus-
 *    gated clipboard visibility.
 *
 * SECURITY: Never log clipboard plaintext, URLs, Base64 payloads, or raw bytes.
 */
internal class VibeAndroidClipboardBridge(
    private val activity: Activity,
    private val onEmitEvent: (Map<String, Any?>) -> Unit,
) {
    companion object {
        private const val TAG = "VibeAndroidClipboard"
        private const val EXTRA_REMOTE_WRITE = "dev.viberemote.clipboard.remote_write"
        private const val CLIPBOARD_CACHE_DIR = "vibe_clipboard"
        private const val MAX_CACHE_FILES = 10
        private const val MAX_CACHE_TOTAL_BYTES = 32L * 1024L * 1024L
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "vibe-android-clipboard-io").apply { isDaemon = true }
    }
    private val clipboardManager: ClipboardManager? by lazy {
        activity.applicationContext.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
    }
    private val tracker = VibeAndroidClipboardTracker()
    private var listenerRegistered = false
    @Volatile
    private var disposed = false

    private val clipboardListener = ClipboardManager.OnPrimaryClipChangedListener {
        if (disposed) return@OnPrimaryClipChangedListener
        val peek = peekClipboard(fromListener = true)
        onEmitEvent(
            buildMap {
                put("type", "clipboardChanged")
                putAll(peek)
            }
        )
    }

    fun start() {
        if (listenerRegistered) return
        try {
            clipboardManager?.addPrimaryClipChangedListener(clipboardListener)
            listenerRegistered = true
        } catch (e: Exception) {
            Log.w(TAG, "Failed to register clipboard listener: ${e.message}")
        }
    }

    fun dispose() {
        disposed = true
        if (listenerRegistered) {
            try {
                clipboardManager?.removePrimaryClipChangedListener(clipboardListener)
            } catch (_: Exception) {
            }
            listenerRegistered = false
        }
        ioExecutor.shutdown()
    }

    /**
     * Android 10–16 grants clipboard read access only after the Activity window
     * actually gains focus (often one frame after `onResume`). Schedule a
     * post-frame focus-ready signal once `hasWindowFocus()` is confirmed true
     * so Dart's `VibeIosClipboardCoordinator` atomically restores foreground
     * active state, runs D5 arbitration against the backgrounded baseline, and
     * flushes or discards any staged remote downlink.
     */
    fun onWindowFocusGained() {
        if (disposed) return
        val decor = activity.window?.decorView
        val task = Runnable {
            if (disposed || !activity.hasWindowFocus()) return@Runnable
            val peek = peekClipboard(fromListener = false)
            onEmitEvent(
                buildMap {
                    put("type", "clipboardFocusReady")
                    putAll(peek)
                    put("isActive", true)
                }
            )
        }
        if (decor != null) {
            decor.post(task)
        } else {
            mainHandler.post(task)
        }
    }

    fun peekClipboard(fromListener: Boolean = false): Map<String, Any> {
        val focused = activity.hasWindowFocus()
        if (!focused && !fromListener) {
            // Do not advance or consume tracker timestamps before Android window
            // focus is granted (onResume fires before onWindowFocusChanged(true));
            // preserving baseline ensures `clipboardFocusReady` detects background
            // copies accurately.
            return mapOf(
                "changeCount" to tracker.currentChangeCount,
                "hasStrings" to false,
                "hasImages" to false,
                "hasURLs" to false,
                "hasContent" to false,
                "isActive" to false,
                "isRemoteWrite" to false,
            )
        }
        val cm = clipboardManager
        val desc = runCatching { cm?.primaryClipDescription }.getOrNull()
        val mimeTypes = extractMimeTypes(desc)
        val flags = VibeAndroidClipboardGuard.classifyPeek(mimeTypes)
        val markedRemote = desc?.extras?.getBoolean(EXTRA_REMOTE_WRITE, false) == true
        val obs = tracker.observe(
            timestamp = desc?.timestamp,
            hasContent = flags.hasContent,
            fromListener = fromListener,
            markedRemoteWrite = markedRemote,
        )
        return mapOf(
            "changeCount" to obs.changeCount,
            "hasStrings" to flags.hasStrings,
            "hasImages" to flags.hasImages,
            "hasURLs" to flags.hasURLs,
            "hasContent" to flags.hasContent,
            "isActive" to focused,
            "isRemoteWrite" to obs.isRemoteWrite,
        )
    }

    fun readClipboard(callback: (Map<String, Any>) -> Unit) {
        val cm = clipboardManager
        if (cm == null) {
            callback(mapOf("status" to "inactive"))
            return
        }
        val desc = runCatching { cm.primaryClipDescription }.getOrNull()
        val mimeTypes = extractMimeTypes(desc)
        val flags = VibeAndroidClipboardGuard.classifyPeek(mimeTypes)
        val markedRemote = desc?.extras?.getBoolean(EXTRA_REMOTE_WRITE, false) == true
        val obs = tracker.observe(
            timestamp = desc?.timestamp,
            hasContent = flags.hasContent,
            fromListener = false,
            markedRemoteWrite = markedRemote,
        )
        val count = obs.changeCount

        if (!flags.hasContent) {
            callback(mapOf("status" to "empty", "changeCount" to count))
            return
        }

        val clip = try {
            cm.primaryClip
        } catch (_: Exception) {
            callback(mapOf("status" to "denied", "changeCount" to count))
            return
        }
        if (clip == null || clip.itemCount <= 0) {
            callback(mapOf("status" to "empty", "changeCount" to count))
            return
        }
        val item = clip.getItemAt(0)

        // Priority 1: Plain text
        if (flags.hasStrings) {
            val text = VibeAndroidClipboardGuard.extractPlainText(
                mimeTypes = mimeTypes,
                itemText = item?.text,
                itemHtmlText = item?.htmlText,
                hasUri = item?.uri != null,
                hasIntent = item?.intent != null,
                coercedText = { item?.coerceToText(activity) },
            ).orEmpty()
            if (text.isNotEmpty()) {
                val utf8Bytes = text.toByteArray(Charsets.UTF_8)
                if (utf8Bytes.size > VibeAndroidClipboardGuard.MAX_TEXT_BYTES) {
                    callback(
                        mapOf(
                            "status" to "too_large",
                            "format" to "text",
                            "byteLength" to utf8Bytes.size,
                            "changeCount" to count,
                        )
                    )
                    return
                }
                val digest = VibeAndroidClipboardGuard.sha256Hex(utf8Bytes)
                callback(
                    mapOf(
                        "status" to "ok",
                        "format" to "text",
                        "text" to text,
                        "digest" to digest,
                        "byteLength" to utf8Bytes.size,
                        "changeCount" to count,
                    )
                )
                return
            }
        }

        // Priority 2: Image strictly via `content://` URI (read & encode off main thread).
        // Reject `file://` and any non-content schemes so untrusted apps cannot
        // coerce VibeRemote into reading its own private sandbox files under our UID.
        val candidateImageUri = item?.uri
        if (flags.hasImages &&
            candidateImageUri != null &&
            VibeAndroidClipboardGuard.isAllowedImageUriScheme(candidateImageUri.scheme)
        ) {
            val resolver = activity.applicationContext.contentResolver
            ioExecutor.execute {
                val result = readImageUriOffMainThread(resolver, candidateImageUri, count)
                mainHandler.post { callback(result) }
            }
            return
        }

        // Priority 3: URL fallback (`text/uri-list` or HTTP(S) URI)
        if (flags.hasURLs || item?.uri != null) {
            val candidateUrl = item?.uri?.toString()?.takeIf {
                it.startsWith("http://", ignoreCase = true) ||
                    it.startsWith("https://", ignoreCase = true)
            } ?: item?.text?.toString()?.trim()?.takeIf {
                it.startsWith("http://", ignoreCase = true) ||
                    it.startsWith("https://", ignoreCase = true)
            }
            if (!candidateUrl.isNullOrEmpty()) {
                val utf8Bytes = candidateUrl.toByteArray(Charsets.UTF_8)
                if (utf8Bytes.size > VibeAndroidClipboardGuard.MAX_TEXT_BYTES) {
                    callback(
                        mapOf(
                            "status" to "too_large",
                            "format" to "text",
                            "byteLength" to utf8Bytes.size,
                            "changeCount" to count,
                        )
                    )
                    return
                }
                val digest = VibeAndroidClipboardGuard.sha256Hex(utf8Bytes)
                callback(
                    mapOf(
                        "status" to "ok",
                        "format" to "text",
                        "text" to candidateUrl,
                        "digest" to digest,
                        "byteLength" to utf8Bytes.size,
                        "changeCount" to count,
                    )
                )
                return
            }
        }

        callback(mapOf("status" to "empty", "changeCount" to count))
    }

    fun writeClipboard(args: Map<*, *>?, callback: (Map<String, Any>) -> Unit) {
        val cm = clipboardManager
        if (cm == null) {
            callback(mapOf("ok" to false, "reason" to "not_ready"))
            return
        }
        val format = args?.get("format")?.toString()?.lowercase().orEmpty()
        when (format) {
            "text" -> {
                val text = args?.get("text")?.toString().orEmpty()
                if (text.isEmpty()) {
                    callback(mapOf("ok" to false, "reason" to "empty"))
                    return
                }
                val utf8Bytes = text.toByteArray(Charsets.UTF_8)
                if (utf8Bytes.size > VibeAndroidClipboardGuard.MAX_TEXT_BYTES) {
                    callback(mapOf("ok" to false, "reason" to "too_large"))
                    return
                }
                val digest = VibeAndroidClipboardGuard.sha256Hex(utf8Bytes)
                try {
                    val clip = ClipData.newPlainText("VibeRemote", text).apply {
                        description.extras = PersistableBundle().apply {
                            putBoolean(EXTRA_REMOTE_WRITE, true)
                        }
                    }
                    cm.setPrimaryClip(clip)
                    val afterTs = runCatching { cm.primaryClipDescription?.timestamp }.getOrNull()
                    val newChangeCount = tracker.recordRemoteWrite(afterTs, digest = digest)
                    callback(
                        mapOf(
                            "ok" to true,
                            "changeCount" to newChangeCount,
                            "digest" to digest,
                        )
                    )
                } catch (e: Exception) {
                    Log.w(TAG, "writeClipboard(text) failed: ${e.message}")
                    callback(mapOf("ok" to false, "reason" to "failed"))
                }
            }

            "png" -> {
                val rawBase64 = args?.get("base64")?.toString()?.trim().orEmpty()
                if (rawBase64.isEmpty()) {
                    callback(mapOf("ok" to false, "reason" to "empty"))
                    return
                }
                if (rawBase64.length > VibeAndroidClipboardGuard.MAX_PNG_BASE64_BYTES) {
                    callback(mapOf("ok" to false, "reason" to "too_large"))
                    return
                }
                ioExecutor.execute {
                    val decoded = try {
                        Base64.decode(rawBase64, Base64.DEFAULT)
                    } catch (_: Exception) {
                        mainHandler.post {
                            callback(mapOf("ok" to false, "reason" to "invalid_payload"))
                        }
                        return@execute
                    }
                    if (decoded.isEmpty()) {
                        mainHandler.post {
                            callback(mapOf("ok" to false, "reason" to "invalid_payload"))
                        }
                        return@execute
                    }
                    if (decoded.size > VibeAndroidClipboardGuard.MAX_PNG_BYTES) {
                        mainHandler.post {
                            callback(mapOf("ok" to false, "reason" to "too_large"))
                        }
                        return@execute
                    }
                    if (!VibeAndroidClipboardGuard.hasValidPngMagic(decoded)) {
                        mainHandler.post {
                            callback(mapOf("ok" to false, "reason" to "invalid_png"))
                        }
                        return@execute
                    }

                    val digest = VibeAndroidClipboardGuard.sha256Hex(decoded)
                    val targetFile = try {
                        writePngToLruCache(decoded, digest)
                    } catch (e: Exception) {
                        Log.w(TAG, "writePngToLruCache failed: ${e.message}")
                        mainHandler.post {
                            callback(mapOf("ok" to false, "reason" to "failed"))
                        }
                        return@execute
                    }

                    mainHandler.post {
                        if (disposed) {
                            callback(mapOf("ok" to false, "reason" to "not_ready"))
                            return@post
                        }
                        try {
                            val authority = "${activity.packageName}.fileprovider"
                            val contentUri = FileProvider.getUriForFile(activity, authority, targetFile)
                            val clip = ClipData.newUri(
                                activity.applicationContext.contentResolver,
                                "VibeRemote Image",
                                contentUri,
                            ).apply {
                                description.extras = PersistableBundle().apply {
                                    putBoolean(EXTRA_REMOTE_WRITE, true)
                                }
                            }
                            cm.setPrimaryClip(clip)
                            val afterTs = runCatching { cm.primaryClipDescription?.timestamp }.getOrNull()
                            val newChangeCount = tracker.recordRemoteWrite(afterTs, digest = digest)
                            callback(
                                mapOf(
                                    "ok" to true,
                                    "changeCount" to newChangeCount,
                                    "digest" to digest,
                                )
                            )
                        } catch (e: Exception) {
                            Log.w(TAG, "writeClipboard(png) failed: ${e.message}")
                            callback(mapOf("ok" to false, "reason" to "failed"))
                        }
                    }
                }
            }

            else -> callback(mapOf("ok" to false, "reason" to "invalid_format"))
        }
    }

    private fun readImageUriOffMainThread(
        resolver: android.content.ContentResolver,
        uri: Uri,
        changeCount: Int,
    ): Map<String, Any> {
        val rawBytes = try {
            readBoundedBytes(resolver, uri, VibeAndroidClipboardGuard.MAX_PNG_BYTES + 1)
        } catch (_: SecurityException) {
            return mapOf("status" to "denied", "changeCount" to changeCount)
        } catch (_: Exception) {
            return mapOf("status" to "empty", "changeCount" to changeCount)
        }

        if (rawBytes == null || rawBytes.isEmpty()) {
            return mapOf("status" to "empty", "changeCount" to changeCount)
        }

        // Fast-path: valid PNG magic -> zero re-encoding passthrough.
        if (VibeAndroidClipboardGuard.hasValidPngMagic(rawBytes)) {
            if (rawBytes.size > VibeAndroidClipboardGuard.MAX_PNG_BYTES) {
                return mapOf(
                    "status" to "too_large",
                    "format" to "png",
                    "byteLength" to rawBytes.size,
                    "changeCount" to changeCount,
                )
            }
            val digest = VibeAndroidClipboardGuard.sha256Hex(rawBytes)
            val base64 = Base64.encodeToString(rawBytes, Base64.NO_WRAP)
            return mapOf(
                "status" to "ok",
                "format" to "png",
                "base64" to base64,
                "digest" to digest,
                "byteLength" to rawBytes.size,
                "changeCount" to changeCount,
            )
        }

        // Non-PNG (JPEG/WebP/HEIC/BMP): decode & re-encode to PNG bounded at 12 MiB.
        if (rawBytes.size > VibeAndroidClipboardGuard.MAX_PNG_BYTES) {
            return mapOf(
                "status" to "too_large",
                "format" to "png",
                "byteLength" to rawBytes.size,
                "changeCount" to changeCount,
            )
        }
        val bitmap = BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size)
            ?: return mapOf("status" to "empty", "changeCount" to changeCount)
        val pngBytes = try {
            val out = ByteArrayOutputStream()
            if (!bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)) {
                return mapOf("status" to "empty", "changeCount" to changeCount)
            }
            out.toByteArray()
        } finally {
            bitmap.recycle()
        }

        if (pngBytes.isEmpty() || !VibeAndroidClipboardGuard.hasValidPngMagic(pngBytes)) {
            return mapOf("status" to "empty", "changeCount" to changeCount)
        }
        if (pngBytes.size > VibeAndroidClipboardGuard.MAX_PNG_BYTES) {
            return mapOf(
                "status" to "too_large",
                "format" to "png",
                "byteLength" to pngBytes.size,
                "changeCount" to changeCount,
            )
        }
        val digest = VibeAndroidClipboardGuard.sha256Hex(pngBytes)
        val base64 = Base64.encodeToString(pngBytes, Base64.NO_WRAP)
        return mapOf(
            "status" to "ok",
            "format" to "png",
            "base64" to base64,
            "digest" to digest,
            "byteLength" to pngBytes.size,
            "changeCount" to changeCount,
        )
    }

    private fun readBoundedBytes(
        resolver: android.content.ContentResolver,
        uri: Uri,
        maxBytes: Int,
    ): ByteArray? {
        resolver.openInputStream(uri)?.use { input ->
            val out = ByteArrayOutputStream()
            val buf = ByteArray(16 * 1024)
            var total = 0
            while (true) {
                val n = input.read(buf)
                if (n <= 0) break
                val remaining = maxBytes - total
                if (remaining <= 0) break
                val toWrite = minOf(n, remaining)
                out.write(buf, 0, toWrite)
                total += toWrite
                if (total >= maxBytes) break
            }
            return out.toByteArray()
        }
        return null
    }

    private fun writePngToLruCache(pngBytes: ByteArray, digest: String): File {
        val dir = File(activity.cacheDir, CLIPBOARD_CACHE_DIR)
        if (!dir.exists()) {
            dir.mkdirs()
        }
        val fileName = "clip_${digest.take(16)}.png"
        val target = File(dir, fileName)
        FileOutputStream(target).use { fos ->
            fos.write(pngBytes)
            fos.flush()
        }
        target.setLastModified(System.currentTimeMillis())
        pruneCacheLru(dir, keepFile = target)
        return target
    }

    private fun pruneCacheLru(dir: File, keepFile: File) {
        val files = dir.listFiles { f -> f.isFile && f.name.endsWith(".png") }
            ?.sortedByDescending { it.lastModified() }
            ?: return
        var keptCount = 0
        var keptBytes = 0L
        for (file in files) {
            val isPinned = file.name == keepFile.name
            val size = file.length().coerceAtLeast(0L)
            if (isPinned || (keptCount < MAX_CACHE_FILES && keptBytes + size <= MAX_CACHE_TOTAL_BYTES)) {
                keptCount++
                keptBytes += size
            } else {
                runCatching { file.delete() }
            }
        }
    }

    private fun extractMimeTypes(desc: ClipDescription?): List<String> {
        if (desc == null) return emptyList()
        val count = desc.mimeTypeCount
        if (count <= 0) return emptyList()
        val out = ArrayList<String>(count)
        for (i in 0 until count) {
            desc.getMimeType(i)?.let { out.add(it) }
        }
        return out
    }
}

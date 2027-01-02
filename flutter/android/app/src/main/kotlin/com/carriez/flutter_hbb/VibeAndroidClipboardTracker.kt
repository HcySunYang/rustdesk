package com.carriez.flutter_hbb

import java.security.MessageDigest

/**
 * Zero-prompt clipboard change counter backed by Android's
 * `ClipDescription.timestamp` (API 26+, below `minSdk = 28`).
 *
 * Solves two Android 10–16 pitfalls:
 * 1. Android 10+ suppresses `OnPrimaryClipChangedListener` while an app is not
 *    focused in the foreground. Observing `primaryClipDescription.timestamp` on
 *    every `peekClipboard` / `readClipboard` / `onWindowFocusChanged` advances
 *    `changeCount` immediately on resume without touching `primaryClip`
 *    (zero Android 12+ paste toast).
 * 2. `writeClipboard` synchronously advances `changeCount` right after
 *    `setPrimaryClip()`, returns that exact new value + SHA-256 digest, and
 *    deduplicates the subsequent asynchronous `OnPrimaryClipChangedListener`
 *    callback so Dart's `_lastRemoteWriteChangeCount` stays strictly aligned
 *    with `isRemoteWrite`.
 */
internal class VibeAndroidClipboardTracker(initialChangeCount: Int = 1) {

    data class Observation(
        val changeCount: Int,
        val isRemoteWrite: Boolean,
        val changed: Boolean,
    )

    private val lock = Any()
    private var changeCount: Int = initialChangeCount
    private var hasBaseline: Boolean = false
    private var lastObservedTimestamp: Long? = null
    private var lastRemoteWriteTimestamp: Long? = null
    private var lastRemoteWriteChangeCount: Int = -1
    private var lastRemoteWriteDigest: String? = null
    private var pendingRemoteWriteListenerDedup: Boolean = false

    val currentChangeCount: Int
        get() = synchronized(lock) { changeCount }

    fun isLastRemoteWriteDigest(digest: String?): Boolean = synchronized(lock) {
        !digest.isNullOrEmpty() && digest == lastRemoteWriteDigest
    }

    fun observe(
        timestamp: Long?,
        hasContent: Boolean,
        fromListener: Boolean,
        markedRemoteWrite: Boolean = false,
    ): Observation = synchronized(lock) {
        val validTs = timestamp?.takeIf { it > 0L }
        var changed = false

        if (!hasBaseline) {
            hasBaseline = true
            lastObservedTimestamp = validTs
            if (fromListener) {
                if (pendingRemoteWriteListenerDedup || markedRemoteWrite) {
                    pendingRemoteWriteListenerDedup = false
                } else {
                    changeCount += 1
                    changed = true
                }
            }
        } else if (validTs != null) {
            if (validTs != lastObservedTimestamp) {
                // Genuine clipboard update (including background copy on Android 10–16,
                // or transition from empty clipboard to first copied item).
                lastObservedTimestamp = validTs
                if ((pendingRemoteWriteListenerDedup && fromListener && validTs == lastRemoteWriteTimestamp) ||
                    (markedRemoteWrite && validTs == lastRemoteWriteTimestamp)
                ) {
                    pendingRemoteWriteListenerDedup = false
                } else {
                    pendingRemoteWriteListenerDedup = false
                    changeCount += 1
                    changed = true
                }
            } else if (fromListener) {
                if (pendingRemoteWriteListenerDedup) {
                    // Deduplicate async listener callback from our own writeClipboard().
                    pendingRemoteWriteListenerDedup = false
                } else if (hasContent) {
                    // Foreground rapid update within the same millisecond.
                    changeCount += 1
                    changed = true
                }
            }
        } else if (fromListener) {
            if (pendingRemoteWriteListenerDedup) {
                pendingRemoteWriteListenerDedup = false
            } else {
                changeCount += 1
                changed = true
            }
        }

        val isRemoteWrite = markedRemoteWrite ||
            (changeCount == lastRemoteWriteChangeCount) ||
            (validTs != null && validTs == lastRemoteWriteTimestamp)

        Observation(
            changeCount = changeCount,
            isRemoteWrite = isRemoteWrite,
            changed = changed,
        )
    }

    fun recordRemoteWrite(
        afterWriteTimestamp: Long?,
        digest: String? = null,
    ): Int = synchronized(lock) {
        val validTs = afterWriteTimestamp?.takeIf { it > 0L }
        hasBaseline = true
        changeCount += 1
        if (validTs != null) {
            lastObservedTimestamp = validTs
            lastRemoteWriteTimestamp = validTs
        } else {
            lastRemoteWriteTimestamp = null
        }
        lastRemoteWriteChangeCount = changeCount
        lastRemoteWriteDigest = digest
        pendingRemoteWriteListenerDedup = true
        changeCount
    }
}

/**
 * Pure MIME, PNG magic, SHA-256, and text-extraction guard for Android's sole
 * bidirectional clipboard bridge (`spec.md` §3.3).
 *
 * - Classifies `text` (`hasStrings`), `image` (`hasImages`), and
 *   `text/uri-list` (`hasURLs`) strictly from `ClipDescription` MIME metadata
 *   without ever accessing `primaryClip` during peek (zero paste toast).
 * - Guarantees image-only or URI/Intent-only clips are NEVER coerced into
 *   `content://...` text via `ClipData.Item.coerceToText()`.
 */
internal object VibeAndroidClipboardGuard {

    const val MAX_TEXT_BYTES = 4 * 1024 * 1024
    const val MAX_PNG_BYTES = 12 * 1024 * 1024
    const val MAX_PNG_BASE64_BYTES = 16 * 1024 * 1024

    private val PNG_MAGIC = byteArrayOf(
        0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A
    )

    data class PeekFlags(
        val hasStrings: Boolean,
        val hasImages: Boolean,
        val hasURLs: Boolean,
        val hasContent: Boolean,
    )

    fun isTextMimeType(mimeType: String?): Boolean {
        val normalized = mimeType?.trim()?.lowercase() ?: return false
        if (normalized == "text/uri-list") return false
        return normalized == "text/plain" ||
            normalized == "text/html" ||
            normalized.startsWith("text/")
    }

    fun isImageMimeType(mimeType: String?): Boolean {
        val normalized = mimeType?.trim()?.lowercase() ?: return false
        return normalized.startsWith("image/")
    }

    fun isUrlMimeType(mimeType: String?): Boolean {
        val normalized = mimeType?.trim()?.lowercase() ?: return false
        return normalized == "text/uri-list"
    }

    fun classifyPeek(mimeTypes: Collection<String>): PeekFlags {
        val hasStrings = mimeTypes.any { isTextMimeType(it) }
        val hasImages = mimeTypes.any { isImageMimeType(it) }
        val hasURLs = mimeTypes.any { isUrlMimeType(it) }
        return PeekFlags(
            hasStrings = hasStrings,
            hasImages = hasImages,
            hasURLs = hasURLs,
            hasContent = hasStrings || hasImages || hasURLs,
        )
    }

    fun extractPlainText(
        mimeTypes: Collection<String>,
        itemText: CharSequence?,
        itemHtmlText: String?,
        hasUri: Boolean,
        hasIntent: Boolean,
        coercedText: (() -> CharSequence?)? = null,
    ): String? {
        if (mimeTypes.none { isTextMimeType(it) }) {
            return null
        }
        if (!itemText.isNullOrEmpty()) {
            return itemText.toString()
        }
        if (hasUri || hasIntent) {
            return null
        }
        val coerced = coercedText?.invoke()?.toString()
        if (!coerced.isNullOrEmpty()) {
            return coerced
        }
        return itemHtmlText?.takeIf { it.isNotEmpty() }
    }

    fun isAllowedImageUriScheme(scheme: String?): Boolean {
        return scheme?.trim()?.equals("content", ignoreCase = true) == true
    }

    fun hasValidPngMagic(bytes: ByteArray): Boolean {
        if (bytes.size < PNG_MAGIC.size) return false
        for (i in PNG_MAGIC.indices) {
            if (bytes[i] != PNG_MAGIC[i]) return false
        }
        return true
    }

    fun sha256Hex(bytes: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
        val out = StringBuilder(digest.size * 2)
        for (b in digest) {
            val v = b.toInt() and 0xFF
            out.append(HEX_CHARS[v ushr 4])
            out.append(HEX_CHARS[v and 0x0F])
        }
        return out.toString()
    }

    private const val HEX_CHARS = "0123456789abcdef"
}

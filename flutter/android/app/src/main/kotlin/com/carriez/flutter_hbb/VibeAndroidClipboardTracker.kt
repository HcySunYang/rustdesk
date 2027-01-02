package com.carriez.flutter_hbb

/**
 * Zero-prompt clipboard change counter backed by Android's
 * `ClipDescription.timestamp` (API 26+, below `minSdk = 28`).
 *
 * Solves two Android 10–16 pitfalls:
 * 1. Android 10+ suppresses `OnPrimaryClipChangedListener` while an app is not
 *    focused in the foreground. Observing `primaryClipDescription.timestamp` on
 *    every `peekClipboard` / `readClipboard` advances `changeCount` immediately
 *    on resume without touching `primaryClip` (zero Android 12+ paste toast).
 * 2. `writeClipboard` synchronously advances `changeCount` right after
 *    `setPrimaryClip()`, returns that exact new value, and deduplicates the
 *    subsequent asynchronous `OnPrimaryClipChangedListener` callback so Dart's
 *    `_lastRemoteWriteChangeCount` stays strictly aligned with `isRemoteWrite`.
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
    private var pendingRemoteWriteListenerDedup: Boolean = false

    val currentChangeCount: Int
        get() = synchronized(lock) { changeCount }

    fun observe(
        timestamp: Long?,
        hasContent: Boolean,
        fromListener: Boolean,
    ): Observation = synchronized(lock) {
        val validTs = timestamp?.takeIf { it > 0L }
        var changed = false

        if (!hasBaseline) {
            hasBaseline = true
            lastObservedTimestamp = validTs
            if (fromListener) {
                if (pendingRemoteWriteListenerDedup) {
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
                if (pendingRemoteWriteListenerDedup && fromListener && validTs == lastRemoteWriteTimestamp) {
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

        val isRemoteWrite = (changeCount == lastRemoteWriteChangeCount) ||
            (validTs != null && validTs == lastRemoteWriteTimestamp)

        Observation(
            changeCount = changeCount,
            isRemoteWrite = isRemoteWrite,
            changed = changed,
        )
    }

    fun recordRemoteWrite(afterWriteTimestamp: Long?): Int = synchronized(lock) {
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
        pendingRemoteWriteListenerDedup = true
        changeCount
    }
}

/**
 * Pure MIME & text-extraction guard for Android clipboard reads in AND-2.
 *
 * AND-2 only bridges plain-text clipboard (`text/plain`, `text/html`, and other
 * `text/` subtypes). Image-only or URI/Intent-only clips (such as copying an
 * image from Chrome or Gallery, which sets an `image/` MIME type + a `content://`
 * URI with `item.text == null`) MUST NOT be advertised as readable content or
 * coerced via `ClipData.Item.coerceToText()`, which would stringify the
 * `content://` URI and overwrite the remote Mac's clipboard.
 */
internal object VibeAndroidClipboardGuard {

    data class PeekFlags(
        val hasStrings: Boolean,
        val hasImages: Boolean,
        val hasContent: Boolean,
    )

    fun isTextMimeType(mimeType: String?): Boolean {
        val normalized = mimeType?.trim()?.lowercase() ?: return false
        return normalized == "text/plain" ||
            normalized == "text/html" ||
            normalized.startsWith("text/")
    }

    fun classifyPeek(mimeTypes: Collection<String>): PeekFlags {
        val hasStrings = mimeTypes.any { isTextMimeType(it) }
        return PeekFlags(
            hasStrings = hasStrings,
            hasImages = false,
            hasContent = hasStrings,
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
}

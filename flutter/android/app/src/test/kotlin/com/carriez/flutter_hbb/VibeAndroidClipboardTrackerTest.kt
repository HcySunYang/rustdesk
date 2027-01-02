package com.carriez.flutter_hbb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class VibeAndroidClipboardTrackerTest {

    @Test
    fun backgroundCopyAdvancesChangeCountOnPeekWithoutListenerCallback() {
        val tracker = VibeAndroidClipboardTracker(initialChangeCount = 1)

        // Initial foreground peek establishes baseline timestamp.
        val first = tracker.observe(timestamp = 1_000L, hasContent = true, fromListener = false)
        assertEquals(1, first.changeCount)
        assertFalse(first.isRemoteWrite)

        // Repeated peek with identical timestamp stays stable.
        val same = tracker.observe(timestamp = 1_000L, hasContent = true, fromListener = false)
        assertEquals(1, same.changeCount)
        assertFalse(same.changed)

        // User switches to another app on Android 10–16, copies new text (no listener fired),
        // and resumes VibeRemote -> peekClipboard observes new ClipDescription.timestamp.
        val afterBgCopy = tracker.observe(timestamp = 2_500L, hasContent = true, fromListener = false)
        assertEquals(2, afterBgCopy.changeCount)
        assertTrue(afterBgCopy.changed)
        assertFalse(afterBgCopy.isRemoteWrite)
    }

    @Test
    fun emptyClipboardTransitioningToFirstBackgroundCopyAdvancesChangeCount() {
        val tracker = VibeAndroidClipboardTracker(initialChangeCount = 1)

        val empty = tracker.observe(timestamp = null, hasContent = false, fromListener = false)
        assertEquals(1, empty.changeCount)

        val afterFirstCopy = tracker.observe(timestamp = 5_000L, hasContent = true, fromListener = false)
        assertEquals(2, afterFirstCopy.changeCount)
        assertTrue(afterFirstCopy.changed)
        assertFalse(afterFirstCopy.isRemoteWrite)
    }

    @Test
    fun writeClipboardReturnsSynchronousChangeCountAndDeduplicatesAsyncListener() {
        val tracker = VibeAndroidClipboardTracker(initialChangeCount = 1)
        tracker.observe(timestamp = 1_000L, hasContent = true, fromListener = false)

        // Downlink Mac -> Android writeClipboard() synchronously advances & returns count=2.
        val writtenCount = tracker.recordRemoteWrite(afterWriteTimestamp = 3_000L)
        assertEquals(2, writtenCount)
        assertEquals(2, tracker.currentChangeCount)

        // Async OnPrimaryClipChangedListener arrives later for the same write -> deduplicated.
        val asyncEcho = tracker.observe(timestamp = 3_000L, hasContent = true, fromListener = true)
        assertEquals(2, asyncEcho.changeCount)
        assertTrue(asyncEcho.isRemoteWrite)
        assertFalse(asyncEcho.changed)

        // Subsequent peek still sees isRemoteWrite=true and count=2.
        val peekAfterWrite = tracker.observe(timestamp = 3_000L, hasContent = true, fromListener = false)
        assertEquals(2, peekAfterWrite.changeCount)
        assertTrue(peekAfterWrite.isRemoteWrite)

        // Subsequent user copy advances to 3 and clears isRemoteWrite.
        val userCopy = tracker.observe(timestamp = 4_000L, hasContent = true, fromListener = false)
        assertEquals(3, userCopy.changeCount)
        assertFalse(userCopy.isRemoteWrite)
        assertTrue(userCopy.changed)
    }

    @Test
    fun writeClipboardFallbackWhenSystemReturnsZeroOrNullTimestamp() {
        val tracker = VibeAndroidClipboardTracker(initialChangeCount = 1)
        tracker.observe(timestamp = null, hasContent = false, fromListener = false)

        val writtenCount = tracker.recordRemoteWrite(afterWriteTimestamp = 0L)
        assertEquals(2, writtenCount)

        // Async listener for that write is deduplicated once.
        val echo = tracker.observe(timestamp = 0L, hasContent = true, fromListener = true)
        assertEquals(2, echo.changeCount)
        assertTrue(echo.isRemoteWrite)

        // Next genuine foreground listener callback advances to 3.
        val next = tracker.observe(timestamp = 0L, hasContent = true, fromListener = true)
        assertEquals(3, next.changeCount)
        assertFalse(next.isRemoteWrite)
    }

    @Test
    fun imageOnlyContentUriClipAdvertisesImageWithoutCoercingToText() {
        val peek = VibeAndroidClipboardGuard.classifyPeek(listOf("image/png"))
        assertFalse(peek.hasStrings)
        assertTrue(peek.hasImages)
        assertFalse(peek.hasURLs)
        assertTrue(peek.hasContent)

        val extracted = VibeAndroidClipboardGuard.extractPlainText(
            mimeTypes = listOf("image/jpeg"),
            itemText = null,
            itemHtmlText = null,
            hasUri = true,
            hasIntent = false,
            coercedText = { throw AssertionError("must not coerce image-only content:// URI to text") },
        )
        assertNull(extracted)

        val uriListPeek = VibeAndroidClipboardGuard.classifyPeek(listOf("text/uri-list"))
        assertFalse(uriListPeek.hasStrings)
        assertFalse(uriListPeek.hasImages)
        assertTrue(uriListPeek.hasURLs)
        assertTrue(uriListPeek.hasContent)
    }

    @Test
    fun pngMagicAndSha256ValidationWorkDeterministically() {
        val validPng = byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x01)
        val jpegBytes = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0xE0.toByte(), 0x00, 0x10, 0x4A, 0x46)
        assertTrue(VibeAndroidClipboardGuard.hasValidPngMagic(validPng))
        assertFalse(VibeAndroidClipboardGuard.hasValidPngMagic(jpegBytes))
        assertFalse(VibeAndroidClipboardGuard.hasValidPngMagic(byteArrayOf(0x89.toByte(), 0x50)))

        val digest = VibeAndroidClipboardGuard.sha256Hex("hello".toByteArray(Charsets.UTF_8))
        assertEquals("2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824", digest)
    }

    @Test
    fun imageUriSchemeGuardAllowsOnlyContentUrisAndRejectsFileUris() {
        assertTrue(VibeAndroidClipboardGuard.isAllowedImageUriScheme("content"))
        assertTrue(VibeAndroidClipboardGuard.isAllowedImageUriScheme("CONTENT"))
        assertFalse(VibeAndroidClipboardGuard.isAllowedImageUriScheme("file"))
        assertFalse(VibeAndroidClipboardGuard.isAllowedImageUriScheme("FILE"))
        assertFalse(VibeAndroidClipboardGuard.isAllowedImageUriScheme("android.resource"))
        assertFalse(VibeAndroidClipboardGuard.isAllowedImageUriScheme("http"))
        assertFalse(VibeAndroidClipboardGuard.isAllowedImageUriScheme(""))
        assertFalse(VibeAndroidClipboardGuard.isAllowedImageUriScheme(null))
    }

    @Test
    fun textMimeWithContentUriOrIntentAndNoTextRefusesUriStringification() {
        val extractedUri = VibeAndroidClipboardGuard.extractPlainText(
            mimeTypes = listOf("text/plain", "image/png"),
            itemText = null,
            itemHtmlText = null,
            hasUri = true,
            hasIntent = false,
            coercedText = { throw AssertionError("must not coerce content:// URI to text") },
        )
        assertNull(extractedUri)

        val extractedIntent = VibeAndroidClipboardGuard.extractPlainText(
            mimeTypes = listOf("text/plain"),
            itemText = "",
            itemHtmlText = null,
            hasUri = false,
            hasIntent = true,
            coercedText = { throw AssertionError("must not coerce Intent to text") },
        )
        assertNull(extractedIntent)
    }

    @Test
    fun plainTextAndHtmlClipsClassifyAndExtractCleanly() {
        val peek = VibeAndroidClipboardGuard.classifyPeek(listOf("text/plain"))
        assertTrue(peek.hasStrings)
        assertFalse(peek.hasImages)
        assertTrue(peek.hasContent)

        val plain = VibeAndroidClipboardGuard.extractPlainText(
            mimeTypes = listOf("text/plain"),
            itemText = "hello macOS",
            itemHtmlText = null,
            hasUri = false,
            hasIntent = false,
            coercedText = { throw AssertionError("direct item.text should be returned without coerceToText") },
        )
        assertEquals("hello macOS", plain)

        val htmlCoerced = VibeAndroidClipboardGuard.extractPlainText(
            mimeTypes = listOf("text/html"),
            itemText = null,
            itemHtmlText = "<b>code</b>",
            hasUri = false,
            hasIntent = false,
            coercedText = { "code" },
        )
        assertEquals("code", htmlCoerced)
    }
}

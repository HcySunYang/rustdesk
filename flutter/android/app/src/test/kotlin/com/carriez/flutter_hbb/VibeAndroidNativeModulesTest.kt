package com.carriez.flutter_hbb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class VibeAndroidNativeModulesTest {

    // -------------------------------------------------------------------------
    // 1. Chrome Custom Tabs URL Allowlist
    // -------------------------------------------------------------------------

    @Test
    fun urlAllowlistAcceptsHttpsAndLoopbackPortForwardOnly() {
        assertNotNull(VibeAndroidUrlAllowlist.validate("https://example.com"))
        assertNotNull(VibeAndroidUrlAllowlist.validate("https://example.com:8443/app?a=1#top"))
        assertNotNull(VibeAndroidUrlAllowlist.validate("http://127.0.0.1:5173/"))
        assertNotNull(VibeAndroidUrlAllowlist.validate("http://127.0.0.1:3000/dashboard?tab=1"))
        assertTrue(VibeAndroidUrlAllowlist.isLoopbackPreview("http://127.0.0.1:5173/"))
        assertFalse(VibeAndroidUrlAllowlist.isLoopbackPreview("https://example.com"))
    }

    @Test
    fun urlAllowlistRejectsPlainHttpCredentialsAndDangerousSchemes() {
        val disallowed = listOf(
            "",
            "   ",
            "http://example.com",
            "http://192.168.1.10:3000/",
            "http://127.0.0.1/",
            "http://127.0.0.1:0/",
            "http://127.0.0.1:70000/",
            "http://localhost:3000/",
            "https://user:pass@example.com/",
            "http://user:pass@127.0.0.1:3000/",
            "javascript:alert(1)",
            "file:///etc/passwd",
            "data:text/html,<script>alert(1)</script>",
            "content://com.example/secret",
            "intent://scan/#Intent;end",
            "ftp://example.com/file",
            "https://evil.com/path with space",
        )
        for (raw in disallowed) {
            assertNull("Expected disallowed URL to be rejected: $raw", VibeAndroidUrlAllowlist.validate(raw))
        }
    }

    // -------------------------------------------------------------------------
    // 2. Network Path Evaluator & VPN/Tailscale Signature + Priority
    // -------------------------------------------------------------------------

    @Test
    fun networkPathEvaluatorDetectsSwitchVpnChangeAndPrioritizesNetworkOverWake() {
        val eval = VibeAndroidNetworkPathEvaluator()

        // Baseline observation does not emit.
        val wifi = VibeAndroidNetworkPathEvaluator.Snapshot(
            satisfied = true,
            interfaceType = "wifi",
            interfaceName = "wlan0",
            hasVpn = false,
            isMetered = false,
            networkHandle = 100L,
        )
        assertFalse(eval.onPathSnapshot(wifi))
        assertNull(eval.consumePending())

        // Identical snapshot does not emit.
        assertFalse(eval.onPathSnapshot(wifi))

        // Tailscale VPN attaches (tun0 + hasVpn=true) -> emits "network".
        val wifiVpn = wifi.copy(interfaceName = "tun0", hasVpn = true, networkHandle = 101L)
        assertTrue(eval.onPathSnapshot(wifiVpn))

        // Foreground wake arrives inside the same 400ms debounce window -> "network" wins!
        eval.onForegroundWake(backgroundDurationMs = 5_000L)
        val emitted = eval.consumePending()
        assertNotNull(emitted)
        assertEquals("network", emitted!!.reason)
        assertTrue(emitted.hasVpn)
        assertEquals(5_000L, emitted.backgroundDurationMs)

        // Drop followed by cellular recovery -> emits "network".
        eval.onNetworkLost()
        val cell = VibeAndroidNetworkPathEvaluator.Snapshot(
            satisfied = true,
            interfaceType = "cellular",
            interfaceName = "rmnet_data0",
            hasVpn = false,
            isMetered = true,
            networkHandle = 200L,
        )
        assertTrue(eval.onPathSnapshot(cell))
        val cellEmission = eval.consumePending()
        assertEquals("cellular", cellEmission?.interfaceType)
        assertEquals("network", cellEmission?.reason)
    }

    // -------------------------------------------------------------------------
    // 3. External Peripheral Classifier (Filters Virtual & Chassis Keys)
    // -------------------------------------------------------------------------

    @Test
    fun inputDeviceClassifierFiltersVirtualAndChassisDevices() {
        val virtualKb = VibeAndroidInputDeviceClassifier.DeviceDescriptor(
            id = -1,
            name = "Virtual",
            isVirtual = true,
            isExternal = false,
            sources = VibeAndroidInputDeviceClassifier.SOURCE_KEYBOARD,
            keyboardType = VibeAndroidInputDeviceClassifier.KEYBOARD_TYPE_ALPHABETIC,
        )
        val gpioKeys = VibeAndroidInputDeviceClassifier.DeviceDescriptor(
            id = 2,
            name = "gpio-keys",
            isVirtual = false,
            isExternal = true,
            sources = VibeAndroidInputDeviceClassifier.SOURCE_KEYBOARD,
            keyboardType = VibeAndroidInputDeviceClassifier.KEYBOARD_TYPE_ALPHABETIC,
        )
        val nonAlphaButtons = VibeAndroidInputDeviceClassifier.DeviceDescriptor(
            id = 3,
            name = "Headset Buttons",
            isVirtual = false,
            isExternal = true,
            sources = VibeAndroidInputDeviceClassifier.SOURCE_KEYBOARD,
            keyboardType = 1, // NON_ALPHABETIC
        )

        val none = VibeAndroidInputDeviceClassifier.classifyAll(
            listOf(virtualKb, gpioKeys, nonAlphaButtons)
        )
        assertFalse(none.hasExternalKeyboard)
        assertFalse(none.hasExternalMouse)

        val btKeyboard = VibeAndroidInputDeviceClassifier.DeviceDescriptor(
            id = 10,
            name = "Keychron K3 Pro",
            isVirtual = false,
            isExternal = true,
            sources = VibeAndroidInputDeviceClassifier.SOURCE_KEYBOARD,
            keyboardType = VibeAndroidInputDeviceClassifier.KEYBOARD_TYPE_ALPHABETIC,
        )
        val btMouse = VibeAndroidInputDeviceClassifier.DeviceDescriptor(
            id = 11,
            name = "MX Master 3S",
            isVirtual = false,
            isExternal = true,
            sources = VibeAndroidInputDeviceClassifier.SOURCE_MOUSE,
            keyboardType = 0,
        )

        val both = VibeAndroidInputDeviceClassifier.classifyAll(
            listOf(virtualKb, btKeyboard, btMouse)
        )
        assertTrue(both.hasExternalKeyboard)
        assertTrue(both.hasExternalMouse)
        assertEquals("Keychron K3 Pro", both.keyboardName)
        assertEquals("MX Master 3S", both.mouseName)
    }

    // -------------------------------------------------------------------------
    // 4. PiP Aspect Ratio Clamping & Lifecycle State Machine
    // -------------------------------------------------------------------------

    @Test
    fun pipAspectRatioClampsUltrawideAndNarrowDisplaysSafely() {
        // 32:9 ultrawide (3.555) -> clamped to <= 2.39
        val (uwW, uwH) = VibeAndroidPipMath.clampAspectRatio(5120, 1440)
        val uwRatio = uwW.toDouble() / uwH.toDouble()
        assertTrue("Expected <= 2.39, got $uwRatio", uwRatio <= 2.39)
        assertTrue("Expected >= 2.38, got $uwRatio", uwRatio >= 2.38)

        // Tall narrow phone (9:24 = 0.375) -> clamped to >= 0.41841004
        val (nW, nH) = VibeAndroidPipMath.clampAspectRatio(900, 2400)
        val nRatio = nW.toDouble() / nH.toDouble()
        assertTrue("Expected >= 0.41841004, got $nRatio", nRatio >= 0.41841004)
        assertTrue("Expected <= 0.42, got $nRatio", nRatio <= 0.42)

        // Standard 16:9 preserved accurately
        val (stdW, stdH) = VibeAndroidPipMath.clampAspectRatio(1920, 1080)
        assertEquals(1920, stdW)
        assertEquals(1080, stdH)

        // Invalid dimensions fall back safely to 16:9
        val (fbW, fbH) = VibeAndroidPipMath.clampAspectRatio(0, -10)
        assertEquals(16, fbW)
        assertEquals(9, fbH)
    }

    @Test
    fun pipStateTrackerDistinguishesFullscreenRestoreVsUserSwipeDismiss() {
        val tracker = VibeAndroidPipStateTracker()

        // Flow A: Enter PiP -> user taps expand -> onPipModeChanged(false) -> onResume()
        assertEquals(
            VibeAndroidPipStateTracker.Transition.ENTERED_PIP,
            tracker.onPictureInPictureModeChanged(true)
        )
        assertTrue(tracker.isInPip)
        assertEquals(
            VibeAndroidPipStateTracker.Transition.NONE,
            tracker.onPictureInPictureModeChanged(false)
        )
        assertEquals(
            VibeAndroidPipStateTracker.Transition.RESTORED_FULLSCREEN,
            tracker.onActivityResumed()
        )
        assertEquals(
            VibeAndroidPipStateTracker.Transition.NONE,
            tracker.onActivityStopped()
        )

        // Flow B (Reverse-order ROM): Enter PiP -> onPipModeChanged(false) -> onStop()
        tracker.onActivityStarted()
        assertEquals(
            VibeAndroidPipStateTracker.Transition.ENTERED_PIP,
            tracker.onPictureInPictureModeChanged(true)
        )
        assertEquals(
            VibeAndroidPipStateTracker.Transition.NONE,
            tracker.onPictureInPictureModeChanged(false)
        )
        assertEquals(
            VibeAndroidPipStateTracker.Transition.USER_DISMISSED_PIP,
            tracker.onActivityStopped()
        )

        // Flow C (Standard Android API 28–36 dismissal): Enter PiP -> onStop() -> onPipModeChanged(false)
        tracker.onActivityStarted()
        assertEquals(
            VibeAndroidPipStateTracker.Transition.ENTERED_PIP,
            tracker.onPictureInPictureModeChanged(true)
        )
        assertEquals(
            VibeAndroidPipStateTracker.Transition.NONE,
            tracker.onActivityStopped()
        )
        assertEquals(
            VibeAndroidPipStateTracker.Transition.USER_DISMISSED_PIP,
            tracker.onPictureInPictureModeChanged(false)
        )
        // Reopening app later must NOT falsely emit RESTORED_FULLSCREEN
        tracker.onActivityStarted()
        assertEquals(
            VibeAndroidPipStateTracker.Transition.NONE,
            tracker.onActivityResumed()
        )

        // Flow D (Screen-off while in PiP -> screen-on -> user expands PiP): zero false dismissal
        assertEquals(
            VibeAndroidPipStateTracker.Transition.ENTERED_PIP,
            tracker.onPictureInPictureModeChanged(true)
        )
        assertEquals(
            VibeAndroidPipStateTracker.Transition.NONE,
            tracker.onActivityStopped() // screen turned off while PiP stays active
        )
        tracker.onActivityStarted() // screen wakes up -> clears isStopped
        assertEquals(
            VibeAndroidPipStateTracker.Transition.NONE,
            tracker.onPictureInPictureModeChanged(false)
        )
        assertEquals(
            VibeAndroidPipStateTracker.Transition.RESTORED_FULLSCREEN,
            tracker.onActivityResumed()
        )
    }

    @Test
    fun capturedButtonDifferDeduplicatesDownButtonPressAndSupportsChords() {
        val differ = VibeAndroidCapturedButtonDiffer()

        // ACTION_DOWN(PRIMARY) -> emits single "left" down
        assertEquals(
            listOf(VibeAndroidCapturedButtonDiffer.Transition("left", true)),
            differ.update(VibeAndroidCapturedButtonDiffer.BUTTON_PRIMARY)
        )
        // Immediately followed by ACTION_BUTTON_PRESS(PRIMARY) with same buttonState -> deduplicated!
        assertTrue(differ.update(VibeAndroidCapturedButtonDiffer.BUTTON_PRIMARY).isEmpty())

        // Chord: press SECONDARY while PRIMARY remains held -> emits only "right" down
        val bothMask = VibeAndroidCapturedButtonDiffer.BUTTON_PRIMARY or
            VibeAndroidCapturedButtonDiffer.BUTTON_SECONDARY
        assertEquals(
            listOf(VibeAndroidCapturedButtonDiffer.Transition("right", true)),
            differ.update(bothMask)
        )

        // Release PRIMARY while SECONDARY stays held -> emits only "left" up
        assertEquals(
            listOf(VibeAndroidCapturedButtonDiffer.Transition("left", false)),
            differ.update(VibeAndroidCapturedButtonDiffer.BUTTON_SECONDARY)
        )

        // ACTION_BUTTON_RELEASE(SECONDARY) -> emits "right" up
        assertEquals(
            listOf(VibeAndroidCapturedButtonDiffer.Transition("right", false)),
            differ.update(0)
        )
        // Immediately followed by ACTION_UP(0) -> deduplicated!
        assertTrue(differ.update(0).isEmpty())

        // releaseAllHeld() emits up transitions for every held button on capture drop
        differ.update(
            VibeAndroidCapturedButtonDiffer.BUTTON_PRIMARY or
                VibeAndroidCapturedButtonDiffer.BUTTON_TERTIARY
        )
        assertEquals(
            listOf(
                VibeAndroidCapturedButtonDiffer.Transition("left", false),
                VibeAndroidCapturedButtonDiffer.Transition("wheel", false),
            ),
            differ.releaseAllHeld()
        )
        assertTrue(differ.releaseAllHeld().isEmpty())

        // Reset clears held state cleanly
        differ.update(VibeAndroidCapturedButtonDiffer.BUTTON_BACK)
        differ.reset()
        assertEquals(
            listOf(VibeAndroidCapturedButtonDiffer.Transition("back", true)),
            differ.update(VibeAndroidCapturedButtonDiffer.BUTTON_BACK)
        )
    }

    @Test
    fun capturedTouchpadTrackerConvertsAbsoluteSensorCoordsToSignedRelativeDeltas() {
        val tracker = VibeAndroidCapturedTouchpadTracker()

        // Finger touches down at high absolute sensor coordinates (1200, 800) -> establishes baseline, zero jump
        tracker.onGestureReset(
            listOf(VibeAndroidCapturedTouchpadTracker.PointerSample(id = 0, x = 1200.0, y = 800.0))
        )

        // Move LEFT and UP to (1185, 790) -> exact negative relative delta (-15, -10), never positive runaway!
        val leftUp = tracker.onMoveSample(
            listOf(VibeAndroidCapturedTouchpadTracker.PointerSample(id = 0, x = 1185.0, y = 790.0))
        ) as VibeAndroidCapturedTouchpadTracker.Output.Move
        assertEquals(-15.0, leftUp.dx, 0.001)
        assertEquals(-10.0, leftUp.dy, 0.001)

        // Move RIGHT and DOWN to (1205, 810) -> (+20, +20)
        val rightDown = tracker.onMoveSample(
            listOf(VibeAndroidCapturedTouchpadTracker.PointerSample(id = 0, x = 1205.0, y = 810.0))
        ) as VibeAndroidCapturedTouchpadTracker.Output.Move
        assertEquals(20.0, rightDown.dx, 0.001)
        assertEquals(20.0, rightDown.dy, 0.001)

        // Lift finger and touch down at a far corner (100, 50) -> zero jump on re-anchor
        tracker.onGestureReset(emptyList())
        tracker.onGestureReset(
            listOf(VibeAndroidCapturedTouchpadTracker.PointerSample(id = 1, x = 100.0, y = 50.0))
        )
        val afterRetouch = tracker.onMoveSample(
            listOf(VibeAndroidCapturedTouchpadTracker.PointerSample(id = 1, x = 95.0, y = 50.0))
        ) as VibeAndroidCapturedTouchpadTracker.Output.Move
        assertEquals(-5.0, afterRetouch.dx, 0.001)
        assertEquals(0.0, afterRetouch.dy, 0.001)

        // Two-finger vertical drag -> emits Scroll without cursor jump
        tracker.onGestureReset(
            listOf(
                VibeAndroidCapturedTouchpadTracker.PointerSample(id = 1, x = 300.0, y = 400.0),
                VibeAndroidCapturedTouchpadTracker.PointerSample(id = 2, x = 400.0, y = 400.0),
            )
        )
        val scroll = tracker.onMoveSample(
            listOf(
                VibeAndroidCapturedTouchpadTracker.PointerSample(id = 1, x = 300.0, y = 352.0),
                VibeAndroidCapturedTouchpadTracker.PointerSample(id = 2, x = 400.0, y = 352.0),
            )
        ) as VibeAndroidCapturedTouchpadTracker.Output.Scroll
        assertEquals(0.0, scroll.scrollX, 0.001)
        assertEquals(1.0, scroll.scrollY, 0.001)
    }

    // -------------------------------------------------------------------------
    // 5. Display 120Hz Mode Selector & 200dp Gesture Exclusion Policy
    // -------------------------------------------------------------------------

    @Test
    fun displayModeSelectorPicksHighestRefreshRateAtCurrentResolution() {
        val modes = listOf(
            VibeAndroidDisplayModeSelector.ModeCandidate(1, 1080, 2400, 60f),
            VibeAndroidDisplayModeSelector.ModeCandidate(2, 1080, 2400, 120f),
            VibeAndroidDisplayModeSelector.ModeCandidate(3, 1440, 3200, 144f),
        )
        assertEquals(
            2,
            VibeAndroidDisplayModeSelector.selectHighestRefreshModeId(1080, 2400, modes)
        )
    }

    @Test
    fun gestureExclusionRespectsAndroid200dpPerEdgeBudget() {
        val density = 3.0f // 200dp = 600px
        val rects = VibeAndroidGestureExclusionPolicy.computeEdgeRects(
            viewWidthPx = 1080,
            viewHeightPx = 2400,
            density = density,
            topRatio = 0.0,
            bottomRatio = 1.0,
        )
        assertEquals(2, rects.size)
        for (rect in rects) {
            val heightPx = rect.bottom - rect.top
            assertTrue("Height $heightPx must not exceed 200dp (600px)", heightPx <= 600)
        }
        assertEquals(0, rects[0].left)
        assertEquals(1080, rects[1].right)
    }
}

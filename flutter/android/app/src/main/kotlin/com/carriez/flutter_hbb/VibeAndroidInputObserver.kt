package com.carriez.flutter_hbb

import android.app.Activity
import android.content.Context
import android.hardware.input.InputManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.InputDevice
import android.view.MotionEvent
import android.view.PointerIcon
import android.view.View
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterView

/**
 * Pure JVM hardware peripheral classifier (`spec.md` §3.3).
 *
 * Strictly filters out Android virtual devices (`isVirtual`, `id <= 0`) and
 * built-in chassis keys (volume/power/fingerprint) so only genuine external
 * alphabetic keyboards and external pointing devices (Bluetooth/USB mice &
 * trackpads) trigger peripheral passthrough and `PointerCapture`.
 */
internal object VibeAndroidInputDeviceClassifier {

    const val SOURCE_KEYBOARD = 0x00000101
    const val SOURCE_MOUSE = 0x00002002
    const val SOURCE_MOUSE_RELATIVE = 0x00020004
    const val SOURCE_TOUCHPAD = 0x00100008
    const val KEYBOARD_TYPE_ALPHABETIC = 2

    data class DeviceDescriptor(
        val id: Int,
        val name: String,
        val isVirtual: Boolean,
        val isExternal: Boolean,
        val sources: Int,
        val keyboardType: Int,
    )

    data class PeripheralSnapshot(
        val hasExternalKeyboard: Boolean,
        val hasExternalMouse: Boolean,
        val keyboardName: String,
        val mouseName: String,
    ) {
        fun toEventMap(): Map<String, Any> = mapOf(
            "type" to "inputPeripheralsChanged",
            "hasExternalKeyboard" to hasExternalKeyboard,
            "hasExternalMouse" to hasExternalMouse,
            "keyboardName" to keyboardName,
            "mouseName" to mouseName,
        )
    }

    private val IGNORED_VIRTUAL_NAME_TOKENS = listOf(
        "virtual",
        "uinput",
        "gpio-keys",
        "qpnp_pon",
        "pmic8xxx",
        "fingerprint",
        "headset",
        "earphone",
        "avr",
        "hdmi",
    )

    fun isRealExternalKeyboard(device: DeviceDescriptor): Boolean {
        if (device.id <= 0 || device.isVirtual) return false
        if ((device.sources and SOURCE_KEYBOARD) != SOURCE_KEYBOARD) return false
        if (device.keyboardType != KEYBOARD_TYPE_ALPHABETIC) return false
        if (!device.isExternal) return false
        val lower = device.name.trim().lowercase()
        if (IGNORED_VIRTUAL_NAME_TOKENS.any { lower.contains(it) }) return false
        return true
    }

    fun isRealExternalMouse(device: DeviceDescriptor): Boolean {
        if (device.id <= 0 || device.isVirtual) return false
        val hasMouseSource =
            (device.sources and SOURCE_MOUSE) == SOURCE_MOUSE ||
            (device.sources and SOURCE_MOUSE_RELATIVE) == SOURCE_MOUSE_RELATIVE ||
            (device.sources and SOURCE_TOUCHPAD) == SOURCE_TOUCHPAD
        if (!hasMouseSource) return false
        if (!device.isExternal) return false
        val lower = device.name.trim().lowercase()
        if (IGNORED_VIRTUAL_NAME_TOKENS.any { lower.contains(it) }) return false
        return true
    }

    fun classifyAll(devices: Iterable<DeviceDescriptor>): PeripheralSnapshot {
        var hasKeyboard = false
        var hasMouse = false
        var keyboardName = ""
        var mouseName = ""

        for (device in devices) {
            if (!hasKeyboard && isRealExternalKeyboard(device)) {
                hasKeyboard = true
                keyboardName = sanitizeVendorName(device.name)
            }
            if (!hasMouse && isRealExternalMouse(device)) {
                hasMouse = true
                mouseName = sanitizeVendorName(device.name)
            }
            if (hasKeyboard && hasMouse) break
        }

        return PeripheralSnapshot(
            hasExternalKeyboard = hasKeyboard,
            hasExternalMouse = hasMouse,
            keyboardName = keyboardName,
            mouseName = mouseName,
        )
    }

    fun sanitizeVendorName(raw: String?): String {
        val trimmed = raw?.trim().orEmpty()
        return if (trimmed.length <= 48) trimmed else trimmed.substring(0, 48)
    }
}

/**
 * Pure JVM bitmask differ for Android `OnCapturedPointerListener` button state.
 *
 * Android emits both `ACTION_DOWN` + `ACTION_BUTTON_PRESS` on click (and
 * `ACTION_BUTTON_RELEASE` + `ACTION_UP` on release) with identical `buttonState`
 * bits. Diffing `buttonState` bit-by-bit against the last observed mask ensures
 * every physical button press and release emits strictly once, including
 * multi-button chords and button changes arriving on `ACTION_MOVE`.
 */
internal class VibeAndroidCapturedButtonDiffer {
    companion object {
        const val BUTTON_PRIMARY = 1 shl 0
        const val BUTTON_SECONDARY = 1 shl 1
        const val BUTTON_TERTIARY = 1 shl 2
        const val BUTTON_BACK = 1 shl 3
        const val BUTTON_FORWARD = 1 shl 4

        private val TRACKED_BUTTONS = listOf(
            BUTTON_PRIMARY to "left",
            BUTTON_SECONDARY to "right",
            BUTTON_TERTIARY to "wheel",
            BUTTON_BACK to "back",
            BUTTON_FORWARD to "forward",
        )
    }

    data class Transition(
        val button: String,
        val pressed: Boolean,
    )

    private var lastState: Int = 0

    fun update(newButtonState: Int): List<Transition> {
        val changed = newButtonState xor lastState
        if (changed == 0) return emptyList()
        val out = ArrayList<Transition>(2)
        for ((bit, name) in TRACKED_BUTTONS) {
            if ((changed and bit) != 0) {
                out.add(Transition(button = name, pressed = (newButtonState and bit) != 0))
            }
        }
        lastState = newButtonState
        return out
    }

    fun releaseAllHeld(): List<Transition> = update(0)

    fun reset() {
        lastState = 0
    }
}

/**
 * Pure JVM tracker converting captured Android `SOURCE_TOUCHPAD` absolute
 * sensor coordinates (`0..sensorMax`) into signed relative cursor deltas
 * (`Move`) for 1-finger movement and (`Scroll`) for 2-finger scrolling.
 *
 * Under Android `OnCapturedPointerListener`, only `SOURCE_MOUSE_RELATIVE`
 * delivers relative `(dx, dy)`; `SOURCE_TOUCHPAD` (e.g. tablet keyboard folios
 * & Bluetooth touchpads) delivers absolute coordinates that would slam the
 * remote cursor into the bottom-right corner if summed directly as deltas.
 */
internal class VibeAndroidCapturedTouchpadTracker {
    sealed class Output {
        data class Move(val dx: Double, val dy: Double) : Output()
        data class Scroll(val scrollX: Double, val scrollY: Double) : Output()
    }

    data class PointerSample(
        val id: Int,
        val x: Double,
        val y: Double,
    )

    companion object {
        // Normalize raw touchpad sensor pixels into comfortable wheel detent ticks.
        private const val SCROLL_PIXELS_PER_NOTCH = 48.0
    }

    private val lastPositions = HashMap<Int, Pair<Double, Double>>(4)
    private var lastPointerCount = 0

    fun onGestureReset(activePointers: List<PointerSample>) {
        lastPositions.clear()
        for (p in activePointers) {
            lastPositions[p.id] = p.x to p.y
        }
        lastPointerCount = activePointers.size
    }

    /**
     * Processes one chronological sample frame from a `SOURCE_TOUCHPAD`
     * `ACTION_MOVE` event (called for each historical sample and then the
     * current sample). Returns `null` when establishing or resetting baselines.
     */
    fun onMoveSample(activePointers: List<PointerSample>): Output? {
        val count = activePointers.size
        if (count == 0) {
            reset()
            return null
        }

        // Finger-count transition (e.g. 1 -> 2 fingers): re-anchor baselines with zero jump.
        if (count != lastPointerCount) {
            onGestureReset(activePointers)
            return null
        }

        if (count == 1) {
            val p = activePointers[0]
            val prev = lastPositions[p.id]
            lastPositions[p.id] = p.x to p.y
            if (prev == null) return null
            val dx = p.x - prev.first
            val dy = p.y - prev.second
            if (dx == 0.0 && dy == 0.0) return null
            return Output.Move(dx = dx, dy = dy)
        }

        if (count == 2) {
            var sumDx = 0.0
            var sumDy = 0.0
            var matched = 0
            for (p in activePointers) {
                val prev = lastPositions[p.id]
                lastPositions[p.id] = p.x to p.y
                if (prev != null) {
                    sumDx += (p.x - prev.first)
                    sumDy += (p.y - prev.second)
                    matched++
                }
            }
            if (matched != 2) return null
            val avgDx = sumDx / 2.0
            val avgDy = sumDy / 2.0
            if (avgDx == 0.0 && avgDy == 0.0) return null
            return Output.Scroll(
                scrollX = avgDx / SCROLL_PIXELS_PER_NOTCH,
                scrollY = -avgDy / SCROLL_PIXELS_PER_NOTCH,
            )
        }

        // 3+ fingers: keep baselines fresh without emitting cursor jumps.
        onGestureReset(activePointers)
        return null
    }

    fun reset() {
        lastPositions.clear()
        lastPointerCount = 0
    }
}

/**
 * Android external peripheral & `PointerCapture` bridge (`spec.md` §3.3).
 *
 * - Monitors `InputManager` connect/disconnect events and emits deduplicated
 *   `inputPeripheralsChanged` snapshots over `viberemote/android_events`.
 * - Supports `setPointerCapture(enabled)` using Android's `View.requestPointerCapture()`
 *   (API 26+) + `PointerIcon.TYPE_NULL` (hides local Android cursor) to stream raw
 *   relative mouse deltas (`dx`, `dy`), scroll axes, and full mouse buttons to Flutter.
 * - Automatically releases capture on focus loss, pause, PiP entry, or mouse disconnect.
 */
internal class VibeAndroidInputObserver(
    private val activity: Activity,
    private val onEmitEvent: (Map<String, Any?>) -> Unit,
) : InputManager.InputDeviceListener {

    companion object {
        private const val TAG = "VibeAndroidInput"
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val inputManager: InputManager? =
        activity.applicationContext.getSystemService(Context.INPUT_SERVICE) as? InputManager

    private var registered = false
    private var lastSnapshot: VibeAndroidInputDeviceClassifier.PeripheralSnapshot? = null
    private var pointerCaptureDesired = false
    private var pointerCaptureAttachedView: View? = null
    private val capturedButtonDiffer = VibeAndroidCapturedButtonDiffer()
    private val capturedTouchpadTracker = VibeAndroidCapturedTouchpadTracker()

    private val capturedPointerListener = View.OnCapturedPointerListener { _, event ->
        handleCapturedMotionEvent(event)
    }

    fun start() {
        if (registered) return
        try {
            inputManager?.registerInputDeviceListener(this, mainHandler)
            registered = true
            emitCurrentSnapshot(force = true)
        } catch (e: Exception) {
            Log.w(TAG, "Failed to register InputDeviceListener: ${e.message}")
        }
    }

    fun stop() {
        setPointerCapture(false)
        if (registered) {
            try {
                inputManager?.unregisterInputDeviceListener(this)
            } catch (_: Exception) {
            }
            registered = false
        }
        lastSnapshot = null
    }

    fun currentSnapshotMap(): Map<String, Any> {
        return computeSnapshot().toEventMap()
    }

    fun setPointerCapture(enabled: Boolean): Boolean {
        pointerCaptureDesired = enabled
        val targetView = resolveTargetView()
        if (!enabled) {
            releasePointerCaptureInternal(targetView)
            return true
        }
        if (targetView == null) return false
        val snap = computeSnapshot()
        if (!snap.hasExternalMouse) {
            releasePointerCaptureInternal(targetView)
            return false
        }
        return applyPointerCaptureInternal(targetView)
    }

    fun onWindowFocusChanged(hasFocus: Boolean) {
        val targetView = resolveTargetView()
        if (!hasFocus) {
            releasePointerCaptureInternal(targetView)
            return
        }
        if (pointerCaptureDesired && targetView != null && computeSnapshot().hasExternalMouse) {
            targetView.post {
                if (pointerCaptureDesired && activity.hasWindowFocus()) {
                    applyPointerCaptureInternal(targetView)
                }
            }
        }
    }

    fun onActivityPausedOrPip() {
        releasePointerCaptureInternal(resolveTargetView())
    }

    override fun onInputDeviceAdded(deviceId: Int) {
        emitCurrentSnapshot(force = false)
    }

    override fun onInputDeviceRemoved(deviceId: Int) {
        val snap = emitCurrentSnapshot(force = false)
        if (!snap.hasExternalMouse && pointerCaptureDesired) {
            releasePointerCaptureInternal(resolveTargetView())
        }
    }

    override fun onInputDeviceChanged(deviceId: Int) {
        emitCurrentSnapshot(force = false)
    }

    private fun computeSnapshot(): VibeAndroidInputDeviceClassifier.PeripheralSnapshot {
        val im = inputManager ?: return VibeAndroidInputDeviceClassifier.PeripheralSnapshot(
            hasExternalKeyboard = false,
            hasExternalMouse = false,
            keyboardName = "",
            mouseName = "",
        )
        val ids = runCatching { im.inputDeviceIds }.getOrNull() ?: IntArray(0)
        val descriptors = ArrayList<VibeAndroidInputDeviceClassifier.DeviceDescriptor>(ids.size)
        for (id in ids) {
            val dev = runCatching { im.getInputDevice(id) }.getOrNull() ?: continue
            val external = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                dev.isExternal
            } else {
                !dev.isVirtual && dev.id > 0
            }
            descriptors.add(
                VibeAndroidInputDeviceClassifier.DeviceDescriptor(
                    id = dev.id,
                    name = dev.name.orEmpty(),
                    isVirtual = dev.isVirtual,
                    isExternal = external,
                    sources = dev.sources,
                    keyboardType = dev.keyboardType,
                )
            )
        }
        return VibeAndroidInputDeviceClassifier.classifyAll(descriptors)
    }

    private fun emitCurrentSnapshot(force: Boolean): VibeAndroidInputDeviceClassifier.PeripheralSnapshot {
        val snap = computeSnapshot()
        if (force || snap != lastSnapshot) {
            lastSnapshot = snap
            onEmitEvent(snap.toEventMap())
        }
        return snap
    }

    private fun resolveTargetView(): View? {
        return activity.findViewById<FlutterView>(FlutterActivity.FLUTTER_VIEW_ID)
            ?: activity.window?.decorView
    }

    private fun applyPointerCaptureInternal(view: View): Boolean {
        return try {
            view.isFocusable = true
            view.isFocusableInTouchMode = true
            view.requestFocus()
            view.pointerIcon = PointerIcon.getSystemIcon(activity, PointerIcon.TYPE_NULL)
            view.setOnCapturedPointerListener(capturedPointerListener)
            pointerCaptureAttachedView = view
            capturedButtonDiffer.reset()
            capturedTouchpadTracker.reset()
            view.requestPointerCapture()
            onEmitEvent(mapOf("type" to "pointerCaptureChanged", "captured" to true))
            true
        } catch (e: Exception) {
            Log.w(TAG, "requestPointerCapture failed: ${e.message}")
            false
        }
    }

    private fun releasePointerCaptureInternal(view: View?) {
        // Release any physically held buttons before dropping capture so a focus
        // loss or modal sheet opening mid-drag never leaves stuck remote buttons.
        emitButtonTransitions(0)
        val target = view ?: pointerCaptureAttachedView
        if (target != null) {
            runCatching {
                if (target.hasPointerCapture()) {
                    target.releasePointerCapture()
                }
            }
            runCatching { target.setOnCapturedPointerListener(null) }
            runCatching {
                target.pointerIcon = PointerIcon.getSystemIcon(activity, PointerIcon.TYPE_ARROW)
            }
        }
        val wasAttached = pointerCaptureAttachedView != null
        pointerCaptureAttachedView = null
        capturedButtonDiffer.reset()
        capturedTouchpadTracker.reset()
        if (wasAttached) {
            onEmitEvent(mapOf("type" to "pointerCaptureChanged", "captured" to false))
        }
    }

    private fun emitButtonTransitions(buttonState: Int) {
        for (transition in capturedButtonDiffer.update(buttonState)) {
            onEmitEvent(
                mapOf(
                    "type" to "capturedPointer",
                    "event" to if (transition.pressed) "down" else "up",
                    "button" to transition.button,
                )
            )
        }
    }

    private fun handleCapturedMotionEvent(event: MotionEvent): Boolean {
        // Captured SOURCE_TOUCHPAD (e.g. tablet keyboard folios & external touchpads)
        // delivers absolute sensor coordinates rather than relative deltas; route through
        // VibeAndroidCapturedTouchpadTracker so coordinates are diffed safely.
        val isAbsoluteTouchpad =
            event.isFromSource(InputDevice.SOURCE_TOUCHPAD) &&
                !event.isFromSource(InputDevice.SOURCE_MOUSE_RELATIVE)
        if (isAbsoluteTouchpad) {
            return handleCapturedTouchpadEvent(event)
        }

        when (event.actionMasked) {
            MotionEvent.ACTION_MOVE,
            MotionEvent.ACTION_HOVER_MOVE -> {
                // Accumulate all VSync-batched historical relative samples (125Hz–1000Hz mice)
                // together with the current sample so zero pointer movement is ever lost.
                var dx = 0.0
                var dy = 0.0
                val historySize = event.historySize
                for (i in 0 until historySize) {
                    dx += event.getHistoricalX(i).toDouble()
                    dy += event.getHistoricalY(i).toDouble()
                }
                dx += event.x.toDouble()
                dy += event.y.toDouble()
                if (dx != 0.0 || dy != 0.0) {
                    onEmitEvent(
                        mapOf(
                            "type" to "capturedPointer",
                            "event" to "move",
                            "dx" to dx,
                            "dy" to dy,
                            "buttons" to event.buttonState,
                        )
                    )
                }
                emitButtonTransitions(event.buttonState)
                return true
            }
            MotionEvent.ACTION_SCROLL -> {
                val vScroll = event.getAxisValue(MotionEvent.AXIS_VSCROLL).toDouble()
                val hScroll = event.getAxisValue(MotionEvent.AXIS_HSCROLL).toDouble()
                if (vScroll != 0.0 || hScroll != 0.0) {
                    onEmitEvent(
                        mapOf(
                            "type" to "capturedPointer",
                            "event" to "scroll",
                            "scrollX" to hScroll,
                            "scrollY" to vScroll,
                        )
                    )
                }
                return true
            }
            MotionEvent.ACTION_BUTTON_PRESS,
            MotionEvent.ACTION_DOWN,
            MotionEvent.ACTION_BUTTON_RELEASE,
            MotionEvent.ACTION_UP -> {
                emitButtonTransitions(event.buttonState)
                return true
            }
            else -> return false
        }
    }

    private fun handleCapturedTouchpadEvent(event: MotionEvent): Boolean {
        fun snapshotCurrentPointers(excludeIndex: Int = -1): List<VibeAndroidCapturedTouchpadTracker.PointerSample> {
            val count = event.pointerCount
            val out = ArrayList<VibeAndroidCapturedTouchpadTracker.PointerSample>(count)
            for (idx in 0 until count) {
                if (idx == excludeIndex) continue
                out.add(
                    VibeAndroidCapturedTouchpadTracker.PointerSample(
                        id = event.getPointerId(idx),
                        x = event.getX(idx).toDouble(),
                        y = event.getY(idx).toDouble(),
                    )
                )
            }
            return out
        }

        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN,
            MotionEvent.ACTION_POINTER_DOWN -> {
                capturedTouchpadTracker.onGestureReset(snapshotCurrentPointers())
                emitButtonTransitions(event.buttonState)
                return true
            }
            MotionEvent.ACTION_UP,
            MotionEvent.ACTION_POINTER_UP -> {
                capturedTouchpadTracker.onGestureReset(
                    snapshotCurrentPointers(excludeIndex = event.actionIndex)
                )
                emitButtonTransitions(event.buttonState)
                return true
            }
            MotionEvent.ACTION_CANCEL -> {
                capturedTouchpadTracker.reset()
                emitButtonTransitions(0)
                return true
            }
            MotionEvent.ACTION_BUTTON_PRESS,
            MotionEvent.ACTION_BUTTON_RELEASE -> {
                emitButtonTransitions(event.buttonState)
                return true
            }
            MotionEvent.ACTION_MOVE,
            MotionEvent.ACTION_HOVER_MOVE -> {
                var moveDx = 0.0
                var moveDy = 0.0
                var scrollX = 0.0
                var scrollY = 0.0

                val count = event.pointerCount
                val historySize = event.historySize
                for (h in 0 until historySize) {
                    val samples = ArrayList<VibeAndroidCapturedTouchpadTracker.PointerSample>(count)
                    for (idx in 0 until count) {
                        samples.add(
                            VibeAndroidCapturedTouchpadTracker.PointerSample(
                                id = event.getPointerId(idx),
                                x = event.getHistoricalX(idx, h).toDouble(),
                                y = event.getHistoricalY(idx, h).toDouble(),
                            )
                        )
                    }
                    when (val out = capturedTouchpadTracker.onMoveSample(samples)) {
                        is VibeAndroidCapturedTouchpadTracker.Output.Move -> {
                            moveDx += out.dx
                            moveDy += out.dy
                        }
                        is VibeAndroidCapturedTouchpadTracker.Output.Scroll -> {
                            scrollX += out.scrollX
                            scrollY += out.scrollY
                        }
                        null -> {}
                    }
                }
                when (val out = capturedTouchpadTracker.onMoveSample(snapshotCurrentPointers())) {
                    is VibeAndroidCapturedTouchpadTracker.Output.Move -> {
                        moveDx += out.dx
                        moveDy += out.dy
                    }
                    is VibeAndroidCapturedTouchpadTracker.Output.Scroll -> {
                        scrollX += out.scrollX
                        scrollY += out.scrollY
                    }
                    null -> {}
                }

                if (moveDx != 0.0 || moveDy != 0.0) {
                    onEmitEvent(
                        mapOf(
                            "type" to "capturedPointer",
                            "event" to "move",
                            "dx" to moveDx,
                            "dy" to moveDy,
                            "buttons" to event.buttonState,
                        )
                    )
                }
                if (scrollX != 0.0 || scrollY != 0.0) {
                    onEmitEvent(
                        mapOf(
                            "type" to "capturedPointer",
                            "event" to "scroll",
                            "scrollX" to scrollX,
                            "scrollY" to scrollY,
                        )
                    )
                }
                emitButtonTransitions(event.buttonState)
                return true
            }
            else -> return false
        }
    }
}

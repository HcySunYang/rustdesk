package com.carriez.flutter_hbb

import android.view.KeyCharacterMap
import android.view.KeyEvent

/**
 * Pure scalar KeyEvent converter mirrored with `libs/scrap/src/common/android_wire.rs`.
 * Zero Protobuf dependency on the Kotlin side.
 */
object KeyEventConverter {
    // KeyboardMode enum values (libs/base/protos/message.proto)
    const val MODE_LEGACY = 0
    const val MODE_MAP = 1
    const val MODE_TRANSLATE = 2
    const val MODE_AUTO = 3

    // KeyEvent.union discriminator (libs/scrap/src/common/android_wire.rs)
    const val UNION_NONE = 0
    const val UNION_CONTROL_KEY = 1
    const val UNION_CHR = 2
    const val UNION_UNICODE = 3
    const val UNION_SEQ = 4

    // Modifier bitmask (libs/scrap/src/common/android_wire.rs)
    private const val MOD_ALT = 1 shl 0
    private const val MOD_CONTROL = 1 shl 1
    private const val MOD_CAPS_LOCK = 1 shl 2
    private const val MOD_META = 1 shl 3
    private const val MOD_NUM_LOCK = 1 shl 4
    private const val MOD_RSHIFT = 1 shl 5
    private const val MOD_SHIFT = 1 shl 6
    private const val MOD_RALT = 1 shl 7
    private const val MOD_RCONTROL = 1 shl 8

    // ControlKey enum values (libs/base/protos/message.proto)
    const val CONTROL_KEY_ALT = 1
    const val CONTROL_KEY_BACKSPACE = 2
    const val CONTROL_KEY_CAPS_LOCK = 3
    const val CONTROL_KEY_CONTROL = 4
    const val CONTROL_KEY_DELETE = 5
    const val CONTROL_KEY_DOWN_ARROW = 6
    const val CONTROL_KEY_END = 7
    const val CONTROL_KEY_ESCAPE = 8
    const val CONTROL_KEY_F1 = 9
    const val CONTROL_KEY_F10 = 10
    const val CONTROL_KEY_F11 = 11
    const val CONTROL_KEY_F12 = 12
    const val CONTROL_KEY_F2 = 13
    const val CONTROL_KEY_F3 = 14
    const val CONTROL_KEY_F4 = 15
    const val CONTROL_KEY_F5 = 16
    const val CONTROL_KEY_F6 = 17
    const val CONTROL_KEY_F7 = 18
    const val CONTROL_KEY_F8 = 19
    const val CONTROL_KEY_F9 = 20
    const val CONTROL_KEY_HOME = 21
    const val CONTROL_KEY_LEFT_ARROW = 22
    const val CONTROL_KEY_META = 23
    const val CONTROL_KEY_PAGE_DOWN = 25
    const val CONTROL_KEY_PAGE_UP = 26
    const val CONTROL_KEY_RETURN = 27
    const val CONTROL_KEY_RIGHT_ARROW = 28
    const val CONTROL_KEY_SHIFT = 29
    const val CONTROL_KEY_SPACE = 30
    const val CONTROL_KEY_TAB = 31
    const val CONTROL_KEY_UP_ARROW = 32
    const val CONTROL_KEY_CLEAR = 44
    const val CONTROL_KEY_PAUSE = 46
    const val CONTROL_KEY_INSERT = 58
    const val CONTROL_KEY_NUM_LOCK = 63
    const val CONTROL_KEY_RSHIFT = 73
    const val CONTROL_KEY_RCONTROL = 74
    const val CONTROL_KEY_RALT = 75
    const val CONTROL_KEY_VOLUME_MUTE = 76
    const val CONTROL_KEY_VOLUME_UP = 77
    const val CONTROL_KEY_VOLUME_DOWN = 78
    const val CONTROL_KEY_POWER = 79
    const val CONTROL_KEY_LOCK_SCREEN = 101
    const val CONTROL_KEY_OPEN_NOTIFICATIONS = 102

    fun toAndroidKeyEvent(
        down: Boolean,
        press: Boolean,
        mode: Int,
        unionKind: Int,
        code: Int,
        modifiersMask: Int,
    ): KeyEvent {
        val keyCode = when (unionKind) {
            UNION_CHR -> {
                if (mode == MODE_MAP || mode == MODE_TRANSLATE) {
                    code
                } else {
                    convertUnicodeToKeyCode(code)
                }
            }
            UNION_UNICODE -> convertUnicodeToKeyCode(code)
            UNION_CONTROL_KEY -> convertControlKeyToKeyCode(code)
            else -> 0
        }

        val modifiers = convertModifierMask(modifiersMask)
        val action = if (down || press) KeyEvent.ACTION_DOWN else KeyEvent.ACTION_UP
        return KeyEvent(0, 0, action, keyCode, 0, modifiers)
    }

    private fun convertModifierMask(mask: Int): Int {
        var meta = 0
        if ((mask and MOD_ALT) != 0) meta = meta or KeyEvent.META_ALT_ON
        if ((mask and MOD_CONTROL) != 0) meta = meta or KeyEvent.META_CTRL_ON
        if ((mask and MOD_CAPS_LOCK) != 0) meta = meta or KeyEvent.META_CAPS_LOCK_ON
        if ((mask and MOD_META) != 0) meta = meta or KeyEvent.META_META_ON
        if ((mask and MOD_NUM_LOCK) != 0) meta = meta or KeyEvent.META_NUM_LOCK_ON
        if ((mask and MOD_RSHIFT) != 0) meta = meta or KeyEvent.META_SHIFT_RIGHT_ON
        if ((mask and MOD_SHIFT) != 0) meta = meta or KeyEvent.META_SHIFT_ON
        if ((mask and MOD_RALT) != 0) meta = meta or KeyEvent.META_ALT_RIGHT_ON
        if ((mask and MOD_RCONTROL) != 0) meta = meta or KeyEvent.META_CTRL_RIGHT_ON
        return meta
    }

    private fun convertUnicodeToKeyCode(unicode: Int): Int {
        if (unicode <= 0 || unicode > Char.MAX_VALUE.code) return 0
        val charMap = KeyCharacterMap.load(KeyCharacterMap.VIRTUAL_KEYBOARD)
        val events = charMap.getEvents(charArrayOf(unicode.toChar()))
        if (events != null && events.isNotEmpty()) {
            return events[0].keyCode
        }
        return 0
    }

    private fun convertControlKeyToKeyCode(controlKey: Int): Int {
        return when (controlKey) {
            CONTROL_KEY_ALT -> KeyEvent.KEYCODE_ALT_LEFT
            CONTROL_KEY_BACKSPACE -> KeyEvent.KEYCODE_DEL
            CONTROL_KEY_CONTROL -> KeyEvent.KEYCODE_CTRL_LEFT
            CONTROL_KEY_CAPS_LOCK -> KeyEvent.KEYCODE_CAPS_LOCK
            CONTROL_KEY_META -> KeyEvent.KEYCODE_META_LEFT
            CONTROL_KEY_NUM_LOCK -> KeyEvent.KEYCODE_NUM_LOCK
            CONTROL_KEY_RSHIFT -> KeyEvent.KEYCODE_SHIFT_RIGHT
            CONTROL_KEY_SHIFT -> KeyEvent.KEYCODE_SHIFT_LEFT
            CONTROL_KEY_RALT -> KeyEvent.KEYCODE_ALT_RIGHT
            CONTROL_KEY_RCONTROL -> KeyEvent.KEYCODE_CTRL_RIGHT
            CONTROL_KEY_DOWN_ARROW -> KeyEvent.KEYCODE_DPAD_DOWN
            CONTROL_KEY_LEFT_ARROW -> KeyEvent.KEYCODE_DPAD_LEFT
            CONTROL_KEY_RIGHT_ARROW -> KeyEvent.KEYCODE_DPAD_RIGHT
            CONTROL_KEY_UP_ARROW -> KeyEvent.KEYCODE_DPAD_UP
            CONTROL_KEY_END -> KeyEvent.KEYCODE_MOVE_END
            CONTROL_KEY_HOME -> KeyEvent.KEYCODE_MOVE_HOME
            CONTROL_KEY_PAGE_UP -> KeyEvent.KEYCODE_PAGE_UP
            CONTROL_KEY_PAGE_DOWN -> KeyEvent.KEYCODE_PAGE_DOWN
            CONTROL_KEY_INSERT -> KeyEvent.KEYCODE_INSERT
            CONTROL_KEY_ESCAPE -> KeyEvent.KEYCODE_ESCAPE
            CONTROL_KEY_F1 -> KeyEvent.KEYCODE_F1
            CONTROL_KEY_F2 -> KeyEvent.KEYCODE_F2
            CONTROL_KEY_F3 -> KeyEvent.KEYCODE_F3
            CONTROL_KEY_F4 -> KeyEvent.KEYCODE_F4
            CONTROL_KEY_F5 -> KeyEvent.KEYCODE_F5
            CONTROL_KEY_F6 -> KeyEvent.KEYCODE_F6
            CONTROL_KEY_F7 -> KeyEvent.KEYCODE_F7
            CONTROL_KEY_F8 -> KeyEvent.KEYCODE_F8
            CONTROL_KEY_F9 -> KeyEvent.KEYCODE_F9
            CONTROL_KEY_F10 -> KeyEvent.KEYCODE_F10
            CONTROL_KEY_F11 -> KeyEvent.KEYCODE_F11
            CONTROL_KEY_F12 -> KeyEvent.KEYCODE_F12
            CONTROL_KEY_SPACE -> KeyEvent.KEYCODE_SPACE
            CONTROL_KEY_TAB -> KeyEvent.KEYCODE_TAB
            CONTROL_KEY_RETURN -> KeyEvent.KEYCODE_ENTER
            CONTROL_KEY_DELETE -> KeyEvent.KEYCODE_FORWARD_DEL
            CONTROL_KEY_CLEAR -> KeyEvent.KEYCODE_CLEAR
            CONTROL_KEY_PAUSE -> KeyEvent.KEYCODE_BREAK
            CONTROL_KEY_VOLUME_MUTE -> KeyEvent.KEYCODE_VOLUME_MUTE
            CONTROL_KEY_VOLUME_UP -> KeyEvent.KEYCODE_VOLUME_UP
            CONTROL_KEY_VOLUME_DOWN -> KeyEvent.KEYCODE_VOLUME_DOWN
            CONTROL_KEY_POWER -> KeyEvent.KEYCODE_POWER
            else -> 0
        }
    }
}

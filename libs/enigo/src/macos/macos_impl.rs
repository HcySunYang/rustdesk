use core_graphics;
// TODO(dustin): use only the things i need

use self::core_graphics::display::*;
use self::core_graphics::event::*;
use self::core_graphics::event_source::*;
use std::collections::HashMap as Map;
use std::ffi::c_void;
use std::ffi::CStr;
use std::os::raw::*;
use std::ptr::null_mut;

use crate::macos::keycodes::*;
use crate::{Key, KeyboardControllable, MouseButton, MouseControllable};
use objc::runtime::Class;

struct MyCGEvent;
type TISInputSourceRef = *mut c_void;
type CFDataRef = *const c_void;
type OptionBits = u32;
type OSStatus = i32;
type UniChar = u16;
type UniCharCount = usize;
type Boolean = c_uchar;
type CFStringEncoding = u32;

#[repr(C)]
#[derive(Debug, Copy, Clone)]
struct __CFString([u8; 0]);
type CFStringRef = *const __CFString;

#[allow(non_upper_case_globals)]
const kCFStringEncodingUTF8: u32 = 134_217_984;
#[allow(non_upper_case_globals)]
const kUCKeyActionDisplay: u16 = 3;
#[allow(non_upper_case_globals)]
const kUCKeyTranslateDeadKeysBit: OptionBits = 1 << 31;
const BUF_LEN: usize = 4;
const KEYBOARD_ERROR_LOG_INTERVAL: std::time::Duration = std::time::Duration::from_secs(5);

const MOUSE_EVENT_BUTTON_NUMBER_BACK: i64 = 3;
const MOUSE_EVENT_BUTTON_NUMBER_FORWARD: i64 = 4;

const CG_SCROLL_WHEEL_EVENT_IS_CONTINUOUS: u32 = 88;
const CG_SCROLL_WHEEL_EVENT_POINT_DELTA_AXIS_1: u32 = 96;
const CG_SCROLL_WHEEL_EVENT_POINT_DELTA_AXIS_2: u32 = 97;
const CG_SCROLL_WHEEL_EVENT_SCROLL_PHASE: u32 = 99;
const CG_SCROLL_WHEEL_EVENT_MOMENTUM_PHASE: u32 = 123;
const CG_SCROLL_WHEEL_EVENT_IS_DIRECTION_INVERTED: u32 = 137;
const CG_EVENT_TYPE_GESTURE: u32 = 29;
const CG_EVENT_GESTURE_HID_TYPE: u32 = 110;
const CG_EVENT_GESTURE_SCROLL_DELTA_X: u32 = 118;
const CG_EVENT_GESTURE_SCROLL_DELTA_Y: u32 = 119;
const CG_EVENT_GESTURE_PHASE: u32 = 132;
const IOHID_EVENT_TYPE_SCROLL: i64 = 6;
const CG_SCROLL_PHASE_BEGAN: u32 = 1;
const CG_SCROLL_PHASE_CHANGED: u32 = 2;
const CG_SCROLL_PHASE_ENDED: u32 = 4;
const CG_SCROLL_PHASE_CANCELLED: u32 = 8;
const CG_EVENT_SOURCE_USER_DATA: u32 = 42;
const MAX_SCROLL_DELTA: i32 = 4096;

/// The event source user data value of cgevent.
pub const ENIGO_INPUT_EXTRA_VALUE: i64 = 100;

#[allow(improper_ctypes)]
#[allow(non_snake_case)]
#[link(name = "ApplicationServices", kind = "framework")]
#[link(name = "Carbon", kind = "framework")]
extern "C" {
    fn CFDataGetBytePtr(theData: CFDataRef) -> *const u8;
    fn TISCopyCurrentKeyboardInputSource() -> TISInputSourceRef;
    fn TISCopyCurrentKeyboardLayoutInputSource() -> TISInputSourceRef;
    fn TISCopyCurrentASCIICapableKeyboardLayoutInputSource() -> TISInputSourceRef;
    static kTISPropertyUnicodeKeyLayoutData: *mut c_void;
    static kTISPropertyInputSourceID: *mut c_void;
    fn UCKeyTranslate(
        keyLayoutPtr: *const u8, //*const UCKeyboardLayout,
        virtualKeyCode: u16,
        keyAction: u16,
        modifierKeyState: u32,
        keyboardType: u32,
        keyTranslateOptions: OptionBits,
        deadKeyState: *mut u32,
        maxStringLength: UniCharCount,
        actualStringLength: *mut UniCharCount,
        unicodeString: *mut [UniChar; BUF_LEN],
    ) -> OSStatus;
    fn LMGetKbdType() -> u8;
    fn CFStringGetCString(
        theString: CFStringRef,
        buffer: *mut c_char,
        bufferSize: CFIndex,
        encoding: CFStringEncoding,
    ) -> Boolean;

    fn CGEventCreate(source: &CGEventSourceRef) -> *mut MyCGEvent;
    fn CGEventSetType(event: *mut MyCGEvent, eventType: u32);
    fn CGEventPost(tapLocation: CGEventTapLocation, event: *mut MyCGEvent);
    fn CGEventSetIntegerValueField(event: *mut MyCGEvent, field: u32, value: i64);
    fn CGEventSetDoubleValueField(event: *mut MyCGEvent, field: u32, value: f64);
    #[cfg(test)]
    fn CGEventGetType(event: *mut MyCGEvent) -> u32;
    #[cfg(test)]
    fn CGEventGetIntegerValueField(event: *mut MyCGEvent, field: u32) -> i64;
    #[cfg(test)]
    fn CGEventGetDoubleValueField(event: *mut MyCGEvent, field: u32) -> f64;
    // Actually return CFDataRef which is const here, but for coding convenience, return *mut c_void
    fn TISGetInputSourceProperty(source: TISInputSourceRef, property: *const c_void)
        -> *mut c_void;
    // not present in servo/core-graphics
    fn CGEventCreateScrollWheelEvent(
        source: &CGEventSourceRef,
        units: ScrollUnit,
        wheelCount: u32,
        wheel1: i32,
        ...
    ) -> *mut MyCGEvent;
    fn CGEventSourceKeyState(stateID: i32, key: u16) -> bool;
}

#[repr(C)]
#[derive(Clone, Copy)]
struct NSPoint {
    x: f64,
    y: f64,
}

// not present in servo/core-graphics
#[allow(dead_code)]
#[derive(Debug)]
enum ScrollUnit {
    Pixel = 0,
    Line = 1,
}
// hack

/// The main struct for handling the event emitting
pub struct Enigo {
    event_source: Option<CGEventSource>,
    double_click_interval: u32,
    last_click_time: Option<std::time::Instant>,
    multiple_click: i64,
    ignore_flags: bool,
    flags: CGEventFlags,
    char_to_vkey_map: Map<String, Map<char, CGKeyCode>>,
}

impl Enigo {
    /// Set if ignore flags when posting events.
    pub fn set_ignore_flags(&mut self, ignore: bool) {
        self.ignore_flags = ignore;
    }

    ///
    pub fn reset_flag(&mut self) {
        self.flags = CGEventFlags::CGEventFlagNull;
    }

    ///
    pub fn add_flag(&mut self, key: &Key) {
        let flag = match key {
            &Key::CapsLock => CGEventFlags::CGEventFlagAlphaShift,
            &Key::Shift | &Key::RightShift => CGEventFlags::CGEventFlagShift,
            &Key::Control | &Key::RightControl => CGEventFlags::CGEventFlagControl,
            &Key::Alt | &Key::Option | &Key::RightAlt => CGEventFlags::CGEventFlagAlternate,
            &Key::Meta | &Key::RWin | &Key::Command | &Key::Super | &Key::Windows => {
                CGEventFlags::CGEventFlagCommand
            }
            &Key::NumLock => CGEventFlags::CGEventFlagNumericPad,
            _ => CGEventFlags::CGEventFlagNull,
        };
        self.flags |= flag;
    }

    fn post(&self, event: CGEvent, _keycode: Option<u16>) {
        // macOS system may use the previous event flag to generate the next event.
        // Only found this issue when locking the screen.
        // When we use enigo to lock the screen, the next mouse event will have the flag
        // `CGEventFlagControl | CGEventFlagCommand | 0x20000000`.
        // The key event will also have the flag `CGEventFlagControl | CGEventFlagCommand | 0x20000000`.
        // Therefore, we need to set the flag to `event.set_flags(self.flags)` to avoid this.
        self.post_event(event, true);
    }

    fn post_key(&self, event: CGEvent, keycode: u16, key_down: bool) {
        if !self.ignore_flags && !is_macos_modifier_keycode(keycode) {
            event.set_flags(compute_macos_key_event_flags(self.flags, keycode, key_down));
        }
        event.set_integer_value_field(EventField::EVENT_SOURCE_USER_DATA, ENIGO_INPUT_EXTRA_VALUE);
        event.post(CGEventTapLocation::HID);
    }

    fn post_event(&self, event: CGEvent, force_flags: bool) {
        if !self.ignore_flags && (force_flags || self.flags != CGEventFlags::CGEventFlagNull) {
            event.set_flags(self.flags);
        }
        event.set_integer_value_field(EventField::EVENT_SOURCE_USER_DATA, ENIGO_INPUT_EXTRA_VALUE);
        event.post(CGEventTapLocation::HID);
    }
}

impl Default for Enigo {
    fn default() -> Self {
        let mut double_click_interval = 500;
        if let Some(ns_event) = Class::get("NSEvent") {
            let tm: f64 = unsafe { msg_send![ns_event, doubleClickInterval] };
            if tm > 0. {
                double_click_interval = (tm * 1000.) as u32;
                log::info!("double click interval: {}ms", double_click_interval);
            }
        }
        Self {
            // TODO(dustin): return error rather than panic here
            event_source: if let Ok(src) =
                CGEventSource::new(CGEventSourceStateID::CombinedSessionState)
            {
                Some(src)
            } else {
                None
            },
            double_click_interval,
            multiple_click: 1,
            last_click_time: None,
            ignore_flags: false,
            flags: CGEventFlags::CGEventFlagNull,
            char_to_vkey_map: Default::default(),
        }
    }
}

impl MouseControllable for Enigo {
    fn as_any(&self) -> &dyn std::any::Any {
        self
    }

    fn as_mut_any(&mut self) -> &mut dyn std::any::Any {
        self
    }

    fn mouse_move_to(&mut self, x: i32, y: i32) {
        // For absolute movement, we don't set delta values
        // This maintains backward compatibility
        self.mouse_move_to_impl(x, y, None);
    }

    fn mouse_move_relative(&mut self, x: i32, y: i32) {
        let (display_width, display_height) = Self::main_display_size();
        let (current_x, y_inv) = Self::mouse_location_raw_coords();
        let current_y = (display_height as i32) - y_inv;
        // Use saturating arithmetic to prevent overflow/wraparound
        let mut new_x = current_x.saturating_add(x);
        let mut new_y = current_y.saturating_add(y);

        // Define screen center and edge margins for cursor reset
        let center_x = (display_width / 2) as i32;
        let center_y = (display_height / 2) as i32;
        // Margin calculation: 5% of the smaller screen dimension with a minimum of 50px.
        // This provides a comfortable buffer zone to detect when the cursor is approaching
        // screen edges, allowing us to reset it to center before it hits the boundary.
        // This ensures continuous relative mouse movement without getting stuck at edges.
        let margin = (display_width.min(display_height) / 20).max(50) as i32;

        // Check if cursor is approaching screen boundaries
        // Use saturating_sub to prevent negative thresholds on very small displays
        let right = (display_width as i32).saturating_sub(margin);
        let bottom = (display_height as i32).saturating_sub(margin);
        let near_edge = new_x < margin
            || new_x > right
            || new_y < margin
            || new_y > bottom;

        if near_edge {
            // Reset cursor to screen center to allow continuous movement
            // The delta values are still passed correctly for games/apps
            new_x = center_x;
            new_y = center_y;
        }

        // Clamp to screen bounds as a safety measure.
        // Use saturating_sub(1) to ensure coordinates don't exceed the last valid pixel.
        let max_x = (display_width as i32).saturating_sub(1).max(0);
        let max_y = (display_height as i32).saturating_sub(1).max(0);
        new_x = new_x.clamp(0, max_x);
        new_y = new_y.clamp(0, max_y);

        // Pass delta values for relative movement
        // This is critical for browser Pointer Lock API support
        // The delta fields (MOUSE_EVENT_DELTA_X/Y) are used by browsers
        // to calculate movementX/Y in Pointer Lock mode
        self.mouse_move_to_impl(new_x, new_y, Some((x, y)));
    }

    fn mouse_down(&mut self, button: MouseButton) -> crate::ResultType {
        let now = std::time::Instant::now();
        if let Some(t) = self.last_click_time {
            if t.elapsed().as_millis() as u32 <= self.double_click_interval {
                self.multiple_click += 1;
            } else {
                self.multiple_click = 1;
            }
        }
        self.last_click_time = Some(now);
        let (current_x, current_y) = Self::mouse_location();
        let (button, event_type, btn_value) = match button {
            MouseButton::Left => (CGMouseButton::Left, CGEventType::LeftMouseDown, None),
            MouseButton::Middle => (CGMouseButton::Center, CGEventType::OtherMouseDown, None),
            MouseButton::Right => (CGMouseButton::Right, CGEventType::RightMouseDown, None),
            MouseButton::Back => (
                CGMouseButton::Left,
                CGEventType::OtherMouseDown,
                Some(MOUSE_EVENT_BUTTON_NUMBER_BACK),
            ),
            MouseButton::Forward => (
                CGMouseButton::Left,
                CGEventType::OtherMouseDown,
                Some(MOUSE_EVENT_BUTTON_NUMBER_FORWARD),
            ),
            _ => {
                log::info!("Unsupported button {:?}", button);
                return Ok(());
            }
        };
        let dest = CGPoint::new(current_x as f64, current_y as f64);
        if let Some(src) = self.event_source.as_ref() {
            if let Ok(event) = CGEvent::new_mouse_event(src.clone(), event_type, dest, button) {
                if self.multiple_click > 1 {
                    event.set_integer_value_field(
                        EventField::MOUSE_EVENT_CLICK_STATE,
                        self.multiple_click,
                    );
                }
                if let Some(v) = btn_value {
                    event.set_integer_value_field(EventField::MOUSE_EVENT_BUTTON_NUMBER, v);
                }
                self.post(event, None);
            }
        }
        Ok(())
    }

    fn mouse_up(&mut self, button: MouseButton) {
        let (current_x, current_y) = Self::mouse_location();
        let (button, event_type, btn_value) = match button {
            MouseButton::Left => (CGMouseButton::Left, CGEventType::LeftMouseUp, None),
            MouseButton::Middle => (CGMouseButton::Center, CGEventType::OtherMouseUp, None),
            MouseButton::Right => (CGMouseButton::Right, CGEventType::RightMouseUp, None),
            MouseButton::Back => (
                CGMouseButton::Left,
                CGEventType::OtherMouseUp,
                Some(MOUSE_EVENT_BUTTON_NUMBER_BACK),
            ),
            MouseButton::Forward => (
                CGMouseButton::Left,
                CGEventType::OtherMouseUp,
                Some(MOUSE_EVENT_BUTTON_NUMBER_FORWARD),
            ),
            _ => {
                log::info!("Unsupported button {:?}", button);
                return;
            }
        };
        let dest = CGPoint::new(current_x as f64, current_y as f64);
        if let Some(src) = self.event_source.as_ref() {
            if let Ok(event) = CGEvent::new_mouse_event(src.clone(), event_type, dest, button) {
                if self.multiple_click > 1 {
                    event.set_integer_value_field(
                        EventField::MOUSE_EVENT_CLICK_STATE,
                        self.multiple_click,
                    );
                }
                if let Some(v) = btn_value {
                    event.set_integer_value_field(EventField::MOUSE_EVENT_BUTTON_NUMBER, v);
                }
                self.post(event, None);
            }
        }
    }

    fn mouse_click(&mut self, button: MouseButton) {
        self.mouse_down(button).ok();
        self.mouse_up(button);
    }

    fn mouse_scroll_x(&mut self, length: i32) {
        self.mouse_scroll_xy(length, 0, false, 0, 0, false);
    }

    fn mouse_scroll_y(&mut self, length: i32) {
        self.mouse_scroll_xy(0, length, false, 0, 0, false);
    }
}

// https://stackoverflow.
// com/questions/1918841/how-to-convert-ascii-character-to-cgkeycode

impl KeyboardControllable for Enigo {
    fn as_any(&self) -> &dyn std::any::Any {
        self
    }

    fn as_mut_any(&mut self) -> &mut dyn std::any::Any {
        self
    }

    fn key_sequence(&mut self, sequence: &str) {
        // NOTE(dustin): This is a fix for issue https://github.com/enigo-rs/enigo/issues/68
        // TODO(dustin): This could be improved by aggregating 20 bytes worth of graphemes at a time
        // but i am unsure what would happen for grapheme clusters greater than 20 bytes ...
        use unicode_segmentation::UnicodeSegmentation;
        let clusters = UnicodeSegmentation::graphemes(sequence, true).collect::<Vec<&str>>();
        for cluster in clusters {
            if let Some(src) = self.event_source.as_ref() {
                if let Ok(event) = CGEvent::new_keyboard_event(src.clone(), 0, true) {
                    event.set_string(cluster);
                    event.set_flags(CGEventFlags::CGEventFlagNull);
                    event.set_integer_value_field(
                        EventField::EVENT_SOURCE_USER_DATA,
                        ENIGO_INPUT_EXTRA_VALUE,
                    );
                    event.post(CGEventTapLocation::HID);
                } else {
                    hbb_common::throttled_log!(
                        KEYBOARD_ERROR_LOG_INTERVAL,
                        error,
                        "Failed to inject macOS Enigo key-sequence: could not create keyboard event"
                    );
                }
            } else {
                hbb_common::throttled_log!(
                    KEYBOARD_ERROR_LOG_INTERVAL,
                    error,
                    "Failed to inject macOS Enigo key-sequence: event source is not initialized"
                );
            }
        }
    }

    fn key_click(&mut self, key: Key) {
        let keycode = self.key_to_keycode(key);
        if keycode == u16::MAX {
            hbb_common::throttled_log!(
                KEYBOARD_ERROR_LOG_INTERVAL,
                error,
                "Failed to inject macOS Enigo key-click: keycode mapping is unavailable"
            );
            return;
        }

        if let Some(src) = self.event_source.as_ref() {
            if let Ok(event) = CGEvent::new_keyboard_event(src.clone(), keycode, true) {
                self.post_key(event, keycode, true);
            } else {
                hbb_common::throttled_log!(
                    KEYBOARD_ERROR_LOG_INTERVAL,
                    error,
                    "Failed to inject macOS Enigo key-down in key-click: could not create keyboard event"
                );
            }

            if let Ok(event) = CGEvent::new_keyboard_event(src.clone(), keycode, false) {
                self.post_key(event, keycode, false);
            } else {
                hbb_common::throttled_log!(
                    KEYBOARD_ERROR_LOG_INTERVAL,
                    error,
                    "Failed to inject macOS Enigo key-up in key-click: could not create keyboard event"
                );
            }
        } else {
            hbb_common::throttled_log!(
                KEYBOARD_ERROR_LOG_INTERVAL,
                error,
                "Failed to inject macOS Enigo key-click: event source is not initialized"
            );
        }
    }

    fn key_down(&mut self, key: Key) -> crate::ResultType {
        let code = self.key_to_keycode(key);
        if code == u16::MAX {
            return Err("".into());
        }
        if let Some(src) = self.event_source.as_ref() {
            if let Ok(event) = CGEvent::new_keyboard_event(src.clone(), code, true) {
                self.post_key(event, code, true);
            }
        }
        Ok(())
    }

    fn key_up(&mut self, key: Key) {
        let code = self.key_to_keycode(key);
        if code == u16::MAX {
            hbb_common::throttled_log!(
                KEYBOARD_ERROR_LOG_INTERVAL,
                error,
                "Cannot map macOS Enigo key-up to a keycode"
            );
            return;
        }
        if let Some(src) = self.event_source.as_ref() {
            if let Ok(event) = CGEvent::new_keyboard_event(src.clone(), code, false) {
                self.post_key(event, code, false);
            } else {
                hbb_common::throttled_log!(
                    KEYBOARD_ERROR_LOG_INTERVAL,
                    error,
                    "Failed to inject macOS Enigo key-up: could not create keyboard event"
                );
            }
        } else {
            hbb_common::throttled_log!(
                KEYBOARD_ERROR_LOG_INTERVAL,
                error,
                "Failed to inject macOS Enigo key-up: event source is not initialized"
            );
        }
    }

    fn get_key_state(&mut self, key: Key) -> bool {
        let keycode = self.key_to_keycode(key);
        unsafe { CGEventSourceKeyState(1, keycode) }
    }
}

impl Enigo {
    fn pressed_buttons() -> usize {
        if let Some(ns_event) = Class::get("NSEvent") {
            unsafe { msg_send![ns_event, pressedMouseButtons] }
        } else {
            0
        }
    }

    /// Move the mouse cursor directly to logical coordinates `(x, y)` while preserving
    /// relative `(dx, dy)` delta metadata, pressed drag button state, and `ENIGO_INPUT_EXTRA_VALUE`.
    pub fn mouse_move_to_with_delta(&mut self, x: i32, y: i32, dx: i32, dy: i32) {
        self.mouse_move_to_impl(x, y, Some((dx, dy)));
    }

    /// Returns the current macOS `NSEvent.pressedMouseButtons` bitmask
    /// (bit 0 = Left, bit 1 = Right, bit 2 = Middle, bit 3 = Back, bit 4 = Forward).
    pub fn pressed_buttons_mask(&self) -> usize {
        Self::pressed_buttons()
    }

    /// Returns true if the primary (left) mouse button is currently pressed.
    pub fn is_left_button_pressed(&self) -> bool {
        (self.pressed_buttons_mask() & 1) != 0
    }

    /// Cancels any dangling continuous trackpad scroll / companion fluid-swipe gesture
    /// (`CG_SCROLL_PHASE_CANCELLED`) with zero displacement.
    pub fn cancel_trackpad_scroll_gesture(&mut self) {
        self.mouse_scroll_xy(0, 0, true, CG_SCROLL_PHASE_CANCELLED, 0, false);
    }

    /// Normalizes a macOS scroll delta into CoreGraphics's negated, clamped range.
    pub fn normalize_scroll_delta(delta: i32) -> i32 {
        normalize_scroll_delta(delta)
    }

    /// Internal implementation for mouse movement with optional delta values.
    ///
    /// The `delta` parameter is crucial for browser Pointer Lock API support.
    /// When a browser enters Pointer Lock mode, it reads mouse delta values
    /// (MOUSE_EVENT_DELTA_X/Y) directly from CGEvent to calculate movementX/Y.
    /// Without setting these fields, the browser sees zero movement.
    fn mouse_move_to_impl(&mut self, x: i32, y: i32, delta: Option<(i32, i32)>) {
        let pressed = Self::pressed_buttons();

        // Determine event type and corresponding mouse button based on pressed buttons.
        // The CGMouseButton must match the event type for drag events.
        let (event_type, button) = if pressed & 1 > 0 {
            (CGEventType::LeftMouseDragged, CGMouseButton::Left)
        } else if pressed & 2 > 0 {
            (CGEventType::RightMouseDragged, CGMouseButton::Right)
        } else if pressed & 4 > 0 {
            (CGEventType::OtherMouseDragged, CGMouseButton::Center)
        } else {
            (CGEventType::MouseMoved, CGMouseButton::Left) // Button doesn't matter for MouseMoved
        };

        let dest = CGPoint::new(x as f64, y as f64);
        if let Some(src) = self.event_source.as_ref() {
            if let Ok(event) =
                CGEvent::new_mouse_event(src.clone(), event_type, dest, button)
            {
                // Set delta fields for relative mouse movement
                // This is essential for Pointer Lock API in browsers
                if let Some((dx, dy)) = delta {
                    event.set_integer_value_field(EventField::MOUSE_EVENT_DELTA_X, dx as i64);
                    event.set_integer_value_field(EventField::MOUSE_EVENT_DELTA_Y, dy as i64);
                }
                self.post(event, None);
            }
        }
    }

    /// Fetches the `(width, height)` in pixels of the main display
    pub fn main_display_size() -> (usize, usize) {
        let display_id = unsafe { CGMainDisplayID() };
        let width = unsafe { CGDisplayPixelsWide(display_id) };
        let height = unsafe { CGDisplayPixelsHigh(display_id) };
        (width, height)
    }

    /// Returns the current mouse location in Cocoa coordinates which have Y
    /// inverted from the Carbon coordinates used in the rest of the API.
    /// This function exists so that mouse_move_relative only has to fetch
    /// the screen size once.
    fn mouse_location_raw_coords() -> (i32, i32) {
        if let Some(ns_event) = Class::get("NSEvent") {
            let pt: NSPoint = unsafe { msg_send![ns_event, mouseLocation] };
            (pt.x as i32, pt.y as i32)
        } else {
            (0, 0)
        }
    }

    /// The mouse coordinates in points, only works on the main display
    pub fn mouse_location() -> (i32, i32) {
        let (x, y_inv) = Self::mouse_location_raw_coords();
        let (_, display_height) = Self::main_display_size();
        (x, (display_height as i32) - y_inv)
    }

    fn key_to_keycode(&mut self, key: Key) -> CGKeyCode {
        #[allow(deprecated)]
        // I mean duh, we still need to support deprecated keys until they're removed
        match key {
            Key::Alt => kVK_Option,
            Key::Backspace => kVK_Delete,
            Key::CapsLock => kVK_CapsLock,
            Key::Control => kVK_Control,
            Key::Delete => kVK_ForwardDelete,
            Key::DownArrow => kVK_DownArrow,
            Key::End => kVK_End,
            Key::Escape => kVK_Escape,
            Key::F1 => kVK_F1,
            Key::F10 => kVK_F10,
            Key::F11 => kVK_F11,
            Key::F12 => kVK_F12,
            Key::F2 => kVK_F2,
            Key::F3 => kVK_F3,
            Key::F4 => kVK_F4,
            Key::F5 => kVK_F5,
            Key::F6 => kVK_F6,
            Key::F7 => kVK_F7,
            Key::F8 => kVK_F8,
            Key::F9 => kVK_F9,
            Key::Home => kVK_Home,
            Key::LeftArrow => kVK_LeftArrow,
            Key::Option => kVK_Option,
            Key::PageDown => kVK_PageDown,
            Key::PageUp => kVK_PageUp,
            Key::Return => kVK_Return,
            Key::RightArrow => kVK_RightArrow,
            Key::Shift => kVK_Shift,
            Key::Space => kVK_Space,
            Key::Tab => kVK_Tab,
            Key::UpArrow => kVK_UpArrow,
            Key::Numpad0 => kVK_ANSI_Keypad0,
            Key::Numpad1 => kVK_ANSI_Keypad1,
            Key::Numpad2 => kVK_ANSI_Keypad2,
            Key::Numpad3 => kVK_ANSI_Keypad3,
            Key::Numpad4 => kVK_ANSI_Keypad4,
            Key::Numpad5 => kVK_ANSI_Keypad5,
            Key::Numpad6 => kVK_ANSI_Keypad6,
            Key::Numpad7 => kVK_ANSI_Keypad7,
            Key::Numpad8 => kVK_ANSI_Keypad8,
            Key::Numpad9 => kVK_ANSI_Keypad9,
            Key::Mute => kVK_Mute,
            Key::VolumeDown => kVK_VolumeUp,
            Key::VolumeUp => kVK_VolumeDown,
            Key::Help => kVK_Help,
            Key::Snapshot => kVK_F13,
            Key::Clear => kVK_ANSI_KeypadClear,
            Key::Decimal => kVK_ANSI_KeypadDecimal,
            Key::Multiply => kVK_ANSI_KeypadMultiply,
            Key::Add => kVK_ANSI_KeypadPlus,
            Key::Divide => kVK_ANSI_KeypadDivide,
            Key::NumpadEnter => kVK_ANSI_KeypadEnter,
            Key::Subtract => kVK_ANSI_KeypadMinus,
            Key::Equals => kVK_ANSI_KeypadEquals,
            Key::NumLock => kVK_ANSI_KeypadClear,
            Key::RWin => kVK_RIGHT_COMMAND,
            Key::RightShift => kVK_RightShift,
            Key::RightControl => kVK_RightControl,
            Key::RightAlt => kVK_RightOption,

            Key::Raw(raw_keycode) => raw_keycode,
            Key::Layout(c) => self.map_key_board(c),

            Key::Super | Key::Command | Key::Windows | Key::Meta => kVK_Command,
            _ => u16::MAX,
        }
    }

    #[inline]
    fn map_key_board(&mut self, ch: char) -> CGKeyCode {
        // no idea why below char not working with shift, https://github.com/rustdesk/rustdesk/issues/406#issuecomment-1145157327
        // seems related to numpad char
        if ch == '-' || ch == '=' || ch == '.' || ch == '/' || (ch >= '0' && ch <= '9') {
            return self.map_key_board_en(ch);
        }
        let mut code = u16::MAX;
        unsafe {
            let (keyboard, layout) = get_layout();
            if !keyboard.is_null() && !layout.is_null() {
                let name_ref = TISGetInputSourceProperty(keyboard, kTISPropertyInputSourceID);
                if !name_ref.is_null() {
                    let name = get_string(name_ref as _);
                    if let Some(name) = name {
                        if let Some(m) = self.char_to_vkey_map.get(&name) {
                            code = *m.get(&ch).unwrap_or(&u16::MAX);
                        } else {
                            let m = get_map(&name, layout);
                            code = *m.get(&ch).unwrap_or(&u16::MAX);
                            self.char_to_vkey_map.insert(name.clone(), m);
                        }
                    }
                }
            }
            if !keyboard.is_null() {
                CFRelease(keyboard);
            }
        }
        if code != u16::MAX {
            return code;
        }
        self.map_key_board_en(ch)
    }

    #[inline]
    fn map_key_board_en(&mut self, ch: char) -> CGKeyCode {
        match ch {
            'a' => kVK_ANSI_A,
            'b' => kVK_ANSI_B,
            'c' => kVK_ANSI_C,
            'd' => kVK_ANSI_D,
            'e' => kVK_ANSI_E,
            'f' => kVK_ANSI_F,
            'g' => kVK_ANSI_G,
            'h' => kVK_ANSI_H,
            'i' => kVK_ANSI_I,
            'j' => kVK_ANSI_J,
            'k' => kVK_ANSI_K,
            'l' => kVK_ANSI_L,
            'm' => kVK_ANSI_M,
            'n' => kVK_ANSI_N,
            'o' => kVK_ANSI_O,
            'p' => kVK_ANSI_P,
            'q' => kVK_ANSI_Q,
            'r' => kVK_ANSI_R,
            's' => kVK_ANSI_S,
            't' => kVK_ANSI_T,
            'u' => kVK_ANSI_U,
            'v' => kVK_ANSI_V,
            'w' => kVK_ANSI_W,
            'x' => kVK_ANSI_X,
            'y' => kVK_ANSI_Y,
            'z' => kVK_ANSI_Z,
            '0' => kVK_ANSI_0,
            '1' => kVK_ANSI_1,
            '2' => kVK_ANSI_2,
            '3' => kVK_ANSI_3,
            '4' => kVK_ANSI_4,
            '5' => kVK_ANSI_5,
            '6' => kVK_ANSI_6,
            '7' => kVK_ANSI_7,
            '8' => kVK_ANSI_8,
            '9' => kVK_ANSI_9,
            '-' => kVK_ANSI_Minus,
            '=' => kVK_ANSI_Equal,
            '[' => kVK_ANSI_LeftBracket,
            ']' => kVK_ANSI_RightBracket,
            '\\' => kVK_ANSI_Backslash,
            ';' => kVK_ANSI_Semicolon,
            '\'' => kVK_ANSI_Quote,
            ',' => kVK_ANSI_Comma,
            '.' => kVK_ANSI_Period,
            '/' => kVK_ANSI_Slash,
            '`' => kVK_ANSI_Grave,
            _ => u16::MAX,
        }
    }

    /// Post a single dual-axis scroll wheel event with optional trackpad phase metadata.
    pub fn mouse_scroll_xy(
        &mut self,
        dx: i32,
        dy: i32,
        is_track_pad: bool,
        scroll_phase: u32,
        momentum_phase: u32,
        is_direction_inverted: bool,
    ) {
        let cg_dx = normalize_scroll_delta(dx);
        let cg_dy = normalize_scroll_delta(dy);
        if cg_dx == 0
            && cg_dy == 0
            && (!is_track_pad || (scroll_phase == 0 && momentum_phase == 0))
        {
            return;
        }

        if let Some(src) = self.event_source.as_ref() {
            let units = if is_track_pad {
                ScrollUnit::Pixel
            } else {
                ScrollUnit::Line
            };
            unsafe {
                let mouse_ev = CGEventCreateScrollWheelEvent(
                    &src,
                    units,
                    2, // CGWheelCount 2 = xy (wheel1 = Y, wheel2 = X)
                    cg_dy,
                    cg_dx,
                );
                if mouse_ev.is_null() {
                    return;
                }
                if is_track_pad {
                    CGEventSetIntegerValueField(mouse_ev, CG_SCROLL_WHEEL_EVENT_IS_CONTINUOUS, 1);
                    CGEventSetIntegerValueField(
                        mouse_ev,
                        CG_SCROLL_WHEEL_EVENT_POINT_DELTA_AXIS_1,
                        cg_dy as i64,
                    );
                    CGEventSetIntegerValueField(
                        mouse_ev,
                        CG_SCROLL_WHEEL_EVENT_POINT_DELTA_AXIS_2,
                        cg_dx as i64,
                    );
                    CGEventSetIntegerValueField(
                        mouse_ev,
                        CG_SCROLL_WHEEL_EVENT_SCROLL_PHASE,
                        scroll_phase as i64,
                    );
                    CGEventSetIntegerValueField(
                        mouse_ev,
                        CG_SCROLL_WHEEL_EVENT_MOMENTUM_PHASE,
                        momentum_phase as i64,
                    );
                    CGEventSetIntegerValueField(
                        mouse_ev,
                        CG_SCROLL_WHEEL_EVENT_IS_DIRECTION_INVERTED,
                        i64::from(is_direction_inverted),
                    );
                }
                CGEventSetIntegerValueField(
                    mouse_ev,
                    CG_EVENT_SOURCE_USER_DATA,
                    ENIGO_INPUT_EXTRA_VALUE,
                );
                CGEventPost(CGEventTapLocation::HID, mouse_ev);
                CFRelease(mouse_ev as *const std::ffi::c_void);

                // AppKit's `NSEvent.trackSwipeEventWithOptions:` (used by Notification Center
                // banner swipe-to-dismiss, Safari back/forward swipe, etc.) accumulates swipe
                // progress and detects gesture end exclusively from the companion Gesture
                // (type 29, subtype 6) stream that macOS hardware emits alongside ScrollWheel.
                if let Some((gesture_phase, gesture_dx, gesture_dy)) =
                    companion_scroll_gesture_params(is_track_pad, scroll_phase, cg_dx, cg_dy)
                {
                    let gesture_ev =
                        create_scroll_gesture_event(src, gesture_phase, gesture_dx, gesture_dy);
                    if !gesture_ev.is_null() {
                        CGEventPost(CGEventTapLocation::HID, gesture_ev);
                        CFRelease(gesture_ev as *const std::ffi::c_void);
                    }
                }
            }
        }
    }

    /// handle scroll vertically
    pub fn mouse_scroll_y(&mut self, length: i32, is_track_pad: bool) {
        self.mouse_scroll_xy(0, length, is_track_pad, 0, 0, false)
    }

    /// handle scroll horizontally
    pub fn mouse_scroll_x(&mut self, length: i32, is_track_pad: bool) {
        self.mouse_scroll_xy(length, 0, is_track_pad, 0, 0, false)
    }
}

#[inline]
#[allow(non_upper_case_globals)]
fn is_macos_modifier_keycode(keycode: u16) -> bool {
    matches!(
        keycode,
        kVK_Command
            | kVK_RIGHT_COMMAND
            | kVK_Shift
            | kVK_RightShift
            | kVK_Option
            | kVK_RightOption
            | kVK_Control
            | kVK_RightControl
            | kVK_CapsLock
            | kVK_Function
    )
}

/// Returns macOS CoreGraphics intrinsic modifier flags that hardware keyboards attach to
/// arrow/navigation/function/keypad keys (required by WindowServer Symbolic Hotkeys such as
/// `Ctrl+Left/Right` Space switching, `Ctrl+Up` Mission Control, `F11` / `Cmd+F3` Show Desktop).
#[inline]
#[allow(non_upper_case_globals)]
fn macos_intrinsic_key_flags(keycode: u16) -> CGEventFlags {
    match keycode {
        kVK_UpArrow | kVK_DownArrow | kVK_LeftArrow | kVK_RightArrow => {
            CGEventFlags::CGEventFlagSecondaryFn | CGEventFlags::CGEventFlagNumericPad
        }
        kVK_F1 | kVK_F2 | kVK_F3 | kVK_F4 | kVK_F5 | kVK_F6 | kVK_F7 | kVK_F8 | kVK_F9
        | kVK_F10 | kVK_F11 | kVK_F12 | kVK_F13 | kVK_F14 | kVK_F15 | kVK_F16 | kVK_F17
        | kVK_F18 | kVK_F19 | kVK_F20 | kVK_Home | kVK_End | kVK_PageUp | kVK_PageDown
        | kVK_ForwardDelete | kVK_ANSI_KeypadClear => CGEventFlags::CGEventFlagSecondaryFn,
        kVK_Help => CGEventFlags::CGEventFlagSecondaryFn | CGEventFlags::CGEventFlagHelp,
        kVK_ANSI_Keypad0 | kVK_ANSI_Keypad1 | kVK_ANSI_Keypad2 | kVK_ANSI_Keypad3
        | kVK_ANSI_Keypad4 | kVK_ANSI_Keypad5 | kVK_ANSI_Keypad6 | kVK_ANSI_Keypad7
        | kVK_ANSI_Keypad8 | kVK_ANSI_Keypad9 | kVK_ANSI_KeypadDecimal
        | kVK_ANSI_KeypadMultiply | kVK_ANSI_KeypadPlus | kVK_ANSI_KeypadDivide
        | kVK_ANSI_KeypadEnter | kVK_ANSI_KeypadMinus | kVK_ANSI_KeypadEquals => {
            CGEventFlags::CGEventFlagNumericPad
        }
        _ => CGEventFlags::CGEventFlagNull,
    }
}

/// Computes effective `CGEventFlags` for a macOS `Enigo` keyboard event:
/// - KeyDown merges caller modifier flags with `macos_intrinsic_key_flags(keycode)`.
/// - KeyUp clears intrinsic `SecondaryFn`/`NumericPad`/`Help` bits so they never stick in
///   macOS `CombinedSessionState`.
#[inline]
fn compute_macos_key_event_flags(
    base_flags: CGEventFlags,
    keycode: u16,
    key_down: bool,
) -> CGEventFlags {
    let intrinsic = macos_intrinsic_key_flags(keycode);
    if key_down {
        base_flags | intrinsic
    } else {
        base_flags - intrinsic
    }
}

#[inline]
fn normalize_scroll_delta(delta: i32) -> i32 {
    delta
        .saturating_neg()
        .clamp(-MAX_SCROLL_DELTA, MAX_SCROLL_DELTA)
}

#[inline]
fn companion_scroll_gesture_params(
    is_track_pad: bool,
    scroll_phase: u32,
    cg_dx: i32,
    cg_dy: i32,
) -> Option<(u32, f64, f64)> {
    if !is_track_pad {
        return None;
    }
    match scroll_phase {
        // AppKit initializes cumulative swipe delta from the Began ScrollWheel event itself,
        // so companion Began/Ended/Cancelled carry zero deltas to avoid double counting.
        CG_SCROLL_PHASE_BEGAN | CG_SCROLL_PHASE_ENDED | CG_SCROLL_PHASE_CANCELLED => {
            Some((scroll_phase, 0.0, 0.0))
        }
        // AppKit negates field 119 (vertical gesture delta) relative to scrollingDeltaY.
        CG_SCROLL_PHASE_CHANGED => Some((scroll_phase, cg_dx as f64, -(cg_dy as f64))),
        _ => None,
    }
}

unsafe fn create_scroll_gesture_event(
    src: &CGEventSourceRef,
    phase: u32,
    dx: f64,
    dy: f64,
) -> *mut MyCGEvent {
    let ev = CGEventCreate(src);
    if ev.is_null() {
        return null_mut();
    }
    CGEventSetType(ev, CG_EVENT_TYPE_GESTURE);
    CGEventSetIntegerValueField(ev, CG_EVENT_GESTURE_HID_TYPE, IOHID_EVENT_TYPE_SCROLL);
    CGEventSetIntegerValueField(ev, CG_EVENT_GESTURE_PHASE, phase as i64);
    CGEventSetDoubleValueField(ev, CG_EVENT_GESTURE_SCROLL_DELTA_X, dx);
    CGEventSetDoubleValueField(ev, CG_EVENT_GESTURE_SCROLL_DELTA_Y, dy);
    CGEventSetIntegerValueField(ev, CG_EVENT_SOURCE_USER_DATA, ENIGO_INPUT_EXTRA_VALUE);
    ev
}

#[inline]
unsafe fn get_string(cf_string: CFStringRef) -> Option<String> {
    if !cf_string.is_null() {
        let mut buf: [i8; 255] = [0; 255];
        let success = CFStringGetCString(
            cf_string,
            buf.as_mut_ptr(),
            buf.len() as _,
            kCFStringEncodingUTF8,
        );
        if success != 0 {
            let name: &CStr = CStr::from_ptr(buf.as_ptr());
            if let Ok(name) = name.to_str() {
                return Some(name.to_string());
            }
        }
    }
    None
}

#[inline]
unsafe fn get_layout() -> (TISInputSourceRef, *const u8) {
    let mut keyboard = TISCopyCurrentKeyboardInputSource();
    let mut layout = null_mut();
    if !keyboard.is_null() {
        layout = TISGetInputSourceProperty(keyboard, kTISPropertyUnicodeKeyLayoutData);
    }
    if layout.is_null() {
        if !keyboard.is_null() {
            CFRelease(keyboard);
        }
        // https://github.com/microsoft/vscode/issues/23833
        keyboard = TISCopyCurrentKeyboardLayoutInputSource();
        if !keyboard.is_null() {
            layout = TISGetInputSourceProperty(keyboard, kTISPropertyUnicodeKeyLayoutData);
        }
    }
    if layout.is_null() {
        if !keyboard.is_null() {
            CFRelease(keyboard);
        }
        keyboard = TISCopyCurrentASCIICapableKeyboardLayoutInputSource();
        if !keyboard.is_null() {
            layout = TISGetInputSourceProperty(keyboard, kTISPropertyUnicodeKeyLayoutData);
        }
    }
    if layout.is_null() {
        if !keyboard.is_null() {
            CFRelease(keyboard);
        }
        return (null_mut(), null_mut());
    }
    let layout_ptr = CFDataGetBytePtr(layout as _);
    if layout_ptr.is_null() {
        if !keyboard.is_null() {
            CFRelease(keyboard);
        }
        return (null_mut(), null_mut());
    }
    (keyboard, layout_ptr)
}

#[inline]
fn get_map(name: &str, layout: *const u8) -> Map<char, CGKeyCode> {
    log::info!("Create keyboard map for {}", name);
    let mut keys_down: u32 = 0;
    let mut map = Map::new();
    for keycode in 0..128 {
        let mut buff = [0_u16; BUF_LEN];
        let kb_type = unsafe { LMGetKbdType() };
        let mut length: UniCharCount = 0;
        let _retval = unsafe {
            UCKeyTranslate(
                layout,
                keycode,
                kUCKeyActionDisplay as _,
                0,
                kb_type as _,
                kUCKeyTranslateDeadKeysBit as _,
                &mut keys_down,
                BUF_LEN,
                &mut length,
                &mut buff,
            )
        };
        if length > 0 {
            if let Ok(str) = String::from_utf16(&buff[..length]) {
                if let Some(chr) = str.chars().next() {
                    map.insert(chr, keycode as _);
                }
            }
        }
    }
    map
}
unsafe impl Send for Enigo {}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn scroll_delta_preserves_sign_and_clamps() {
        assert_eq!(normalize_scroll_delta(0), 0);
        assert_eq!(normalize_scroll_delta(15), -15);
        assert_eq!(normalize_scroll_delta(-15), 15);
        assert_eq!(normalize_scroll_delta(100_000), -MAX_SCROLL_DELTA);
        assert_eq!(normalize_scroll_delta(-100_000), MAX_SCROLL_DELTA);
        assert_eq!(normalize_scroll_delta(i32::MIN), MAX_SCROLL_DELTA);
        assert_eq!(normalize_scroll_delta(i32::MAX), -MAX_SCROLL_DELTA);
    }

    #[test]
    fn companion_scroll_gesture_params_maps_active_phases_only() {
        assert_eq!(companion_scroll_gesture_params(false, 2, 30, -10), None);
        assert_eq!(companion_scroll_gesture_params(true, 0, 30, -10), None);
        assert_eq!(
            companion_scroll_gesture_params(true, CG_SCROLL_PHASE_BEGAN, 12, -4),
            Some((CG_SCROLL_PHASE_BEGAN, 0.0, 0.0))
        );
        assert_eq!(
            companion_scroll_gesture_params(true, CG_SCROLL_PHASE_CHANGED, 45, -18),
            Some((CG_SCROLL_PHASE_CHANGED, 45.0, 18.0))
        );
        assert_eq!(
            companion_scroll_gesture_params(true, CG_SCROLL_PHASE_ENDED, 0, 0),
            Some((CG_SCROLL_PHASE_ENDED, 0.0, 0.0))
        );
        assert_eq!(
            companion_scroll_gesture_params(true, CG_SCROLL_PHASE_CANCELLED, 0, 0),
            Some((CG_SCROLL_PHASE_CANCELLED, 0.0, 0.0))
        );
    }

    #[test]
    fn create_scroll_gesture_event_sets_expected_core_graphics_fields() {
        let src = CGEventSource::new(CGEventSourceStateID::CombinedSessionState)
            .expect("CGEventSource");
        unsafe {
            let ev = create_scroll_gesture_event(&src, CG_SCROLL_PHASE_CHANGED, 42.0, -16.0);
            assert!(!ev.is_null());
            assert_eq!(CGEventGetType(ev), CG_EVENT_TYPE_GESTURE);
            assert_eq!(
                CGEventGetIntegerValueField(ev, CG_EVENT_GESTURE_HID_TYPE),
                IOHID_EVENT_TYPE_SCROLL
            );
            assert_eq!(
                CGEventGetIntegerValueField(ev, CG_EVENT_GESTURE_PHASE),
                CG_SCROLL_PHASE_CHANGED as i64
            );
            assert_eq!(
                CGEventGetDoubleValueField(ev, CG_EVENT_GESTURE_SCROLL_DELTA_X),
                42.0
            );
            assert_eq!(
                CGEventGetDoubleValueField(ev, CG_EVENT_GESTURE_SCROLL_DELTA_Y),
                -16.0
            );
            assert_eq!(
                CGEventGetIntegerValueField(ev, CG_EVENT_SOURCE_USER_DATA),
                ENIGO_INPUT_EXTRA_VALUE
            );
            CFRelease(ev as *const std::ffi::c_void);
        }
    }

    #[test]
    fn macos_key_event_flags_preserve_intrinsic_on_down_and_clear_on_up() {
        // Ctrl + LeftArrow down must carry Control | SecondaryFn | NumericPad for Space switching.
        let down = compute_macos_key_event_flags(
            CGEventFlags::CGEventFlagControl,
            kVK_LeftArrow,
            true,
        );
        assert!(down.contains(CGEventFlags::CGEventFlagControl));
        assert!(down.contains(CGEventFlags::CGEventFlagSecondaryFn));
        assert!(down.contains(CGEventFlags::CGEventFlagNumericPad));

        // KeyUp clears SecondaryFn & NumericPad to avoid sticky Fn/NumericPad in macOS.
        let up = compute_macos_key_event_flags(
            CGEventFlags::CGEventFlagControl,
            kVK_LeftArrow,
            false,
        );
        assert!(up.contains(CGEventFlags::CGEventFlagControl));
        assert!(!up.contains(CGEventFlags::CGEventFlagSecondaryFn));
        assert!(!up.contains(CGEventFlags::CGEventFlagNumericPad));

        // Cmd + F3 / F11 carry SecondaryFn on down and clear on up.
        let f3_down =
            compute_macos_key_event_flags(CGEventFlags::CGEventFlagCommand, kVK_F3, true);
        assert_eq!(
            f3_down,
            CGEventFlags::CGEventFlagCommand | CGEventFlags::CGEventFlagSecondaryFn
        );
        let f11_down =
            compute_macos_key_event_flags(CGEventFlags::CGEventFlagNull, kVK_F11, true);
        assert_eq!(f11_down, CGEventFlags::CGEventFlagSecondaryFn);
        let f11_up =
            compute_macos_key_event_flags(CGEventFlags::CGEventFlagNull, kVK_F11, false);
        assert_eq!(f11_up, CGEventFlags::CGEventFlagNull);

        // Plain letter Q has no intrinsic SecondaryFn/NumericPad.
        let q_down = compute_macos_key_event_flags(
            CGEventFlags::CGEventFlagControl | CGEventFlags::CGEventFlagCommand,
            kVK_ANSI_Q,
            true,
        );
        assert_eq!(
            q_down,
            CGEventFlags::CGEventFlagControl | CGEventFlags::CGEventFlagCommand
        );

        // Modifier keycodes are identified so post_key preserves CoreGraphics FlagsChanged masks.
        assert!(is_macos_modifier_keycode(kVK_Control));
        assert!(is_macos_modifier_keycode(kVK_Command));
        assert!(is_macos_modifier_keycode(kVK_Option));
        assert!(is_macos_modifier_keycode(kVK_Shift));
        assert!(!is_macos_modifier_keycode(kVK_LeftArrow));
        assert!(!is_macos_modifier_keycode(kVK_ANSI_Q));
    }

    #[test]
    fn enigo_add_flag_covers_option_and_right_side_modifiers() {
        let mut en = Enigo::default();
        en.reset_flag();
        en.add_flag(&Key::Option);
        assert!(en.flags.contains(CGEventFlags::CGEventFlagAlternate));

        en.reset_flag();
        en.add_flag(&Key::RightShift);
        en.add_flag(&Key::RightControl);
        en.add_flag(&Key::RightAlt);
        en.add_flag(&Key::RWin);
        assert!(en.flags.contains(CGEventFlags::CGEventFlagShift));
        assert!(en.flags.contains(CGEventFlags::CGEventFlagControl));
        assert!(en.flags.contains(CGEventFlags::CGEventFlagAlternate));
        assert!(en.flags.contains(CGEventFlags::CGEventFlagCommand));
    }
}

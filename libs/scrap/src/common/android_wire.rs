use base::message_proto::{
    key_event, Clipboard, ClipboardFormat, ControlKey, KeyEvent, MultiClipboards,
};

pub const KEY_UNION_NONE: i32 = 0;
pub const KEY_UNION_CONTROL_KEY: i32 = 1;
pub const KEY_UNION_CHR: i32 = 2;
pub const KEY_UNION_UNICODE: i32 = 3;
pub const KEY_UNION_SEQ: i32 = 4;

// Platform-neutral modifier bitmask mirrored in Kotlin KeyEventConverter.
pub const MOD_ALT: i32 = 1 << 0;
pub const MOD_CONTROL: i32 = 1 << 1;
pub const MOD_CAPS_LOCK: i32 = 1 << 2;
pub const MOD_META: i32 = 1 << 3;
pub const MOD_NUM_LOCK: i32 = 1 << 4;
pub const MOD_RSHIFT: i32 = 1 << 5;
pub const MOD_SHIFT: i32 = 1 << 6;
pub const MOD_RALT: i32 = 1 << 7;
pub const MOD_RCONTROL: i32 = 1 << 8;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AndroidKeyEventScalars {
    pub down: bool,
    pub press: bool,
    pub mode: i32,
    pub union_kind: i32,
    pub code: i32,
    pub modifiers_mask: i32,
    pub seq: String,
}

pub fn unpack_key_event_scalars(event: &KeyEvent) -> AndroidKeyEventScalars {
    let (union_kind, code, seq) = match &event.union {
        Some(key_event::Union::ControlKey(ck)) => (KEY_UNION_CONTROL_KEY, ck.value(), String::new()),
        Some(key_event::Union::Chr(c)) => (KEY_UNION_CHR, *c as i32, String::new()),
        Some(key_event::Union::Unicode(u)) => (KEY_UNION_UNICODE, *u as i32, String::new()),
        Some(key_event::Union::Seq(s)) => (KEY_UNION_SEQ, 0, s.clone()),
        _ => (KEY_UNION_NONE, 0, String::new()),
    };

    let mut modifiers_mask = 0;
    for m in &event.modifiers {
        let bit = match m.enum_value() {
            Ok(ControlKey::Alt) => MOD_ALT,
            Ok(ControlKey::Control) => MOD_CONTROL,
            Ok(ControlKey::CapsLock) => MOD_CAPS_LOCK,
            Ok(ControlKey::Meta) => MOD_META,
            Ok(ControlKey::NumLock) => MOD_NUM_LOCK,
            Ok(ControlKey::RShift) => MOD_RSHIFT,
            Ok(ControlKey::Shift) => MOD_SHIFT,
            Ok(ControlKey::RAlt) => MOD_RALT,
            Ok(ControlKey::RControl) => MOD_RCONTROL,
            _ => 0,
        };
        modifiers_mask |= bit;
    }

    AndroidKeyEventScalars {
        down: event.down,
        press: event.press,
        mode: event.mode.value(),
        union_kind,
        code,
        modifiers_mask,
        seq,
    }
}

pub fn build_text_multi_clipboards(text: String) -> MultiClipboards {
    let mut cb = Clipboard::new();
    cb.format = ClipboardFormat::Text.into();
    cb.content = text.into_bytes().into();
    let mut mcb = MultiClipboards::new();
    mcb.clipboards.push(cb);
    mcb
}

pub fn extract_text_from_clipboard(cb: &Clipboard) -> Option<String> {
    if cb.format.enum_value() != Ok(ClipboardFormat::Text) {
        return None;
    }
    String::from_utf8(cb.content.to_vec()).ok()
}

pub fn extract_text_from_multi_clipboards(mcb: &MultiClipboards) -> Option<String> {
    mcb.clipboards
        .iter()
        .find_map(extract_text_from_clipboard)
}

#[cfg(test)]
mod tests {
    use super::*;
    use base::message_proto::KeyboardMode;
    use hbb_common::protobuf::EnumOrUnknown;

    #[test]
    fn unpack_control_key_with_modifiers() {
        let mut ke = KeyEvent::new();
        ke.down = true;
        ke.press = false;
        ke.mode = EnumOrUnknown::new(KeyboardMode::Map);
        ke.set_control_key(ControlKey::LockScreen);
        ke.modifiers = vec![
            EnumOrUnknown::new(ControlKey::Control),
            EnumOrUnknown::new(ControlKey::Shift),
            EnumOrUnknown::new(ControlKey::RAlt),
        ];

        let scalars = unpack_key_event_scalars(&ke);
        assert!(scalars.down);
        assert!(!scalars.press);
        assert_eq!(scalars.mode, KeyboardMode::Map as i32);
        assert_eq!(scalars.union_kind, KEY_UNION_CONTROL_KEY);
        assert_eq!(scalars.code, ControlKey::LockScreen as i32);
        assert_eq!(scalars.modifiers_mask, MOD_CONTROL | MOD_SHIFT | MOD_RALT);
        assert!(scalars.seq.is_empty());

        let mut notif = KeyEvent::new();
        notif.press = true;
        notif.set_control_key(ControlKey::OpenNotifications);
        let notif_scalars = unpack_key_event_scalars(&notif);
        assert_eq!(notif_scalars.union_kind, KEY_UNION_CONTROL_KEY);
        assert_eq!(notif_scalars.code, 102);
        assert_eq!(notif_scalars.code, ControlKey::OpenNotifications as i32);
    }

    #[test]
    fn unpack_seq_and_chr_and_unicode() {
        let mut seq_ke = KeyEvent::new();
        seq_ke.press = true;
        seq_ke.mode = EnumOrUnknown::new(KeyboardMode::Legacy);
        seq_ke.set_seq("你好Vibe".to_string());
        let s = unpack_key_event_scalars(&seq_ke);
        assert_eq!(s.union_kind, KEY_UNION_SEQ);
        assert_eq!(s.code, 0);
        assert_eq!(s.seq, "你好Vibe");
        assert!(s.press);

        let mut chr_ke = KeyEvent::new();
        chr_ke.down = true;
        chr_ke.mode = EnumOrUnknown::new(KeyboardMode::Translate);
        chr_ke.set_chr(0x41);
        let c = unpack_key_event_scalars(&chr_ke);
        assert_eq!(c.union_kind, KEY_UNION_CHR);
        assert_eq!(c.code, 0x41);

        let mut uni_ke = KeyEvent::new();
        uni_ke.press = true;
        uni_ke.set_unicode(0x4E2D);
        let u = unpack_key_event_scalars(&uni_ke);
        assert_eq!(u.union_kind, KEY_UNION_UNICODE);
        assert_eq!(u.code, 0x4E2D);
    }

    #[test]
    fn host_text_clipboard_roundtrip_and_filtering() {
        let mcb = build_text_multi_clipboards("hello vibe".to_string());
        assert_eq!(
            extract_text_from_multi_clipboards(&mcb).as_deref(),
            Some("hello vibe")
        );

        let mut html_only = MultiClipboards::new();
        let mut html_cb = Clipboard::new();
        html_cb.format = ClipboardFormat::Html.into();
        html_cb.content = b"<b>hi</b>".to_vec().into();
        html_only.clipboards.push(html_cb);
        assert_eq!(extract_text_from_multi_clipboards(&html_only), None);
    }
}

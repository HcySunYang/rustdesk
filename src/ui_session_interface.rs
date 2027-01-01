use crate::{
    common::{get_supported_keyboard_modes, is_keyboard_mode_supported},
    input::{
        MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT, MOUSE_SCROLL_DIR_MASK, MOUSE_SCROLL_DIR_NATURAL,
        MOUSE_SCROLL_DIR_SHIFT, MOUSE_SCROLL_DIR_TRADITIONAL, MOUSE_TYPE_DOWN, MOUSE_TYPE_MASK,
        MOUSE_TYPE_TRACKPAD, MOUSE_TYPE_UP, MOUSE_TYPE_WHEEL,
    },
    ui_interface::use_texture_render,
};
use async_trait::async_trait;
#[cfg(not(feature = "flutter"))]
use base::fs;
use base::{config::keys, message_proto::*};
#[cfg(feature = "flutter")]
use bytes::Bytes;
use hbb_common::{
    allow_err,
    config::{Config, LocalConfig, PeerConfig},
    get_version_number, log,
    rendezvous_proto::ConnType,
    tokio::{
        self,
        sync::mpsc,
        time::{Duration as TokioDuration, Instant},
    },
    whoami, SessionID, Stream,
};
use rdev::{Event, EventType::*, KeyCode};
#[cfg(all(
    any(feature = "vram", target_os = "macos", target_os = "ios"),
    feature = "flutter"
))]
use std::ffi::c_void;
use std::{
    collections::HashMap,
    ops::{Deref, DerefMut},
    str::FromStr,
    sync::{
        atomic::{AtomicU8, AtomicUsize, Ordering},
        Arc, Mutex, RwLock,
    },
    time::SystemTime,
};
use uuid::Uuid;

use crate::client::io_loop::Remote;
use crate::client::{
    check_if_retry, handle_hash, handle_login_error, handle_login_from_ui, handle_test_delay,
    input_os_password, send_mouse, send_pointer_device_event, FileManager, Key, LoginConfigHandler,
    QualityStatus, KEY_MAP,
};
#[cfg(not(any(target_os = "android", target_os = "ios")))]
use crate::common::GrabState;
use crate::keyboard;
use crate::{client::Data, client::Interface};

#[cfg(any(target_os = "android", target_os = "ios", test))]
#[path = "platform/mobile_wheel.rs"]
mod mobile_wheel;

const CHANGE_RESOLUTION_VALID_TIMEOUT_SECS: u64 = 15;

#[derive(Clone, Default)]
pub struct Session<T: InvokeUiSession> {
    pub password: String,
    pub args: Vec<String>,
    pub lc: Arc<RwLock<LoginConfigHandler>>,
    pub sender: Arc<RwLock<Option<mpsc::UnboundedSender<Data>>>>,
    pub thread: Arc<Mutex<Option<std::thread::JoinHandle<()>>>>,
    pub ui_handler: T,
    pub server_keyboard_enabled: Arc<RwLock<bool>>,
    pub server_file_transfer_enabled: Arc<RwLock<bool>>,
    pub server_clipboard_enabled: Arc<RwLock<bool>>,
    pub last_change_display: Arc<Mutex<ChangeDisplayRecord>>,
    pub connection_round_state: Arc<Mutex<ConnectionRoundState>>,
    pub printer_names: Arc<RwLock<HashMap<i32, String>>>,
    // Indicate whether the session is reconnected.
    // Used to auto start file transfer after reconnection.
    pub reconnect_count: Arc<AtomicUsize>,
    pub last_audit_note: Arc<Mutex<String>>,
    pub audit_guid: Arc<Mutex<String>>,
    // Session-scoped bitmask of virtual keyboard modifiers currently held down via
    // `Session::input_key(..., press: false)` so `Session::send_mouse` includes them in
    // `MouseEvent.modifiers` (preventing macOS `fix_modifiers` from force-releasing held
    // modifiers on `MOUSE_TYPE_DOWN`).
    pub held_virtual_modifiers: Arc<AtomicU8>,
    // Every cursor shape as the peer sent it, compressed, by the id the UI knows it by. The
    // peer sends a shape once, and a window asks for it whenever it has to draw it again.
    #[cfg(feature = "flutter")]
    pub cursor_shapes: Arc<RwLock<HashMap<u64, CursorData>>>,
}

#[derive(Clone)]
pub struct SessionPermissionConfig {
    pub lc: Arc<RwLock<LoginConfigHandler>>,
    pub server_keyboard_enabled: Arc<RwLock<bool>>,
    pub server_file_transfer_enabled: Arc<RwLock<bool>>,
    pub server_clipboard_enabled: Arc<RwLock<bool>>,
}

pub struct ChangeDisplayRecord {
    time: Instant,
    display: i32,
    width: i32,
    height: i32,
}

enum ConnectionState {
    Connecting,
    Connected,
    Disconnected,
}

/// ConnectionRoundState is used to control the reconnecting logic.
pub struct ConnectionRoundState {
    round: u32,
    state: ConnectionState,
}

impl ConnectionRoundState {
    pub fn new_round(&mut self) -> u32 {
        self.round += 1;
        self.state = ConnectionState::Connecting;
        self.round
    }

    pub fn set_connected(&mut self) {
        self.state = ConnectionState::Connected;
    }

    pub fn is_round_gt(&self, round: u32) -> bool {
        if round == u32::MAX && self.round == 0 {
            true
        } else {
            round < self.round
        }
    }

    pub fn set_disconnected(&mut self, round: u32) -> bool {
        if self.is_round_gt(round) {
            false
        } else {
            self.state = ConnectionState::Disconnected;
            true
        }
    }

    pub fn is_connected(&self) -> bool {
        matches!(self.state, ConnectionState::Connected)
    }
}

impl Default for ConnectionRoundState {
    fn default() -> Self {
        Self {
            round: 0,
            state: ConnectionState::Connecting,
        }
    }
}

impl Default for ChangeDisplayRecord {
    fn default() -> Self {
        Self {
            time: Instant::now()
                - TokioDuration::from_secs(CHANGE_RESOLUTION_VALID_TIMEOUT_SECS + 1),
            display: 0,
            width: 0,
            height: 0,
        }
    }
}

impl ChangeDisplayRecord {
    fn new(display: i32, width: i32, height: i32) -> Self {
        Self {
            time: Instant::now(),
            display,
            width,
            height,
        }
    }

    pub fn is_the_same_record(&self, display: i32, width: i32, height: i32) -> bool {
        self.time.elapsed().as_secs() < CHANGE_RESOLUTION_VALID_TIMEOUT_SECS
            && self.display == display
            && self.width == width
            && self.height == height
    }
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
impl SessionPermissionConfig {
    pub fn is_text_clipboard_required(&self) -> bool {
        *self.server_clipboard_enabled.read().unwrap()
            && *self.server_keyboard_enabled.read().unwrap()
            && !self.lc.read().unwrap().disable_clipboard.v
            && !self.lc.read().unwrap().view_only.v
    }

    #[cfg(feature = "unix-file-copy-paste")]
    pub fn is_file_clipboard_required(&self) -> bool {
        let lc = self.lc.read().unwrap();
        *self.server_keyboard_enabled.read().unwrap()
            && *self.server_file_transfer_enabled.read().unwrap()
            && lc.enable_file_copy_paste.v
            && !lc.view_only.v
    }
}

impl<T: InvokeUiSession> Session<T> {
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    pub fn get_permission_config(&self) -> SessionPermissionConfig {
        SessionPermissionConfig {
            lc: self.lc.clone(),
            server_keyboard_enabled: self.server_keyboard_enabled.clone(),
            server_file_transfer_enabled: self.server_file_transfer_enabled.clone(),
            server_clipboard_enabled: self.server_clipboard_enabled.clone(),
        }
    }

    pub fn is_file_transfer(&self) -> bool {
        self.lc
            .read()
            .unwrap()
            .conn_type
            .eq(&ConnType::FILE_TRANSFER)
    }

    pub fn is_default(&self) -> bool {
        self.lc
            .read()
            .unwrap()
            .conn_type
            .eq(&ConnType::DEFAULT_CONN)
    }

    pub fn is_view_camera(&self) -> bool {
        self.lc.read().unwrap().conn_type.eq(&ConnType::VIEW_CAMERA)
    }

    pub fn is_terminal(&self) -> bool {
        self.lc.read().unwrap().conn_type.eq(&ConnType::TERMINAL)
    }

    pub fn is_port_forward(&self) -> bool {
        let conn_type = self.lc.read().unwrap().conn_type;
        conn_type == ConnType::PORT_FORWARD || conn_type == ConnType::RDP
    }

    #[cfg(not(target_os = "android"))]
    pub fn is_rdp(&self) -> bool {
        self.lc.read().unwrap().conn_type.eq(&ConnType::RDP)
    }

    #[cfg(feature = "flutter")]
    pub fn is_multi_ui_session(&self) -> bool {
        self.ui_handler.is_multi_ui_session()
    }

    pub fn get_view_style(&self) -> String {
        self.lc.read().unwrap().view_style.clone()
    }

    pub fn get_scroll_style(&self) -> String {
        self.lc.read().unwrap().scroll_style.clone()
    }

    pub fn get_edge_scroll_edge_thickness(&self) -> i32 {
        self.lc.read().unwrap().edge_scroll_edge_thickness
    }

    pub fn get_image_quality(&self) -> String {
        self.lc.read().unwrap().image_quality.clone()
    }

    pub fn get_custom_image_quality(&self) -> Vec<i32> {
        self.lc.read().unwrap().custom_image_quality.clone()
    }

    pub fn get_peer_version(&self) -> i64 {
        self.lc.read().unwrap().version.clone()
    }

    pub fn get_trackpad_speed(&self) -> i32 {
        self.lc.read().unwrap().trackpad_speed
    }

    pub fn fallback_keyboard_mode(&self) -> String {
        let peer_version = self.get_peer_version();
        let platform = self.peer_platform();

        let supported_modes = get_supported_keyboard_modes(peer_version, &platform);
        if let Some(mode) = supported_modes.first() {
            return mode.to_string();
        } else {
            if self.get_peer_version() >= get_version_number("1.2.0") {
                return KeyboardMode::Map.to_string();
            } else {
                return KeyboardMode::Legacy.to_string();
            }
        }
    }

    // Caution: This function must be called after peer info is received.
    pub fn get_keyboard_mode(&self) -> String {
        let mode = self.lc.read().unwrap().keyboard_mode.clone();
        let keyboard_mode = KeyboardMode::from_str(&mode);

        // Note: peer_version is 0 before peer info is received.
        let peer_version = self.get_peer_version();
        let platform = self.peer_platform();

        // Saved keyboard mode still exists in this version.
        if let Ok(mode) = keyboard_mode {
            if is_keyboard_mode_supported(&mode, peer_version, &platform) {
                return mode.to_string();
            }
        }
        self.fallback_keyboard_mode()
    }

    pub fn is_keyboard_mode_supported(&self, mode: String) -> bool {
        if let Ok(mode) = KeyboardMode::from_str(&mode[..]) {
            crate::common::is_keyboard_mode_supported(
                &mode,
                self.get_peer_version(),
                &self.peer_platform(),
            )
        } else {
            false
        }
    }

    pub fn save_keyboard_mode(&self, value: String) {
        self.lc.write().unwrap().save_keyboard_mode(value);
    }

    pub fn get_reverse_mouse_wheel(&self) -> String {
        self.lc.read().unwrap().reverse_mouse_wheel.clone()
    }

    pub fn get_displays_as_individual_windows(&self) -> String {
        self.lc
            .read()
            .unwrap()
            .displays_as_individual_windows
            .clone()
    }

    pub fn get_use_all_my_displays_for_the_remote_session(&self) -> String {
        self.lc
            .read()
            .unwrap()
            .use_all_my_displays_for_the_remote_session
            .clone()
    }

    pub fn save_reverse_mouse_wheel(&self, value: String) {
        self.lc.write().unwrap().save_reverse_mouse_wheel(value);
    }

    pub fn save_displays_as_individual_windows(&self, value: String) {
        self.lc
            .write()
            .unwrap()
            .save_displays_as_individual_windows(value);
    }

    pub fn save_use_all_my_displays_for_the_remote_session(&self, value: String) {
        self.lc
            .write()
            .unwrap()
            .save_use_all_my_displays_for_the_remote_session(value);
    }

    pub fn save_view_style(&self, value: String) {
        self.lc.write().unwrap().save_view_style(value);
    }

    pub fn save_scroll_style(&self, value: String) {
        self.lc.write().unwrap().save_scroll_style(value);
    }

    pub fn save_edge_scroll_edge_thickness(&self, value: i32) {
        self.lc
            .write()
            .unwrap()
            .save_edge_scroll_edge_thickness(value);
    }

    pub fn save_flutter_option(&self, k: String, v: String) {
        self.lc.write().unwrap().save_ui_flutter(k, v);
    }

    pub fn get_flutter_option(&self, k: String) -> String {
        self.lc.read().unwrap().get_ui_flutter(&k)
    }

    pub fn toggle_option(&self, name: String) {
        let msg = self.lc.write().unwrap().toggle_option(name.clone());
        #[cfg(all(target_os = "windows", not(feature = "flutter")))]
        if name == keys::OPTION_ENABLE_FILE_COPY_PASTE {
            self.send(Data::ToggleClipboardFile);
        }
        if let Some(msg) = msg {
            self.send(Data::Message(msg));
        }
    }

    pub fn toggle_privacy_mode(&self, impl_key: String, on: bool) {
        let mut misc = Misc::new();
        misc.set_toggle_privacy_mode(TogglePrivacyMode {
            impl_key,
            on,
            ..Default::default()
        });
        let mut msg_out = Message::new();
        msg_out.set_misc(misc);
        self.send(Data::Message(msg_out));
    }

    pub fn get_toggle_option(&self, name: String) -> bool {
        self.lc.read().unwrap().get_toggle_option(&name)
    }

    #[cfg(not(feature = "flutter"))]
    pub fn is_privacy_mode_supported(&self) -> bool {
        self.lc.read().unwrap().is_privacy_mode_supported()
    }

    #[cfg(not(target_os = "ios"))]
    pub fn is_text_clipboard_required(&self) -> bool {
        *self.server_clipboard_enabled.read().unwrap()
            && *self.server_keyboard_enabled.read().unwrap()
            && !self.lc.read().unwrap().disable_clipboard.v
            && !self.lc.read().unwrap().view_only.v
    }

    #[cfg(any(feature = "flutter", target_os = "ios", test))]
    pub fn can_send_ios_upstream_clipboard(&self) -> bool {
        let (view_only, disable_clipboard) = {
            let lc = self.lc.read().unwrap();
            (lc.view_only.v, lc.disable_clipboard.v)
        };
        let server_clipboard_enabled = *self.server_clipboard_enabled.read().unwrap();
        let server_keyboard_enabled = *self.server_keyboard_enabled.read().unwrap();
        is_ios_upstream_clipboard_allowed(
            self.is_file_transfer(),
            self.is_port_forward(),
            view_only,
            disable_clipboard,
            server_clipboard_enabled,
            server_keyboard_enabled,
        )
    }

    #[cfg(any(feature = "flutter", target_os = "ios", test))]
    pub fn send_ios_upstream_clipboard_json(&self, payload_json: &str) {
        if !self.can_send_ios_upstream_clipboard() {
            return;
        }
        match build_ios_upstream_clipboard_message(payload_json) {
            Ok(msg) => {
                self.send(Data::Message(msg));
            }
            Err(reason) => {
                // SECURITY: Never log clipboard plaintext, base64 payload, or raw JSON.
                log::warn!("Invalid vibe-ios-send-clipboard payload: {}", reason);
            }
        }
    }

    #[cfg(any(target_os = "windows", feature = "unix-file-copy-paste"))]
    pub fn is_file_clipboard_required(&self) -> bool {
        let lc = self.lc.read().unwrap();
        *self.server_keyboard_enabled.read().unwrap()
            && *self.server_file_transfer_enabled.read().unwrap()
            && lc.enable_file_copy_paste.v
            && !lc.view_only.v
    }

    #[cfg(feature = "flutter")]
    pub fn refresh_video(&self, display: i32) {
        if crate::common::is_support_multi_ui_session_num(self.lc.read().unwrap().version) {
            self.send(Data::Message(LoginConfigHandler::refresh_display(
                display as _,
            )));
        } else {
            self.send(Data::Message(LoginConfigHandler::refresh()));
        }
    }

    pub fn toggle_virtual_display(&self, index: i32, on: bool) {
        self.toggle_virtual_display_with_mode(index, on, 0, 0, true);
    }

    pub fn toggle_virtual_display_with_mode(
        &self,
        index: i32,
        on: bool,
        width: u32,
        height: u32,
        hidpi: bool,
    ) {
        let mut misc = Misc::new();
        misc.set_toggle_virtual_display(ToggleVirtualDisplay {
            display: index,
            on,
            width,
            height,
            hidpi,
            ..Default::default()
        });
        let mut msg_out = Message::new();
        msg_out.set_misc(misc);
        self.send(Data::Message(msg_out));
    }

    #[cfg(not(feature = "flutter"))]
    pub fn refresh_video(&self, _display: i32) {
        self.send(Data::Message(LoginConfigHandler::refresh()));
    }

    pub fn record_screen(&self, start: bool) {
        self.send(Data::RecordScreen(start));
    }

    pub fn is_screenshot_supported(&self) -> bool {
        crate::common::is_support_screenshot_num(self.lc.read().unwrap().version)
    }

    pub fn take_screenshot(&self, display: i32, sid: String) {
        self.send(Data::TakeScreenshot((display, sid)));
    }

    pub fn is_recording(&self) -> bool {
        self.lc.read().unwrap().record_state
    }

    pub fn save_custom_image_quality(&self, custom_image_quality: i32) {
        let msg = self
            .lc
            .write()
            .unwrap()
            .save_custom_image_quality(custom_image_quality);
        self.send(Data::Message(msg));
    }

    pub fn save_image_quality(&self, value: String) {
        let msg = self.lc.write().unwrap().save_image_quality(value);
        if let Some(msg) = msg {
            self.send(Data::Message(msg));
        }
    }

    pub fn save_trackpad_speed(&self, trackpad_speed: i32) {
        self.lc.write().unwrap().save_trackpad_speed(trackpad_speed);
    }

    pub fn set_custom_fps(&self, custom_fps: i32) {
        let msg = self.lc.write().unwrap().set_custom_fps(custom_fps, true);
        self.send(Data::Message(msg));
    }

    pub fn get_remember(&self) -> bool {
        self.lc.read().unwrap().remember
    }

    #[cfg(not(feature = "flutter"))]
    pub fn set_write_override(
        &mut self,
        job_id: i32,
        file_num: i32,
        is_override: bool,
        remember: bool,
        is_upload: bool,
    ) -> bool {
        self.send(Data::SetConfirmOverrideFile((
            job_id,
            file_num,
            is_override,
            remember,
            is_upload,
        )));
        true
    }

    pub fn alternative_codecs(&self) -> (bool, bool, bool, bool) {
        let luid = self.lc.read().unwrap().adapter_luid;
        let mark_unsupported = self.lc.read().unwrap().mark_unsupported.clone();
        let decoder = scrap::codec::Decoder::supported_decodings(
            None,
            use_texture_render(),
            luid,
            &mark_unsupported,
        );
        let mut vp8 = decoder.ability_vp8 > 0;
        let mut av1 = decoder.ability_av1 > 0;
        let mut h264 = decoder.ability_h264 > 0;
        let mut h265 = decoder.ability_h265 > 0;
        let enc = &self.lc.read().unwrap().supported_encoding;
        vp8 = vp8 && enc.vp8;
        av1 = av1 && enc.av1;
        h264 = h264 && enc.h264;
        h265 = h265 && enc.h265;
        (vp8, av1, h264, h265)
    }

    pub fn update_supported_decodings(&self) {
        let msg = self.lc.write().unwrap().update_supported_decodings();
        self.send(Data::Message(msg));
    }

    pub fn use_texture_render_changed(&self) {
        self.send(Data::ResetDecoder(None));
        self.update_supported_decodings();
        self.send(Data::Message(LoginConfigHandler::refresh()));
    }

    pub fn restart_remote_device(&self) {
        let mut lc = self.lc.write().unwrap();
        lc.mark_restarting_remote_device();
        let msg = lc.restart_remote_device();
        self.send(Data::Message(msg));
    }

    pub fn get_audit_server(&self, typ: String) -> String {
        if LocalConfig::get_option("access_token").is_empty() {
            return "".to_owned();
        }
        crate::get_audit_server(
            Config::get_option("api-server"),
            Config::get_option("custom-rendezvous-server"),
            typ,
        )
    }

    pub fn send_note(&self, note: String) {
        let url = self.get_audit_server("conn".to_string());
        let id = self.get_id();
        let session_id = self.lc.read().unwrap().session_id;
        *self.last_audit_note.lock().unwrap() = note.clone();
        std::thread::spawn(move || {
            send_note(url, id, session_id, note);
        });
    }

    #[cfg(not(feature = "flutter"))]
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    pub fn is_xfce(&self) -> bool {
        crate::platform::is_xfce()
    }

    pub fn remove_port_forward(&self, port: i32) {
        let mut config = self.load_config();
        config.port_forwards = config
            .port_forwards
            .drain(..)
            .filter(|x| x.0 != port)
            .collect();
        self.save_config(config);
        self.send(Data::RemovePortForward(port));
    }

    pub fn add_port_forward(&self, port: i32, remote_host: String, remote_port: i32) {
        let mut config = self.load_config();
        if config
            .port_forwards
            .iter()
            .filter(|x| x.0 == port)
            .next()
            .is_some()
        {
            return;
        }
        let pf = (port, remote_host, remote_port);
        config.port_forwards.push(pf.clone());
        self.save_config(config);
        self.send(Data::AddPortForward(pf));
    }

    pub fn get_option(&self, k: String) -> String {
        if k.eq("remote_dir") {
            return self.lc.read().unwrap().get_remote_dir();
        }
        self.lc.read().unwrap().get_option(&k)
    }

    pub fn set_option(&self, k: String, mut v: String) {
        if k == keys::OPTION_MAX_BITRATE_MBPS {
            let Some((normalized, msg)) = build_max_bitrate_option_message(&v) else {
                log::warn!("Ignoring invalid {}: {:?}", keys::OPTION_MAX_BITRATE_MBPS, v);
                return;
            };
            self.lc.write().unwrap().set_option(k, normalized);
            self.send(Data::Message(msg));
            return;
        }
        if k == keys::OPTION_VIBE_RETINA_CAPTURE_MODE {
            let Some((normalized, msg)) = build_retina_capture_mode_option_message(&v) else {
                log::warn!(
                    "Ignoring invalid {}: {:?}",
                    keys::OPTION_VIBE_RETINA_CAPTURE_MODE,
                    v
                );
                return;
            };
            self.lc.write().unwrap().set_option(k, normalized);
            self.send(Data::Message(msg));
            return;
        }
        let mut lc = self.lc.write().unwrap();
        if k.eq("remote_dir") {
            v = lc.get_all_remote_dir(v);
        }
        lc.set_option(k, v);
    }

    #[inline]
    pub fn load_config(&self) -> PeerConfig {
        self.lc.read().unwrap().load_config()
    }

    #[inline]
    pub(super) fn save_config(&self, config: PeerConfig) {
        self.lc.write().unwrap().save_config(config);
    }

    pub fn is_restarting_remote_device(&self) -> bool {
        self.lc.read().unwrap().is_restarting_remote_device()
    }

    #[inline]
    pub fn peer_platform(&self) -> String {
        self.lc.read().unwrap().info.platform.clone()
    }

    pub fn get_platform(&self, is_remote: bool) -> String {
        if is_remote {
            self.peer_platform()
        } else {
            whoami::platform().to_string()
        }
    }

    pub fn get_path_sep(&self, is_remote: bool) -> &'static str {
        let p = self.get_platform(is_remote);
        if &p == crate::PLATFORM_WINDOWS {
            return "\\";
        } else {
            return "/";
        }
    }

    pub fn input_os_password(&self, pass: String, activate: bool) {
        input_os_password(pass, activate, self.clone());
    }

    #[cfg(not(feature = "flutter"))]
    pub fn get_chatbox(&self) -> String {
        #[cfg(feature = "inline")]
        return crate::ui::inline::get_chatbox();
        #[cfg(not(feature = "inline"))]
        return "".to_owned();
    }

    pub fn swap_modifier_key(&self, msg: &mut KeyEvent) {
        let allow_swap_key = self.get_toggle_option("allow_swap_key".to_string());
        if allow_swap_key {
            if let Some(key_event::Union::ControlKey(ck)) = msg.union {
                let ck = ck.enum_value_or_default();
                let ck = match ck {
                    ControlKey::Control => ControlKey::Meta,
                    ControlKey::Meta => ControlKey::Control,
                    ControlKey::RControl => ControlKey::Meta,
                    ControlKey::RWin => ControlKey::Control,
                    _ => ck,
                };
                msg.set_control_key(ck);
            }
            msg.modifiers = msg
                .modifiers
                .iter()
                .map(|ck| {
                    let ck = ck.enum_value_or_default();
                    let ck = match ck {
                        ControlKey::Control => ControlKey::Meta,
                        ControlKey::Meta => ControlKey::Control,
                        ControlKey::RControl => ControlKey::Meta,
                        ControlKey::RWin => ControlKey::Control,
                        _ => ck,
                    };
                    hbb_common::protobuf::EnumOrUnknown::new(ck)
                })
                .collect();

            let code = msg.chr();
            if code != 0 {
                let mut peer = self.peer_platform().to_lowercase();
                peer.retain(|c| !c.is_whitespace());

                let key = match peer.as_str() {
                    "windows" => {
                        let key = rdev::win_key_from_scancode(code);
                        let key = match key {
                            rdev::Key::ControlLeft => rdev::Key::MetaLeft,
                            rdev::Key::MetaLeft => rdev::Key::ControlLeft,
                            rdev::Key::ControlRight => rdev::Key::MetaLeft,
                            rdev::Key::MetaRight => rdev::Key::ControlLeft,
                            _ => key,
                        };
                        rdev::win_scancode_from_key(key).unwrap_or_default()
                    }
                    "macos" => {
                        let key = rdev::macos_key_from_code(code as _);
                        let key = match key {
                            rdev::Key::ControlLeft => rdev::Key::MetaLeft,
                            rdev::Key::MetaLeft => rdev::Key::ControlLeft,
                            rdev::Key::ControlRight => rdev::Key::MetaLeft,
                            rdev::Key::MetaRight => rdev::Key::ControlLeft,
                            _ => key,
                        };
                        rdev::macos_keycode_from_key(key).unwrap_or_default() as _
                    }
                    _ => {
                        let key = rdev::linux_key_from_code(code);
                        let key = match key {
                            rdev::Key::ControlLeft => rdev::Key::MetaLeft,
                            rdev::Key::MetaLeft => rdev::Key::ControlLeft,
                            rdev::Key::ControlRight => rdev::Key::MetaLeft,
                            rdev::Key::MetaRight => rdev::Key::ControlLeft,
                            _ => key,
                        };
                        rdev::linux_keycode_from_key(key).unwrap_or_default()
                    }
                };
                msg.set_chr(key);
            }
        }
    }

    pub fn send_key_event(&self, evt: &KeyEvent) {
        // mode: legacy(0), map(1), translate(2), auto(3)

        let mut msg = evt.clone();
        self.swap_modifier_key(&mut msg);
        let mut msg_out = Message::new();
        msg_out.set_key_event(msg);
        self.send(Data::Message(msg_out));
    }

    pub fn send_chat(&self, text: String) {
        let mut misc = Misc::new();
        misc.set_chat_message(ChatMessage {
            text,
            ..Default::default()
        });
        let mut msg_out = Message::new();
        msg_out.set_misc(misc);
        self.send(Data::Message(msg_out));
    }

    // Terminal methods
    pub fn open_terminal(&self, terminal_id: i32, rows: u32, cols: u32) {
        let mut action = TerminalAction::new();
        action.set_open(OpenTerminal {
            terminal_id,
            rows,
            cols,
            ..Default::default()
        });
        let mut msg_out = Message::new();
        msg_out.set_terminal_action(action);
        self.send(Data::Message(msg_out));
    }

    pub fn send_terminal_input(&self, terminal_id: i32, data: String) {
        let mut action = TerminalAction::new();
        action.set_data(TerminalData {
            terminal_id,
            data: bytes::Bytes::from(data.into_bytes()),
            ..Default::default()
        });
        let mut msg_out = Message::new();
        msg_out.set_terminal_action(action);
        self.send(Data::Message(msg_out));
    }

    pub fn resize_terminal(&self, terminal_id: i32, rows: u32, cols: u32) {
        let mut action = TerminalAction::new();
        action.set_resize(ResizeTerminal {
            terminal_id,
            rows,
            cols,
            ..Default::default()
        });
        let mut msg_out = Message::new();
        msg_out.set_terminal_action(action);
        self.send(Data::Message(msg_out));
    }

    pub fn close_terminal(&self, terminal_id: i32) {
        let mut action = TerminalAction::new();
        action.set_close(CloseTerminal {
            terminal_id,
            ..Default::default()
        });
        let mut msg_out = Message::new();
        msg_out.set_terminal_action(action);
        self.send(Data::Message(msg_out));
    }

    pub fn capture_displays(&self, add: Vec<i32>, sub: Vec<i32>, set: Vec<i32>) {
        let mut misc = Misc::new();
        misc.set_capture_displays(CaptureDisplays {
            add,
            sub,
            set,
            ..Default::default()
        });
        let mut msg_out = Message::new();
        msg_out.set_misc(misc);
        self.send(Data::Message(msg_out));
    }

    pub fn switch_display(&self, display: i32) {
        let (w, h) = resolve_switch_display_resolution(
            allow_persisted_custom_resolution(),
            self.lc.read().unwrap().get_custom_resolution(display),
        );

        let mut misc = Misc::new();
        misc.set_switch_display(SwitchDisplay {
            display,
            width: w,
            height: h,
            ..Default::default()
        });
        let mut msg_out = Message::new();
        msg_out.set_misc(misc);
        self.send(Data::Message(msg_out));

        if !use_texture_render() {
            self.capture_displays(vec![], vec![], vec![display]);
        }
    }

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    pub fn enter(&self, keyboard_mode: String) {
        let session_id = self.lc.read().unwrap().session_id as u128;
        keyboard::client::change_grab_status(GrabState::Run, &keyboard_mode, session_id);
    }

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    pub fn leave(&self, keyboard_mode: String) {
        let session_id = self.lc.read().unwrap().session_id as u128;
        keyboard::client::change_grab_status(GrabState::Wait, &keyboard_mode, session_id);
    }

    fn should_use_macos_map_for_input_key(&self) -> bool {
        let platform = self.peer_platform();
        if !is_macos_peer_platform(&platform) {
            return false;
        }
        crate::common::is_keyboard_mode_supported(
            &KeyboardMode::Map,
            self.get_peer_version(),
            &platform,
        )
    }

    // flutter only TODO new input
    pub fn input_key(
        &self,
        name: &str,
        down: bool,
        press: bool,
        alt: bool,
        ctrl: bool,
        shift: bool,
        command: bool,
    ) {
        update_virtual_modifier_mask(&self.held_virtual_modifiers, name, down, press);
        if self.should_use_macos_map_for_input_key() {
            if let Some(events) =
                build_macos_map_key_events(name, down, press, alt, ctrl, shift, command)
            {
                for event in &events {
                    self.send_key_event(event);
                }
                return;
            }
        }
        let chars: Vec<char> = name.chars().collect();
        if chars.len() == 1 {
            let key = Key::_Raw(chars[0] as _);
            self._input_key(key, down, press, alt, ctrl, shift, command);
        } else {
            if let Some(key) = KEY_MAP.get(name) {
                self._input_key(key.clone(), down, press, alt, ctrl, shift, command);
            }
        }
    }

    pub fn input_string(&self, value: &str) {
        let mut key_event = KeyEvent::new();
        key_event.set_seq(value.to_owned());
        let mut msg_out = Message::new();
        msg_out.set_key_event(key_event);
        self.send(Data::Message(msg_out));
    }

    #[cfg(any(target_os = "ios"))]
    pub fn handle_flutter_raw_key_event(
        &self,
        _session_id: SessionID,
        _keyboard_mode: &str,
        _name: &str,
        _platform_code: i32,
        _position_code: i32,
        _lock_modes: i32,
        _down_or_up: bool,
    ) {
    }

    #[cfg(not(any(target_os = "ios")))]
    pub fn handle_flutter_raw_key_event(
        &self,
        session_id: SessionID,
        keyboard_mode: &str,
        name: &str,
        platform_code: i32,
        position_code: i32,
        lock_modes: i32,
        down_or_up: bool,
    ) {
        if name == "flutter_key" {
            self._handle_key_flutter_simulation(keyboard_mode, platform_code, down_or_up);
        } else {
            self._handle_raw_key_non_flutter_simulation(
                session_id,
                keyboard_mode,
                platform_code,
                position_code,
                lock_modes,
                down_or_up,
            );
        }
    }

    #[cfg(not(any(target_os = "ios")))]
    fn _handle_raw_key_non_flutter_simulation(
        &self,
        session_id: SessionID,
        keyboard_mode: &str,
        platform_code: i32,
        position_code: i32,
        lock_modes: i32,
        down_or_up: bool,
    ) {
        if position_code < 0 || platform_code < 0 {
            return;
        }
        let platform_code: u32 = platform_code as _;
        let position_code: KeyCode = position_code as _;

        #[cfg(not(target_os = "windows"))]
        let key = rdev::key_from_code(position_code) as rdev::Key;
        // Windows requires special handling
        #[cfg(target_os = "windows")]
        let key = rdev::get_win_key(platform_code, position_code);

        let event_type = if down_or_up {
            KeyPress(key)
        } else {
            KeyRelease(key)
        };
        let event = Event {
            time: SystemTime::now(),
            unicode: None,
            platform_code,
            position_code: position_code as _,
            event_type,
            usb_hid: 0,
            #[cfg(any(target_os = "windows", target_os = "macos"))]
            extra_data: 0,
        };
        keyboard::client::process_event_with_session(
            keyboard_mode,
            &event,
            Some(lock_modes),
            self,
            session_id,
        );
    }

    pub fn handle_flutter_key_event(
        &self,
        session_id: SessionID,
        keyboard_mode: &str,
        character: &str,
        usb_hid: i32,
        lock_modes: i32,
        down_or_up: bool,
    ) {
        if character == "flutter_key" {
            self._handle_key_flutter_simulation(keyboard_mode, usb_hid, down_or_up);
        } else {
            self._handle_key_non_flutter_simulation(
                session_id,
                keyboard_mode,
                character,
                usb_hid,
                lock_modes,
                down_or_up,
            );
        }
    }

    fn _handle_key_flutter_simulation(
        &self,
        _keyboard_mode: &str,
        platform_code: i32,
        down_or_up: bool,
    ) {
        // https://github.com/flutter/flutter/blob/master/packages/flutter/lib/src/services/keyboard_key.g.dart#L4356
        let ctrl_key = match platform_code {
            0x007f => Some(ControlKey::VolumeMute),
            0x0080 => Some(ControlKey::VolumeUp),
            0x0081 => Some(ControlKey::VolumeDown),
            0x0066 => Some(ControlKey::Power),
            _ => None,
        };
        let Some(ctrl_key) = ctrl_key else { return };
        let mut key_event = KeyEvent {
            mode: KeyboardMode::Translate.into(),
            down: down_or_up,
            ..Default::default()
        };
        key_event.set_control_key(ctrl_key);
        self.send_key_event(&key_event);
    }

    fn _handle_key_non_flutter_simulation(
        &self,
        session_id: SessionID,
        keyboard_mode: &str,
        character: &str,
        usb_hid: i32,
        lock_modes: i32,
        down_or_up: bool,
    ) {
        let key = rdev::usb_hid_key_from_code(usb_hid as _);

        #[cfg(any(target_os = "android", target_os = "ios"))]
        let position_code: KeyCode = 0;
        #[cfg(any(target_os = "android", target_os = "ios"))]
        let platform_code: KeyCode = 0;

        #[cfg(target_os = "windows")]
        let platform_code: u32 = rdev::win_code_from_key(key).unwrap_or(0);
        #[cfg(target_os = "windows")]
        let position_code: KeyCode = rdev::win_scancode_from_key(key).unwrap_or(0) as _;

        #[cfg(not(any(target_os = "windows", target_os = "android", target_os = "ios")))]
        let position_code: KeyCode = rdev::code_from_key(key).unwrap_or(0) as _;
        #[cfg(not(any(
            target_os = "windows",
            target_os = "android",
            target_os = "ios",
            target_os = "linux"
        )))]
        let platform_code: u32 = position_code as _;
        // For translate mode.
        // We need to set the platform code (keysym) if is AltGr.
        // https://github.com/rustdesk/rustdesk/blob/07cf1b4db5ef2f925efd3b16b87c33ce03c94809/src/keyboard.rs#L1029
        // https://github.com/flutter/flutter/issues/153811
        #[cfg(target_os = "linux")]
        let platform_code: u32 = position_code as _;

        let event_type = if down_or_up {
            KeyPress(key)
        } else {
            KeyRelease(key)
        };
        let event = Event {
            time: SystemTime::now(),
            unicode: if character.is_empty() {
                None
            } else {
                Some(rdev::UnicodeInfo {
                    name: Some(character.to_string()),
                    unicode: character.encode_utf16().collect(),
                    // is_dead: is not correct here, because flutter cannot detect deadcode for now.
                    is_dead: false,
                })
            },
            platform_code,
            position_code: position_code as _,
            event_type,
            #[cfg(any(target_os = "android", target_os = "ios"))]
            usb_hid: usb_hid as _,
            #[cfg(not(any(target_os = "android", target_os = "ios")))]
            usb_hid: 0,
            #[cfg(any(target_os = "windows", target_os = "macos"))]
            extra_data: 0,
        };
        keyboard::client::process_event_with_session(
            keyboard_mode,
            &event,
            Some(lock_modes),
            self,
            session_id,
        );
    }

    // flutter only TODO new input
    fn _input_key(
        &self,
        key: Key,
        down: bool,
        press: bool,
        alt: bool,
        ctrl: bool,
        shift: bool,
        command: bool,
    ) {
        let v = if press {
            3
        } else if down {
            1
        } else {
            0
        };
        let mut key_event = KeyEvent::new();
        match key {
            Key::Chr(chr) => {
                key_event.set_chr(chr);
            }
            Key::ControlKey(key) => {
                key_event.set_control_key(key.clone());
            }
            Key::_Raw(raw) => {
                key_event.set_chr(raw);
            }
        }

        if v == 1 {
            key_event.down = true;
        } else if v == 3 {
            key_event.press = true;
        }
        keyboard::client::legacy_modifiers(&mut key_event, alt, ctrl, shift, command);
        key_event.mode = KeyboardMode::Legacy.into();

        self.send_key_event(&key_event);
    }

    pub fn send_touch_scale(&self, scale: i32, alt: bool, ctrl: bool, shift: bool, command: bool) {
        let scale_evt = TouchScaleUpdate {
            scale,
            ..Default::default()
        };
        let mut touch_evt = TouchEvent::new();
        touch_evt.set_scale_update(scale_evt);
        let mut evt = PointerDeviceEvent::new();
        evt.set_touch_event(touch_evt);
        send_pointer_device_event(evt, alt, ctrl, shift, command, self);
    }

    pub fn send_touch_pan_event(
        &self,
        event: &str,
        x: i32,
        y: i32,
        alt: bool,
        ctrl: bool,
        shift: bool,
        command: bool,
    ) {
        let mut touch_evt = TouchEvent::new();
        match event {
            "pan_start" => {
                touch_evt.set_pan_start(TouchPanStart {
                    x,
                    y,
                    ..Default::default()
                });
            }
            "pan_update" => {
                let (x, y) = self.get_scroll_xy((x, y));
                touch_evt.set_pan_update(TouchPanUpdate {
                    x,
                    y,
                    ..Default::default()
                });
            }
            "pan_end" => {
                touch_evt.set_pan_end(TouchPanEnd {
                    x,
                    y,
                    ..Default::default()
                });
            }
            _ => {
                log::warn!("unknown touch pan event: {}", event);
                return;
            }
        };
        let mut evt = PointerDeviceEvent::new();
        evt.set_touch_event(touch_evt);
        send_pointer_device_event(evt, alt, ctrl, shift, command, self);
    }

    #[inline]
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    fn is_scroll_reverse_mode(&self) -> bool {
        self.lc.read().unwrap().reverse_mouse_wheel.eq("Y")
    }

    #[inline]
    fn get_scroll_xy(&self, xy: (i32, i32)) -> (i32, i32) {
        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        if self.is_scroll_reverse_mode() {
            return (-xy.0, -xy.1);
        }
        xy
    }
}

#[cfg(any(not(any(target_os = "android", target_os = "ios")), test))]
#[inline]
fn flip_trackpad_scroll_dir_mask(mask: i32) -> i32 {
    let dir = (mask >> MOUSE_SCROLL_DIR_SHIFT) & MOUSE_SCROLL_DIR_MASK;
    let flipped = match dir {
        MOUSE_SCROLL_DIR_NATURAL => Some(MOUSE_SCROLL_DIR_TRADITIONAL),
        MOUSE_SCROLL_DIR_TRADITIONAL => Some(MOUSE_SCROLL_DIR_NATURAL),
        _ => None,
    };
    if let Some(new_dir) = flipped {
        (mask & !(MOUSE_SCROLL_DIR_MASK << MOUSE_SCROLL_DIR_SHIFT))
            | (new_dir << MOUSE_SCROLL_DIR_SHIFT)
    } else {
        mask
    }
}

impl<T: InvokeUiSession> Session<T> {

    pub fn send_mouse(
        &self,
        mut mask: i32,
        x: i32,
        y: i32,
        alt: bool,
        ctrl: bool,
        shift: bool,
        command: bool,
    ) {
        #[allow(unused_mut)]
        let mut command = command;
        #[cfg(windows)]
        {
            if !command && crate::platform::windows::get_win_key_state() {
                command = true;
            }
        }

        // Compute event type once using MOUSE_TYPE_MASK for reuse
        let event_type = mask & MOUSE_TYPE_MASK;
        let (x, y) = if event_type == MOUSE_TYPE_WHEEL || event_type == MOUSE_TYPE_TRACKPAD {
            #[cfg(not(any(target_os = "android", target_os = "ios")))]
            if event_type == MOUSE_TYPE_TRACKPAD && self.is_scroll_reverse_mode() {
                mask = flip_trackpad_scroll_dir_mask(mask);
            }
            self.get_scroll_xy((x, y))
        } else {
            (x, y)
        };
        #[cfg(any(target_os = "android", target_os = "ios"))]
        let (x, y) = if event_type == MOUSE_TYPE_WHEEL || event_type == MOUSE_TYPE_TRACKPAD {
            mobile_wheel::mobile_wheel_delta((x, y), &self.lc.read().unwrap().reverse_mouse_wheel)
        } else {
            (x, y)
        };

        // #[cfg(not(any(target_os = "android", target_os = "ios")))]
        let (alt, ctrl, shift, command) =
            keyboard::client::get_modifiers_state(alt, ctrl, shift, command);
        let (alt, ctrl, shift, command) = merge_virtual_modifiers_into_mouse(
            self.held_virtual_modifiers.load(Ordering::SeqCst),
            alt,
            ctrl,
            shift,
            command,
        );
        let is_left = (mask & (MOUSE_BUTTON_LEFT << 3)) > 0;
        let is_right = (mask & (MOUSE_BUTTON_RIGHT << 3)) > 0;
        if event_type != MOUSE_TYPE_WHEEL
            && event_type != MOUSE_TYPE_TRACKPAD
            && (is_left ^ is_right)
        {
            let swap_lr = self.get_toggle_option("swap-left-right-mouse".to_string());
            if swap_lr {
                if is_left {
                    mask = (mask & (!(MOUSE_BUTTON_LEFT << 3))) | (MOUSE_BUTTON_RIGHT << 3);
                } else {
                    mask = (mask & (!(MOUSE_BUTTON_RIGHT << 3))) | (MOUSE_BUTTON_LEFT << 3);
                }
            }
        }

        send_mouse(mask, x, y, alt, ctrl, shift, command, self);
        // on macos, ctrl + left button down = right button down, up won't emit, so we need to
        // emit up myself if peer is not macos
        // to-do: how about ctrl + left from win to macos
        if cfg!(target_os = "macos") {
            let buttons = mask >> 3;
            if buttons == MOUSE_BUTTON_LEFT
                && event_type == MOUSE_TYPE_DOWN
                && ctrl
                && self.peer_platform() != "Mac OS"
            {
                self.send_mouse(
                    (MOUSE_BUTTON_LEFT << 3 | MOUSE_TYPE_UP) as _,
                    x,
                    y,
                    alt,
                    ctrl,
                    shift,
                    command,
                );
            }
        }
    }

    pub fn reconnect(&self, force_relay: bool) {
        // 1. If current session is connecting, do not reconnect.
        // 2. If the connection is established, send `Data::Close`.
        // 3. If the connection is disconnected, do nothing.
        let mut connection_round_state_lock = self.connection_round_state.lock().unwrap();
        if self.thread.lock().unwrap().is_some() {
            match connection_round_state_lock.state {
                ConnectionState::Connecting => return,
                ConnectionState::Connected => self.send(Data::Close),
                ConnectionState::Disconnected => {}
            }
        }
        let round = connection_round_state_lock.new_round();
        drop(connection_round_state_lock);

        let cloned = self.clone();

        // override only if true
        if true == force_relay {
            let mut lc = self.lc.write().unwrap();
            lc.force_relay = true;
            // An explicit retry-via-relay is a decision about this peer, not transport
            // necessity: Relay-only ICE for this round like any force-always-relay session,
            // and it is the one kind of relay that belongs in the peer's saved config.
            lc.policy_relay = true;
            lc.peer_relay = true;
        }
        self.held_virtual_modifiers.store(0, Ordering::SeqCst);
        self.lc.write().unwrap().peer_info = None;
        self.reconnect_count.fetch_add(1, Ordering::SeqCst);
        let mut lock = self.thread.lock().unwrap();
        // No need to join the previous thread, because it will exit automatically.
        // And the previous thread will not change important states.
        *lock = Some(std::thread::spawn(move || {
            io_loop(cloned, round);
        }));
    }

    #[cfg(not(feature = "flutter"))]
    pub fn get_icon_path(&self, file_type: i32, ext: String) -> String {
        let mut path = Config::icon_path();
        if file_type == FileType::DirLink as i32 {
            let new_path = path.join("dir_link");
            if !std::fs::metadata(&new_path).is_ok() {
                #[cfg(windows)]
                allow_err!(std::os::windows::fs::symlink_file(&path, &new_path));
                #[cfg(not(windows))]
                allow_err!(std::os::unix::fs::symlink(&path, &new_path));
            }
            path = new_path;
        } else if file_type == FileType::File as i32 {
            if !ext.is_empty() {
                path = path.join(format!("file.{}", ext));
            } else {
                path = path.join("file");
            }
            if !std::fs::metadata(&path).is_ok() {
                allow_err!(std::fs::File::create(&path));
            }
        } else if file_type == FileType::FileLink as i32 {
            let new_path = path.join("file_link");
            if !std::fs::metadata(&new_path).is_ok() {
                path = path.join("file");
                if !std::fs::metadata(&path).is_ok() {
                    allow_err!(std::fs::File::create(&path));
                }
                #[cfg(windows)]
                allow_err!(std::os::windows::fs::symlink_file(&path, &new_path));
                #[cfg(not(windows))]
                allow_err!(std::os::unix::fs::symlink(&path, &new_path));
            }
            path = new_path;
        } else if file_type == FileType::DirDrive as i32 {
            if cfg!(windows) {
                path = fs::get_path("C:");
            } else if cfg!(target_os = "macos") {
                if let Ok(entries) = fs::get_path("/Volumes/").read_dir() {
                    for entry in entries {
                        if let Ok(entry) = entry {
                            path = entry.path();
                            break;
                        }
                    }
                }
            }
        }
        fs::get_string(&path)
    }

    pub fn login(
        &self,
        os_username: String,
        os_password: String,
        password: String,
        remember: bool,
    ) {
        self.send(Data::Login((os_username, os_password, password, remember)));
    }

    pub fn send2fa(&self, code: String, trust_this_device: bool) {
        let mut msg_out = Message::new();
        msg_out.set_auth_2fa(Auth2FA {
            code,
            trust_this_device,
            ..Default::default()
        });
        self.send(Data::Message(msg_out));
    }

    pub fn get_enable_trusted_devices(&self) -> bool {
        self.lc.read().unwrap().enable_trusted_devices
    }

    pub fn new_rdp(&self) {
        self.send(Data::NewRDP);
    }

    pub fn close(&self) {
        self.held_virtual_modifiers.store(0, Ordering::SeqCst);
        self.send(Data::Close);
    }

    pub fn continue_insecure_connection(&self, continue_insecure: bool) {
        let data = if continue_insecure {
            Data::ContinueInsecureConnection
        } else {
            Data::RejectInsecureConnection
        };
        self.send(data);
    }

    fn try_auto_start_job_str(is_reconnected: bool, job_str: &str) -> Option<String> {
        if is_reconnected {
            let job_str = job_str.trim();
            if let Some(stripped) = job_str.strip_suffix('}') {
                format!(r#"{},"auto_start": true}}"#, stripped).into()
            } else {
                // unreachable in normal cases
                log::warn!(
                    "The last character is not '}}': {}, auto start is ignored on flutter",
                    job_str
                );
                Some(job_str.to_owned())
            }
        } else {
            None
        }
    }

    pub fn load_last_jobs(&self) {
        self.clear_all_jobs();
        let pc = self.load_config();
        if pc.transfer.write_jobs.is_empty() && pc.transfer.read_jobs.is_empty() {
            // no last jobs
            return;
        }
        let reconnect_count_thr = if cfg!(feature = "flutter") { 0 } else { 1 };
        let is_reconnected = self.reconnect_count.load(Ordering::SeqCst) > reconnect_count_thr;
        // TODO: can add a confirm dialog
        let mut cnt = 1;
        for job_str in pc.transfer.read_jobs.iter() {
            if !job_str.is_empty() {
                self.load_last_job(
                    cnt,
                    Self::try_auto_start_job_str(is_reconnected, job_str)
                        .as_deref()
                        .unwrap_or(job_str),
                    is_reconnected,
                );
                cnt += 1;
                log::info!("restore read_job: {:?}", job_str);
            }
        }
        for job_str in pc.transfer.write_jobs.iter() {
            if !job_str.is_empty() {
                self.load_last_job(
                    cnt,
                    Self::try_auto_start_job_str(is_reconnected, job_str)
                        .as_deref()
                        .unwrap_or(job_str),
                    is_reconnected,
                );
                cnt += 1;
                log::info!("restore write_job: {:?}", job_str);
            }
        }
        self.update_transfer_list();
    }

    pub fn elevate_direct(&self) {
        self.send(Data::ElevateDirect);
    }

    pub fn elevate_with_logon(&self, username: String, password: String) {
        self.send(Data::ElevateWithLogon(username, password));
    }

    #[cfg(any(target_os = "android", target_os = "ios", not(feature = "flutter")))]
    pub fn switch_sides(&self) {}

    #[cfg(feature = "flutter")]
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    #[tokio::main(flavor = "current_thread")]
    pub async fn switch_sides(&self) {
        match crate::ipc::connect(1000, "").await {
            Ok(mut conn) => {
                if conn
                    .send(&crate::ipc::Data::SwitchSidesRequest(self.get_id()))
                    .await
                    .is_ok()
                {
                    if let Ok(Some(data)) = conn.next_timeout(1000).await {
                        match data {
                            crate::ipc::Data::SwitchSidesRequest(str_uuid) => {
                                if let Ok(uuid) = Uuid::from_str(&str_uuid) {
                                    let mut misc = Misc::new();
                                    misc.set_switch_sides_request(SwitchSidesRequest {
                                        uuid: Bytes::from(uuid.as_bytes().to_vec()),
                                        ..Default::default()
                                    });
                                    let mut msg_out = Message::new();
                                    msg_out.set_misc(misc);
                                    self.send(Data::Message(msg_out));
                                }
                            }
                            _ => {}
                        }
                    }
                }
            }
            Err(err) => {
                log::info!("server not started (will try to start): {}", err);
            }
        }
    }

    fn set_custom_resolution(&self, display: &SwitchDisplay) {
        if !allow_persisted_custom_resolution() {
            if self
                .lc
                .read()
                .unwrap()
                .get_custom_resolution(display.display)
                .is_some()
            {
                self.lc
                    .write()
                    .unwrap()
                    .set_custom_resolution(display.display, None);
            }
            return;
        }
        if display.width == display.original_resolution.width
            && display.height == display.original_resolution.height
        {
            self.lc
                .write()
                .unwrap()
                .set_custom_resolution(display.display, None);
        } else {
            let last_change_display = self.last_change_display.lock().unwrap();
            if last_change_display.display == display.display {
                let wh = if last_change_display.is_the_same_record(
                    display.display,
                    display.width,
                    display.height,
                ) {
                    Some((display.width, display.height))
                } else {
                    // display origin is changed, or some other events.
                    None
                };
                self.lc
                    .write()
                    .unwrap()
                    .set_custom_resolution(display.display, wh);
            }
        }
    }

    #[inline]
    pub fn handle_peer_switch_display(&self, display: &SwitchDisplay) {
        self.ui_handler.switch_display(display);
        self.set_custom_resolution(display);
    }

    #[inline]
    pub fn change_resolution(&self, display: i32, width: i32, height: i32) {
        *self.last_change_display.lock().unwrap() =
            ChangeDisplayRecord::new(display, width, height);
        self.do_change_resolution(display, width, height);
    }

    #[inline]
    fn try_change_init_resolution(&self, display: i32) {
        if !allow_persisted_custom_resolution() {
            // Phase 2B P0 Host-Faithful Display: iOS must never auto-change
            // remote host resolution on connect/reconnect, and purges stale
            // custom_resolutions persisted by older builds.
            if self
                .lc
                .read()
                .unwrap()
                .get_custom_resolution(display)
                .is_some()
            {
                self.lc
                    .write()
                    .unwrap()
                    .set_custom_resolution(display, None);
            }
            return;
        }
        if self.lc.read().unwrap().disable_video {
            return;
        }
        let Some((w, h)) = self.lc.read().unwrap().get_custom_resolution(display) else {
            return;
        };
        self.change_resolution(display, w, h);
    }

    fn do_change_resolution(&self, display: i32, width: i32, height: i32) {
        let mut misc = Misc::new();
        let resolution = Resolution {
            width,
            height,
            ..Default::default()
        };
        if crate::common::is_support_multi_ui_session_num(self.lc.read().unwrap().version) {
            misc.set_change_display_resolution(DisplayResolution {
                display,
                resolution: Some(resolution).into(),
                ..Default::default()
            });
        } else {
            misc.set_change_resolution(resolution);
        }
        let mut msg = Message::new();
        msg.set_misc(misc);
        self.send(Data::Message(msg));
    }

    #[inline]
    pub fn request_voice_call(&self) {
        #[cfg(target_os = "linux")]
        std::thread::spawn(crate::ipc::start_pa);
        self.send(Data::NewVoiceCall);
    }

    #[inline]
    pub fn close_voice_call(&self) {
        self.send(Data::CloseVoiceCall);
    }

    pub fn send_selected_session_id(&self, sid: String) {
        if let Ok(sid) = sid.parse::<u32>() {
            self.lc.write().unwrap().selected_windows_session_id = Some(sid);
            let mut misc = Misc::new();
            misc.set_selected_sid(sid);
            let mut msg = Message::new();
            msg.set_misc(misc);
            self.send(Data::Message(msg));
            let pi = self.lc.read().unwrap().peer_info.clone();
            if let Some(pi) = pi {
                if pi.windows_sessions.current_sid == sid {
                    if self.is_file_transfer() {
                        if pi.username.is_empty() {
                            self.on_error(
                                "No active console user logged on, please connect and logon first.",
                            );
                        } else {
                            #[cfg(not(feature = "flutter"))]
                            {
                                let remote_dir = self.get_option("remote_dir".to_string());
                                let show_hidden =
                                    !self.get_option("remote_show_hidden".to_string()).is_empty();
                                self.read_remote_dir(remote_dir, show_hidden);
                            }
                        }
                    } else if !self.is_terminal() {
                        self.msgbox(
                            "success",
                            "Successful",
                            "Connected, waiting for image...",
                            "",
                        );
                    }
                }
            }
        } else {
            log::error!("selected invalid sid: {}", sid);
        }
    }

    #[inline]
    pub fn request_init_msgs(&self, display: usize) {
        self.send_message_query(display);
    }

    fn send_message_query(&self, display: usize) {
        let mut misc = Misc::new();
        misc.set_message_query(MessageQuery {
            switch_display: display as _,
            ..Default::default()
        });
        let mut msg = Message::new();
        msg.set_misc(misc);
        self.send(Data::Message(msg));
    }

    pub fn get_conn_token(&self) -> Option<String> {
        self.lc.read().unwrap().get_conn_token()
    }

    pub fn printer_response(&self, id: i32, path: String, printer_name: String) {
        self.printer_names.write().unwrap().insert(id, printer_name);
        let to = std::env::temp_dir().join(format!("rustdesk_printer_{id}"));
        self.send(Data::SendFiles((
            id,
            base::fs::JobType::Printer,
            path,
            to.to_string_lossy().to_string(),
            0,
            false,
            true,
        )));
    }
}

pub trait InvokeUiSession: Send + Sync + Clone + 'static + Sized + Default {
    fn set_cursor_data(&self, cd: CursorData);
    fn set_cursor_id(&self, id: String);
    fn set_cursor_position(&self, cp: CursorPosition);
    fn set_display(&self, x: i32, y: i32, w: i32, h: i32, cursor_embedded: bool, scale: f64);
    fn switch_display(&self, display: &SwitchDisplay);
    fn set_peer_info(&self, peer_info: &PeerInfo); // flutter
    fn set_displays(&self, displays: &Vec<DisplayInfo>);
    fn set_platform_additions(&self, data: &str);
    fn on_connected(&self, conn_type: ConnType);
    fn update_privacy_mode(&self);
    fn set_permission(&self, name: &str, value: bool);
    fn close_success(&self);
    fn update_quality_status(&self, qs: QualityStatus);
    fn set_connection_type(&self, is_secured: bool, direct: bool, stream_type: &str);
    fn set_fingerprint(&self, fingerprint: String);
    fn job_error(&self, id: i32, err: String, file_num: i32);
    fn job_done(&self, id: i32, file_num: i32);
    fn clear_all_jobs(&self);
    fn new_message(&self, msg: String);
    fn update_transfer_list(&self);
    fn load_last_job(&self, cnt: i32, job_json: &str, auto_start: bool);
    fn update_folder_files(
        &self,
        id: i32,
        entries: &Vec<FileEntry>,
        path: String,
        is_local: bool,
        only_count: bool,
    );
    fn confirm_delete_files(&self, id: i32, i: i32, name: String);
    fn override_file_confirm(
        &self,
        id: i32,
        file_num: i32,
        to: String,
        is_upload: bool,
        is_identical: bool,
    );
    fn update_block_input_state(&self, on: bool);
    fn job_progress(&self, id: i32, file_num: i32, speed: f64, finished_size: f64);
    fn adapt_size(&self);
    fn on_rgba(&self, display: usize, rgba: &mut scrap::ImageRgb);
    fn msgbox(&self, msgtype: &str, title: &str, text: &str, link: &str, retry: bool);
    #[cfg(any(target_os = "android", target_os = "ios"))]
    fn clipboard(&self, content: String);
    #[cfg(target_os = "ios")]
    fn clipboard_png(&self, _base64: String) {}
    fn cancel_msgbox(&self, tag: &str);
    fn switch_back(&self, id: &str);
    fn portable_service_running(&self, running: bool);
    fn on_voice_call_started(&self);
    fn on_voice_call_closed(&self, reason: &str);
    fn on_voice_call_waiting(&self);
    fn on_voice_call_incoming(&self);
    fn get_rgba(&self, display: usize) -> *const u8;
    fn next_rgba(&self, display: usize);
    #[cfg(all(
        any(feature = "vram", target_os = "macos", target_os = "ios"),
        feature = "flutter"
    ))]
    fn on_texture(&self, display: usize, texture: *mut c_void);
    #[cfg(all(any(target_os = "macos", target_os = "ios"), feature = "flutter"))]
    fn prefers_mac_vt_nv12_output(&self, _display: usize) -> bool {
        false
    }
    fn set_multiple_windows_session(&self, sessions: Vec<WindowsSession>);
    fn set_current_display(&self, disp_idx: i32);
    #[cfg(feature = "flutter")]
    fn is_multi_ui_session(&self) -> bool;
    fn update_record_status(&self, start: bool);
    fn update_empty_dirs(&self, _res: ReadEmptyDirsResponse) {}
    fn printer_request(&self, id: i32, path: String);
    fn handle_screenshot_resp(&self, sid: String, msg: String);
    fn handle_terminal_response(&self, response: TerminalResponse);
    fn on_kvm_control(&self, _ctrl: KvmControl) {}
    fn on_kvm_heartbeat_reply(&self, _probe_id: i64) {}
    fn on_kvm_peer_unsupported(&self) {}
    fn on_disconnected(&self) {}
}

impl<T: InvokeUiSession> Deref for Session<T> {
    type Target = T;

    fn deref(&self) -> &Self::Target {
        &self.ui_handler
    }
}

impl<T: InvokeUiSession> DerefMut for Session<T> {
    fn deref_mut(&mut self) -> &mut Self::Target {
        &mut self.ui_handler
    }
}

impl<T: InvokeUiSession> FileManager for Session<T> {}

#[async_trait]
impl<T: InvokeUiSession> Interface for Session<T> {
    fn get_lch(&self) -> Arc<RwLock<LoginConfigHandler>> {
        return self.lc.clone();
    }

    fn send(&self, data: Data) {
        if let Some(sender) = self.sender.read().unwrap().as_ref() {
            sender.send(data).ok();
        }
    }

    fn msgbox(&self, msgtype: &str, title: &str, text: &str, link: &str) {
        let direct = self.lc.read().unwrap().direct;
        let received = self.lc.read().unwrap().received;
        let retry_for_relay = direct == Some(true) && !received;
        let retry = check_if_retry(msgtype, title, text, retry_for_relay);
        self.ui_handler.msgbox(msgtype, title, text, link, retry);
    }

    fn handle_login_error(&self, err: &str) -> bool {
        handle_login_error(self.lc.clone(), err, self)
    }

    fn set_multiple_windows_session(&self, sessions: Vec<WindowsSession>) {
        self.ui_handler.set_multiple_windows_session(sessions);
    }

    fn handle_peer_info(&self, mut pi: PeerInfo) {
        log::debug!("handle_peer_info :{:?}", pi);
        self.lc.write().unwrap().peer_info = Some(pi.clone());
        if pi.current_display as usize >= pi.displays.len() {
            pi.current_display = 0;
        }
        if get_version_number(&pi.version) < get_version_number("1.1.10") {
            self.set_permission("restart", false);
        }
        if self.is_file_transfer() {
            if pi.username.is_empty() && pi.windows_sessions.sessions.is_empty() {
                self.on_error("No active console user logged on, please connect and logon first.");
                return;
            }
        } else if !self.is_port_forward() && !self.is_terminal() {
            if pi.displays.is_empty() {
                self.lc.write().unwrap().handle_peer_info(&pi);
                self.update_privacy_mode();
                let msg = if self.is_view_camera() {
                    "No cameras"
                } else {
                    "No displays"
                };
                self.msgbox("error", "Error", msg, "");
                return;
            }
            if !self.is_view_camera() {
                self.try_change_init_resolution(pi.current_display);
                let p = self.lc.read().unwrap().should_auto_login();
                if !p.is_empty() {
                    crate::client::auto_login(p, &pi, self.clone());
                }
            }
            let current = &pi.displays[pi.current_display as usize];
            self.set_display(
                current.x,
                current.y,
                current.width,
                current.height,
                current.cursor_embedded,
                current.scale,
            );
        }
        self.update_privacy_mode();
        // Clear audit_guid when connection is established successfully
        *self.audit_guid.lock().unwrap() = String::new();
        *self.last_audit_note.lock().unwrap() = String::new();
        // Save recent peers, then push event to flutter. So flutter can refresh peer page.
        self.lc.write().unwrap().handle_peer_info(&pi);
        self.set_peer_info(&pi);
        if self.is_file_transfer() {
            self.close_success();
        } else if !self.is_port_forward() && !self.is_terminal() {
            self.msgbox(
                "success",
                "Successful",
                "Connected, waiting for image...",
                "",
            );
        }
        self.on_connected(self.lc.read().unwrap().conn_type);
        #[cfg(windows)]
        {
            let mut path = std::env::temp_dir();
            path.push(self.get_id());
            let path = path.with_extension(crate::get_app_name().to_lowercase());
            std::fs::File::create(&path).ok();
            if let Some(path) = path.to_str() {
                crate::platform::windows::add_recent_document(&path);
            }
        }
        if !pi.windows_sessions.sessions.is_empty() {
            let selected = self
                .lc
                .read()
                .unwrap()
                .selected_windows_session_id
                .to_owned();
            if selected == Some(pi.windows_sessions.current_sid) {
                self.send_selected_session_id(pi.windows_sessions.current_sid.to_string());
            } else {
                self.set_multiple_windows_session(pi.windows_sessions.sessions.clone());
            }
        }
    }

    async fn handle_hash(&self, pass: &str, hash: Hash, trust: &mut crate::trusted_devices::client::Session, peer: &mut Stream) -> bool {
        handle_hash(self.lc.clone(), pass, hash, self, trust, peer).await
    }

    async fn handle_login_from_ui(
        &self,
        os_username: String,
        os_password: String,
        password: String,
        remember: bool,
        trust: &mut crate::trusted_devices::client::Session,
        peer: &mut Stream,
    ) {
        if let Err(error) = handle_login_from_ui(
            self.lc.clone(),
            os_username,
            os_password,
            password,
            remember,
            trust,
            peer,
        )
        .await {
            self.on_error(&error.to_string());
        }
    }

    async fn handle_test_delay(&self, t: TestDelay, peer: &mut Stream) {
        if !t.from_client {
            self.update_quality_status(QualityStatus {
                delay: Some(t.last_delay as _),
                target_bitrate: Some(t.target_bitrate as _),
                ..Default::default()
            });
            handle_test_delay(t, peer).await;
        }
    }

    fn swap_modifier_mouse(&self, msg: &mut base::protos::message::MouseEvent) {
        let allow_swap_key = self.get_toggle_option("allow_swap_key".to_string());
        if allow_swap_key {
            msg.modifiers = msg
                .modifiers
                .iter()
                .map(|ck| {
                    let ck = ck.enum_value_or_default();
                    let ck = match ck {
                        ControlKey::Control => ControlKey::Meta,
                        ControlKey::Meta => ControlKey::Control,
                        ControlKey::RControl => ControlKey::Meta,
                        ControlKey::RWin => ControlKey::Control,
                        _ => ck,
                    };
                    hbb_common::protobuf::EnumOrUnknown::new(ck)
                })
                .collect();
        };
    }
}

impl<T: InvokeUiSession> Session<T> {
    pub fn lock_screen(&self) {
        self.send_key_event(&crate::keyboard::client::event_lock_screen());
    }
    pub fn ctrl_alt_del(&self) {
        self.send_key_event(&crate::keyboard::client::event_ctrl_alt_del(
            &self.peer_platform(),
        ));
    }
}

#[tokio::main(flavor = "current_thread")]
pub async fn io_loop<T: InvokeUiSession>(handler: Session<T>, round: u32) {
    #[cfg(target_os = "android")]
    let (sender, receiver) = mpsc::unbounded_channel::<Data>();
    #[cfg(not(target_os = "android"))]
    let (sender, mut receiver) = mpsc::unbounded_channel::<Data>();
    *handler.sender.write().unwrap() = Some(sender.clone());
    let token = crate::vibe_config::rendezvous_token_for_session(
        LocalConfig::get_option("access_token"),
    );
    let key = crate::get_key(false).await;
    #[cfg(not(target_os = "android"))]
    if handler.is_port_forward() {
        handler.lc.write().unwrap().port_forward_mux = crate::port_forward::mux_enabled();
        if handler.is_rdp() {
            #[cfg(target_os = "ios")]
            {
                handler.on_error("RDP is not supported on iOS");
                return;
            }
            #[cfg(not(target_os = "ios"))]
            {
                let port = handler
                    .get_option("rdp_port".to_owned())
                    .parse::<i32>()
                    .unwrap_or(3389);
                std::env::set_var(
                    "rdp_username",
                    handler.get_option("rdp_username".to_owned()),
                );
                std::env::set_var(
                    "rdp_password",
                    handler.get_option("rdp_password".to_owned()),
                );
                log::info!("Remote rdp port: {}", port);
                start_one_port_forward(handler, 0, "".to_owned(), port, receiver, &key, &token)
                    .await;
            }
        } else if handler.args.len() == 0 {
            let pfs = handler.lc.read().unwrap().port_forwards.clone();
            let mut queues = HashMap::<i32, mpsc::UnboundedSender<Data>>::new();
            for d in pfs {
                sender.send(Data::AddPortForward(d)).ok();
            }
            loop {
                match receiver.recv().await {
                    Some(Data::AddPortForward((port, remote_host, remote_port))) => {
                        if should_skip_port_forward_add(&queues, port, remote_port) {
                            continue;
                        }
                        let (sender, receiver) = mpsc::unbounded_channel::<Data>();
                        queues.insert(port, sender);
                        let handler = handler.clone();
                        let key = key.clone();
                        let token = token.clone();
                        tokio::spawn(async move {
                            start_one_port_forward(
                                handler,
                                port,
                                remote_host,
                                remote_port,
                                receiver,
                                &key,
                                &token,
                            )
                            .await;
                        });
                    }
                    Some(Data::RemovePortForward(port)) => {
                        if let Some(s) = queues.remove(&port) {
                            s.send(Data::Close).ok();
                        }
                    }
                    Some(Data::Close) => {
                        // Pass the close on before leaving: breaking alone drops the mappings
                        // with this runtime before they ever see it, so no KCP tunnel could
                        // tell its peer it is closing (see the wait below).
                        for s in queues.values() {
                            s.send(Data::Close).ok();
                        }
                        break;
                    }
                    Some(d) => {
                        for (_, s) in queues.iter() {
                            s.send(d.clone()).ok();
                        }
                    }
                    _ => {}
                }
            }
        } else {
            let port = handler.args[0].parse::<i32>().unwrap_or(0);
            if handler.args.len() != 3
                || handler.args[2].parse::<i32>().unwrap_or(0) <= 0
                || port <= 0
            {
                handler.on_error("Invalid arguments, usage:<br><br> rustdesk --port-forward remote-id listen-port remote-host remote-port");
            }
            let remote_host = handler.args[1].clone();
            let remote_port = handler.args[2].parse::<i32>().unwrap_or(0);
            start_one_port_forward(
                handler,
                port,
                remote_host,
                remote_port,
                receiver,
                &key,
                &token,
            )
            .await;
        }
        // Lets KCP tunnels tell their peers they are closing before this runtime is dropped.
        crate::port_forward::wait_for_tunnel_close_reasons().await;
        return;
    }
    let held_virtual_modifiers = handler.held_virtual_modifiers.clone();
    let mut remote = Remote::new(handler, receiver, sender);
    remote.io_loop(&key, &token, round).await;
    held_virtual_modifiers.store(0, Ordering::SeqCst);
    let _ = remote.sync_jobs_status_to_local().await;
}

#[cfg(not(target_os = "android"))]
fn should_skip_port_forward_add(
    queues: &HashMap<i32, mpsc::UnboundedSender<Data>>,
    port: i32,
    remote_port: i32,
) -> bool {
    !(1..=65535).contains(&port)
        || !(1..=65535).contains(&remote_port)
        || queues.get(&port).map_or(false, |s| !s.is_closed())
}

#[cfg(not(target_os = "android"))]
async fn start_one_port_forward<T: InvokeUiSession>(
    handler: Session<T>,
    port: i32,
    remote_host: String,
    remote_port: i32,
    receiver: mpsc::UnboundedReceiver<Data>,
    key: &str,
    token: &str,
) {
    if let Err(err) = crate::port_forward::listen(
        handler.get_id(),
        handler.password.clone(),
        port,
        handler.clone(),
        receiver,
        key,
        token,
        handler.lc.clone(),
        remote_host,
        remote_port,
    )
    .await
    {
        handler.on_error(&format!("Failed to listen on {}: {}", port, err));
    }
    log::info!("port forward (:{}) exit", port);
}

#[cfg(any(feature = "flutter", target_os = "ios", test))]
const IOS_CLIPBOARD_MAX_TEXT_BYTES: usize = 4 * 1024 * 1024;
#[cfg(any(feature = "flutter", target_os = "ios", test))]
const IOS_CLIPBOARD_MAX_PNG_BASE64_BYTES: usize = 16 * 1024 * 1024;
#[cfg(any(feature = "flutter", target_os = "ios", test))]
const IOS_CLIPBOARD_MAX_PNG_BYTES: usize = 12 * 1024 * 1024;
#[cfg(any(feature = "flutter", target_os = "ios", test))]
const IOS_CLIPBOARD_PNG_MAGIC: &[u8; 8] = b"\x89PNG\r\n\x1a\n";

#[cfg(any(feature = "flutter", target_os = "ios", test))]
pub(crate) fn is_ios_upstream_clipboard_allowed(
    is_file_transfer: bool,
    is_port_forward: bool,
    view_only: bool,
    disable_clipboard: bool,
    server_clipboard_enabled: bool,
    server_keyboard_enabled: bool,
) -> bool {
    !is_file_transfer
        && !is_port_forward
        && !view_only
        && !disable_clipboard
        && server_clipboard_enabled
        && server_keyboard_enabled
}

#[cfg(any(feature = "flutter", target_os = "ios", test))]
pub(crate) fn build_ios_upstream_clipboard_message(
    payload_json: &str,
) -> Result<Message, &'static str> {
    use hbb_common::{
        base64::{engine::general_purpose::STANDARD as BASE64_STANDARD, Engine},
        compress::compress as compress_func,
    };

    #[derive(serde::Deserialize)]
    struct IosClipboardPayload {
        format: String,
        #[serde(default)]
        text: Option<String>,
        #[serde(default)]
        base64: Option<String>,
    }

    let payload: IosClipboardPayload =
        serde_json::from_str(payload_json).map_err(|_| "invalid json")?;

    let cb = match payload.format.as_str() {
        "text" => {
            let text = payload.text.ok_or("missing text field")?;
            if text.is_empty() {
                return Err("empty text");
            }
            if text.len() > IOS_CLIPBOARD_MAX_TEXT_BYTES {
                return Err("text exceeds 4 MiB limit");
            }
            let raw = text.as_bytes();
            let compressed = compress_func(raw);
            let compress = compressed.len() < raw.len();
            let content = if compress {
                compressed
            } else {
                text.into_bytes()
            };
            Clipboard {
                compress,
                content: content.into(),
                format: ClipboardFormat::Text.into(),
                ..Default::default()
            }
        }
        "png" => {
            let raw_b64 = payload.base64.ok_or("missing base64 field")?;
            let b64 = raw_b64.trim();
            if b64.is_empty() {
                return Err("empty base64");
            }
            if b64.len() > IOS_CLIPBOARD_MAX_PNG_BASE64_BYTES {
                return Err("base64 exceeds 16 MiB limit");
            }
            let decoded = BASE64_STANDARD.decode(b64).map_err(|_| "invalid base64")?;
            if decoded.len() > IOS_CLIPBOARD_MAX_PNG_BYTES {
                return Err("png exceeds 12 MiB limit");
            }
            if decoded.len() < IOS_CLIPBOARD_PNG_MAGIC.len()
                || &decoded[..IOS_CLIPBOARD_PNG_MAGIC.len()] != IOS_CLIPBOARD_PNG_MAGIC
            {
                return Err("invalid png magic header");
            }
            Clipboard {
                compress: false,
                content: decoded.into(),
                format: ClipboardFormat::ImagePng.into(),
                ..Default::default()
            }
        }
        _ => return Err("unsupported format"),
    };

    let mut msg = Message::new();
    msg.set_clipboard(cb);
    Ok(msg)
}

fn build_max_bitrate_option_message(raw: &str) -> Option<(String, Message)> {
    let parsed = crate::client::parse_max_bitrate_mbps(raw)?;
    let normalized = match parsed {
        Some(mbps) => mbps.to_string(),
        None => raw.trim().to_owned(),
    };
    let mut misc = Misc::new();
    misc.set_option(OptionMessage {
        max_bitrate_kbps: Some(parsed.map_or(0, |mbps| mbps * 1000)),
        ..Default::default()
    });
    let mut msg = Message::new();
    msg.set_misc(misc);
    Some((normalized, msg))
}

fn build_retina_capture_mode_option_message(raw: &str) -> Option<(String, Message)> {
    let (normalized, code) = crate::client::parse_retina_capture_mode(raw)?;
    let mut misc = Misc::new();
    misc.set_option(OptionMessage {
        capture_scale_mode: Some(code),
        ..Default::default()
    });
    let mut msg = Message::new();
    msg.set_misc(misc);
    Some((normalized.to_owned(), msg))
}

#[inline]
fn allow_persisted_custom_resolution_for_target(is_ios: bool) -> bool {
    !is_ios
}

#[inline]
fn allow_persisted_custom_resolution() -> bool {
    allow_persisted_custom_resolution_for_target(cfg!(target_os = "ios"))
}

#[inline]
fn resolve_switch_display_resolution(
    allow_persisted: bool,
    persisted: Option<(i32, i32)>,
) -> (i32, i32) {
    if !allow_persisted {
        return (0, 0);
    }
    persisted.unwrap_or((0, 0))
}

const VIRTUAL_MOD_ALT: u8 = 1 << 0;
const VIRTUAL_MOD_CTRL: u8 = 1 << 1;
const VIRTUAL_MOD_SHIFT: u8 = 1 << 2;
const VIRTUAL_MOD_COMMAND: u8 = 1 << 3;

#[inline]
fn virtual_modifier_bit_for_input_key(name: &str) -> u8 {
    match name {
        "VK_MENU" | "RAlt" | "Alt_L" | "Alt_R" => VIRTUAL_MOD_ALT,
        "VK_CONTROL" | "RControl" | "Control_L" | "Control_R" => VIRTUAL_MOD_CTRL,
        "VK_SHIFT" | "RShift" | "Shift_L" | "Shift_R" => VIRTUAL_MOD_SHIFT,
        "Meta" | "RWin" | "Meta_L" | "Meta_R" => VIRTUAL_MOD_COMMAND,
        _ => 0,
    }
}

#[inline]
fn update_virtual_modifier_mask(mask: &AtomicU8, name: &str, down: bool, press: bool) {
    if press {
        return;
    }
    let bit = virtual_modifier_bit_for_input_key(name);
    if bit == 0 {
        return;
    }
    if down {
        mask.fetch_or(bit, Ordering::SeqCst);
    } else {
        mask.fetch_and(!bit, Ordering::SeqCst);
    }
}

#[inline]
fn merge_virtual_modifiers_into_mouse(
    mask: u8,
    alt: bool,
    ctrl: bool,
    shift: bool,
    command: bool,
) -> (bool, bool, bool, bool) {
    (
        alt || (mask & VIRTUAL_MOD_ALT) != 0,
        ctrl || (mask & VIRTUAL_MOD_CTRL) != 0,
        shift || (mask & VIRTUAL_MOD_SHIFT) != 0,
        command || (mask & VIRTUAL_MOD_COMMAND) != 0,
    )
}

const MAC_VK_COMMAND: u16 = 0x37;
const MAC_VK_RIGHT_COMMAND: u16 = 0x36;
const MAC_VK_SHIFT: u16 = 0x38;
const MAC_VK_RIGHT_SHIFT: u16 = 0x3C;
const MAC_VK_OPTION: u16 = 0x3A;
const MAC_VK_RIGHT_OPTION: u16 = 0x3D;
const MAC_VK_CONTROL: u16 = 0x3B;
const MAC_VK_RIGHT_CONTROL: u16 = 0x3E;

#[inline]
fn is_macos_peer_platform(platform: &str) -> bool {
    let trimmed = platform.trim();
    trimmed.eq_ignore_ascii_case("Mac OS") || trimmed.eq_ignore_ascii_case("macos")
}

/// Maps `session_input_key` names (Flutter/RustDesk `KEY_MAP` names, modifier aliases, and
/// lowercase ASCII base keys) to macOS Carbon/CoreGraphics virtual keycodes (`kVK_*`).
fn macos_virtual_keycode_for_input_key(name: &str) -> Option<u16> {
    match name {
        // Letters (lowercase base keys & VK_A..VK_Z)
        "a" | "VK_A" => Some(0x00),
        "s" | "VK_S" => Some(0x01),
        "d" | "VK_D" => Some(0x02),
        "f" | "VK_F" => Some(0x03),
        "h" | "VK_H" => Some(0x04),
        "g" | "VK_G" => Some(0x05),
        "z" | "VK_Z" => Some(0x06),
        "x" | "VK_X" => Some(0x07),
        "c" | "VK_C" => Some(0x08),
        "v" | "VK_V" => Some(0x09),
        "b" | "VK_B" => Some(0x0B),
        "q" | "VK_Q" => Some(0x0C),
        "w" | "VK_W" => Some(0x0D),
        "e" | "VK_E" => Some(0x0E),
        "r" | "VK_R" => Some(0x0F),
        "y" | "VK_Y" => Some(0x10),
        "t" | "VK_T" => Some(0x11),
        "o" | "VK_O" => Some(0x1F),
        "u" | "VK_U" => Some(0x20),
        "i" | "VK_I" => Some(0x22),
        "p" | "VK_P" => Some(0x23),
        "l" | "VK_L" => Some(0x25),
        "j" | "VK_J" => Some(0x26),
        "k" | "VK_K" => Some(0x28),
        "n" | "VK_N" => Some(0x2D),
        "m" | "VK_M" => Some(0x2E),
        // Digits
        "1" | "VK_1" => Some(0x12),
        "2" | "VK_2" => Some(0x13),
        "3" | "VK_3" => Some(0x14),
        "4" | "VK_4" => Some(0x15),
        "6" | "VK_6" => Some(0x16),
        "5" | "VK_5" => Some(0x17),
        "9" | "VK_9" => Some(0x19),
        "7" | "VK_7" => Some(0x1A),
        "8" | "VK_8" => Some(0x1C),
        "0" | "VK_0" => Some(0x1D),
        // ANSI punctuation
        "=" | "VK_PLUS" => Some(0x18),
        "-" | "VK_MINUS" => Some(0x1B),
        "]" | "VK_RBRACKET" => Some(0x1E),
        "[" | "VK_LBRACKET" => Some(0x21),
        "'" | "VK_QUOTE" => Some(0x27),
        ";" | "VK_SEMICOLON" => Some(0x29),
        "\\" | "VK_BACKSLASH" => Some(0x2A),
        "," | "VK_COMMA" => Some(0x2B),
        "/" | "VK_SLASH" => Some(0x2C),
        "." => Some(0x2F),
        "`" => Some(0x32),
        // Editing, whitespace, navigation, arrows
        "VK_RETURN" | "VK_ENTER" => Some(0x24),
        "VK_TAB" => Some(0x30),
        "VK_SPACE" | " " => Some(0x31),
        "VK_BACK" => Some(0x33),
        "VK_ESCAPE" => Some(0x35),
        "VK_CAPITAL" => Some(0x39),
        "VK_HELP" => Some(0x72),
        "VK_HOME" => Some(0x73),
        "VK_PRIOR" => Some(0x74),
        "VK_DELETE" => Some(0x75),
        "VK_END" => Some(0x77),
        "VK_NEXT" => Some(0x79),
        "VK_LEFT" => Some(0x7B),
        "VK_RIGHT" => Some(0x7C),
        "VK_DOWN" => Some(0x7D),
        "VK_UP" => Some(0x7E),
        // Function keys F1-F12
        "VK_F1" => Some(0x7A),
        "VK_F2" => Some(0x78),
        "VK_F3" => Some(0x63),
        "VK_F4" => Some(0x76),
        "VK_F5" => Some(0x60),
        "VK_F6" => Some(0x61),
        "VK_F7" => Some(0x62),
        "VK_F8" => Some(0x64),
        "VK_F9" => Some(0x65),
        "VK_F10" => Some(0x6D),
        "VK_F11" => Some(0x67),
        "VK_F12" => Some(0x6F),
        // Modifiers (both RustDesk KEY_MAP names and Flutter/X11 release aliases)
        "Meta" | "Meta_L" => Some(MAC_VK_COMMAND),
        "RWin" | "Meta_R" => Some(MAC_VK_RIGHT_COMMAND),
        "VK_SHIFT" | "Shift_L" => Some(MAC_VK_SHIFT),
        "RShift" | "Shift_R" => Some(MAC_VK_RIGHT_SHIFT),
        "VK_MENU" | "Alt_L" => Some(MAC_VK_OPTION),
        "RAlt" | "Alt_R" => Some(MAC_VK_RIGHT_OPTION),
        "VK_CONTROL" | "Control_L" => Some(MAC_VK_CONTROL),
        "RControl" | "Control_R" => Some(MAC_VK_RIGHT_CONTROL),
        // Numpad
        "VK_DECIMAL" => Some(0x41),
        "VK_MULTIPLY" => Some(0x43),
        "VK_ADD" => Some(0x45),
        "VK_CLEAR" => Some(0x47),
        "VK_DIVIDE" => Some(0x4B),
        "VK_SUBTRACT" => Some(0x4E),
        "VK_NUMPAD0" => Some(0x52),
        "VK_NUMPAD1" => Some(0x53),
        "VK_NUMPAD2" => Some(0x54),
        "VK_NUMPAD3" => Some(0x55),
        "VK_NUMPAD4" => Some(0x56),
        "VK_NUMPAD5" => Some(0x57),
        "VK_NUMPAD6" => Some(0x58),
        "VK_NUMPAD7" => Some(0x59),
        "VK_NUMPAD8" => Some(0x5B),
        "VK_NUMPAD9" => Some(0x5C),
        _ => None,
    }
}

#[inline]
fn make_macos_map_key_event(keycode: u16, down: bool) -> KeyEvent {
    let mut evt = KeyEvent::new();
    evt.mode = KeyboardMode::Map.into();
    evt.set_chr(keycode as u32);
    evt.down = down;
    evt
}

/// Builds hardware-identical macOS `KeyboardMode::Map` events for `Session::input_key`.
/// Returns `None` for non-keycode keys (e.g. `LOCK_SCREEN`, `CTRL_ALT_DEL`, or bare uppercase/
/// Unicode chars without hotkey modifiers) so callers fall back cleanly to `KeyboardMode::Legacy`.
fn build_macos_map_key_events(
    name: &str,
    down: bool,
    press: bool,
    alt: bool,
    ctrl: bool,
    shift: bool,
    command: bool,
) -> Option<Vec<KeyEvent>> {
    let has_any_mod = alt || ctrl || shift || command;
    let keycode = macos_virtual_keycode_for_input_key(name).or_else(|| {
        if has_any_mod && name.len() == 1 {
            let b = name.as_bytes()[0];
            if b.is_ascii_uppercase() {
                let lower = [b.to_ascii_lowercase()];
                std::str::from_utf8(&lower)
                    .ok()
                    .and_then(macos_virtual_keycode_for_input_key)
            } else {
                None
            }
        } else {
            None
        }
    })?;

    if !press {
        return Some(vec![make_macos_map_key_event(keycode, down)]);
    }

    let mut mods: Vec<u16> = Vec::with_capacity(4);
    if ctrl && keycode != MAC_VK_CONTROL && keycode != MAC_VK_RIGHT_CONTROL {
        mods.push(MAC_VK_CONTROL);
    }
    if alt && keycode != MAC_VK_OPTION && keycode != MAC_VK_RIGHT_OPTION {
        mods.push(MAC_VK_OPTION);
    }
    if shift && keycode != MAC_VK_SHIFT && keycode != MAC_VK_RIGHT_SHIFT {
        mods.push(MAC_VK_SHIFT);
    }
    if command && keycode != MAC_VK_COMMAND && keycode != MAC_VK_RIGHT_COMMAND {
        mods.push(MAC_VK_COMMAND);
    }

    let mut events = Vec::with_capacity(mods.len() * 2 + 2);
    for &m in &mods {
        events.push(make_macos_map_key_event(m, true));
    }
    events.push(make_macos_map_key_event(keycode, true));
    events.push(make_macos_map_key_event(keycode, false));
    for &m in mods.iter().rev() {
        events.push(make_macos_map_key_event(m, false));
    }
    Some(events)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn build_max_bitrate_option_message_handles_valid_clamp_clear_and_invalid() {
        let (norm, msg) = build_max_bitrate_option_message("30").unwrap();
        assert_eq!(norm, "30");
        assert_eq!(msg.misc().option().max_bitrate_kbps, Some(30_000));

        let (norm, msg) = build_max_bitrate_option_message("999").unwrap();
        assert_eq!(norm, "100");
        assert_eq!(msg.misc().option().max_bitrate_kbps, Some(100_000));

        let (norm, msg) = build_max_bitrate_option_message("0").unwrap();
        assert_eq!(norm, "0");
        assert_eq!(msg.misc().option().max_bitrate_kbps, Some(0));

        let (norm, msg) = build_max_bitrate_option_message("").unwrap();
        assert_eq!(norm, "");
        assert_eq!(msg.misc().option().max_bitrate_kbps, Some(0));

        assert!(build_max_bitrate_option_message("abc").is_none());
    }

    #[test]
    fn build_retina_capture_mode_option_message_handles_valid_and_invalid() {
        let (norm, msg) = build_retina_capture_mode_option_message("").unwrap();
        assert_eq!(norm, "auto");
        assert_eq!(msg.misc().option().capture_scale_mode, Some(0));

        let (norm, msg) = build_retina_capture_mode_option_message(" AUTO ").unwrap();
        assert_eq!(norm, "auto");
        assert_eq!(msg.misc().option().capture_scale_mode, Some(0));

        let (norm, msg) = build_retina_capture_mode_option_message("1x").unwrap();
        assert_eq!(norm, "1x");
        assert_eq!(msg.misc().option().capture_scale_mode, Some(1));

        let (norm, msg) = build_retina_capture_mode_option_message("Retina").unwrap();
        assert_eq!(norm, "retina");
        assert_eq!(msg.misc().option().capture_scale_mode, Some(2));

        assert!(build_retina_capture_mode_option_message("3x").is_none());
    }

    #[cfg(not(target_os = "android"))]
    #[test]
    fn should_skip_port_forward_add_rejects_invalid_and_live_duplicates_and_allows_retry() {
        let mut queues = HashMap::<i32, mpsc::UnboundedSender<Data>>::new();

        assert!(should_skip_port_forward_add(&queues, 0, 3000));
        assert!(should_skip_port_forward_add(&queues, -1, 3000));
        assert!(should_skip_port_forward_add(&queues, 65536, 3000));
        assert!(should_skip_port_forward_add(&queues, 3000, 0));
        assert!(should_skip_port_forward_add(&queues, 3000, -1));
        assert!(should_skip_port_forward_add(&queues, 3000, 65536));
        assert!(!should_skip_port_forward_add(&queues, 3000, 3000));

        let (tx, rx) = mpsc::unbounded_channel::<Data>();
        queues.insert(3000, tx);
        assert!(should_skip_port_forward_add(&queues, 3000, 3000));
        assert!(!should_skip_port_forward_add(&queues, 5173, 5173));

        drop(rx);
        assert!(!should_skip_port_forward_add(&queues, 3000, 3000));
    }

    #[test]
    fn ios_upstream_clipboard_text_png_validation_and_permission_gating() {
        use hbb_common::{
            base64::{engine::general_purpose::STANDARD as BASE64_STANDARD, Engine},
            compress::decompress,
        };

        // 1. Short text: uncompressed UTF-8 Text
        let short_msg =
            build_ios_upstream_clipboard_message(r#"{"format":"text","text":"hi"}"#).unwrap();
        let cb = short_msg.clipboard();
        assert_eq!(cb.format.enum_value(), Ok(ClipboardFormat::Text));
        assert!(!cb.compress);
        assert_eq!(cb.content.as_ref(), b"hi");

        // 2. Repetitive UTF-8 text (including Chinese): compressed and round-trips cleanly
        let long_text = "你好 VibeRemote! ".repeat(200);
        let long_payload = serde_json::json!({"format": "text", "text": long_text}).to_string();
        let long_msg = build_ios_upstream_clipboard_message(&long_payload).unwrap();
        let long_cb = long_msg.clipboard();
        assert_eq!(long_cb.format.enum_value(), Ok(ClipboardFormat::Text));
        assert!(long_cb.compress);
        let restored = String::from_utf8(decompress(&long_cb.content)).unwrap();
        assert_eq!(restored, long_text);

        // 3. Empty / oversized text rejected
        assert!(build_ios_upstream_clipboard_message(r#"{"format":"text","text":""}"#).is_err());
        let oversized_text = "a".repeat(IOS_CLIPBOARD_MAX_TEXT_BYTES + 1);
        let oversized_text_json =
            serde_json::json!({"format": "text", "text": oversized_text}).to_string();
        assert!(build_ios_upstream_clipboard_message(&oversized_text_json).is_err());

        // 4. Valid PNG with 8-byte PNG magic header -> compress == false, ImagePng
        let mut fake_png = IOS_CLIPBOARD_PNG_MAGIC.to_vec();
        fake_png.extend_from_slice(&[0x00, 0x00, 0x00, 0x0d, b'I', b'H', b'D', b'R']);
        let png_b64 = BASE64_STANDARD.encode(&fake_png);
        let png_json = serde_json::json!({"format": "png", "base64": png_b64}).to_string();
        let png_msg = build_ios_upstream_clipboard_message(&png_json).unwrap();
        let png_cb = png_msg.clipboard();
        assert_eq!(png_cb.format.enum_value(), Ok(ClipboardFormat::ImagePng));
        assert!(!png_cb.compress);
        assert_eq!(png_cb.content.as_ref(), fake_png.as_slice());

        // 5. Invalid PNG magic / invalid base64 / empty base64 rejected
        let non_png_b64 = BASE64_STANDARD.encode(b"\xff\xd8\xff\xe0not-a-png");
        let non_png_json =
            serde_json::json!({"format": "png", "base64": non_png_b64}).to_string();
        assert!(build_ios_upstream_clipboard_message(&non_png_json).is_err());
        assert!(build_ios_upstream_clipboard_message(r#"{"format":"png","base64":""}"#).is_err());
        assert!(
            build_ios_upstream_clipboard_message(r#"{"format":"png","base64":"!!!invalid!!!"}"#)
                .is_err()
        );

        // 6. Oversized base64 (> 16 MiB pre-decode) rejected before decoding
        let huge_b64 = "A".repeat(IOS_CLIPBOARD_MAX_PNG_BASE64_BYTES + 4);
        let huge_b64_json = serde_json::json!({"format": "png", "base64": huge_b64}).to_string();
        assert!(build_ios_upstream_clipboard_message(&huge_b64_json).is_err());

        // 7. Oversized decoded PNG (> 12 MiB decoded, valid base64 <= 16 MiB? Wait: 12 MiB + 1 byte
        // encodes to 16,777,220 bytes which exceeds 16 MiB pre-decode; test exact boundary check too)
        assert!(IOS_CLIPBOARD_MAX_PNG_BYTES < IOS_CLIPBOARD_MAX_PNG_BASE64_BYTES);

        // 8. Invalid JSON & unsupported format rejected
        assert!(build_ios_upstream_clipboard_message("not json").is_err());
        assert!(build_ios_upstream_clipboard_message(r#"{"format":"html","text":"<b>x</b>"}"#).is_err());

        // 9. Permission & session gating
        assert!(is_ios_upstream_clipboard_allowed(
            false, false, false, false, true, true
        ));
        assert!(!is_ios_upstream_clipboard_allowed(
            true, false, false, false, true, true
        )); // file_transfer
        assert!(!is_ios_upstream_clipboard_allowed(
            false, true, false, false, true, true
        )); // port_forward
        assert!(!is_ios_upstream_clipboard_allowed(
            false, false, true, false, true, true
        )); // view_only
        assert!(!is_ios_upstream_clipboard_allowed(
            false, false, false, true, true, true
        )); // disable_clipboard
        assert!(!is_ios_upstream_clipboard_allowed(
            false, false, false, false, false, true
        )); // server_clipboard_enabled = false
        assert!(!is_ios_upstream_clipboard_allowed(
            false, false, false, false, true, false
        )); // server_keyboard_enabled = false
    }

    #[test]
    fn flip_trackpad_scroll_dir_mask_swaps_explicit_directions_and_preserves_other_bits() {
        use crate::input::{
            MOUSE_SCROLL_DIR_UNSPECIFIED, MOUSE_SCROLL_PHASE_BEGAN, MOUSE_SCROLL_PHASE_SHIFT,
        };
        let base = MOUSE_TYPE_TRACKPAD | (MOUSE_SCROLL_PHASE_BEGAN << MOUSE_SCROLL_PHASE_SHIFT);

        let natural = base | (MOUSE_SCROLL_DIR_NATURAL << MOUSE_SCROLL_DIR_SHIFT);
        let traditional = base | (MOUSE_SCROLL_DIR_TRADITIONAL << MOUSE_SCROLL_DIR_SHIFT);
        let unspecified = base | (MOUSE_SCROLL_DIR_UNSPECIFIED << MOUSE_SCROLL_DIR_SHIFT);

        assert_eq!(flip_trackpad_scroll_dir_mask(natural), traditional);
        assert_eq!(flip_trackpad_scroll_dir_mask(traditional), natural);
        assert_eq!(flip_trackpad_scroll_dir_mask(unspecified), unspecified);
    }

    #[test]
    fn ios_disables_persisted_custom_resolution_while_desktop_keeps_it() {
        assert!(!allow_persisted_custom_resolution_for_target(true));
        assert!(allow_persisted_custom_resolution_for_target(false));

        // On iOS, SwitchDisplay never forwards stale persisted custom_resolutions.
        assert_eq!(
            resolve_switch_display_resolution(false, Some((1280, 1024))),
            (0, 0)
        );
        // On desktop, persisted custom_resolutions keep upstream behavior.
        assert_eq!(
            resolve_switch_display_resolution(true, Some((1920, 1080))),
            (1920, 1080)
        );
        assert_eq!(resolve_switch_display_resolution(true, None), (0, 0));
    }

    #[test]
    fn macos_map_key_events_cover_combos_live_modifiers_and_legacy_fallback() {
        assert!(is_macos_peer_platform("Mac OS"));
        assert!(is_macos_peer_platform("macos"));
        assert!(!is_macos_peer_platform("Windows"));
        assert!(!is_macos_peer_platform("Linux"));

        // 1. Ctrl + LeftArrow (Switch Space Left) emits Control down -> Left down/up -> Control up
        let ctrl_left =
            build_macos_map_key_events("VK_LEFT", false, true, false, true, false, false).unwrap();
        let seq: Vec<(KeyboardMode, u32, bool)> = ctrl_left
            .iter()
            .map(|e| (e.mode.enum_value().unwrap(), e.chr(), e.down))
            .collect();
        assert_eq!(
            seq,
            vec![
                (KeyboardMode::Map, MAC_VK_CONTROL as u32, true),
                (KeyboardMode::Map, 0x7B, true),
                (KeyboardMode::Map, 0x7B, false),
                (KeyboardMode::Map, MAC_VK_CONTROL as u32, false),
            ]
        );

        // 2. Ctrl + Cmd + Q (Lock Screen) releases modifiers in strict reverse order
        let ctrl_cmd_q =
            build_macos_map_key_events("q", false, true, false, true, false, true).unwrap();
        let seq_q: Vec<(u32, bool)> = ctrl_cmd_q.iter().map(|e| (e.chr(), e.down)).collect();
        assert_eq!(
            seq_q,
            vec![
                (MAC_VK_CONTROL as u32, true),
                (MAC_VK_COMMAND as u32, true),
                (0x0C, true),
                (0x0C, false),
                (MAC_VK_COMMAND as u32, false),
                (MAC_VK_CONTROL as u32, false),
            ]
        );

        // 3. Option + Shift + F (VS Code / Cursor Format Document)
        let opt_shift_f =
            build_macos_map_key_events("f", false, true, true, false, true, false).unwrap();
        let seq_f: Vec<(u32, bool)> = opt_shift_f.iter().map(|e| (e.chr(), e.down)).collect();
        assert_eq!(
            seq_f,
            vec![
                (MAC_VK_OPTION as u32, true),
                (MAC_VK_SHIFT as u32, true),
                (0x03, true),
                (0x03, false),
                (MAC_VK_SHIFT as u32, false),
                (MAC_VK_OPTION as u32, false),
            ]
        );

        // 4. Explicit modifier hold/release (press == false) for Combo Lock mode
        let cmd_down =
            build_macos_map_key_events("Meta", true, false, false, false, false, false).unwrap();
        assert_eq!(cmd_down.len(), 1);
        assert_eq!(cmd_down[0].chr(), MAC_VK_COMMAND as u32);
        assert!(cmd_down[0].down);
        assert_eq!(cmd_down[0].mode.enum_value(), Ok(KeyboardMode::Map));

        let cmd_up =
            build_macos_map_key_events("Meta", false, false, false, false, false, false).unwrap();
        assert_eq!(cmd_up.len(), 1);
        assert_eq!(cmd_up[0].chr(), MAC_VK_COMMAND as u32);
        assert!(!cmd_up[0].down);

        // 5. All virtual keyboard keys & function keys map to non-None macOS keycodes
        for key in [
            "VK_MINUS",
            "VK_PLUS",
            "VK_LBRACKET",
            "VK_RBRACKET",
            "VK_BACKSLASH",
            "VK_SEMICOLON",
            "VK_QUOTE",
            "VK_COMMA",
            ".",
            "VK_SLASH",
            "`",
            "VK_ESCAPE",
            "VK_TAB",
            "VK_SPACE",
            "VK_RETURN",
            "VK_BACK",
            "VK_DELETE",
            "VK_HOME",
            "VK_END",
            "VK_PRIOR",
            "VK_NEXT",
            "VK_CAPITAL",
            "VK_UP",
            "VK_DOWN",
            "VK_LEFT",
            "VK_RIGHT",
            "VK_F1",
            "VK_F2",
            "VK_F3",
            "VK_F4",
            "VK_F5",
            "VK_F6",
            "VK_F7",
            "VK_F8",
            "VK_F9",
            "VK_F10",
            "VK_F11",
            "VK_F12",
            "VK_CONTROL",
            "VK_SHIFT",
            "VK_MENU",
            "Meta",
            "Control_L",
            "Meta_R",
        ] {
            assert!(
                macos_virtual_keycode_for_input_key(key).is_some(),
                "missing macOS virtual keycode for {key}"
            );
        }

        // 6. Non-keycode special function keys & bare uppercase / Unicode fall back cleanly to Legacy
        assert!(build_macos_map_key_events("LOCK_SCREEN", true, false, false, false, false, false).is_none());
        assert!(build_macos_map_key_events("CTRL_ALT_DEL", true, false, false, false, false, false).is_none());
        assert!(build_macos_map_key_events("A", false, true, false, false, false, false).is_none());
        assert!(build_macos_map_key_events("A", false, true, false, false, false, true).is_some());
        assert!(build_macos_map_key_events("中", false, true, false, false, false, false).is_none());
    }

    #[test]
    fn held_virtual_modifiers_sync_into_mouse_events_and_clear_on_release() {
        let mask = AtomicU8::new(0);

        // Atomic press (press == true) does not latch session-held modifier bits.
        update_virtual_modifier_mask(&mask, "Meta", false, true);
        assert_eq!(mask.load(Ordering::SeqCst), 0);

        // Explicit hold (press == false, down == true) sets modifier bits and merges into mouse.
        update_virtual_modifier_mask(&mask, "Meta", true, false);
        update_virtual_modifier_mask(&mask, "VK_SHIFT", true, false);
        assert_eq!(
            merge_virtual_modifiers_into_mouse(
                mask.load(Ordering::SeqCst),
                false,
                false,
                false,
                false,
            ),
            (false, false, true, true)
        );
        // Caller-supplied modifiers (e.g., physical keyboard) OR cleanly with virtual bits.
        assert_eq!(
            merge_virtual_modifiers_into_mouse(
                mask.load(Ordering::SeqCst),
                true,
                false,
                false,
                false,
            ),
            (true, false, true, true)
        );

        // Non-modifier keys leave the mask unchanged.
        update_virtual_modifier_mask(&mask, "VK_LEFT", true, false);
        update_virtual_modifier_mask(&mask, "VK_LEFT", false, false);
        assert_eq!(
            merge_virtual_modifiers_into_mouse(
                mask.load(Ordering::SeqCst),
                false,
                false,
                false,
                false,
            ),
            (false, false, true, true)
        );

        // Explicit release clears only the released modifier.
        update_virtual_modifier_mask(&mask, "Meta", false, false);
        assert_eq!(
            merge_virtual_modifiers_into_mouse(
                mask.load(Ordering::SeqCst),
                false,
                false,
                false,
                false,
            ),
            (false, false, true, false)
        );

        // Control/Option aliases work symmetrically and clear cleanly.
        update_virtual_modifier_mask(&mask, "VK_CONTROL", true, false);
        update_virtual_modifier_mask(&mask, "VK_MENU", true, false);
        assert_eq!(
            merge_virtual_modifiers_into_mouse(
                mask.load(Ordering::SeqCst),
                false,
                false,
                false,
                false,
            ),
            (true, true, true, false)
        );
        update_virtual_modifier_mask(&mask, "Shift_L", false, false);
        update_virtual_modifier_mask(&mask, "Control_L", false, false);
        update_virtual_modifier_mask(&mask, "Alt_L", false, false);
        assert_eq!(mask.load(Ordering::SeqCst), 0);
    }
}

#[tokio::main(flavor = "current_thread")]
async fn send_note(url: String, id: String, sid: u64, note: String) {
    let body = serde_json::json!({ "id": id, "session_id": sid, "note": note });
    allow_err!(crate::post_request(url, body.to_string(), "").await);
}

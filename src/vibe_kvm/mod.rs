pub mod drag;
pub mod engine;
pub mod geometry;
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub mod host;
pub mod scroll;
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub mod session;

#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub use session::{
    cmd_cancel_drag, cmd_login_password, cmd_pause, cmd_resume, cmd_set_drag_drop, cmd_start,
    cmd_stop, cmd_stop_blocking, cmd_switch_focus, cmd_update_layout, forward_clipboard_msg,
    get_local_displays_json, get_state_json, has_connected_session, is_text_clipboard_required,
};
#[cfg(all(
    not(any(target_os = "android", target_os = "ios")),
    feature = "unix-file-copy-paste"
))]
pub use session::is_file_clipboard_required;


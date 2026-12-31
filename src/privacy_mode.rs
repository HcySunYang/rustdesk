use crate::ui_interface::get_option;
#[cfg(windows)]
use crate::{
    display_service,
    ipc::{connect, Data},
    platform::is_installed,
};
#[cfg(windows)]
use hbb_common::tokio;
use hbb_common::{anyhow::anyhow, bail, lazy_static, tokio::sync::oneshot, ResultType};
use serde_derive::{Deserialize, Serialize};
use std::{
    collections::HashMap,
    sync::{Arc, Mutex},
};

#[cfg(windows)]
pub mod win_exclude_from_capture;
#[cfg(windows)]
mod win_input;
#[cfg(windows)]
pub mod win_mag;
#[cfg(windows)]
pub mod win_topmost_window;

#[cfg(target_os = "macos")]
pub mod macos;

#[cfg(windows)]
mod win_virtual_display;
#[cfg(windows)]
pub use win_virtual_display::{check_privacy_mode, restore_reg_connectivity};

pub const INVALID_PRIVACY_MODE_CONN_ID: i32 = 0;
pub const OCCUPIED: &'static str = "Privacy occupied by another one.";
pub const TURN_OFF_OTHER_ID: &'static str =
    "Failed to turn off privacy mode that belongs to someone else.";
pub const NO_PHYSICAL_DISPLAYS: &'static str = "no_need_privacy_mode_no_physical_displays_tip";

pub const PRIVACY_MODE_IMPL_WIN_MAG: &str = "privacy_mode_impl_mag";
pub const PRIVACY_MODE_IMPL_WIN_EXCLUDE_FROM_CAPTURE: &str =
    "privacy_mode_impl_exclude_from_capture";
pub const PRIVACY_MODE_IMPL_WIN_VIRTUAL_DISPLAY: &str = "privacy_mode_impl_virtual_display";

#[derive(Debug, Serialize, Deserialize, Clone)]
#[serde(tag = "t", content = "c")]
pub enum PrivacyModeState {
    OffSucceeded,
    OffByPeer,
    OffUnknown,
}

pub trait PrivacyMode: Sync + Send {
    fn is_async_privacy_mode(&self) -> bool;

    fn init(&self) -> ResultType<()>;
    fn clear(&mut self);
    fn turn_on_privacy(&mut self, conn_id: i32) -> ResultType<bool>;
    fn turn_off_privacy(&mut self, conn_id: i32, state: Option<PrivacyModeState>)
        -> ResultType<()>;

    /// Atomically transfers ownership of an active privacy mode session from `from_conn_id`
    /// to `to_conn_id` without toggling physical display blackout, EventTap, or audio mute.
    /// Returns `Ok(true)` if ownership matched `from_conn_id` and was updated to `to_conn_id`,
    /// or `Ok(false)` if the current owner is no longer `from_conn_id` (or privacy mode is off).
    fn transfer_owner(&mut self, _from_conn_id: i32, _to_conn_id: i32) -> ResultType<bool> {
        Ok(false)
    }

    fn pre_conn_id(&self) -> i32;

    fn get_impl_key(&self) -> &str;

    #[cfg(windows)]
    fn add_prepared_virtual_display(&mut self, _index: u32) -> ResultType<()> {
        bail!(
            "Prepared virtual displays are unsupported for {}",
            self.get_impl_key()
        );
    }

    #[inline]
    fn check_on_conn_id(&self, conn_id: i32) -> ResultType<bool> {
        let pre_conn_id = self.pre_conn_id();
        if pre_conn_id == conn_id {
            return Ok(true);
        }
        if pre_conn_id != INVALID_PRIVACY_MODE_CONN_ID {
            bail!(OCCUPIED);
        }
        Ok(false)
    }

    /// `INVALID_PRIVACY_MODE_CONN_ID` deliberately bypasses the ownership check, meaning
    /// "turn it off whoever owns it": shutdown (`ipc::Data::Close`), `reset_all`, and
    /// `TurnOnGuard`, which undoes a half-finished turn-on however far it got. A caller
    /// acting for one connection must pass that connection's own id, or it can turn off
    /// privacy mode belonging to another.
    #[inline]
    fn check_off_conn_id(&self, conn_id: i32) -> ResultType<()> {
        let pre_conn_id = self.pre_conn_id();
        if pre_conn_id != INVALID_PRIVACY_MODE_CONN_ID
            && conn_id != INVALID_PRIVACY_MODE_CONN_ID
            && pre_conn_id != conn_id
        {
            bail!(TURN_OFF_OTHER_ID)
        }
        Ok(())
    }
}

lazy_static::lazy_static! {
    pub static ref DEFAULT_PRIVACY_MODE_IMPL: String = {
        #[cfg(windows)]
        {
            if win_exclude_from_capture::is_supported() {
                PRIVACY_MODE_IMPL_WIN_EXCLUDE_FROM_CAPTURE
            } else {
                if display_service::is_privacy_mode_mag_supported() {
                    PRIVACY_MODE_IMPL_WIN_MAG
                } else {
                    if is_installed() {
                        PRIVACY_MODE_IMPL_WIN_VIRTUAL_DISPLAY
                    } else {
                        ""
                    }
                }
            }.to_owned()
        }
        #[cfg(not(windows))]
        {
            #[cfg(target_os = "macos")]
            {
                macos::PRIVACY_MODE_IMPL.to_owned()
            }
            #[cfg(not(target_os = "macos"))]
            {
                "".to_owned()
            }
        }
    };

    static ref PRIVACY_MODE: Arc<Mutex<Option<Box<dyn PrivacyMode>>>> = {
        let mut cur_impl = get_option("privacy-mode-impl-key".to_owned());
        if !get_supported_privacy_mode_impl().iter().any(|(k, _)| k == &cur_impl) {
            cur_impl = DEFAULT_PRIVACY_MODE_IMPL.to_owned();
        }

        let privacy_mode = match PRIVACY_MODE_CREATOR.lock().unwrap().get(&(&cur_impl as &str)) {
            Some(creator) => Some(creator(&cur_impl)),
            None => None,
        };
        Arc::new(Mutex::new(privacy_mode))
    };
}

pub type PrivacyModeCreator = fn(impl_key: &str) -> Box<dyn PrivacyMode>;
lazy_static::lazy_static! {
    static ref PRIVACY_MODE_CREATOR: Arc<Mutex<HashMap<&'static str, PrivacyModeCreator>>> = {
        #[cfg(not(windows))]
        let mut map: HashMap<&'static str, PrivacyModeCreator> = HashMap::new();
        #[cfg(target_os = "macos")]
        {
            map.insert(macos::PRIVACY_MODE_IMPL, |impl_key: &str| {
                Box::new(macos::PrivacyModeImpl::new(impl_key))
            });
        }
        #[cfg(windows)]
        let mut map: HashMap<&'static str, PrivacyModeCreator> = HashMap::new();
        #[cfg(windows)]
        {
            if win_exclude_from_capture::is_supported() {
                map.insert(win_exclude_from_capture::PRIVACY_MODE_IMPL, |impl_key: &str| {
                    Box::new(win_exclude_from_capture::PrivacyModeImpl::new(impl_key))
                });
            } else {
                map.insert(win_mag::PRIVACY_MODE_IMPL, |impl_key: &str| {
                    Box::new(win_mag::PrivacyModeImpl::new(impl_key))
                });
            }

            map.insert(win_virtual_display::PRIVACY_MODE_IMPL, |impl_key: &str| {
                    Box::new(win_virtual_display::PrivacyModeImpl::new(impl_key))
                });
        }
        Arc::new(Mutex::new(map))
    };
}

#[inline]
pub fn init() -> Option<ResultType<()>> {
    Some(PRIVACY_MODE.lock().unwrap().as_ref()?.init())
}

#[inline]
pub fn clear() -> Option<()> {
    Some(PRIVACY_MODE.lock().unwrap().as_mut()?.clear())
}

#[inline]
pub fn switch(impl_key: &str) {
    let mut privacy_mode_lock = PRIVACY_MODE.lock().unwrap();
    if let Some(privacy_mode) = privacy_mode_lock.as_ref() {
        if privacy_mode.get_impl_key() == impl_key {
            return;
        }
    }

    if let Some(creator) = PRIVACY_MODE_CREATOR.lock().unwrap().get(impl_key) {
        *privacy_mode_lock = Some(creator(impl_key));
    }
}

fn get_supported_impl(impl_key: &str) -> String {
    let supported_impls = get_supported_privacy_mode_impl();
    if supported_impls.iter().any(|(k, _)| k == &impl_key) {
        return impl_key.to_owned();
    };
    // TODO: Is it a good idea to use fallback here? Because user do not know the fallback.
    // fallback
    let mut cur_impl = get_option("privacy-mode-impl-key".to_owned());
    if !get_supported_privacy_mode_impl()
        .iter()
        .any(|(k, _)| k == &cur_impl)
    {
        // fallback
        cur_impl = DEFAULT_PRIVACY_MODE_IMPL.to_owned();
    }
    cur_impl
}

#[cfg(windows)]
pub fn prepare_virtual_display(
    impl_key: &str,
    conn_id: i32,
) -> ResultType<Option<oneshot::Receiver<ResultType<Option<u32>>>>> {
    const LOG_INTERVAL: std::time::Duration = std::time::Duration::from_secs(1);
    if get_supported_impl(impl_key) != PRIVACY_MODE_IMPL_WIN_VIRTUAL_DISPLAY
        || !crate::virtual_display_manager::is_amyuni_idd()
        || !crate::virtual_display_manager::is_virtual_display_supported()
        || get_privacy_mode_conn_id()
            .is_some_and(|owner| owner != INVALID_PRIVACY_MODE_CONN_ID && owner != conn_id)
    {
        return Ok(None);
    }
    let (tx, rx) = oneshot::channel();
    std::thread::Builder::new()
        .name("privacy-prepare".to_owned())
        .spawn(move || {
            let result =
                crate::virtual_display_manager::amyuni_idd::prepare_privacy_monitor(|| {
                    tx.is_closed()
                });
            if let Err(Err(error)) = tx.send(result) {
                hbb_common::throttled_log!(
                    LOG_INTERVAL,
                    debug,
                    "Privacy mode preparation ended after cancellation: {}",
                    error
                );
            }
        })?;
    Ok(Some(rx))
}

pub async fn turn_on_privacy(
    impl_key: &str,
    conn_id: i32,
    #[cfg(windows)] prepared_display: Option<u32>,
) -> Option<ResultType<bool>> {
    #[cfg(windows)]
    if get_supported_impl(impl_key) == PRIVACY_MODE_IMPL_WIN_VIRTUAL_DISPLAY
        && crate::virtual_display_manager::is_amyuni_idd()
    {
        return turn_on_privacy_async(impl_key.to_string(), conn_id, prepared_display).await;
    }
    if is_async_privacy_mode() {
        turn_on_privacy_async(
            impl_key.to_string(),
            conn_id,
            #[cfg(windows)]
            prepared_display,
        )
        .await
    } else {
        turn_on_privacy_sync(
            impl_key,
            conn_id,
            #[cfg(windows)]
            prepared_display,
        )
    }
}

#[inline]
fn is_async_privacy_mode() -> bool {
    PRIVACY_MODE
        .lock()
        .unwrap()
        .as_ref()
        .map_or(false, |m| m.is_async_privacy_mode())
}

#[inline]
async fn turn_on_privacy_async(
    impl_key: String,
    conn_id: i32,
    #[cfg(windows)] prepared_display: Option<u32>,
) -> Option<ResultType<bool>> {
    let (tx, rx) = oneshot::channel();
    std::thread::spawn(move || {
        let res = turn_on_privacy_sync(
            &impl_key,
            conn_id,
            #[cfg(windows)]
            prepared_display,
        );
        let _ = tx.send(res);
    });
    // Wait at most 7.5 seconds for the result.
    // Because it may take a long time to turn on the privacy mode with amyuni idd.
    // Some laptops may take time to plug in a virtual display.
    match hbb_common::timeout(7500, rx).await {
        Ok(res) => match res {
            Ok(res) => res,
            Err(e) => Some(Err(anyhow!(e.to_string()))),
        },
        Err(e) => Some(Err(anyhow!(e.to_string()))),
    }
}

fn turn_on_privacy_sync(
    impl_key: &str,
    conn_id: i32,
    #[cfg(windows)] prepared_display: Option<u32>,
) -> Option<ResultType<bool>> {
    // Check if privacy mode is already on or occupied by another one
    let mut privacy_mode_lock = PRIVACY_MODE.lock().unwrap();

    // Check or switch privacy mode implementation
    let impl_key = get_supported_impl(impl_key);

    let mut cur_impl_key = "".to_string();
    if let Some(privacy_mode) = privacy_mode_lock.as_ref() {
        cur_impl_key = privacy_mode.get_impl_key().to_string();
        let check_on_conn_id = privacy_mode.check_on_conn_id(conn_id);
        match check_on_conn_id.as_ref() {
            Ok(true) => {
                if cur_impl_key == impl_key {
                    // Same peer, same implementation.
                    return Some(Ok(true));
                } else {
                    // Same peer, switch to new implementation.
                }
            }
            Err(_) => return Some(check_on_conn_id),
            _ => {}
        }
    }

    if cur_impl_key != impl_key {
        if let Some(creator) = PRIVACY_MODE_CREATOR
            .lock()
            .unwrap()
            .get(&(&impl_key as &str))
        {
            if let Some(privacy_mode) = privacy_mode_lock.as_mut() {
                privacy_mode.clear();
            }

            *privacy_mode_lock = Some(creator(&impl_key));
        } else {
            return Some(Err(anyhow!("Unsupported privacy mode: {}", impl_key)));
        }
    }

    let privacy_mode = privacy_mode_lock.as_mut()?;
    #[cfg(windows)]
    if let Some(index) = prepared_display {
        if let Err(error) = privacy_mode.add_prepared_virtual_display(index) {
            return Some(Err(error));
        }
    }

    // turn on privacy mode
    let res = Some(privacy_mode.turn_on_privacy(conn_id));
    drop(privacy_mode_lock);
    #[cfg(not(target_os = "ios"))]
    if matches!(res, Some(Ok(true))) {
        crate::hbbs_http::sync::notify_sessions_changed();
    }
    res
}

pub(crate) const PEER_ID_MAX_CHARS: usize = 64;
pub(crate) const PEER_NAME_MAX_CHARS: usize = 64;
pub(crate) const PEER_PLATFORM_MAX_CHARS: usize = 32;

/// Strips control characters, trims whitespace, and truncates to `max_chars` Unicode scalar values.
pub(crate) fn sanitize_peer_field(raw: &str, max_chars: usize) -> String {
    let cleaned: String = raw.chars().filter(|c| !c.is_control()).collect();
    cleaned
        .trim()
        .chars()
        .take(max_chars)
        .collect::<String>()
        .trim_end()
        .to_owned()
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct OccupiedControllerInfo {
    pub name: String,
    pub platform: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct RemoteOccupiedPayload {
    pub count: usize,
    pub controllers: Vec<OccupiedControllerInfo>,
    pub privacy_mode: bool,
}

impl RemoteOccupiedPayload {
    pub(crate) fn to_login_error(&self) -> String {
        let json = serde_json::to_string(self).unwrap_or_else(|_| {
            format!(
                r#"{{"count":{},"controllers":[],"privacy_mode":{}}}"#,
                self.count, self.privacy_mode
            )
        });
        format!("{}{}", crate::client::VIBE_REMOTE_OCCUPIED_PREFIX, json)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RemoteSessionSnapshot {
    pub conn_id: i32,
    pub peer_id: String,
    pub peer_name: String,
    pub platform: String,
    pub privacy_mode: bool,
    pub connected_at: i64,
}

#[cfg(not(target_os = "ios"))]
pub(crate) enum RemoteSessionAdmission {
    AllowNormal,
    Evict {
        evict_superseded: Vec<hbb_common::tokio::sync::mpsc::UnboundedSender<crate::ipc::Data>>,
        evict_taken_over: Vec<hbb_common::tokio::sync::mpsc::UnboundedSender<crate::ipc::Data>>,
    },
    TransferredPrivacy {
        owner_id: i32,
        impl_key: String,
        evict_superseded: Vec<hbb_common::tokio::sync::mpsc::UnboundedSender<crate::ipc::Data>>,
        evict_taken_over: Vec<hbb_common::tokio::sync::mpsc::UnboundedSender<crate::ipc::Data>>,
    },
    AdoptedOrphanPrivacy {
        owner_id: i32,
        impl_key: String,
        evict_superseded: Vec<hbb_common::tokio::sync::mpsc::UnboundedSender<crate::ipc::Data>>,
        evict_taken_over: Vec<hbb_common::tokio::sync::mpsc::UnboundedSender<crate::ipc::Data>>,
    },
    RejectOccupied(RemoteOccupiedPayload),
    RejectLegacyPrivacyOccupied,
    RejectUnauthorizedOccupied,
}

#[cfg(not(target_os = "ios"))]
fn close_other_remote_connections_for_privacy_on(
    pm_mutex: &Mutex<Option<Box<dyn PrivacyMode>>>,
    authed_conns: &Mutex<Vec<crate::server::AuthedConn>>,
    owner_id: i32,
) {
    use crate::server::AuthConnType;

    // Global lock order: PRIVACY_MODE -> AUTHED_CONNS. Collect senders and drop both locks
    // before dispatching signals.
    let senders: Vec<(
        i32,
        hbb_common::tokio::sync::mpsc::UnboundedSender<crate::ipc::Data>,
    )> = {
        let privacy_mode_lock = pm_mutex.lock().unwrap_or_else(|e| e.into_inner());
        // Ownership can change while the caller validates the capturer.
        if privacy_mode_lock.as_ref().map(|mode| mode.pre_conn_id()) != Some(owner_id) {
            return;
        }
        authed_conns
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .iter()
            .filter(|c| c.conn_type == AuthConnType::Remote && c.conn_id != owner_id)
            .map(|c| (c.conn_id, c.sender.clone()))
            .collect()
    };
    for (conn_id, sender) in senders {
        if let Err(err) = sender.send(crate::ipc::Data::Close) {
            hbb_common::log::debug!(
                "Failed to close connection {} for privacy mode: {}",
                conn_id,
                err
            );
        }
    }
}

#[cfg(not(target_os = "ios"))]
pub(crate) fn close_other_remote_connections_for_privacy(owner_id: i32) {
    close_other_remote_connections_for_privacy_on(
        &PRIVACY_MODE,
        &crate::server::AUTHED_CONNS,
        owner_id,
    );
}

#[cfg(not(target_os = "ios"))]
fn build_occupied_payload(
    conns: &[crate::server::AuthedConn],
    privacy_owner_id: Option<i32>,
    my_conn_id: i32,
    privacy_active: bool,
) -> RemoteOccupiedPayload {
    use crate::server::AuthConnType;

    let mut controllers = Vec::new();
    let mut seen_ids = Vec::new();
    if let Some(oid) = privacy_owner_id {
        if oid != my_conn_id {
            if let Some(owner) = conns.iter().find(|c| c.conn_id == oid) {
                let name = if owner.peer_name.is_empty() {
                    sanitize_peer_field(owner.session_key.name(), PEER_NAME_MAX_CHARS)
                } else {
                    sanitize_peer_field(&owner.peer_name, PEER_NAME_MAX_CHARS)
                };
                controllers.push(OccupiedControllerInfo {
                    name,
                    platform: sanitize_peer_field(&owner.platform, PEER_PLATFORM_MAX_CHARS),
                });
                seen_ids.push(oid);
            }
        }
    }
    for c in conns
        .iter()
        .filter(|c| c.conn_type == AuthConnType::Remote && !c.disable_video && c.conn_id != my_conn_id)
    {
        if seen_ids.contains(&c.conn_id) {
            continue;
        }
        let name = if c.peer_name.is_empty() {
            sanitize_peer_field(c.session_key.name(), PEER_NAME_MAX_CHARS)
        } else {
            sanitize_peer_field(&c.peer_name, PEER_NAME_MAX_CHARS)
        };
        controllers.push(OccupiedControllerInfo {
            name,
            platform: sanitize_peer_field(&c.platform, PEER_PLATFORM_MAX_CHARS),
        });
        seen_ids.push(c.conn_id);
    }
    RemoteOccupiedPayload {
        count: controllers.len(),
        controllers,
        privacy_mode: privacy_active,
    }
}

#[cfg(not(target_os = "ios"))]
fn partition_evictions(
    conns: &[crate::server::AuthedConn],
    my_conn_id: i32,
    my_peer_id: &str,
    include_non_video_remote: bool,
) -> (
    Vec<hbb_common::tokio::sync::mpsc::UnboundedSender<crate::ipc::Data>>,
    Vec<hbb_common::tokio::sync::mpsc::UnboundedSender<crate::ipc::Data>>,
) {
    use crate::server::AuthConnType;

    let mut evict_superseded = Vec::new();
    let mut evict_taken_over = Vec::new();
    for c in conns.iter().filter(|c| {
        c.conn_id != my_conn_id
            && c.conn_type == AuthConnType::Remote
            && (include_non_video_remote || !c.disable_video)
    }) {
        if !my_peer_id.is_empty() && c.session_key.peer_id() == my_peer_id {
            evict_superseded.push(c.sender.clone());
        } else {
            evict_taken_over.push(c.sender.clone());
        }
    }
    (evict_superseded, evict_taken_over)
}

#[cfg(not(target_os = "ios"))]
fn evaluate_non_privacy_video_conflicts(
    conns: &[crate::server::AuthedConn],
    my_conn_id: i32,
    my_peer_id: &str,
    my_disable_video: bool,
    is_strong_auth: bool,
    takeover_intent: base::message_proto::option_message::BoolOption,
    commit_transfer: bool,
) -> RemoteSessionAdmission {
    use crate::server::AuthConnType;
    use base::message_proto::option_message::BoolOption;

    if my_disable_video {
        return RemoteSessionAdmission::AllowNormal;
    }

    let mut has_conflict = false;
    let mut all_same_device = !my_peer_id.is_empty();
    for c in conns.iter().filter(|c| {
        c.conn_type == AuthConnType::Remote && !c.disable_video && c.conn_id != my_conn_id
    }) {
        has_conflict = true;
        if c.session_key.peer_id() != my_peer_id {
            all_same_device = false;
        }
    }
    if !has_conflict {
        return RemoteSessionAdmission::AllowNormal;
    }

    if all_same_device && is_strong_auth {
        if !commit_transfer {
            return RemoteSessionAdmission::AllowNormal;
        }
        let (evict_superseded, evict_taken_over) =
            partition_evictions(conns, my_conn_id, my_peer_id, false);
        return RemoteSessionAdmission::Evict {
            evict_superseded,
            evict_taken_over,
        };
    }

    if !is_strong_auth {
        return if takeover_intent == BoolOption::NotSet {
            RemoteSessionAdmission::AllowNormal
        } else {
            RemoteSessionAdmission::RejectUnauthorizedOccupied
        };
    }

    match takeover_intent {
        BoolOption::NotSet => RemoteSessionAdmission::AllowNormal,
        BoolOption::No => {
            RemoteSessionAdmission::RejectOccupied(build_occupied_payload(conns, None, my_conn_id, false))
        }
        BoolOption::Yes => {
            if !commit_transfer {
                RemoteSessionAdmission::AllowNormal
            } else {
                let (evict_superseded, evict_taken_over) =
                    partition_evictions(conns, my_conn_id, my_peer_id, false);
                RemoteSessionAdmission::Evict {
                    evict_superseded,
                    evict_taken_over,
                }
            }
        }
    }
}

/// Evaluates unified remote-desktop single-control exclusivity and privacy mode admission,
/// and (when `commit_transfer == true`) atomically transfers privacy ownership and collects
/// evicted senders inside a single `PRIVACY_MODE -> AUTHED_CONNS` critical section.
///
/// Global lock order is strictly `PRIVACY_MODE -> AUTHED_CONNS`, matching
/// `close_other_remote_connections_for_privacy` and preventing AB-BA / main-queue cycles.
/// Any transfer failure or unexpected concurrent owner state fails closed.
#[cfg(not(target_os = "ios"))]
fn admit_or_transfer_remote_session_on(
    pm_mutex: &Mutex<Option<Box<dyn PrivacyMode>>>,
    authed_conns: &Mutex<Vec<crate::server::AuthedConn>>,
    my_conn_id: i32,
    my_peer_id: &str,
    my_disable_video: bool,
    is_strong_auth: bool,
    takeover_intent: base::message_proto::option_message::BoolOption,
    prefer_adopt_orphan: bool,
    commit_transfer: bool,
) -> RemoteSessionAdmission {
    use crate::server::AuthConnType;
    use base::message_proto::option_message::BoolOption;

    let mut pm_guard = pm_mutex.lock().unwrap_or_else(|e| e.into_inner());
    let Some(pm) = pm_guard.as_mut() else {
        let conns = authed_conns.lock().unwrap_or_else(|e| e.into_inner());
        return evaluate_non_privacy_video_conflicts(
            &conns,
            my_conn_id,
            my_peer_id,
            my_disable_video,
            is_strong_auth,
            takeover_intent,
            commit_transfer,
        );
    };
    let owner_id = pm.pre_conn_id();
    if owner_id == INVALID_PRIVACY_MODE_CONN_ID || owner_id == my_conn_id {
        let conns = authed_conns.lock().unwrap_or_else(|e| e.into_inner());
        return evaluate_non_privacy_video_conflicts(
            &conns,
            my_conn_id,
            my_peer_id,
            my_disable_video,
            is_strong_auth,
            takeover_intent,
            commit_transfer,
        );
    }

    // Privacy mode is active and owned by another connection (`owner_id`).
    // Acquire AUTHED_CONNS strictly after PRIVACY_MODE.
    let conns = authed_conns.lock().unwrap_or_else(|e| e.into_inner());
    let owner_peer_id = conns
        .iter()
        .find(|c| c.conn_id == owner_id)
        .map(|c| c.session_key.peer_id().to_owned());

    match owner_peer_id {
        Some(owner_peer_id) => {
            // KVM (`disable_video == true`) and Click-approved connections may never
            // learn active controller details or take over privacy mode.
            if my_disable_video || !is_strong_auth {
                return RemoteSessionAdmission::RejectLegacyPrivacyOccupied;
            }
            let all_same_device = !my_peer_id.is_empty()
                && owner_peer_id == my_peer_id
                && conns
                    .iter()
                    .filter(|c| {
                        c.conn_type == AuthConnType::Remote
                            && !c.disable_video
                            && c.conn_id != my_conn_id
                    })
                    .all(|c| c.session_key.peer_id() == my_peer_id);

            if !all_same_device {
                match takeover_intent {
                    BoolOption::NotSet => {
                        return RemoteSessionAdmission::RejectLegacyPrivacyOccupied;
                    }
                    BoolOption::No => {
                        return RemoteSessionAdmission::RejectOccupied(build_occupied_payload(
                            &conns,
                            Some(owner_id),
                            my_conn_id,
                            true,
                        ));
                    }
                    BoolOption::Yes => {}
                }
            }

            if !commit_transfer {
                return RemoteSessionAdmission::AllowNormal;
            }

            match pm.transfer_owner(owner_id, my_conn_id) {
                Ok(true) => {
                    let (evict_superseded, evict_taken_over) =
                        partition_evictions(&conns, my_conn_id, my_peer_id, true);
                    RemoteSessionAdmission::TransferredPrivacy {
                        owner_id,
                        impl_key: pm.get_impl_key().to_owned(),
                        evict_superseded,
                        evict_taken_over,
                    }
                }
                Ok(false) => {
                    // On macOS, async local escape / display error can swap ACTIVE_CONN_ID to
                    // INVALID_PRIVACY_MODE_CONN_ID without holding PRIVACY_MODE. If privacy
                    // mode is genuinely inactive now, re-evaluate non-privacy conflicts;
                    // otherwise fail closed.
                    if pm.pre_conn_id() == INVALID_PRIVACY_MODE_CONN_ID {
                        evaluate_non_privacy_video_conflicts(
                            &conns,
                            my_conn_id,
                            my_peer_id,
                            my_disable_video,
                            is_strong_auth,
                            takeover_intent,
                            commit_transfer,
                        )
                    } else {
                        RemoteSessionAdmission::RejectLegacyPrivacyOccupied
                    }
                }
                Err(err) => {
                    hbb_common::log::warn!(
                        "#{} failed to transfer privacy mode from #{}: {}",
                        my_conn_id,
                        owner_id,
                        err
                    );
                    RemoteSessionAdmission::RejectLegacyPrivacyOccupied
                }
            }
        }
        None => {
            // Owner is no longer in AUTHED_CONNS (orphan state).
            let non_privacy_precheck = evaluate_non_privacy_video_conflicts(
                &conns,
                my_conn_id,
                my_peer_id,
                my_disable_video,
                is_strong_auth,
                takeover_intent,
                false,
            );
            if !commit_transfer {
                return non_privacy_precheck;
            }
            if matches!(
                non_privacy_precheck,
                RemoteSessionAdmission::RejectOccupied(_)
                    | RemoteSessionAdmission::RejectLegacyPrivacyOccupied
                    | RemoteSessionAdmission::RejectUnauthorizedOccupied
            ) {
                return non_privacy_precheck;
            }
            if prefer_adopt_orphan && !my_disable_video && is_strong_auth {
                match pm.transfer_owner(owner_id, my_conn_id) {
                    Ok(true) => {
                        let (evict_superseded, evict_taken_over) =
                            partition_evictions(&conns, my_conn_id, my_peer_id, true);
                        return RemoteSessionAdmission::AdoptedOrphanPrivacy {
                            owner_id,
                            impl_key: pm.get_impl_key().to_owned(),
                            evict_superseded,
                            evict_taken_over,
                        };
                    }
                    Ok(false) if pm.pre_conn_id() == INVALID_PRIVACY_MODE_CONN_ID => {
                        return evaluate_non_privacy_video_conflicts(
                            &conns,
                            my_conn_id,
                            my_peer_id,
                            my_disable_video,
                            is_strong_auth,
                            takeover_intent,
                            true,
                        );
                    }
                    _ => {}
                }
            }
            // Drop AUTHED_CONNS before calling platform FFI `turn_off_privacy`, then re-acquire
            // strictly inside PRIVACY_MODE -> AUTHED_CONNS order.
            drop(conns);
            match pm.turn_off_privacy(owner_id, None) {
                Ok(()) => {
                    let conns = authed_conns.lock().unwrap_or_else(|e| e.into_inner());
                    evaluate_non_privacy_video_conflicts(
                        &conns,
                        my_conn_id,
                        my_peer_id,
                        my_disable_video,
                        is_strong_auth,
                        takeover_intent,
                        true,
                    )
                }
                Err(err) => {
                    hbb_common::log::warn!(
                        "#{} failed to clear orphaned privacy mode owned by #{}: {}",
                        my_conn_id,
                        owner_id,
                        err
                    );
                    if pm.pre_conn_id() == INVALID_PRIVACY_MODE_CONN_ID {
                        let conns = authed_conns.lock().unwrap_or_else(|e| e.into_inner());
                        evaluate_non_privacy_video_conflicts(
                            &conns,
                            my_conn_id,
                            my_peer_id,
                            my_disable_video,
                            is_strong_auth,
                            takeover_intent,
                            true,
                        )
                    } else {
                        RemoteSessionAdmission::RejectLegacyPrivacyOccupied
                    }
                }
            }
        }
    }
}

#[cfg(not(target_os = "ios"))]
pub(crate) fn admit_or_transfer_remote_session(
    my_conn_id: i32,
    my_peer_id: &str,
    my_disable_video: bool,
    is_strong_auth: bool,
    takeover_intent: base::message_proto::option_message::BoolOption,
    prefer_adopt_orphan: bool,
    commit_transfer: bool,
) -> RemoteSessionAdmission {
    admit_or_transfer_remote_session_on(
        &PRIVACY_MODE,
        &crate::server::AUTHED_CONNS,
        my_conn_id,
        my_peer_id,
        my_disable_video,
        is_strong_auth,
        takeover_intent,
        prefer_adopt_orphan,
        commit_transfer,
    )
}

/// Defense-in-depth runtime guard for `update_options` (`disable_video: true -> false`).
/// Atomically verifies under `PRIVACY_MODE -> AUTHED_CONNS` that neither privacy mode nor
/// another active video remote session conflicts with `my_conn_id`, and flips `disable_video`
/// to `false` inside the same critical section.
#[cfg(not(target_os = "ios"))]
fn try_enable_video_for_remote_on(
    pm_mutex: &Mutex<Option<Box<dyn PrivacyMode>>>,
    authed_conns: &Mutex<Vec<crate::server::AuthedConn>>,
    my_conn_id: i32,
) -> bool {
    use crate::server::AuthConnType;

    let pm_guard = pm_mutex.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(owner_id) = pm_guard.as_ref().map(|pm| pm.pre_conn_id()) {
        if owner_id != INVALID_PRIVACY_MODE_CONN_ID && owner_id != my_conn_id {
            return false;
        }
    }
    let mut conns = authed_conns.lock().unwrap_or_else(|e| e.into_inner());
    let has_other_video_remote = conns.iter().any(|c| {
        c.conn_type == AuthConnType::Remote && !c.disable_video && c.conn_id != my_conn_id
    });
    if has_other_video_remote {
        return false;
    }
    if let Some(me) = conns
        .iter_mut()
        .find(|c| c.conn_id == my_conn_id && c.conn_type == AuthConnType::Remote)
    {
        me.disable_video = false;
    }
    true
}

#[cfg(not(target_os = "ios"))]
pub(crate) fn try_enable_video_for_remote(my_conn_id: i32) -> bool {
    try_enable_video_for_remote_on(&PRIVACY_MODE, &crate::server::AUTHED_CONNS, my_conn_id)
}

/// Captures an atomic snapshot of active video remote desktop sessions (`AuthConnType::Remote && !disable_video`)
/// for heartbeat reporting, strictly following `PRIVACY_MODE -> AUTHED_CONNS`.
#[cfg(not(target_os = "ios"))]
pub(crate) fn snapshot_active_remote_sessions_on(
    pm_mutex: &Mutex<Option<Box<dyn PrivacyMode>>>,
    authed_conns: &Mutex<Vec<crate::server::AuthedConn>>,
) -> Vec<RemoteSessionSnapshot> {
    use crate::server::AuthConnType;

    let pm_guard = pm_mutex.lock().unwrap_or_else(|e| e.into_inner());
    let privacy_owner_id = pm_guard
        .as_ref()
        .map(|pm| pm.pre_conn_id())
        .filter(|&id| id != INVALID_PRIVACY_MODE_CONN_ID);
    let conns = authed_conns.lock().unwrap_or_else(|e| e.into_inner());
    conns
        .iter()
        .filter(|c| c.conn_type == AuthConnType::Remote && !c.disable_video)
        .map(|c| {
            let peer_name = if c.peer_name.is_empty() {
                sanitize_peer_field(c.session_key.name(), PEER_NAME_MAX_CHARS)
            } else {
                sanitize_peer_field(&c.peer_name, PEER_NAME_MAX_CHARS)
            };
            RemoteSessionSnapshot {
                conn_id: c.conn_id,
                peer_id: sanitize_peer_field(c.session_key.peer_id(), PEER_ID_MAX_CHARS),
                peer_name,
                platform: sanitize_peer_field(&c.platform, PEER_PLATFORM_MAX_CHARS),
                privacy_mode: privacy_owner_id == Some(c.conn_id),
                connected_at: c.connected_at,
            }
        })
        .collect()
}

#[cfg(not(target_os = "ios"))]
pub fn snapshot_active_remote_sessions() -> Vec<RemoteSessionSnapshot> {
    snapshot_active_remote_sessions_on(&PRIVACY_MODE, &crate::server::AUTHED_CONNS)
}

#[inline]
pub fn turn_off_privacy(conn_id: i32, state: Option<PrivacyModeState>) -> Option<ResultType<()>> {
    let res = {
        let mut guard = PRIVACY_MODE.lock().unwrap_or_else(|e| e.into_inner());
        Some(guard.as_mut()?.turn_off_privacy(conn_id, state))
    };
    #[cfg(not(target_os = "ios"))]
    if matches!(res, Some(Ok(()))) {
        crate::hbbs_http::sync::notify_sessions_changed();
    }
    res
}

#[inline]
pub fn transfer_privacy_owner(from_conn_id: i32, to_conn_id: i32) -> ResultType<bool> {
    if from_conn_id == INVALID_PRIVACY_MODE_CONN_ID || to_conn_id == INVALID_PRIVACY_MODE_CONN_ID {
        return Ok(false);
    }
    let mut guard = PRIVACY_MODE.lock().unwrap_or_else(|e| e.into_inner());
    match guard.as_mut() {
        Some(pm) => pm.transfer_owner(from_conn_id, to_conn_id),
        None => Ok(false),
    }
}

#[inline]
pub fn check_on_conn_id(conn_id: i32) -> Option<ResultType<bool>> {
    Some(
        PRIVACY_MODE
            .lock()
            .unwrap()
            .as_ref()?
            .check_on_conn_id(conn_id),
    )
}

#[cfg(windows)]
#[tokio::main(flavor = "current_thread")]
async fn set_privacy_mode_state(
    conn_id: i32,
    state: PrivacyModeState,
    impl_key: String,
    ms_timeout: u64,
) -> ResultType<()> {
    let mut c = connect(ms_timeout, "_cm").await?;
    c.send(&Data::PrivacyModeState((conn_id, state, impl_key)))
        .await
}

pub fn get_supported_privacy_mode_impl() -> Vec<(&'static str, &'static str)> {
    #[cfg(target_os = "windows")]
    {
        let mut vec_impls = Vec::new();

        if win_exclude_from_capture::is_supported() {
            vec_impls.push((
                PRIVACY_MODE_IMPL_WIN_EXCLUDE_FROM_CAPTURE,
                "privacy_mode_impl_mag_tip",
            ));
        } else {
            if display_service::is_privacy_mode_mag_supported() {
                vec_impls.push((PRIVACY_MODE_IMPL_WIN_MAG, "privacy_mode_impl_mag_tip"));
            }
        }

        if is_installed() && crate::platform::windows::is_self_service_running() {
            vec_impls.push((
                PRIVACY_MODE_IMPL_WIN_VIRTUAL_DISPLAY,
                "privacy_mode_impl_virtual_display_tip",
            ));
        }

        vec_impls
    }
    #[cfg(target_os = "macos")]
    {
        // No translation is intended for privacy_mode_impl_macos_tip as it is a 
        // placeholder for macOS specific privacy mode implementation which currently
        // doesn't provide multiple modes like Windows does.
        vec![(macos::PRIVACY_MODE_IMPL, "privacy_mode_impl_macos_tip")]
    }
    #[cfg(not(any(target_os = "windows", target_os = "macos")))]
    {
        Vec::new()
    }
}

#[inline]
pub fn get_cur_impl_key() -> Option<String> {
    PRIVACY_MODE
        .lock()
        .unwrap()
        .as_ref()
        .map(|pm| pm.get_impl_key().to_owned())
}

#[inline]
pub fn is_current_privacy_mode_impl(impl_key: &str) -> bool {
    PRIVACY_MODE
        .lock()
        .unwrap()
        .as_ref()
        .map(|pm| pm.get_impl_key() == impl_key)
        .unwrap_or(false)
}

#[inline]
#[cfg(not(windows))]
pub fn check_privacy_mode_err(
    _privacy_mode_id: i32,
    _display_idx: usize,
    _timeout_millis: u64,
) -> String {
    "".to_owned()
}

#[inline]
#[cfg(windows)]
pub fn check_privacy_mode_err(
    privacy_mode_id: i32,
    display_idx: usize,
    timeout_millis: u64,
) -> String {
    // win magnifier implementation requires a test of creating a capturer.
    if is_current_privacy_mode_impl(PRIVACY_MODE_IMPL_WIN_MAG) {
        crate::video_service::test_create_capturer(privacy_mode_id, display_idx, timeout_millis)
    } else {
        "".to_owned()
    }
}

#[inline]
pub fn is_privacy_mode_supported() -> bool {
    !DEFAULT_PRIVACY_MODE_IMPL.is_empty()
}

#[inline]
pub fn get_privacy_mode_conn_id() -> Option<i32> {
    PRIVACY_MODE
        .lock()
        .unwrap()
        .as_ref()
        .map(|pm| pm.pre_conn_id())
}

#[inline]
pub fn is_in_privacy_mode() -> bool {
    #[cfg(target_os = "macos")]
    {
        macos::is_privacy_mode_active_lockfree()
    }
    #[cfg(not(target_os = "macos"))]
    {
        PRIVACY_MODE
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .as_ref()
            .map(|pm| pm.pre_conn_id() != INVALID_PRIVACY_MODE_CONN_ID)
            .unwrap_or(false)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::server::{AuthConnType, AuthedConn, SessionKey};
    use hbb_common::tokio::sync::mpsc;

    #[derive(Clone, Copy)]
    enum TransferBehavior {
        Normal,
        ReturnFalseKeepOwner,
        ReturnFalseClearOwner,
        ReturnErr,
    }

    struct MockPrivacyMode {
        impl_key: &'static str,
        owner: i32,
        transfer_behavior: TransferBehavior,
        turn_off_fails: bool,
        turn_off_calls: usize,
    }

    impl MockPrivacyMode {
        fn new(owner: i32) -> Self {
            Self {
                impl_key: "privacy_mode_impl_mock",
                owner,
                transfer_behavior: TransferBehavior::Normal,
                turn_off_fails: false,
                turn_off_calls: 0,
            }
        }
    }

    impl PrivacyMode for MockPrivacyMode {
        fn is_async_privacy_mode(&self) -> bool {
            false
        }

        fn init(&self) -> ResultType<()> {
            Ok(())
        }

        fn clear(&mut self) {
            self.owner = INVALID_PRIVACY_MODE_CONN_ID;
        }

        fn turn_on_privacy(&mut self, conn_id: i32) -> ResultType<bool> {
            self.owner = conn_id;
            Ok(true)
        }

        fn turn_off_privacy(
            &mut self,
            conn_id: i32,
            _state: Option<PrivacyModeState>,
        ) -> ResultType<()> {
            self.turn_off_calls += 1;
            self.check_off_conn_id(conn_id)?;
            if self.turn_off_fails {
                bail!("simulated turn_off failure");
            }
            self.owner = INVALID_PRIVACY_MODE_CONN_ID;
            Ok(())
        }

        fn transfer_owner(&mut self, from_conn_id: i32, to_conn_id: i32) -> ResultType<bool> {
            match self.transfer_behavior {
                TransferBehavior::Normal => {
                    if from_conn_id == INVALID_PRIVACY_MODE_CONN_ID
                        || to_conn_id == INVALID_PRIVACY_MODE_CONN_ID
                        || self.owner != from_conn_id
                    {
                        return Ok(false);
                    }
                    self.owner = to_conn_id;
                    Ok(true)
                }
                TransferBehavior::ReturnFalseKeepOwner => Ok(false),
                TransferBehavior::ReturnFalseClearOwner => {
                    self.owner = INVALID_PRIVACY_MODE_CONN_ID;
                    Ok(false)
                }
                TransferBehavior::ReturnErr => bail!("simulated transfer error"),
            }
        }

        fn pre_conn_id(&self) -> i32 {
            self.owner
        }

        fn get_impl_key(&self) -> &str {
            self.impl_key
        }
    }

    fn mk_authed_full(
        conn_id: i32,
        conn_type: AuthConnType,
        peer_id: &str,
        peer_name: &str,
        platform: &str,
        disable_video: bool,
        connected_at: i64,
        sender: mpsc::UnboundedSender<crate::ipc::Data>,
    ) -> AuthedConn {
        AuthedConn {
            conn_id,
            conn_type,
            disable_video,
            session_key: SessionKey::new_for_test(peer_id, peer_name, conn_id as u64),
            peer_name: peer_name.to_owned(),
            platform: platform.to_owned(),
            connected_at,
            sender,
            printer: false,
        }
    }

    fn mk_authed(
        conn_id: i32,
        peer_id: &str,
        disable_video: bool,
        sender: mpsc::UnboundedSender<crate::ipc::Data>,
    ) -> AuthedConn {
        mk_authed_full(
            conn_id,
            AuthConnType::Remote,
            peer_id,
            "Chunyang's MacBook Air",
            "macOS",
            disable_video,
            1_767_100_000,
            sender,
        )
    }

    #[test]
    fn admit_or_transfer_enforces_security_boundaries_and_fail_closed() {
        use base::message_proto::option_message::BoolOption;

        let (old_tx, mut old_rx) = mpsc::unbounded_channel();
        let conns = Mutex::new(vec![mk_authed(101, "iphone-A", false, old_tx)]);

        // 1. Active privacy owner owned by iphone-A:
        //    - legacy client (NotSet) from foreign peer -> RejectLegacyPrivacyOccupied
        //    - new client (No) from foreign peer -> RejectOccupied with VIBE_REMOTE_OCCUPIED JSON
        //    - empty peer with NotSet -> RejectLegacyPrivacyOccupied
        //    - Click auth (is_strong_auth=false) or disable_video=true even with Yes -> RejectLegacyPrivacyOccupied (never leaks details, never takes over)
        let pm: Mutex<Option<Box<dyn PrivacyMode>>> =
            Mutex::new(Some(Box::new(MockPrivacyMode::new(101))));
        assert!(matches!(
            admit_or_transfer_remote_session_on(
                &pm,
                &conns,
                102,
                "stranger-B",
                false,
                true,
                BoolOption::NotSet,
                false,
                false
            ),
            RemoteSessionAdmission::RejectLegacyPrivacyOccupied
        ));
        match admit_or_transfer_remote_session_on(
            &pm,
            &conns,
            102,
            "stranger-B",
            false,
            true,
            BoolOption::No,
            false,
            false,
        ) {
            RemoteSessionAdmission::RejectOccupied(payload) => {
                assert_eq!(payload.count, 1);
                assert!(payload.privacy_mode);
                assert_eq!(payload.controllers.len(), 1);
                assert_eq!(payload.controllers[0].name, "Chunyang's MacBook Air");
                assert_eq!(payload.controllers[0].platform, "macOS");
                assert_eq!(
                    payload.to_login_error(),
                    r#"VIBE_REMOTE_OCCUPIED:{"count":1,"controllers":[{"name":"Chunyang's MacBook Air","platform":"macOS"}],"privacy_mode":true}"#
                );
            }
            _ => panic!("expected RejectOccupied for foreign device with takeover=No"),
        }
        assert!(matches!(
            admit_or_transfer_remote_session_on(
                &pm,
                &conns,
                102,
                "",
                false,
                true,
                BoolOption::NotSet,
                false,
                false
            ),
            RemoteSessionAdmission::RejectLegacyPrivacyOccupied
        ));
        // Click auth (is_strong_auth=false) MUST NOT learn controller details or take over.
        assert!(matches!(
            admit_or_transfer_remote_session_on(
                &pm,
                &conns,
                102,
                "stranger-B",
                false,
                false,
                BoolOption::Yes,
                false,
                true
            ),
            RemoteSessionAdmission::RejectLegacyPrivacyOccupied
        ));
        assert!(matches!(
            admit_or_transfer_remote_session_on(
                &pm,
                &conns,
                102,
                "stranger-B",
                false,
                false,
                BoolOption::No,
                false,
                false
            ),
            RemoteSessionAdmission::RejectLegacyPrivacyOccupied
        ));
        // KVM (disable_video=true) cannot take over privacy mode even from same peer.
        assert!(matches!(
            admit_or_transfer_remote_session_on(
                &pm,
                &conns,
                102,
                "iphone-A",
                true,
                true,
                BoolOption::Yes,
                false,
                true
            ),
            RemoteSessionAdmission::RejectLegacyPrivacyOccupied
        ));

        // 2. Same device reconnect with strong auth:
        //    - silently allowed regardless of takeover_intent (even No or NotSet)
        //    - pre-check (commit=false) returns AllowNormal without mutating owner
        //    - commit=true atomically transfers 101 -> 102 with CloseSuperseded & 0 turn_off calls
        assert!(matches!(
            admit_or_transfer_remote_session_on(
                &pm,
                &conns,
                102,
                "iphone-A",
                false,
                true,
                BoolOption::No,
                false,
                false
            ),
            RemoteSessionAdmission::AllowNormal
        ));
        assert_eq!(pm.lock().unwrap().as_ref().unwrap().pre_conn_id(), 101);

        match admit_or_transfer_remote_session_on(
            &pm,
            &conns,
            102,
            "iphone-A",
            false,
            true,
            BoolOption::No,
            false,
            true,
        ) {
            RemoteSessionAdmission::TransferredPrivacy {
                owner_id,
                impl_key,
                evict_superseded,
                evict_taken_over,
            } => {
                assert_eq!(owner_id, 101);
                assert_eq!(impl_key, "privacy_mode_impl_mock");
                assert_eq!(evict_superseded.len(), 1);
                assert!(evict_taken_over.is_empty());
                evict_superseded[0]
                    .send(crate::ipc::Data::CloseSuperseded)
                    .unwrap();
                assert!(matches!(
                    old_rx.try_recv(),
                    Ok(crate::ipc::Data::CloseSuperseded)
                ));
            }
            _ => panic!("expected atomic TransferredPrivacy"),
        }
        assert_eq!(pm.lock().unwrap().as_ref().unwrap().pre_conn_id(), 102);

        // 2b. Foreign device with strong auth + takeover=Yes atomically transfers privacy
        //     ownership WITHOUT calling turn_off_privacy (zero flash) and schedules CloseTakenOver.
        let (tx_102, mut rx_102) = mpsc::unbounded_channel();
        let (tx_103, _rx_103) = mpsc::unbounded_channel();
        let conns_takeover = Mutex::new(vec![
            mk_authed(102, "iphone-A", false, tx_102),
            mk_authed(103, "ipad-B", false, tx_103),
        ]);
        assert!(matches!(
            admit_or_transfer_remote_session_on(
                &pm,
                &conns_takeover,
                103,
                "ipad-B",
                false,
                true,
                BoolOption::Yes,
                false,
                false
            ),
            RemoteSessionAdmission::AllowNormal
        ));
        match admit_or_transfer_remote_session_on(
            &pm,
            &conns_takeover,
            103,
            "ipad-B",
            false,
            true,
            BoolOption::Yes,
            false,
            true,
        ) {
            RemoteSessionAdmission::TransferredPrivacy {
                owner_id,
                impl_key,
                evict_superseded,
                evict_taken_over,
            } => {
                assert_eq!(owner_id, 102);
                assert_eq!(impl_key, "privacy_mode_impl_mock");
                assert!(evict_superseded.is_empty());
                assert_eq!(evict_taken_over.len(), 1);
                evict_taken_over[0]
                    .send(crate::ipc::Data::CloseTakenOver {
                        by_name: "iPad Pro".to_owned(),
                        by_platform: "iOS".to_owned(),
                    })
                    .unwrap();
                assert!(matches!(
                    rx_102.try_recv(),
                    Ok(crate::ipc::Data::CloseTakenOver { by_name, by_platform })
                        if by_name == "iPad Pro" && by_platform == "iOS"
                ));
            }
            _ => panic!("expected atomic foreign TransferredPrivacy"),
        }
        assert_eq!(pm.lock().unwrap().as_ref().unwrap().pre_conn_id(), 103);

        // 3. Fail-closed on transfer_owner Err or Ok(false) while owner is still active.
        let mut mock_err = MockPrivacyMode::new(101);
        mock_err.transfer_behavior = TransferBehavior::ReturnErr;
        let pm_err: Mutex<Option<Box<dyn PrivacyMode>>> = Mutex::new(Some(Box::new(mock_err)));
        assert!(matches!(
            admit_or_transfer_remote_session_on(
                &pm_err,
                &conns,
                102,
                "iphone-A",
                false,
                true,
                BoolOption::Yes,
                false,
                true
            ),
            RemoteSessionAdmission::RejectLegacyPrivacyOccupied
        ));

        let mut mock_false_keep = MockPrivacyMode::new(101);
        mock_false_keep.transfer_behavior = TransferBehavior::ReturnFalseKeepOwner;
        let pm_false_keep: Mutex<Option<Box<dyn PrivacyMode>>> =
            Mutex::new(Some(Box::new(mock_false_keep)));
        assert!(matches!(
            admit_or_transfer_remote_session_on(
                &pm_false_keep,
                &conns,
                102,
                "iphone-A",
                false,
                true,
                BoolOption::Yes,
                false,
                true
            ),
            RemoteSessionAdmission::RejectLegacyPrivacyOccupied
        ));

        // 4. Async shutdown cleared owner concurrently (Ok(false) + pre_conn_id == 0):
        //    falls through to non-privacy evaluation (same device -> Evict superseded).
        let mut mock_false_clear = MockPrivacyMode::new(101);
        mock_false_clear.transfer_behavior = TransferBehavior::ReturnFalseClearOwner;
        let pm_false_clear: Mutex<Option<Box<dyn PrivacyMode>>> =
            Mutex::new(Some(Box::new(mock_false_clear)));
        assert!(matches!(
            admit_or_transfer_remote_session_on(
                &pm_false_clear,
                &conns,
                102,
                "iphone-A",
                false,
                true,
                BoolOption::Yes,
                false,
                true
            ),
            RemoteSessionAdmission::Evict {
                evict_superseded,
                evict_taken_over,
            } if evict_superseded.len() == 1 && evict_taken_over.is_empty()
        ));

        // 5. Orphan recovery: adopt when prefer_adopt_orphan && !disable_video && is_strong_auth;
        //    clear otherwise; fail-closed if orphan teardown fails while still active.
        let empty_conns: Mutex<Vec<AuthedConn>> = Mutex::new(Vec::new());
        let pm_orphan_adopt: Mutex<Option<Box<dyn PrivacyMode>>> =
            Mutex::new(Some(Box::new(MockPrivacyMode::new(999))));
        assert!(matches!(
            admit_or_transfer_remote_session_on(
                &pm_orphan_adopt,
                &empty_conns,
                201,
                "iphone-A",
                false,
                true,
                BoolOption::No,
                true,
                true
            ),
            RemoteSessionAdmission::AdoptedOrphanPrivacy { owner_id: 999, .. }
        ));
        assert_eq!(
            pm_orphan_adopt.lock().unwrap().as_ref().unwrap().pre_conn_id(),
            201
        );

        let pm_orphan_clear: Mutex<Option<Box<dyn PrivacyMode>>> =
            Mutex::new(Some(Box::new(MockPrivacyMode::new(999))));
        assert!(matches!(
            admit_or_transfer_remote_session_on(
                &pm_orphan_clear,
                &empty_conns,
                202,
                "iphone-A",
                false,
                false,
                BoolOption::No,
                false,
                true
            ),
            RemoteSessionAdmission::AllowNormal
        ));
        assert_eq!(
            pm_orphan_clear.lock().unwrap().as_ref().unwrap().pre_conn_id(),
            INVALID_PRIVACY_MODE_CONN_ID
        );

        let mut mock_orphan_fail = MockPrivacyMode::new(999);
        mock_orphan_fail.turn_off_fails = true;
        let pm_orphan_fail: Mutex<Option<Box<dyn PrivacyMode>>> =
            Mutex::new(Some(Box::new(mock_orphan_fail)));
        assert!(matches!(
            admit_or_transfer_remote_session_on(
                &pm_orphan_fail,
                &empty_conns,
                203,
                "iphone-A",
                false,
                false,
                BoolOption::No,
                false,
                true
            ),
            RemoteSessionAdmission::RejectLegacyPrivacyOccupied
        ));
    }

    #[cfg(not(target_os = "ios"))]
    #[test]
    fn non_privacy_single_control_exclusivity_takeover_and_auxiliary_coexistence() {
        use base::message_proto::option_message::BoolOption;

        let pm_off: Mutex<Option<Box<dyn PrivacyMode>>> =
            Mutex::new(Some(Box::new(MockPrivacyMode::new(INVALID_PRIVACY_MODE_CONN_ID))));
        let (tx_video, _rx_video) = mpsc::unbounded_channel();
        let (tx_kvm, _rx_kvm) = mpsc::unbounded_channel();
        let (tx_ft, _rx_ft) = mpsc::unbounded_channel();
        let (tx_term, _rx_term) = mpsc::unbounded_channel();
        let (tx_pf, _rx_pf) = mpsc::unbounded_channel();
        let long_name = format!("MacBook-{}\n\t", "X".repeat(80));
        let conns = Mutex::new(vec![
            mk_authed_full(
                10,
                AuthConnType::Remote,
                "mac-A",
                &long_name,
                "macOS",
                false,
                1_767_100_001,
                tx_video,
            ),
            mk_authed_full(
                11,
                AuthConnType::Remote,
                "mac-kvm",
                "KVM Mac",
                "macOS",
                true,
                1_767_100_002,
                tx_kvm,
            ),
            mk_authed_full(
                12,
                AuthConnType::FileTransfer,
                "iphone-ft",
                "iPhone FT",
                "iOS",
                false,
                1_767_100_003,
                tx_ft,
            ),
            mk_authed_full(
                13,
                AuthConnType::Terminal,
                "iphone-term",
                "iPhone Term",
                "iOS",
                false,
                1_767_100_004,
                tx_term,
            ),
            mk_authed_full(
                14,
                AuthConnType::PortForward,
                "iphone-pf",
                "iPhone PF",
                "iOS",
                false,
                1_767_100_005,
                tx_pf,
            ),
        ]);

        // 1. KVM (disable_video=true) in non-privacy mode does not conflict with active video remote.
        assert!(matches!(
            admit_or_transfer_remote_session_on(
                &pm_off,
                &conns,
                20,
                "mac-kvm-2",
                true,
                true,
                BoolOption::No,
                false,
                true
            ),
            RemoteSessionAdmission::AllowNormal
        ));

        // 2. Legacy client (NotSet) from foreign device keeps backward-compatible AllowNormal in non-privacy mode.
        assert!(matches!(
            admit_or_transfer_remote_session_on(
                &pm_off,
                &conns,
                21,
                "legacy-peer",
                false,
                true,
                BoolOption::NotSet,
                false,
                true
            ),
            RemoteSessionAdmission::AllowNormal
        ));

        // 3. New client (No) from foreign device gets VIBE_REMOTE_OCCUPIED with privacy_mode=false
        //    and name sanitized & truncated <= 64 chars.
        match admit_or_transfer_remote_session_on(
            &pm_off,
            &conns,
            22,
            "iphone-B",
            false,
            true,
            BoolOption::No,
            false,
            false,
        ) {
            RemoteSessionAdmission::RejectOccupied(payload) => {
                assert_eq!(payload.count, 1);
                assert!(!payload.privacy_mode);
                assert_eq!(payload.controllers.len(), 1);
                assert_eq!(payload.controllers[0].name.chars().count(), 64);
                assert!(!payload.controllers[0].name.contains('\n'));
                assert_eq!(payload.controllers[0].platform, "macOS");
            }
            _ => panic!("expected RejectOccupied in non-privacy mode"),
        }

        // 4. Click auth (is_strong_auth=false) with No/Yes is rejected without leaking controller names.
        assert!(matches!(
            admit_or_transfer_remote_session_on(
                &pm_off,
                &conns,
                23,
                "iphone-B",
                false,
                false,
                BoolOption::Yes,
                false,
                true
            ),
            RemoteSessionAdmission::RejectUnauthorizedOccupied
        ));
        assert!(matches!(
            admit_or_transfer_remote_session_on(
                &pm_off,
                &conns,
                23,
                "iphone-B",
                false,
                false,
                BoolOption::No,
                false,
                false
            ),
            RemoteSessionAdmission::RejectUnauthorizedOccupied
        ));

        // 5. Same device reconnect silently evicts only the old video remote (CloseSuperseded),
        //    leaving KVM/FT/Terminal/PortForward completely untouched.
        match admit_or_transfer_remote_session_on(
            &pm_off,
            &conns,
            24,
            "mac-A",
            false,
            true,
            BoolOption::No,
            false,
            true,
        ) {
            RemoteSessionAdmission::Evict {
                evict_superseded,
                evict_taken_over,
            } => {
                assert_eq!(evict_superseded.len(), 1);
                assert!(evict_taken_over.is_empty());
            }
            _ => panic!("expected same-device Evict"),
        }

        // 6. Foreign device with strong auth + takeover=Yes evicts ONLY the active video remote
        //    via CloseTakenOver (never touches KVM/FT/Terminal/PortForward).
        match admit_or_transfer_remote_session_on(
            &pm_off,
            &conns,
            25,
            "iphone-B",
            false,
            true,
            BoolOption::Yes,
            false,
            true,
        ) {
            RemoteSessionAdmission::Evict {
                evict_superseded,
                evict_taken_over,
            } => {
                assert!(evict_superseded.is_empty());
                assert_eq!(evict_taken_over.len(), 1);
            }
            _ => panic!("expected foreign takeover Evict"),
        }

        // 7. Defense-in-depth runtime disable_video=false upgrade guard:
        //    - KVM conn #11 MUST be rejected while video remote #10 is active.
        assert!(!try_enable_video_for_remote_on(&pm_off, &conns, 11));
        assert!(conns.lock().unwrap()[1].disable_video);
        //    - Once video remote #10 leaves, KVM conn #11 can atomically upgrade to video.
        conns.lock().unwrap().retain(|c| c.conn_id != 10);
        assert!(try_enable_video_for_remote_on(&pm_off, &conns, 11));
        assert!(!conns.lock().unwrap()[0].disable_video);
        //    - If privacy mode is owned by another connection, upgrade is still rejected.
        let pm_owned: Mutex<Option<Box<dyn PrivacyMode>>> =
            Mutex::new(Some(Box::new(MockPrivacyMode::new(99))));
        conns.lock().unwrap()[0].disable_video = true;
        assert!(!try_enable_video_for_remote_on(&pm_owned, &conns, 11));
        assert!(conns.lock().unwrap()[0].disable_video);
    }

    #[cfg(not(target_os = "ios"))]
    #[test]
    fn snapshot_active_remote_sessions_filters_non_video_and_reflects_privacy_owner() {
        let pm: Mutex<Option<Box<dyn PrivacyMode>>> =
            Mutex::new(Some(Box::new(MockPrivacyMode::new(10))));
        let (tx, _rx) = mpsc::unbounded_channel();
        let conns = Mutex::new(vec![
            mk_authed_full(
                10,
                AuthConnType::Remote,
                "987654321",
                "Chunyang的MacBook Air",
                "macOS",
                false,
                1_767_100_000,
                tx.clone(),
            ),
            mk_authed_full(
                11,
                AuthConnType::Remote,
                "kvm-peer",
                "KVM",
                "macOS",
                true,
                1_767_100_001,
                tx.clone(),
            ),
            mk_authed_full(
                12,
                AuthConnType::FileTransfer,
                "ft-peer",
                "FT",
                "iOS",
                false,
                1_767_100_002,
                tx.clone(),
            ),
            mk_authed_full(
                13,
                AuthConnType::Terminal,
                "term-peer",
                "Term",
                "iOS",
                false,
                1_767_100_003,
                tx.clone(),
            ),
            mk_authed_full(
                14,
                AuthConnType::PortForward,
                "pf-peer",
                "PF",
                "macOS",
                false,
                1_767_100_004,
                tx.clone(),
            ),
            mk_authed_full(
                15,
                AuthConnType::ViewCamera,
                "cam-peer",
                "Cam",
                "iOS",
                false,
                1_767_100_005,
                tx,
            ),
        ]);

        let snap = snapshot_active_remote_sessions_on(&pm, &conns);
        assert_eq!(snap.len(), 1);
        assert_eq!(
            snap[0],
            RemoteSessionSnapshot {
                conn_id: 10,
                peer_id: "987654321".to_owned(),
                peer_name: "Chunyang的MacBook Air".to_owned(),
                platform: "macOS".to_owned(),
                privacy_mode: true,
                connected_at: 1_767_100_000,
            }
        );

        // When privacy mode is off, privacy_mode flag in snapshot becomes false.
        pm.lock().unwrap().as_mut().unwrap().clear();
        let snap_off = snapshot_active_remote_sessions_on(&pm, &conns);
        assert_eq!(snap_off.len(), 1);
        assert!(!snap_off[0].privacy_mode);
    }

    #[cfg(not(target_os = "ios"))]
    #[test]
    fn admit_or_transfer_and_close_other_remote_connections_concurrent_no_deadlock() {
        use base::message_proto::option_message::BoolOption;

        let pm: Arc<Mutex<Option<Box<dyn PrivacyMode>>>> =
            Arc::new(Mutex::new(Some(Box::new(MockPrivacyMode::new(1)))));
        let (tx1, _rx1) = mpsc::unbounded_channel();
        let (tx2, _rx2) = mpsc::unbounded_channel();
        let (tx3, _rx3) = mpsc::unbounded_channel();
        let conns: Arc<Mutex<Vec<AuthedConn>>> = Arc::new(Mutex::new(vec![
            mk_authed(1, "iphone-A", false, tx1),
            mk_authed(2, "iphone-A", false, tx2),
            mk_authed(3, "stranger-B", true, tx3),
        ]));

        let iterations = 1_000usize;
        let pm_a = Arc::clone(&pm);
        let conns_a = Arc::clone(&conns);
        let t1 = std::thread::spawn(move || {
            for i in 0..iterations {
                let target = if i % 2 == 0 { 2 } else { 1 };
                let _ = admit_or_transfer_remote_session_on(
                    &pm_a,
                    &conns_a,
                    target,
                    "iphone-A",
                    false,
                    true,
                    BoolOption::No,
                    false,
                    true,
                );
            }
        });

        let pm_b = Arc::clone(&pm);
        let conns_b = Arc::clone(&conns);
        let t2 = std::thread::spawn(move || {
            for i in 0..iterations {
                let owner = if i % 2 == 0 { 1 } else { 2 };
                close_other_remote_connections_for_privacy_on(&pm_b, &conns_b, owner);
            }
        });

        let pm_c = Arc::clone(&pm);
        let conns_c = Arc::clone(&conns);
        let t3 = std::thread::spawn(move || {
            for _ in 0..iterations {
                let res = admit_or_transfer_remote_session_on(
                    &pm_c,
                    &conns_c,
                    3,
                    "stranger-B",
                    true,
                    false,
                    BoolOption::Yes,
                    false,
                    true,
                );
                assert!(matches!(
                    res,
                    RemoteSessionAdmission::RejectLegacyPrivacyOccupied
                ));
                assert!(!try_enable_video_for_remote_on(&pm_c, &conns_c, 3));
                let _ = snapshot_active_remote_sessions_on(&pm_c, &conns_c);
            }
        });

        t1.join().unwrap();
        t2.join().unwrap();
        t3.join().unwrap();
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn macos_is_in_privacy_mode_does_not_block_while_privacy_mode_mutex_is_held() {
        use std::sync::mpsc as std_mpsc;
        use std::time::Duration;

        struct ActiveConnGuard(i32);
        impl Drop for ActiveConnGuard {
            fn drop(&mut self) {
                macos::swap_active_conn_id_for_test(self.0);
            }
        }

        let (locked_tx, locked_rx) = std_mpsc::channel();
        let (release_tx, release_rx) = std_mpsc::channel();

        // Hold global PRIVACY_MODE mutex on a worker thread (simulating turn_on_privacy /
        // turn_off_privacy calling MacSetPrivacyMode -> dispatch_sync(main_queue)).
        let holder = std::thread::spawn(move || {
            let _guard = PRIVACY_MODE.lock().unwrap_or_else(|e| e.into_inner());
            locked_tx.send(()).unwrap();
            let _ = release_rx.recv_timeout(Duration::from_secs(5));
        });

        locked_rx
            .recv_timeout(Duration::from_secs(2))
            .expect("worker thread failed to acquire PRIVACY_MODE");

        // While PRIVACY_MODE is held, query is_in_privacy_mode() from another thread (simulating
        // Queue::main() input handler) and verify it never blocks and observes atomic transitions.
        let (probe_tx, probe_rx) = std_mpsc::channel();
        let probe = std::thread::spawn(move || {
            let prev = macos::swap_active_conn_id_for_test(INVALID_PRIVACY_MODE_CONN_ID);
            let _restore = ActiveConnGuard(prev);
            let off_initial = is_in_privacy_mode();
            macos::swap_active_conn_id_for_test(77);
            let on_active = is_in_privacy_mode();
            macos::swap_active_conn_id_for_test(INVALID_PRIVACY_MODE_CONN_ID);
            let off_after = is_in_privacy_mode();
            probe_tx.send((off_initial, on_active, off_after)).unwrap();
        });

        let (off_initial, on_active, off_after) = probe_rx
            .recv_timeout(Duration::from_secs(1))
            .expect("is_in_privacy_mode() deadlocked on PRIVACY_MODE mutex!");
        assert!(!off_initial);
        assert!(on_active);
        assert!(!off_after);

        let _ = release_tx.send(());
        probe.join().unwrap();
        holder.join().unwrap();
    }
}

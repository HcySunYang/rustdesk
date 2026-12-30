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
    Some(privacy_mode.turn_on_privacy(conn_id))
}

#[cfg(not(target_os = "ios"))]
pub(crate) enum RemotePrivacyAdmission {
    AllowNormal,
    Transferred {
        owner_id: i32,
        old_sender: hbb_common::tokio::sync::mpsc::UnboundedSender<crate::ipc::Data>,
        impl_key: String,
    },
    AdoptedOrphan {
        owner_id: i32,
        impl_key: String,
    },
    RejectOccupied,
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

/// Evaluates remote-desktop privacy mode admission and (when `commit_transfer == true`)
/// atomically transfers or clears ownership inside a single `PRIVACY_MODE` critical section.
///
/// Global lock order is strictly `PRIVACY_MODE -> AUTHED_CONNS`, matching
/// `close_other_remote_connections_for_privacy` and preventing AB-BA / main-queue cycles.
/// Any transfer failure or unexpected concurrent owner state fails closed (`RejectOccupied`).
#[cfg(not(target_os = "ios"))]
fn admit_or_transfer_remote_owner_on(
    pm_mutex: &Mutex<Option<Box<dyn PrivacyMode>>>,
    authed_conns: &Mutex<Vec<crate::server::AuthedConn>>,
    my_conn_id: i32,
    my_peer_id: &str,
    allow_takeover: bool,
    prefer_adopt_orphan: bool,
    commit_transfer: bool,
) -> RemotePrivacyAdmission {
    let mut pm_guard = pm_mutex.lock().unwrap_or_else(|e| e.into_inner());
    let Some(pm) = pm_guard.as_mut() else {
        return RemotePrivacyAdmission::AllowNormal;
    };
    let owner_id = pm.pre_conn_id();
    if owner_id == INVALID_PRIVACY_MODE_CONN_ID || owner_id == my_conn_id {
        return RemotePrivacyAdmission::AllowNormal;
    }

    // Acquire AUTHED_CONNS only after PRIVACY_MODE and release it immediately after lookup.
    let owner_info = {
        let conns = authed_conns.lock().unwrap_or_else(|e| e.into_inner());
        conns
            .iter()
            .find(|c| c.conn_id == owner_id)
            .map(|c| (c.session_key.peer_id().to_owned(), c.sender.clone()))
    };

    match owner_info {
        Some((owner_peer_id, old_sender)) => {
            if !allow_takeover || my_peer_id.is_empty() || owner_peer_id != my_peer_id {
                return RemotePrivacyAdmission::RejectOccupied;
            }
            if !commit_transfer {
                return RemotePrivacyAdmission::AllowNormal;
            }
            match pm.transfer_owner(owner_id, my_conn_id) {
                Ok(true) => RemotePrivacyAdmission::Transferred {
                    owner_id,
                    old_sender,
                    impl_key: pm.get_impl_key().to_owned(),
                },
                Ok(false) => {
                    // On macOS, async local escape / display error can swap ACTIVE_CONN_ID to
                    // INVALID_PRIVACY_MODE_CONN_ID without holding PRIVACY_MODE. Only allow if
                    // privacy mode is genuinely inactive; otherwise fail closed.
                    if pm.pre_conn_id() == INVALID_PRIVACY_MODE_CONN_ID {
                        RemotePrivacyAdmission::AllowNormal
                    } else {
                        RemotePrivacyAdmission::RejectOccupied
                    }
                }
                Err(err) => {
                    hbb_common::log::warn!(
                        "#{} failed to transfer privacy mode from #{}: {}",
                        my_conn_id,
                        owner_id,
                        err
                    );
                    RemotePrivacyAdmission::RejectOccupied
                }
            }
        }
        None => {
            // Owner is no longer in AUTHED_CONNS (orphan state).
            if !commit_transfer {
                return RemotePrivacyAdmission::AllowNormal;
            }
            if prefer_adopt_orphan && allow_takeover {
                match pm.transfer_owner(owner_id, my_conn_id) {
                    Ok(true) => {
                        return RemotePrivacyAdmission::AdoptedOrphan {
                            owner_id,
                            impl_key: pm.get_impl_key().to_owned(),
                        };
                    }
                    Ok(false) if pm.pre_conn_id() == INVALID_PRIVACY_MODE_CONN_ID => {
                        return RemotePrivacyAdmission::AllowNormal;
                    }
                    _ => {}
                }
            }
            match pm.turn_off_privacy(owner_id, None) {
                Ok(()) => RemotePrivacyAdmission::AllowNormal,
                Err(err) => {
                    hbb_common::log::warn!(
                        "#{} failed to clear orphaned privacy mode owned by #{}: {}",
                        my_conn_id,
                        owner_id,
                        err
                    );
                    if pm.pre_conn_id() == INVALID_PRIVACY_MODE_CONN_ID {
                        RemotePrivacyAdmission::AllowNormal
                    } else {
                        RemotePrivacyAdmission::RejectOccupied
                    }
                }
            }
        }
    }
}

#[cfg(not(target_os = "ios"))]
pub(crate) fn admit_or_transfer_remote_owner(
    my_conn_id: i32,
    my_peer_id: &str,
    allow_takeover: bool,
    prefer_adopt_orphan: bool,
    commit_transfer: bool,
) -> RemotePrivacyAdmission {
    admit_or_transfer_remote_owner_on(
        &PRIVACY_MODE,
        &crate::server::AUTHED_CONNS,
        my_conn_id,
        my_peer_id,
        allow_takeover,
        prefer_adopt_orphan,
        commit_transfer,
    )
}

#[inline]
pub fn turn_off_privacy(conn_id: i32, state: Option<PrivacyModeState>) -> Option<ResultType<()>> {
    Some(
        PRIVACY_MODE
            .lock()
            .unwrap()
            .as_mut()?
            .turn_off_privacy(conn_id, state),
    )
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
    PRIVACY_MODE
        .lock()
        .unwrap()
        .as_ref()
        .map(|pm| pm.pre_conn_id() != INVALID_PRIVACY_MODE_CONN_ID)
        .unwrap_or(false)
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

    fn mk_authed(
        conn_id: i32,
        peer_id: &str,
        disable_video: bool,
        sender: mpsc::UnboundedSender<crate::ipc::Data>,
    ) -> AuthedConn {
        AuthedConn {
            conn_id,
            conn_type: AuthConnType::Remote,
            disable_video,
            session_key: SessionKey::new_for_test(peer_id, "Device", conn_id as u64),
            sender,
            printer: false,
        }
    }

    #[test]
    fn admit_or_transfer_enforces_security_boundaries_and_fail_closed() {
        let (old_tx, mut old_rx) = mpsc::unbounded_channel();
        let conns = Mutex::new(vec![mk_authed(101, "iphone-A", false, old_tx)]);

        // 1. Active owner owned by iphone-A:
        //    - foreign peer -> RejectOccupied
        //    - empty peer -> RejectOccupied
        //    - allow_takeover=false (e.g. disable_video=true or Click auth) even for same peer -> RejectOccupied
        let pm: Mutex<Option<Box<dyn PrivacyMode>>> =
            Mutex::new(Some(Box::new(MockPrivacyMode::new(101))));
        assert!(matches!(
            admit_or_transfer_remote_owner_on(&pm, &conns, 102, "stranger-B", true, false, false),
            RemotePrivacyAdmission::RejectOccupied
        ));
        assert!(matches!(
            admit_or_transfer_remote_owner_on(&pm, &conns, 102, "", true, false, false),
            RemotePrivacyAdmission::RejectOccupied
        ));
        assert!(matches!(
            admit_or_transfer_remote_owner_on(&pm, &conns, 102, "iphone-A", false, false, false),
            RemotePrivacyAdmission::RejectOccupied
        ));
        assert!(matches!(
            admit_or_transfer_remote_owner_on(&pm, &conns, 102, "iphone-A", false, false, true),
            RemotePrivacyAdmission::RejectOccupied
        ));

        // 2. Same device with allow_takeover=true:
        //    - pre-check (commit=false) returns AllowNormal without mutating owner
        //    - commit=true atomically transfers 101 -> 102 and returns old_sender + impl_key
        assert!(matches!(
            admit_or_transfer_remote_owner_on(&pm, &conns, 102, "iphone-A", true, false, false),
            RemotePrivacyAdmission::AllowNormal
        ));
        assert_eq!(pm.lock().unwrap().as_ref().unwrap().pre_conn_id(), 101);

        match admit_or_transfer_remote_owner_on(&pm, &conns, 102, "iphone-A", true, false, true) {
            RemotePrivacyAdmission::Transferred {
                owner_id,
                old_sender,
                impl_key,
            } => {
                assert_eq!(owner_id, 101);
                assert_eq!(impl_key, "privacy_mode_impl_mock");
                old_sender.send(crate::ipc::Data::CloseSuperseded).unwrap();
                assert!(matches!(
                    old_rx.try_recv(),
                    Ok(crate::ipc::Data::CloseSuperseded)
                ));
            }
            _ => panic!("expected atomic Transferred"),
        }
        assert_eq!(pm.lock().unwrap().as_ref().unwrap().pre_conn_id(), 102);

        // 3. Fail-closed on transfer_owner Err or Ok(false) while owner is still active.
        let mut mock_err = MockPrivacyMode::new(101);
        mock_err.transfer_behavior = TransferBehavior::ReturnErr;
        let pm_err: Mutex<Option<Box<dyn PrivacyMode>>> = Mutex::new(Some(Box::new(mock_err)));
        assert!(matches!(
            admit_or_transfer_remote_owner_on(&pm_err, &conns, 102, "iphone-A", true, false, true),
            RemotePrivacyAdmission::RejectOccupied
        ));

        let mut mock_false_keep = MockPrivacyMode::new(101);
        mock_false_keep.transfer_behavior = TransferBehavior::ReturnFalseKeepOwner;
        let pm_false_keep: Mutex<Option<Box<dyn PrivacyMode>>> =
            Mutex::new(Some(Box::new(mock_false_keep)));
        assert!(matches!(
            admit_or_transfer_remote_owner_on(
                &pm_false_keep,
                &conns,
                102,
                "iphone-A",
                true,
                false,
                true
            ),
            RemotePrivacyAdmission::RejectOccupied
        ));

        // 4. Async shutdown cleared owner concurrently (Ok(false) + pre_conn_id == 0) -> AllowNormal.
        let mut mock_false_clear = MockPrivacyMode::new(101);
        mock_false_clear.transfer_behavior = TransferBehavior::ReturnFalseClearOwner;
        let pm_false_clear: Mutex<Option<Box<dyn PrivacyMode>>> =
            Mutex::new(Some(Box::new(mock_false_clear)));
        assert!(matches!(
            admit_or_transfer_remote_owner_on(
                &pm_false_clear,
                &conns,
                102,
                "iphone-A",
                true,
                false,
                true
            ),
            RemotePrivacyAdmission::AllowNormal
        ));

        // 5. Orphan recovery: adopt when prefer_adopt_orphan && allow_takeover; clear otherwise;
        //    fail-closed if orphan teardown fails while still active.
        let empty_conns: Mutex<Vec<AuthedConn>> = Mutex::new(Vec::new());
        let pm_orphan_adopt: Mutex<Option<Box<dyn PrivacyMode>>> =
            Mutex::new(Some(Box::new(MockPrivacyMode::new(999))));
        assert!(matches!(
            admit_or_transfer_remote_owner_on(
                &pm_orphan_adopt,
                &empty_conns,
                201,
                "iphone-A",
                true,
                true,
                true
            ),
            RemotePrivacyAdmission::AdoptedOrphan { owner_id: 999, .. }
        ));
        assert_eq!(
            pm_orphan_adopt.lock().unwrap().as_ref().unwrap().pre_conn_id(),
            201
        );

        let pm_orphan_clear: Mutex<Option<Box<dyn PrivacyMode>>> =
            Mutex::new(Some(Box::new(MockPrivacyMode::new(999))));
        assert!(matches!(
            admit_or_transfer_remote_owner_on(
                &pm_orphan_clear,
                &empty_conns,
                202,
                "iphone-A",
                false,
                false,
                true
            ),
            RemotePrivacyAdmission::AllowNormal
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
            admit_or_transfer_remote_owner_on(
                &pm_orphan_fail,
                &empty_conns,
                203,
                "iphone-A",
                false,
                false,
                true
            ),
            RemotePrivacyAdmission::RejectOccupied
        ));
    }

    #[cfg(not(target_os = "ios"))]
    #[test]
    fn admit_or_transfer_and_close_other_remote_connections_concurrent_no_deadlock() {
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
                let _ = admit_or_transfer_remote_owner_on(
                    &pm_a, &conns_a, target, "iphone-A", true, false, true,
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
                let res = admit_or_transfer_remote_owner_on(
                    &pm_c,
                    &conns_c,
                    3,
                    "stranger-B",
                    false,
                    false,
                    true,
                );
                assert!(matches!(res, RemotePrivacyAdmission::RejectOccupied));
            }
        });

        t1.join().unwrap();
        t2.join().unwrap();
        t3.join().unwrap();
    }
}

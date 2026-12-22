#![cfg_attr(not(feature = "flutter"), allow(dead_code))]

#[cfg(target_os = "macos")]
use crate::platform::macos::{
    current_bundle_build_number, current_macos_version, get_bundle_id, install_vibe_update_from_dmg,
    is_installed_daemon, VibeInstallError,
};
use hbb_common::{config::LocalConfig, log};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{
    io::{Read, Write},
    path::{Component, Path},
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Mutex,
    },
    time::{Duration, Instant},
};
use url::Url;

const EVENT_NAME_UPDATE_STATE: &str = "vibe-update-state";
const OPTION_VIBE_SKIPPED_UPDATE_VERSION: &str = "vibe-skipped-update-version";

pub(crate) const ERROR_NETWORK: &str = "NETWORK_ERROR";
pub(crate) const ERROR_UNSUPPORTED_MACOS: &str = "UNSUPPORTED_MACOS";
pub(crate) const ERROR_INVALID_INSTALL_LOCATION: &str = "INVALID_INSTALL_LOCATION";
pub(crate) const ERROR_DEBUG_BUILD_UNSUPPORTED: &str = "DEBUG_BUILD_UNSUPPORTED";
pub(crate) const ERROR_INTEGRITY_CHECK_FAILED: &str = "INTEGRITY_CHECK_FAILED";
pub(crate) const ERROR_PERMISSION_DENIED: &str = "PERMISSION_DENIED";
pub(crate) const ERROR_INSTALL_FAILED: &str = "INSTALL_FAILED";
pub(crate) const ERROR_ACTIVE_CONNECTIONS: &str = "ACTIVE_CONNECTIONS";

#[cfg(target_os = "macos")]
const FALLBACK_MSG_NETWORK: &str =
    "Unable to reach the update server. Check your network and try again.";
#[cfg(target_os = "macos")]
const FALLBACK_MSG_INSTALL_FAILED: &str =
    "Update installation failed and the previous version was restored. Retry or download from the website.";
#[cfg(target_os = "macos")]
const FALLBACK_MSG_INTEGRITY_FAILED: &str =
    "Package integrity verification failed. Update canceled for safety. Retry or download from the website.";
#[cfg(target_os = "macos")]
const FALLBACK_MSG_INVALID_INSTALL_LOCATION: &str =
    "Move VibeRemote to your Applications folder before using in-app updates.";
#[cfg(target_os = "macos")]
const FALLBACK_MSG_DEBUG_BUILD: &str =
    "In-app updates are disabled for development debug builds.";
#[cfg(target_os = "macos")]
const FALLBACK_MSG_PERMISSION_DENIED: &str =
    "System authorization was canceled. Try installing again or download from the website.";

const MIN_DMG_SIZE_BYTES: u64 = 1024 * 1024; // 1 MiB
const MAX_DMG_SIZE_BYTES: u64 = 512 * 1024 * 1024; // 512 MiB
const MAX_RELEASE_NOTES_COUNT: usize = 8;
const MAX_RELEASE_NOTE_CHARS: usize = 120;
#[cfg(target_os = "macos")]
const MAX_MANIFEST_BYTES: u64 = 256 * 1024;
#[cfg(target_os = "macos")]
const CHECK_TIMEOUT: Duration = Duration::from_secs(15);
#[cfg(target_os = "macos")]
const CHECK_READ_TIMEOUT: Duration = Duration::from_secs(10);
#[cfg(target_os = "macos")]
const DOWNLOAD_CONNECT_TIMEOUT: Duration = Duration::from_secs(15);
#[cfg(target_os = "macos")]
const DOWNLOAD_READ_TIMEOUT: Duration = Duration::from_secs(15);
#[cfg(target_os = "macos")]
const DOWNLOAD_TOTAL_TIMEOUT: Duration = Duration::from_secs(900);
const CHECK_DEDUP_WINDOW: Duration = Duration::from_secs(10);
const PROGRESS_EMIT_INTERVAL: Duration = Duration::from_millis(200);
#[cfg(target_os = "macos")]
const MAX_REDIRECTS: usize = 5;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum UpdatePhase {
    Idle,
    Checking,
    UpToDate,
    Available,
    Downloading,
    Verifying,
    ReadyToInstall,
    Installing,
    Error,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct UpdateStateSnapshot {
    pub name: &'static str,
    pub phase: UpdatePhase,
    pub manual: bool,
    pub current_version: String,
    pub current_build: u64,
    pub latest_version: String,
    pub latest_build: u64,
    pub size_bytes: u64,
    pub size_label: String,
    pub published_at: String,
    #[serde(rename = "minMacOS")]
    pub min_macos: String,
    pub release_notes: Vec<String>,
    pub release_notes_en: Vec<String>,
    pub downloaded_bytes: u64,
    pub speed_bytes_per_sec: u64,
    pub active_connection_count: usize,
    pub skipped_version: String,
    pub error_code: String,
    pub error_message: String,
}

impl UpdateStateSnapshot {
    fn new_idle(current_version: String, current_build: u64, skipped_version: String) -> Self {
        Self {
            name: EVENT_NAME_UPDATE_STATE,
            phase: UpdatePhase::Idle,
            manual: false,
            current_version,
            current_build,
            latest_version: String::new(),
            latest_build: 0,
            size_bytes: 0,
            size_label: String::new(),
            published_at: String::new(),
            min_macos: String::new(),
            release_notes: Vec::new(),
            release_notes_en: Vec::new(),
            downloaded_bytes: 0,
            speed_bytes_per_sec: 0,
            active_connection_count: 0,
            skipped_version,
            error_code: String::new(),
            error_message: String::new(),
        }
    }

    fn apply_manifest(&mut self, manifest: &ReleaseManifest) {
        self.latest_version = manifest.version.clone();
        self.latest_build = manifest.build_number;
        self.size_bytes = manifest.size_bytes;
        self.size_label = manifest.size_label.clone();
        self.published_at = manifest.published_at.clone();
        self.min_macos = manifest.min_macos.clone();
        self.release_notes = manifest.release_notes.clone();
        self.release_notes_en = manifest.release_notes_en.clone();
    }

    fn clear_error(&mut self) {
        self.error_code.clear();
        self.error_message.clear();
    }

    fn set_error(&mut self, code: &str, message: impl Into<String>) {
        self.phase = UpdatePhase::Error;
        self.error_code = code.to_owned();
        self.error_message = message.into();
    }

    fn to_json(&self) -> String {
        serde_json::to_string(self).unwrap_or_else(|_| {
            r#"{"name":"vibe-update-state","phase":"idle","errorCode":"","errorMessage":""}"#
                .to_owned()
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct ReleaseManifest {
    pub version: String,
    #[serde(default)]
    pub build_number: u64,
    pub filename: String,
    pub url: String,
    pub size_bytes: u64,
    pub size_label: String,
    pub sha256: String,
    #[serde(rename = "minMacOS")]
    pub min_macos: String,
    pub published_at: String,
    #[serde(default)]
    pub release_notes: Vec<String>,
    #[serde(default)]
    pub release_notes_en: Vec<String>,
}

#[derive(Debug, Default, Deserialize)]
#[serde(rename_all = "camelCase")]
struct CheckRequest {
    #[serde(default)]
    manual: bool,
}

#[derive(Debug, Default, Deserialize)]
#[serde(rename_all = "camelCase")]
struct InstallRequest {
    #[serde(default)]
    force_disconnect: bool,
}

#[derive(Debug, Default, Deserialize)]
#[serde(rename_all = "camelCase")]
struct SkipRequest {
    #[serde(default)]
    version: String,
}

#[derive(Debug)]
struct UpdaterState {
    snapshot: UpdateStateSnapshot,
    latest_manifest: Option<ReleaseManifest>,
    manifest_etag: Option<String>,
    manifest_etag_value: Option<ReleaseManifest>,
    #[cfg(target_os = "macos")]
    cached_dmg_path: Option<std::path::PathBuf>,
    check_in_flight: bool,
    last_check_started: Option<Instant>,
    download_in_flight: bool,
    install_in_flight: bool,
    cancel_download: Arc<AtomicBool>,
    #[cfg(target_os = "macos")]
    cancel_notify: Arc<hbb_common::tokio::sync::Notify>,
}

impl UpdaterState {
    fn new(current_version: String, current_build: u64, skipped_version: String) -> Self {
        Self {
            snapshot: UpdateStateSnapshot::new_idle(
                current_version,
                current_build,
                skipped_version,
            ),
            latest_manifest: None,
            manifest_etag: None,
            manifest_etag_value: None,
            #[cfg(target_os = "macos")]
            cached_dmg_path: None,
            check_in_flight: false,
            last_check_started: None,
            download_in_flight: false,
            install_in_flight: false,
            cancel_download: Arc::new(AtomicBool::new(false)),
            #[cfg(target_os = "macos")]
            cancel_notify: Arc::new(hbb_common::tokio::sync::Notify::new()),
        }
    }

    fn cached_manifest_etag(&self) -> Option<(String, ReleaseManifest)> {
        match (&self.manifest_etag, &self.manifest_etag_value) {
            (Some(etag), Some(manifest)) if !etag.is_empty() => {
                Some((etag.clone(), manifest.clone()))
            }
            _ => None,
        }
    }

    fn update_manifest_etag(&mut self, etag: Option<String>, manifest: ReleaseManifest) {
        match etag.map(|e| e.trim().to_owned()).filter(|e| !e.is_empty() && e.len() <= 256) {
            Some(clean_etag) => {
                self.manifest_etag = Some(clean_etag);
                self.manifest_etag_value = Some(manifest);
            }
            None => {
                self.manifest_etag = None;
                self.manifest_etag_value = None;
            }
        }
    }

    /// Evaluates whether a new check should be spawned or deduplicated.
    /// Returns `true` when the caller should spawn a check task.
    fn begin_check(&mut self, manual: bool, now: Instant, skipped_version: String) -> bool {
        self.snapshot.skipped_version = skipped_version;
        if self.download_in_flight || self.install_in_flight {
            return false;
        }
        if self.check_in_flight {
            if manual {
                self.snapshot.manual = true;
            }
            return false;
        }
        if !manual
            && self
                .last_check_started
                .is_some_and(|t| now.saturating_duration_since(t) < CHECK_DEDUP_WINDOW)
            && !matches!(self.snapshot.phase, UpdatePhase::Idle | UpdatePhase::Error)
        {
            return false;
        }
        self.check_in_flight = true;
        self.last_check_started = Some(now);
        self.snapshot.phase = UpdatePhase::Checking;
        self.snapshot.manual = manual;
        self.snapshot.clear_error();
        true
    }

    fn should_discard_check_result(&mut self) -> bool {
        if self.download_in_flight || self.install_in_flight {
            self.check_in_flight = false;
            true
        } else {
            false
        }
    }

    fn finish_check_cancelled_or_error(&mut self, code: &str, message: impl Into<String>) -> bool {
        if self.should_discard_check_result() {
            return false;
        }
        self.check_in_flight = false;
        self.snapshot.set_error(code, message);
        true
    }

    fn finish_check_up_to_date(&mut self, manifest: &ReleaseManifest) -> bool {
        if self.should_discard_check_result() {
            return false;
        }
        self.check_in_flight = false;
        self.latest_manifest = None;
        #[cfg(target_os = "macos")]
        {
            self.cached_dmg_path = None;
        }
        self.snapshot.apply_manifest(manifest);
        self.snapshot.downloaded_bytes = 0;
        self.snapshot.speed_bytes_per_sec = 0;
        self.snapshot.clear_error();
        self.snapshot.phase = UpdatePhase::UpToDate;
        true
    }

    fn finish_check_unsupported_macos(&mut self, manifest: &ReleaseManifest) -> bool {
        if self.should_discard_check_result() {
            return false;
        }
        self.check_in_flight = false;
        self.latest_manifest = None;
        #[cfg(target_os = "macos")]
        {
            self.cached_dmg_path = None;
        }
        self.snapshot.apply_manifest(manifest);
        self.snapshot.downloaded_bytes = 0;
        self.snapshot.speed_bytes_per_sec = 0;
        self.snapshot.set_error(
            ERROR_UNSUPPORTED_MACOS,
            format!(
                "This update requires {} or later and cannot be installed on this macOS version.",
                manifest.min_macos
            ),
        );
        true
    }

    fn finish_check_available(
        &mut self,
        manifest: ReleaseManifest,
        #[cfg(target_os = "macos")] cached_path: Option<std::path::PathBuf>,
        #[cfg(not(target_os = "macos"))] cached_path: Option<()>,
        active_conns: usize,
    ) -> bool {
        if self.should_discard_check_result() {
            return false;
        }
        self.check_in_flight = false;
        self.snapshot.apply_manifest(&manifest);
        self.snapshot.clear_error();
        let size_bytes = manifest.size_bytes;
        self.latest_manifest = Some(manifest);
        if let Some(path) = cached_path {
            #[cfg(target_os = "macos")]
            {
                self.cached_dmg_path = Some(path);
            }
            #[cfg(not(target_os = "macos"))]
            let _ = path;
            self.snapshot.downloaded_bytes = size_bytes;
            self.snapshot.speed_bytes_per_sec = 0;
            self.snapshot.active_connection_count = active_conns;
            self.snapshot.phase = UpdatePhase::ReadyToInstall;
        } else {
            #[cfg(target_os = "macos")]
            {
                self.cached_dmg_path = None;
            }
            self.snapshot.downloaded_bytes = 0;
            self.snapshot.speed_bytes_per_sec = 0;
            self.snapshot.active_connection_count = 0;
            self.snapshot.phase = UpdatePhase::Available;
        }
        true
    }

    fn cancel_active_download(&mut self) -> bool {
        if self.download_in_flight {
            self.cancel_download.store(true, Ordering::Release);
            #[cfg(target_os = "macos")]
            self.cancel_notify.notify_waiters();
            true
        } else {
            false
        }
    }

    fn finish_download_cancelled(&mut self) {
        self.download_in_flight = false;
        self.snapshot.downloaded_bytes = 0;
        self.snapshot.speed_bytes_per_sec = 0;
        self.snapshot.clear_error();
        if self.latest_manifest.is_some() {
            self.snapshot.phase = UpdatePhase::Available;
        } else {
            self.snapshot.phase = UpdatePhase::Idle;
        }
    }

    fn mark_active_connections_blocking(&mut self, count: usize) {
        self.install_in_flight = false;
        self.snapshot.phase = UpdatePhase::ReadyToInstall;
        self.snapshot.active_connection_count = count;
        self.snapshot.error_code = ERROR_ACTIVE_CONNECTIONS.to_owned();
        self.snapshot.error_message = format!(
            "{} active remote session(s) will briefly disconnect and reconnect after restart.",
            count
        );
    }
}

lazy_static::lazy_static! {
    static ref UPDATER: Mutex<UpdaterState> = Mutex::new(UpdaterState::new(
        crate::VERSION.to_owned(),
        resolve_current_build_number(),
        load_skipped_version(),
    ));
}

fn resolve_current_build_number() -> u64 {
    #[cfg(target_os = "macos")]
    if let Some(build) = current_bundle_build_number() {
        return build;
    }
    crate::vibe_config::app_build_number()
}

fn load_skipped_version() -> String {
    LocalConfig::get_option(OPTION_VIBE_SKIPPED_UPDATE_VERSION)
        .trim()
        .to_owned()
}

#[cfg(target_os = "macos")]
fn emit_state_event(json: String) {
    #[cfg(feature = "flutter")]
    {
        let _ = crate::flutter::push_global_event(crate::flutter::APP_TYPE_MAIN, json);
    }
    #[cfg(not(feature = "flutter"))]
    {
        let _ = json;
    }
}

pub(crate) fn get_state_json() -> String {
    let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
    state.snapshot.skipped_version = load_skipped_version();
    state.snapshot.to_json()
}

pub(crate) fn parse_semver(raw: &str) -> Option<(u64, u64, u64)> {
    let trimmed = raw.trim();
    if trimmed.is_empty()
        || trimmed.contains('/')
        || trimmed.contains('\\')
        || trimmed.contains("..")
        || trimmed.to_ascii_lowercase().contains("latest")
    {
        return None;
    }
    let mut parts = trimmed.split('.');
    let major = parse_decimal_u64(parts.next()?)?;
    let minor = parse_decimal_u64(parts.next()?)?;
    let patch = parse_decimal_u64(parts.next()?)?;
    if parts.next().is_some() {
        return None;
    }
    Some((major, minor, patch))
}

fn parse_decimal_u64(part: &str) -> Option<u64> {
    if part.is_empty() || !part.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    part.parse::<u64>().ok()
}

/// Anti-downgrade comparison: SemVer `(major, minor, patch)` first, then `buildNumber`.
pub(crate) fn is_remote_newer(
    current_version: &str,
    current_build: u64,
    remote_version: &str,
    remote_build: u64,
) -> Option<bool> {
    let cur = parse_semver(current_version)?;
    let rem = parse_semver(remote_version)?;
    match rem.cmp(&cur) {
        std::cmp::Ordering::Greater => Some(true),
        std::cmp::Ordering::Less => Some(false),
        std::cmp::Ordering::Equal => Some(remote_build > current_build),
    }
}

pub(crate) fn parse_macos_version(raw: &str) -> Option<(u64, u64, u64)> {
    let mut trimmed = raw.trim();
    if trimmed.len() >= 5 && trimmed[..5].eq_ignore_ascii_case("macos") {
        trimmed = trimmed[5..].trim_start();
    }
    trimmed = trimmed.trim_end_matches('+').trim();
    if trimmed.is_empty() {
        return None;
    }
    let mut parts = trimmed.split('.');
    let major = parse_decimal_u64(parts.next()?)?;
    let minor = match parts.next() {
        Some(p) => parse_decimal_u64(p)?,
        None => 0,
    };
    let patch = match parts.next() {
        Some(p) => parse_decimal_u64(p)?,
        None => 0,
    };
    if parts.next().is_some() {
        return None;
    }
    Some((major, minor, patch))
}

pub(crate) fn is_macos_version_supported(current: &str, required: &str) -> Option<bool> {
    Some(parse_macos_version(current)? >= parse_macos_version(required)?)
}

pub(crate) fn validate_manifest(mut manifest: ReleaseManifest) -> Result<ReleaseManifest, String> {
    manifest.version = manifest.version.trim().to_owned();
    if parse_semver(&manifest.version).is_none() {
        return Err("Invalid manifest version".to_owned());
    }
    manifest.filename = manifest.filename.trim().to_owned();
    let expected_filename = format!("VibeRemote-{}-arm64.dmg", manifest.version);
    if manifest.filename != expected_filename
        || manifest.filename.contains('/')
        || manifest.filename.contains('\\')
        || manifest.filename.contains("..")
    {
        return Err("Invalid manifest filename".to_owned());
    }
    manifest.url = manifest.url.trim().to_owned();
    let expected_url = format!("/releases/{}", manifest.filename);
    if manifest.url != expected_url {
        return Err("Invalid manifest relative URL".to_owned());
    }
    if !(MIN_DMG_SIZE_BYTES..=MAX_DMG_SIZE_BYTES).contains(&manifest.size_bytes) {
        return Err("Manifest sizeBytes out of allowed range".to_owned());
    }
    manifest.sha256 = manifest.sha256.trim().to_owned();
    if manifest.sha256.len() != 64
        || !manifest
            .sha256
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
    {
        return Err("Invalid manifest sha256".to_owned());
    }
    manifest.min_macos = manifest.min_macos.trim().to_owned();
    if parse_macos_version(&manifest.min_macos).is_none() {
        return Err("Invalid manifest minMacOS".to_owned());
    }
    manifest.size_label = manifest.size_label.trim().to_owned();
    manifest.published_at = manifest.published_at.trim().to_owned();
    manifest.release_notes = manifest
        .release_notes
        .into_iter()
        .filter_map(|line| {
            let trimmed = line.trim();
            if trimmed.is_empty() {
                None
            } else {
                Some(trimmed.chars().take(MAX_RELEASE_NOTE_CHARS).collect::<String>())
            }
        })
        .take(MAX_RELEASE_NOTES_COUNT)
        .collect();
    manifest.release_notes_en = manifest
        .release_notes_en
        .into_iter()
        .filter_map(|line| {
            let trimmed = line.trim();
            if trimmed.is_empty() {
                None
            } else {
                Some(trimmed.chars().take(MAX_RELEASE_NOTE_CHARS).collect::<String>())
            }
        })
        .take(MAX_RELEASE_NOTES_COUNT)
        .collect();
    Ok(manifest)
}

pub(crate) fn validate_redirect_target(
    target: &Url,
    allowed_host: &str,
    allowed_port: Option<u16>,
) -> Result<(), &'static str> {
    if target.scheme() != "https" {
        return Err("Redirect scheme must be https");
    }
    if !target.username().is_empty() || target.password().is_some() {
        return Err("Redirect URL must not contain credentials");
    }
    let Some(host) = target.host_str() else {
        return Err("Redirect URL missing host");
    };
    if !host.eq_ignore_ascii_case(allowed_host) {
        return Err("Cross-host redirect rejected");
    }
    if target.port_or_known_default() != allowed_port.or(Some(443)) {
        return Err("Cross-port redirect rejected");
    }
    Ok(())
}

pub(crate) fn is_valid_bundle_identifier(bundle_id: &str) -> bool {
    !bundle_id.is_empty()
        && bundle_id.len() <= 255
        && bundle_id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'_' | b'-'))
}

pub(crate) fn is_valid_team_identifier(team_id: &str) -> bool {
    !team_id.is_empty()
        && team_id.len() <= 32
        && team_id.bytes().all(|b| b.is_ascii_alphanumeric())
}

pub(crate) fn build_developer_id_codesign_requirement(
    bundle_id: &str,
    team_id: &str,
) -> Option<String> {
    if !is_valid_bundle_identifier(bundle_id) || !is_valid_team_identifier(team_id) {
        return None;
    }
    Some(format!(
        r#"=anchor apple generic and identifier "{bundle_id}" and certificate 1[field.1.2.840.113635.100.6.2.6] /* exists */ and certificate leaf[field.1.2.840.113635.100.6.1.13] /* exists */ and certificate leaf[subject.OU] = "{team_id}""#
    ))
}

pub(crate) fn parse_codesign_team_identifier(output: &str) -> Option<String> {
    for line in output.lines() {
        let trimmed = line.trim();
        if let Some(raw_value) = trimmed.strip_prefix("TeamIdentifier=") {
            let value = raw_value.trim();
            if value.eq_ignore_ascii_case("not set") || !is_valid_team_identifier(value) {
                return None;
            }
            return Some(value.to_owned());
        }
    }
    None
}

pub(crate) fn validate_install_bundle_path(
    bundle_path: &Path,
    home_dir: Option<&Path>,
) -> Result<(), String> {
    let raw = bundle_path.to_string_lossy();
    if raw.contains("AppTranslocation") || raw.starts_with("/Volumes/") || raw == "/Volumes" {
        return Err(
            "Bundle is running from a mounted volume or AppTranslocation path".to_owned(),
        );
    }
    if bundle_path
        .components()
        .any(|c| matches!(c, Component::ParentDir))
    {
        return Err("Bundle path contains parent traversal".to_owned());
    }
    if bundle_path.extension().and_then(|e| e.to_str()) != Some("app") {
        return Err("Bundle path does not end with .app".to_owned());
    }
    let Some(parent) = bundle_path.parent() else {
        return Err("Bundle path has no parent directory".to_owned());
    };
    if parent == Path::new("/Applications") {
        return Ok(());
    }
    if let Some(home) = home_dir {
        if !home.as_os_str().is_empty() && parent == home.join("Applications") {
            return Ok(());
        }
    }
    Err(format!(
        "Bundle parent {} is not /Applications or ~/Applications",
        parent.display()
    ))
}

pub(crate) fn is_applescript_user_canceled(stderr: &str) -> bool {
    let lower = stderr.to_ascii_lowercase();
    lower.contains("user canceled")
        || lower.contains("user cancelled")
        || stderr.contains("(-128)")
}

fn should_query_daemon_ipc_for_active_conns(
    query_ipc: bool,
    local_total: usize,
    daemon_installed: bool,
    is_service_stopped: bool,
) -> bool {
    query_ipc && local_total == 0 && daemon_installed && !is_service_stopped
}

#[derive(Debug, PartialEq, Eq)]
enum StreamDownloadError {
    Cancelled,
    SizeExceeded,
    SizeMismatch { expected: u64, actual: u64 },
    Sha256Mismatch,
    Io(String),
}

#[cfg(test)]
fn stream_to_writer_bounded<R, W, F>(
    reader: &mut R,
    writer: &mut W,
    expected_size: u64,
    expected_sha256: &str,
    cancel: &AtomicBool,
    mut on_progress: F,
) -> Result<(), StreamDownloadError>
where
    R: Read,
    W: Write,
    F: FnMut(u64, u64),
{
    let mut buf = [0u8; 64 * 1024];
    let mut hasher = Sha256::new();
    let mut total_read: u64 = 0;
    let started = Instant::now();
    let mut last_emit = Instant::now() - PROGRESS_EMIT_INTERVAL;
    let mut last_pct: u64 = 0;
    let hard_cap = expected_size.saturating_add(1);

    loop {
        if cancel.load(Ordering::Acquire) {
            return Err(StreamDownloadError::Cancelled);
        }
        let n = match reader.read(&mut buf) {
            Ok(n) => n,
            Err(err) if err.kind() == std::io::ErrorKind::Interrupted => {
                if cancel.load(Ordering::Acquire) {
                    return Err(StreamDownloadError::Cancelled);
                }
                continue;
            }
            Err(err) => {
                if cancel.load(Ordering::Acquire) {
                    return Err(StreamDownloadError::Cancelled);
                }
                return Err(StreamDownloadError::Io(err.to_string()));
            }
        };
        if n == 0 {
            break;
        }
        if cancel.load(Ordering::Acquire) {
            return Err(StreamDownloadError::Cancelled);
        }
        total_read = total_read.saturating_add(n as u64);
        if total_read >= hard_cap {
            return Err(StreamDownloadError::SizeExceeded);
        }
        writer
            .write_all(&buf[..n])
            .map_err(|err| StreamDownloadError::Io(err.to_string()))?;
        hasher.update(&buf[..n]);

        let now = Instant::now();
        let pct = if expected_size > 0 {
            total_read.saturating_mul(100) / expected_size
        } else {
            0
        };
        if now.saturating_duration_since(last_emit) >= PROGRESS_EMIT_INTERVAL || pct > last_pct {
            let elapsed_ms = started.elapsed().as_millis().max(1) as u64;
            let speed = total_read.saturating_mul(1000) / elapsed_ms;
            on_progress(total_read, speed);
            last_emit = now;
            last_pct = pct;
        }
    }

    if total_read != expected_size {
        return Err(StreamDownloadError::SizeMismatch {
            expected: expected_size,
            actual: total_read,
        });
    }
    writer
        .flush()
        .map_err(|err| StreamDownloadError::Io(err.to_string()))?;
    let actual_sha = hex::encode(hasher.finalize());
    if actual_sha != expected_sha256 {
        return Err(StreamDownloadError::Sha256Mismatch);
    }
    Ok(())
}

#[cfg(target_os = "macos")]
mod macos_runtime {
    use super::*;
    use hbb_common::tokio::{self, sync::Notify};
    use reqwest::{
        header::{HeaderMap, HeaderValue, ACCEPT, ETAG, IF_NONE_MATCH, REFERER, USER_AGENT},
        redirect::Policy,
        Client, Response, StatusCode,
    };
    use std::{
        fs::{self, File, OpenOptions},
        os::unix::fs::{OpenOptionsExt, PermissionsExt},
        path::PathBuf,
    };

    const FALLBACK_BUNDLE_ID: &str = "com.viberemote.VibeRemote";

    struct TempFileCleanupGuard(Option<PathBuf>);

    impl TempFileCleanupGuard {
        fn new(path: PathBuf) -> Self {
            Self(Some(path))
        }

        fn disarm(&mut self) {
            self.0 = None;
        }
    }

    impl Drop for TempFileCleanupGuard {
        fn drop(&mut self) {
            if let Some(path) = self.0.take() {
                let _ = fs::remove_file(path);
            }
        }
    }

    fn build_strict_client(
        portal_url: &Url,
        connect_timeout: Duration,
        read_timeout: Duration,
        total_timeout: Duration,
    ) -> Result<Client, String> {
        let allowed_host = portal_url
            .host_str()
            .ok_or_else(|| "Portal URL missing host".to_owned())?
            .to_owned();
        let allowed_port = portal_url.port_or_known_default();
        let redirect_policy = Policy::custom(move |attempt| {
            if attempt.previous().len() >= MAX_REDIRECTS {
                return attempt.error("too many redirects");
            }
            match validate_redirect_target(attempt.url(), &allowed_host, allowed_port) {
                Ok(()) => attempt.follow(),
                Err(reason) => attempt.error(reason),
            }
        });

        Client::builder()
            .https_only(true)
            .min_tls_version(reqwest::tls::Version::TLS_1_2)
            .use_rustls_tls()
            .connect_timeout(connect_timeout)
            .read_timeout(read_timeout)
            .timeout(total_timeout)
            .redirect(redirect_policy)
            .build()
            .map_err(|err| format!("Failed to construct HTTPS client: {err}"))
    }

    fn user_agent_value() -> String {
        format!("VibeRemote/{} (macOS; arm64)", crate::VERSION)
    }

    fn updates_cache_dir() -> Result<PathBuf, String> {
        let home = std::env::var_os("HOME")
            .filter(|v| !v.is_empty())
            .ok_or_else(|| "HOME environment variable is unset".to_owned())?;
        let bundle_id = get_bundle_id()
            .filter(|id| !id.is_empty() && !id.contains('/') && !id.contains(".."))
            .unwrap_or_else(|| FALLBACK_BUNDLE_ID.to_owned());
        let dir = PathBuf::from(home)
            .join("Library/Caches")
            .join(bundle_id)
            .join("updates");
        fs::create_dir_all(&dir)
            .map_err(|err| format!("Failed to create updates cache directory: {err}"))?;
        let meta = fs::symlink_metadata(&dir)
            .map_err(|err| format!("Failed to inspect updates cache directory: {err}"))?;
        if meta.file_type().is_symlink() || !meta.file_type().is_dir() {
            return Err("Updates cache directory is not a regular directory".to_owned());
        }
        fs::set_permissions(&dir, fs::Permissions::from_mode(0o700))
            .map_err(|err| format!("Failed to harden updates cache directory permissions: {err}"))?;
        Ok(dir)
    }

    fn verify_cached_dmg(path: &Path, expected_size: u64, expected_sha256: &str) -> bool {
        let Ok(meta) = fs::symlink_metadata(path) else {
            return false;
        };
        if meta.file_type().is_symlink() || !meta.file_type().is_file() || meta.len() != expected_size
        {
            return false;
        }
        let Ok(mut file) = OpenOptions::new()
            .read(true)
            .custom_flags(hbb_common::libc::O_NOFOLLOW)
            .open(path)
        else {
            return false;
        };
        let Ok(opened_meta) = file.metadata() else {
            return false;
        };
        if !opened_meta.is_file() || opened_meta.len() != expected_size {
            return false;
        }
        let mut hasher = Sha256::new();
        let mut buf = [0u8; 64 * 1024];
        let mut total = 0u64;
        loop {
            match file.read(&mut buf) {
                Ok(0) => break,
                Ok(n) => {
                    total = total.saturating_add(n as u64);
                    if total > expected_size {
                        return false;
                    }
                    hasher.update(&buf[..n]);
                }
                Err(_) => return false,
            }
        }
        total == expected_size && hex::encode(hasher.finalize()) == expected_sha256
    }

    fn current_active_connection_count(query_ipc: bool) -> usize {
        let incoming = crate::Connection::alive_conns().len();
        #[cfg(feature = "flutter")]
        let controlling = crate::flutter::sessions::get_sessions().len();
        #[cfg(not(feature = "flutter"))]
        let controlling = 0usize;
        let mut total = incoming.saturating_add(controlling);
        let is_service_stopped = hbb_common::config::option2bool(
            "stop-service",
            &crate::ui_interface::get_option("stop-service"),
        );
        if should_query_daemon_ipc_for_active_conns(
            query_ipc,
            total,
            is_installed_daemon(false),
            is_service_stopped,
        ) {
            if !crate::updater::has_no_active_conns_ipc() {
                total = 1;
            }
        }
        total
    }

    fn gracefully_close_active_connections() {
        #[cfg(feature = "flutter")]
        {
            for session in crate::flutter::sessions::get_sessions() {
                session.close();
            }
        }
        for conn_id in crate::Connection::alive_conns() {
            crate::ui_cm_interface::close(conn_id);
        }
        let _ = crate::privacy_mode::turn_off_privacy(0, None);
        crate::server::display_service::restore_resolutions();
        #[cfg(target_os = "macos")]
        let _ = crate::virtual_display_manager::reset_all();
        std::thread::sleep(Duration::from_millis(250));
    }

    pub(super) fn trigger_check_impl(raw_json: &str) {
        let req = if raw_json.trim().is_empty() {
            CheckRequest::default()
        } else {
            serde_json::from_str::<CheckRequest>(raw_json).unwrap_or_default()
        };

        let Some(portal_base) = crate::vibe_config::portal_base_url() else {
            let json = get_state_json();
            emit_state_event(json);
            return;
        };

        let should_spawn = {
            let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
            let started = state.begin_check(req.manual, Instant::now(), load_skipped_version());
            emit_state_event(state.snapshot.to_json());
            started
        };
        if !should_spawn {
            return;
        }

        if let Err(err) = std::thread::Builder::new()
            .name("vibe-updater-check".to_owned())
            .spawn(move || run_check_worker(portal_base))
        {
            log::error!("Failed to spawn vibe-updater-check thread: {err}");
            let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
            state.finish_check_cancelled_or_error(
                ERROR_NETWORK,
                FALLBACK_MSG_NETWORK,
            );
            emit_state_event(state.snapshot.to_json());
        }
    }

    enum ManifestFetchOutcome {
        Modified {
            manifest: ReleaseManifest,
            etag: Option<String>,
        },
        NotModified {
            etag: Option<String>,
        },
    }

    async fn fetch_manifest_async(
        portal_base: &str,
        cached_etag: Option<&str>,
    ) -> Result<ManifestFetchOutcome, String> {
        let base_url = Url::parse(portal_base).map_err(|_| "Invalid portal URL".to_owned())?;
        let manifest_url = format!("{}/releases/latest.json", portal_base);
        let client = build_strict_client(
            &base_url,
            Duration::from_secs(10),
            CHECK_READ_TIMEOUT,
            CHECK_TIMEOUT,
        )?;

        let mut headers = HeaderMap::new();
        if let Ok(ua) = HeaderValue::from_str(&user_agent_value()) {
            headers.insert(USER_AGENT, ua);
        }
        headers.insert(ACCEPT, HeaderValue::from_static("application/json"));
        if let Some(etag) = cached_etag.map(str::trim).filter(|e| !e.is_empty()) {
            if let Ok(val) = HeaderValue::from_str(etag) {
                headers.insert(IF_NONE_MATCH, val);
            }
        }

        let mut response = client
            .get(&manifest_url)
            .headers(headers)
            .send()
            .await
            .map_err(|err| format!("Manifest request failed: {err}"))?;
        let response_etag = response
            .headers()
            .get(ETAG)
            .and_then(|v| v.to_str().ok())
            .map(|s| s.trim().to_owned())
            .filter(|s| !s.is_empty());

        if response.status() == StatusCode::NOT_MODIFIED {
            return Ok(ManifestFetchOutcome::NotModified {
                etag: response_etag,
            });
        }
        if !response.status().is_success() {
            return Err(format!("Manifest request returned HTTP {}", response.status()));
        }
        let mut body = Vec::new();
        while let Some(chunk) = response
            .chunk()
            .await
            .map_err(|err| format!("Failed to read manifest body: {err}"))?
        {
            if (body.len() as u64).saturating_add(chunk.len() as u64) > MAX_MANIFEST_BYTES {
                return Err("Manifest body exceeded maximum allowed size".to_owned());
            }
            body.extend_from_slice(&chunk);
        }
        let raw: ReleaseManifest = serde_json::from_slice(&body)
            .map_err(|err| format!("Manifest JSON parse error: {err}"))?;
        let manifest = validate_manifest(raw)?;
        Ok(ManifestFetchOutcome::Modified {
            manifest,
            etag: response_etag,
        })
    }

    fn run_check_worker(portal_base: String) {
        let cached_entry = {
            let state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
            state.cached_manifest_etag()
        };
        let cached_etag_ref = cached_entry.as_ref().map(|(e, _)| e.as_str());

        let fetch_result = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .map_err(|err| format!("Failed to build check runtime: {err}"))
            .and_then(|rt| rt.block_on(fetch_manifest_async(&portal_base, cached_etag_ref)));

        let manifest = match fetch_result {
            Ok(ManifestFetchOutcome::Modified { manifest, etag }) => {
                let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
                state.update_manifest_etag(etag, manifest.clone());
                manifest
            }
            Ok(ManifestFetchOutcome::NotModified { etag }) => match cached_entry {
                Some((prev_etag, cached_manifest)) => {
                    let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
                    state.update_manifest_etag(etag.or(Some(prev_etag)), cached_manifest.clone());
                    cached_manifest
                }
                None => {
                    log::warn!("Received HTTP 304 without cached manifest");
                    let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
                    if state.finish_check_cancelled_or_error(ERROR_NETWORK, FALLBACK_MSG_NETWORK) {
                        emit_state_event(state.snapshot.to_json());
                    }
                    return;
                }
            },
            Err(err) => {
                log::warn!("VibeRemote update check failed: {err}");
                let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
                if state.finish_check_cancelled_or_error(
                    ERROR_NETWORK,
                    FALLBACK_MSG_NETWORK,
                ) {
                    emit_state_event(state.snapshot.to_json());
                }
                return;
            }
        };

        let (current_version, current_build) = {
            let state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
            (
                state.snapshot.current_version.clone(),
                state.snapshot.current_build,
            )
        };

        let is_newer = is_remote_newer(
            &current_version,
            current_build,
            &manifest.version,
            manifest.build_number,
        )
        .unwrap_or(false);

        if !is_newer {
            let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
            if state.finish_check_up_to_date(&manifest) {
                emit_state_event(state.snapshot.to_json());
            }
            return;
        }

        if let Some(current_os) = current_macos_version() {
            if !is_macos_version_supported(&current_os, &manifest.min_macos).unwrap_or(false) {
                log::warn!(
                    "Remote release requires {} which exceeds current macOS {}",
                    manifest.min_macos,
                    current_os
                );
                let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
                if state.finish_check_unsupported_macos(&manifest) {
                    emit_state_event(state.snapshot.to_json());
                }
                return;
            }
        }

        let cached_path = updates_cache_dir()
            .ok()
            .map(|dir| dir.join(&manifest.filename))
            .filter(|p| verify_cached_dmg(p, manifest.size_bytes, &manifest.sha256));
        let active_conns = if cached_path.is_some() {
            current_active_connection_count(true)
        } else {
            0
        };

        let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
        if state.finish_check_available(manifest, cached_path, active_conns) {
            emit_state_event(state.snapshot.to_json());
        }
    }

    pub(super) fn trigger_download_impl() {
        let Some(portal_base) = crate::vibe_config::portal_base_url() else {
            let json = get_state_json();
            emit_state_event(json);
            return;
        };

        let (manifest, cancel_flag, cancel_notify) = {
            let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
            if state.download_in_flight || state.install_in_flight {
                emit_state_event(state.snapshot.to_json());
                return;
            }
            let Some(manifest) = state.latest_manifest.clone() else {
                emit_state_event(state.snapshot.to_json());
                return;
            };
            let cancel = Arc::new(AtomicBool::new(false));
            let notify = Arc::new(Notify::new());
            state.cancel_download = Arc::clone(&cancel);
            state.cancel_notify = Arc::clone(&notify);
            state.download_in_flight = true;
            state.snapshot.phase = UpdatePhase::Downloading;
            state.snapshot.downloaded_bytes = 0;
            state.snapshot.speed_bytes_per_sec = 0;
            state.snapshot.clear_error();
            emit_state_event(state.snapshot.to_json());
            (manifest, cancel, notify)
        };

        if let Err(err) = std::thread::Builder::new()
            .name("vibe-updater-download".to_owned())
            .spawn(move || run_download_worker(portal_base, manifest, cancel_flag, cancel_notify))
        {
            log::error!("Failed to spawn vibe-updater-download thread: {err}");
            let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
            state.download_in_flight = false;
            state.snapshot.set_error(
                ERROR_NETWORK,
                FALLBACK_MSG_NETWORK,
            );
            emit_state_event(state.snapshot.to_json());
        }
    }

    async fn stream_response_to_writer_bounded<W, F>(
        response: &mut Response,
        writer: &mut W,
        expected_size: u64,
        expected_sha256: &str,
        cancel: &AtomicBool,
        cancel_notify: &Notify,
        mut on_progress: F,
    ) -> Result<(), StreamDownloadError>
    where
        W: Write,
        F: FnMut(u64, u64),
    {
        let mut hasher = Sha256::new();
        let mut total_read: u64 = 0;
        let started = Instant::now();
        let mut last_emit = Instant::now() - PROGRESS_EMIT_INTERVAL;
        let mut last_pct: u64 = 0;
        let hard_cap = expected_size.saturating_add(1);

        loop {
            if cancel.load(Ordering::Acquire) {
                return Err(StreamDownloadError::Cancelled);
            }
            let next_chunk = tokio::select! {
                _ = cancel_notify.notified() => {
                    return Err(StreamDownloadError::Cancelled);
                }
                res = response.chunk() => {
                    match res {
                        Ok(opt) => opt,
                        Err(err) => {
                            if cancel.load(Ordering::Acquire) {
                                return Err(StreamDownloadError::Cancelled);
                            }
                            return Err(StreamDownloadError::Io(err.to_string()));
                        }
                    }
                }
            };
            let Some(chunk) = next_chunk else {
                break;
            };
            if cancel.load(Ordering::Acquire) {
                return Err(StreamDownloadError::Cancelled);
            }
            total_read = total_read.saturating_add(chunk.len() as u64);
            if total_read >= hard_cap {
                return Err(StreamDownloadError::SizeExceeded);
            }
            writer
                .write_all(&chunk)
                .map_err(|err| StreamDownloadError::Io(err.to_string()))?;
            hasher.update(&chunk);

            let now = Instant::now();
            let pct = if expected_size > 0 {
                total_read.saturating_mul(100) / expected_size
            } else {
                0
            };
            if now.saturating_duration_since(last_emit) >= PROGRESS_EMIT_INTERVAL || pct > last_pct
            {
                let elapsed_ms = started.elapsed().as_millis().max(1) as u64;
                let speed = total_read.saturating_mul(1000) / elapsed_ms;
                on_progress(total_read, speed);
                last_emit = now;
                last_pct = pct;
            }
        }

        if total_read != expected_size {
            return Err(StreamDownloadError::SizeMismatch {
                expected: expected_size,
                actual: total_read,
            });
        }
        writer
            .flush()
            .map_err(|err| StreamDownloadError::Io(err.to_string()))?;
        let actual_sha = hex::encode(hasher.finalize());
        if actual_sha != expected_sha256 {
            return Err(StreamDownloadError::Sha256Mismatch);
        }
        Ok(())
    }

    fn run_download_worker(
        portal_base: String,
        manifest: ReleaseManifest,
        cancel: Arc<AtomicBool>,
        cancel_notify: Arc<Notify>,
    ) {
        let cache_dir = match updates_cache_dir() {
            Ok(dir) => dir,
            Err(err) => {
                log::error!("Failed to prepare updates cache dir: {err}");
                let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
                state.download_in_flight = false;
                state.snapshot.set_error(
                    ERROR_INSTALL_FAILED,
                    FALLBACK_MSG_INSTALL_FAILED,
                );
                emit_state_event(state.snapshot.to_json());
                return;
            }
        };

        let final_path = cache_dir.join(&manifest.filename);
        if verify_cached_dmg(&final_path, manifest.size_bytes, &manifest.sha256) {
            let active_conns = current_active_connection_count(true);
            let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
            state.download_in_flight = false;
            state.cached_dmg_path = Some(final_path);
            state.snapshot.downloaded_bytes = manifest.size_bytes;
            state.snapshot.speed_bytes_per_sec = 0;
            state.snapshot.active_connection_count = active_conns;
            state.snapshot.clear_error();
            state.snapshot.phase = UpdatePhase::ReadyToInstall;
            emit_state_event(state.snapshot.to_json());
            return;
        }

        let downloaded_path = {
            let rt = match tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
            {
                Ok(rt) => rt,
                Err(err) => {
                    log::error!("Failed to build download runtime: {err}");
                    let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
                    state.download_in_flight = false;
                    state.snapshot.set_error(
                        ERROR_NETWORK,
                        FALLBACK_MSG_NETWORK,
                    );
                    emit_state_event(state.snapshot.to_json());
                    return;
                }
            };
            rt.block_on(download_dmg_to_cache_async(
                &portal_base,
                &manifest,
                &cache_dir,
                &final_path,
                &cancel,
                &cancel_notify,
            ))
        };

        if let Some(ready_path) = downloaded_path {
            // Query IPC active connection count strictly after the download runtime has been dropped.
            let active_conns = current_active_connection_count(true);
            let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
            state.download_in_flight = false;
            state.cached_dmg_path = Some(ready_path);
            state.snapshot.phase = UpdatePhase::ReadyToInstall;
            state.snapshot.downloaded_bytes = manifest.size_bytes;
            state.snapshot.speed_bytes_per_sec = 0;
            state.snapshot.active_connection_count = active_conns;
            state.snapshot.clear_error();
            emit_state_event(state.snapshot.to_json());
        }
    }

    async fn download_dmg_to_cache_async(
        portal_base: &str,
        manifest: &ReleaseManifest,
        cache_dir: &Path,
        final_path: &Path,
        cancel: &AtomicBool,
        cancel_notify: &Notify,
    ) -> Option<PathBuf> {
        let part_name = format!(
            ".{}.part.{}.{}",
            manifest.filename,
            std::process::id(),
            hbb_common::rand::random::<u32>()
        );
        let temp_path = cache_dir.join(part_name);
        let mut temp_guard = TempFileCleanupGuard::new(temp_path.clone());

        let mut temp_file: File = match OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .custom_flags(hbb_common::libc::O_NOFOLLOW)
            .open(&temp_path)
        {
            Ok(f) => f,
            Err(err) => {
                log::error!("Failed to create update temp file: {err}");
                let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
                state.download_in_flight = false;
                state.snapshot.set_error(
                    ERROR_INSTALL_FAILED,
                    FALLBACK_MSG_INSTALL_FAILED,
                );
                emit_state_event(state.snapshot.to_json());
                return None;
            }
        };

        let base_url = match Url::parse(portal_base) {
            Ok(u) => u,
            Err(_) => {
                let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
                state.download_in_flight = false;
                state.snapshot.set_error(
                    ERROR_NETWORK,
                    FALLBACK_MSG_NETWORK,
                );
                emit_state_event(state.snapshot.to_json());
                return None;
            }
        };

        let client = match build_strict_client(
            &base_url,
            DOWNLOAD_CONNECT_TIMEOUT,
            DOWNLOAD_READ_TIMEOUT,
            DOWNLOAD_TOTAL_TIMEOUT,
        ) {
            Ok(c) => c,
            Err(err) => {
                log::warn!("Failed to build download HTTPS client: {err}");
                let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
                state.download_in_flight = false;
                state.snapshot.set_error(
                    ERROR_NETWORK,
                    FALLBACK_MSG_NETWORK,
                );
                emit_state_event(state.snapshot.to_json());
                return None;
            }
        };

        let download_url = format!("{}/releases/{}", portal_base, manifest.filename);
        let referer_value = format!("{}/", portal_base);
        let mut headers = HeaderMap::new();
        if let Ok(referer) = HeaderValue::from_str(&referer_value) {
            headers.insert(REFERER, referer);
        }
        if let Ok(ua) = HeaderValue::from_str(&user_agent_value()) {
            headers.insert(USER_AGENT, ua);
        }

        if cancel.load(Ordering::Acquire) {
            drop(temp_file);
            drop(temp_guard);
            let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
            state.finish_download_cancelled();
            emit_state_event(state.snapshot.to_json());
            return None;
        }

        let mut response = match tokio::select! {
            _ = cancel_notify.notified() => {
                drop(temp_file);
                drop(temp_guard);
                let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
                state.finish_download_cancelled();
                emit_state_event(state.snapshot.to_json());
                return None;
            }
            res = client.get(&download_url).headers(headers).send() => res,
        } {
            Ok(resp) => resp,
            Err(err) => {
                let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
                if cancel.load(Ordering::Acquire) {
                    state.finish_download_cancelled();
                } else {
                    log::warn!("Update DMG download request failed: {err}");
                    state.download_in_flight = false;
                    state.snapshot.set_error(
                        ERROR_NETWORK,
                        FALLBACK_MSG_NETWORK,
                    );
                }
                emit_state_event(state.snapshot.to_json());
                return None;
            }
        };

        if !response.status().is_success() {
            log::warn!(
                "Update DMG download returned non-success status: {}",
                response.status()
            );
            let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
            state.download_in_flight = false;
            state.snapshot.set_error(
                ERROR_NETWORK,
                FALLBACK_MSG_NETWORK,
            );
            emit_state_event(state.snapshot.to_json());
            return None;
        }

        if let Some(content_len) = response.content_length() {
            if content_len != manifest.size_bytes {
                log::warn!(
                    "Update DMG Content-Length mismatch: header={} manifest={}",
                    content_len,
                    manifest.size_bytes
                );
                let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
                state.download_in_flight = false;
                state.snapshot.set_error(
                    ERROR_INTEGRITY_CHECK_FAILED,
                    FALLBACK_MSG_INTEGRITY_FAILED,
                );
                emit_state_event(state.snapshot.to_json());
                return None;
            }
        }

        let stream_res = stream_response_to_writer_bounded(
            &mut response,
            &mut temp_file,
            manifest.size_bytes,
            &manifest.sha256,
            cancel,
            cancel_notify,
            |downloaded, speed| {
                let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
                state.snapshot.downloaded_bytes = downloaded;
                state.snapshot.speed_bytes_per_sec = speed;
                emit_state_event(state.snapshot.to_json());
            },
        )
        .await;

        match stream_res {
            Ok(()) => {
                {
                    let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
                    state.snapshot.phase = UpdatePhase::Verifying;
                    state.snapshot.downloaded_bytes = manifest.size_bytes;
                    state.snapshot.speed_bytes_per_sec = 0;
                    emit_state_event(state.snapshot.to_json());
                }

                if let Err(err) = temp_file.sync_all() {
                    log::warn!("Failed to fsync downloaded update DMG: {err}");
                    let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
                    state.download_in_flight = false;
                    state.snapshot.set_error(
                        ERROR_INSTALL_FAILED,
                        FALLBACK_MSG_INSTALL_FAILED,
                    );
                    emit_state_event(state.snapshot.to_json());
                    return None;
                }
                drop(temp_file);

                if let Err(err) = fs::rename(&temp_path, final_path) {
                    log::warn!("Failed to atomically move downloaded DMG into cache: {err}");
                    let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
                    state.download_in_flight = false;
                    state.snapshot.set_error(
                        ERROR_INSTALL_FAILED,
                        FALLBACK_MSG_INSTALL_FAILED,
                    );
                    emit_state_event(state.snapshot.to_json());
                    return None;
                }
                temp_guard.disarm();
                Some(final_path.to_path_buf())
            }
            Err(StreamDownloadError::Cancelled) => {
                drop(temp_file);
                drop(temp_guard);
                let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
                state.finish_download_cancelled();
                emit_state_event(state.snapshot.to_json());
                None
            }
            Err(StreamDownloadError::SizeExceeded)
            | Err(StreamDownloadError::SizeMismatch { .. })
            | Err(StreamDownloadError::Sha256Mismatch) => {
                log::warn!("Update DMG failed bounded size/SHA-256 verification");
                drop(temp_file);
                drop(temp_guard);
                let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
                state.download_in_flight = false;
                state.snapshot.set_error(
                    ERROR_INTEGRITY_CHECK_FAILED,
                    FALLBACK_MSG_INTEGRITY_FAILED,
                );
                emit_state_event(state.snapshot.to_json());
                None
            }
            Err(StreamDownloadError::Io(err)) => {
                drop(temp_file);
                drop(temp_guard);
                let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
                if cancel.load(Ordering::Acquire) {
                    state.finish_download_cancelled();
                } else {
                    log::warn!("Update DMG download I/O error: {err}");
                    state.download_in_flight = false;
                    state.snapshot.set_error(
                        ERROR_NETWORK,
                        FALLBACK_MSG_NETWORK,
                    );
                }
                emit_state_event(state.snapshot.to_json());
                None
            }
        }
    }

    pub(super) fn cancel_download_impl() {
        let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
        state.cancel_active_download();
    }

    pub(super) fn trigger_install_impl(raw_json: &str) {
        let req = if raw_json.trim().is_empty() {
            InstallRequest::default()
        } else {
            serde_json::from_str::<InstallRequest>(raw_json).unwrap_or_default()
        };

        let (manifest, dmg_path) = {
            let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
            if state.install_in_flight || state.download_in_flight {
                emit_state_event(state.snapshot.to_json());
                return;
            }
            let (Some(manifest), Some(dmg_path)) =
                (state.latest_manifest.clone(), state.cached_dmg_path.clone())
            else {
                emit_state_event(state.snapshot.to_json());
                return;
            };
            state.install_in_flight = true;
            state.snapshot.clear_error();
            (manifest, dmg_path)
        };

        if let Err(err) = std::thread::Builder::new()
            .name("vibe-updater-install".to_owned())
            .spawn(move || run_install_worker(manifest, dmg_path, req.force_disconnect))
        {
            log::error!("Failed to spawn vibe-updater-install thread: {err}");
            let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
            state.install_in_flight = false;
            state.snapshot.set_error(
                ERROR_INSTALL_FAILED,
                FALLBACK_MSG_INSTALL_FAILED,
            );
            emit_state_event(state.snapshot.to_json());
        }
    }

    fn run_install_worker(
        manifest: ReleaseManifest,
        dmg_path: PathBuf,
        force_disconnect: bool,
    ) {
        if let Some(current_os) = current_macos_version() {
            if !is_macos_version_supported(&current_os, &manifest.min_macos).unwrap_or(false) {
                let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
                state.install_in_flight = false;
                state.snapshot.set_error(
                    ERROR_UNSUPPORTED_MACOS,
                    format!(
                        "This update requires {} or later and cannot be installed on this macOS version.",
                        manifest.min_macos
                    ),
                );
                emit_state_event(state.snapshot.to_json());
                return;
            }
        }

        let active_count = current_active_connection_count(true);
        if active_count > 0 && !force_disconnect {
            let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
            state.mark_active_connections_blocking(active_count);
            emit_state_event(state.snapshot.to_json());
            return;
        }

        {
            let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
            state.snapshot.phase = UpdatePhase::Installing;
            state.snapshot.active_connection_count = active_count;
            state.snapshot.clear_error();
            emit_state_event(state.snapshot.to_json());
        }

        let before_quit = || {
            #[cfg(target_os = "macos")]
            crate::vibe_kvm::cmd_stop_blocking(Duration::from_millis(500));
            if active_count > 0 {
                gracefully_close_active_connections();
            } else {
                let _ = crate::privacy_mode::turn_off_privacy(0, None);
                crate::server::display_service::restore_resolutions();
                #[cfg(target_os = "macos")]
                let _ = crate::virtual_display_manager::reset_all();
            }
        };

        match install_vibe_update_from_dmg(
            &dmg_path,
            &manifest.sha256,
            manifest.size_bytes,
            before_quit,
        ) {
            Ok(()) => {
                log::info!("VibeRemote update swap initiated cleanly; quitting GUI for relaunch");
            }
            Err(err) => {
                let (code, message, detail) = match err {
                    VibeInstallError::InvalidInstallLocation(detail) => (
                        ERROR_INVALID_INSTALL_LOCATION,
                        FALLBACK_MSG_INVALID_INSTALL_LOCATION,
                        detail,
                    ),
                    VibeInstallError::DebugBuildUnsupported(detail) => (
                        ERROR_DEBUG_BUILD_UNSUPPORTED,
                        FALLBACK_MSG_DEBUG_BUILD,
                        detail,
                    ),
                    VibeInstallError::IntegrityCheckFailed(detail) => {
                        let _ = fs::remove_file(&dmg_path);
                        (
                            ERROR_INTEGRITY_CHECK_FAILED,
                            FALLBACK_MSG_INTEGRITY_FAILED,
                            detail,
                        )
                    }
                    VibeInstallError::PermissionDenied(detail) => (
                        ERROR_PERMISSION_DENIED,
                        FALLBACK_MSG_PERMISSION_DENIED,
                        detail,
                    ),
                    VibeInstallError::InstallFailed(detail) => (
                        ERROR_INSTALL_FAILED,
                        FALLBACK_MSG_INSTALL_FAILED,
                        detail,
                    ),
                };
                log::warn!("VibeRemote update install aborted ({code}): {detail}");
                let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
                state.install_in_flight = false;
                if code == ERROR_INTEGRITY_CHECK_FAILED {
                    state.cached_dmg_path = None;
                }
                state.snapshot.set_error(code, message);
                emit_state_event(state.snapshot.to_json());
            }
        }
    }

    pub(super) fn set_skipped_version_impl(raw_json: &str) {
        let req = if raw_json.trim().is_empty() {
            SkipRequest::default()
        } else {
            serde_json::from_str::<SkipRequest>(raw_json).unwrap_or_default()
        };
        let version = req.version.trim().to_owned();
        if !version.is_empty() && parse_semver(&version).is_none() {
            log::warn!("Ignoring invalid skipped update version");
            return;
        }
        LocalConfig::set_option(OPTION_VIBE_SKIPPED_UPDATE_VERSION.to_owned(), version.clone());
        let mut state = UPDATER.lock().unwrap_or_else(|e| e.into_inner());
        state.snapshot.skipped_version = version;
        emit_state_event(state.snapshot.to_json());
    }
}

#[cfg(target_os = "macos")]
pub(crate) fn trigger_check(raw_json: &str) {
    macos_runtime::trigger_check_impl(raw_json);
}

#[cfg(target_os = "macos")]
pub(crate) fn trigger_download() {
    macos_runtime::trigger_download_impl();
}

#[cfg(target_os = "macos")]
pub(crate) fn cancel_download() {
    macos_runtime::cancel_download_impl();
}

#[cfg(target_os = "macos")]
pub(crate) fn trigger_install(raw_json: &str) {
    macos_runtime::trigger_install_impl(raw_json);
}

#[cfg(target_os = "macos")]
pub(crate) fn set_skipped_version(raw_json: &str) {
    macos_runtime::set_skipped_version_impl(raw_json);
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;

    fn sample_manifest() -> ReleaseManifest {
        ReleaseManifest {
            version: "1.5.14".to_owned(),
            build_number: 82,
            filename: "VibeRemote-1.5.14-arm64.dmg".to_owned(),
            url: "/releases/VibeRemote-1.5.14-arm64.dmg".to_owned(),
            size_bytes: 36_700_160,
            size_label: "35 MB".to_owned(),
            sha256: "a".repeat(64),
            min_macos: "macOS 12.3+".to_owned(),
            published_at: "2026-12-08T12:00:00Z".to_owned(),
            release_notes: vec!["Added in-app automatic updates".to_owned()],
            release_notes_en: vec!["Added in-app automatic updates".to_owned()],
        }
    }

    #[test]
    fn semver_and_build_number_prevent_downgrade() {
        assert_eq!(is_remote_newer("1.5.13", 81, "1.5.14", 82), Some(true));
        assert_eq!(is_remote_newer("1.5.13", 81, "1.6.0", 1), Some(true));
        assert_eq!(is_remote_newer("1.5.13", 81, "1.5.13", 82), Some(true));
        assert_eq!(is_remote_newer("1.5.13", 81, "1.5.13", 81), Some(false));
        assert_eq!(is_remote_newer("1.5.13", 81, "1.5.13", 80), Some(false));
        assert_eq!(is_remote_newer("1.5.14", 82, "1.5.13", 99), Some(false));
        assert_eq!(is_remote_newer("1.5.13", 81, "latest", 82), None);
        assert_eq!(is_remote_newer("1.5.13", 81, "1.5", 82), None);
    }

    #[test]
    fn manifest_validation_enforces_strict_contract() {
        let valid = validate_manifest(sample_manifest()).expect("sample manifest should be valid");
        assert_eq!(valid.version, "1.5.14");
        assert_eq!(valid.release_notes.len(), 1);

        // Filename traversal / mismatch rejected
        let mut bad_file = sample_manifest();
        bad_file.filename = "../VibeRemote-1.5.14-arm64.dmg".to_owned();
        assert!(validate_manifest(bad_file).is_err());

        // Absolute or mismatched URL rejected
        let mut bad_url = sample_manifest();
        bad_url.url = "https://evil.example.com/VibeRemote-1.5.14-arm64.dmg".to_owned();
        assert!(validate_manifest(bad_url).is_err());

        // Size out of 1 MiB ..= 512 MiB rejected
        let mut too_small = sample_manifest();
        too_small.size_bytes = 512;
        assert!(validate_manifest(too_small).is_err());
        let mut too_large = sample_manifest();
        too_large.size_bytes = MAX_DMG_SIZE_BYTES + 1;
        assert!(validate_manifest(too_large).is_err());

        // Non-lowercase or short SHA-256 rejected
        let mut bad_sha = sample_manifest();
        bad_sha.sha256 = "A".repeat(64);
        assert!(validate_manifest(bad_sha).is_err());
        let mut short_sha = sample_manifest();
        short_sha.sha256 = "a".repeat(63);
        assert!(validate_manifest(short_sha).is_err());

        // Release notes capped to 8 items and 120 chars each
        let mut many_notes = sample_manifest();
        many_notes.release_notes = (0..12)
            .map(|i| format!("  {}{}  ", i, "x".repeat(150)))
            .collect();
        let cleaned = validate_manifest(many_notes).expect("notes should normalize");
        assert_eq!(cleaned.release_notes.len(), 8);
        assert!(cleaned
            .release_notes
            .iter()
            .all(|n| n.chars().count() == 120));
    }

    #[test]
    fn redirect_policy_rejects_cross_host_cross_port_and_http() {
        let ok_url = Url::parse("https://viberemote.example.com/releases/a.dmg").unwrap();
        assert!(validate_redirect_target(&ok_url, "viberemote.example.com", Some(443)).is_ok());

        let http_url = Url::parse("http://viberemote.example.com/releases/a.dmg").unwrap();
        assert!(validate_redirect_target(&http_url, "viberemote.example.com", Some(443)).is_err());

        let evil_host = Url::parse("https://evil.example.com/releases/a.dmg").unwrap();
        assert!(validate_redirect_target(&evil_host, "viberemote.example.com", Some(443)).is_err());

        let other_port = Url::parse("https://viberemote.example.com:8443/releases/a.dmg").unwrap();
        assert!(
            validate_redirect_target(&other_port, "viberemote.example.com", Some(443)).is_err()
        );

        let with_creds = Url::parse("https://u:p@viberemote.example.com/releases/a.dmg").unwrap();
        assert!(
            validate_redirect_target(&with_creds, "viberemote.example.com", Some(443)).is_err()
        );
    }

    #[test]
    fn macos_version_parsing_and_comparison() {
        assert_eq!(parse_macos_version("macOS 12.3+"), Some((12, 3, 0)));
        assert_eq!(parse_macos_version("15.4.1"), Some((15, 4, 1)));
        assert_eq!(parse_macos_version("macOS 14"), Some((14, 0, 0)));
        assert_eq!(parse_macos_version("invalid"), None);

        assert_eq!(is_macos_version_supported("15.4.1", "macOS 12.3+"), Some(true));
        assert_eq!(is_macos_version_supported("12.3", "macOS 12.3+"), Some(true));
        assert_eq!(is_macos_version_supported("12.2.9", "macOS 12.3+"), Some(false));
    }

    #[test]
    fn codesign_team_identifier_parsing() {
        let signed = "\
Executable=/Applications/VibeRemote.app/Contents/MacOS/VibeRemote
Identifier=com.viberemote.app
Authority=Developer ID Application: Example Corp (A1B2C3D4E5)
TeamIdentifier=A1B2C3D4E5
";
        assert_eq!(
            parse_codesign_team_identifier(signed),
            Some("A1B2C3D4E5".to_owned())
        );

        let adhoc = "Identifier=com.viberemote.app\nTeamIdentifier=not set\n";
        assert_eq!(parse_codesign_team_identifier(adhoc), None);
        assert_eq!(parse_codesign_team_identifier("Identifier=foo"), None);
    }

    #[test]
    fn install_bundle_path_validation() {
        let home = Path::new("/Users/alice");
        assert!(validate_install_bundle_path(
            Path::new("/Applications/VibeRemote.app"),
            Some(home)
        )
        .is_ok());
        assert!(validate_install_bundle_path(
            Path::new("/Users/alice/Applications/VibeRemote.app"),
            Some(home)
        )
        .is_ok());

        for bad in [
            "/Volumes/VibeRemote/VibeRemote.app",
            "/private/var/folders/xx/yy/T/AppTranslocation/123/d/VibeRemote.app",
            "/Users/alice/Downloads/VibeRemote.app",
            "/Applications/Subdir/VibeRemote.app",
            "/Applications/VibeRemote",
        ] {
            assert!(
                validate_install_bundle_path(Path::new(bad), Some(home)).is_err(),
                "expected {bad} to be rejected"
            );
        }
    }

    #[test]
    fn applescript_user_cancel_detection() {
        assert!(is_applescript_user_canceled("execution error: User canceled. (-128)"));
        assert!(is_applescript_user_canceled("osascript error (-128)"));
        assert!(!is_applescript_user_canceled("Update app TeamIdentifier mismatch"));
    }

    #[test]
    fn daemon_ipc_active_conn_query_respects_stop_service() {
        assert!(should_query_daemon_ipc_for_active_conns(true, 0, true, false));
        assert!(!should_query_daemon_ipc_for_active_conns(true, 0, true, true));
        assert!(!should_query_daemon_ipc_for_active_conns(true, 1, true, false));
        assert!(!should_query_daemon_ipc_for_active_conns(true, 0, false, false));
        assert!(!should_query_daemon_ipc_for_active_conns(false, 0, true, false));
    }

    #[test]
    fn bounded_stream_verifies_sha256_enforces_cap_and_supports_cancel() {
        let payload = vec![0x42u8; 128 * 1024];
        let expected_sha = hex::encode(Sha256::digest(&payload));
        let cancel = AtomicBool::new(false);

        // Happy path
        let mut out = Vec::new();
        let mut progress_calls = 0usize;
        let res = stream_to_writer_bounded(
            &mut Cursor::new(&payload),
            &mut out,
            payload.len() as u64,
            &expected_sha,
            &cancel,
            |_, _| progress_calls += 1,
        );
        assert_eq!(res, Ok(()));
        assert_eq!(out.len(), payload.len());
        assert!(progress_calls >= 1);

        // Exceeds sizeBytes + 1 hard cap
        let oversized = vec![0x42u8; payload.len() + 10];
        let mut out2 = Vec::new();
        let res = stream_to_writer_bounded(
            &mut Cursor::new(&oversized),
            &mut out2,
            payload.len() as u64,
            &expected_sha,
            &cancel,
            |_, _| {},
        );
        assert_eq!(res, Err(StreamDownloadError::SizeExceeded));

        // SHA-256 mismatch
        let mut out3 = Vec::new();
        let res = stream_to_writer_bounded(
            &mut Cursor::new(&payload),
            &mut out3,
            payload.len() as u64,
            &"0".repeat(64),
            &cancel,
            |_, _| {},
        );
        assert_eq!(res, Err(StreamDownloadError::Sha256Mismatch));

        // Immediate cancellation
        let cancel_now = AtomicBool::new(true);
        let mut out4 = Vec::new();
        let res = stream_to_writer_bounded(
            &mut Cursor::new(&payload),
            &mut out4,
            payload.len() as u64,
            &expected_sha,
            &cancel_now,
            |_, _| {},
        );
        assert_eq!(res, Err(StreamDownloadError::Cancelled));
    }

    #[test]
    fn state_machine_dedup_cancel_and_active_connections() {
        let mut state = UpdaterState::new("1.5.13".to_owned(), 81, String::new());
        let t0 = Instant::now();

        // First check spawns; concurrent check deduplicates and upgrades manual flag
        assert!(state.begin_check(false, t0, String::new()));
        assert_eq!(state.snapshot.phase, UpdatePhase::Checking);
        assert!(!state.snapshot.manual);
        assert!(!state.begin_check(true, t0, String::new()));
        assert!(state.snapshot.manual);

        // Simulate check finished with available manifest, then passive check within 10s deduplicates
        state.check_in_flight = false;
        state.latest_manifest = Some(sample_manifest());
        state.snapshot.phase = UpdatePhase::Available;
        assert!(!state.begin_check(false, t0 + Duration::from_secs(3), String::new()));
        // Manual check is allowed even within 10s once previous check completed
        assert!(state.begin_check(true, t0 + Duration::from_secs(3), String::new()));

        // Active download cancellation returns cleanly to Available
        state.check_in_flight = false;
        state.download_in_flight = true;
        state.snapshot.phase = UpdatePhase::Downloading;
        state.snapshot.downloaded_bytes = 1024;
        assert!(state.cancel_active_download());
        assert!(state.cancel_download.load(Ordering::Acquire));
        state.finish_download_cancelled();
        assert_eq!(state.snapshot.phase, UpdatePhase::Available);
        assert_eq!(state.snapshot.downloaded_bytes, 0);

        // Active connections block install until forceDisconnect
        state.mark_active_connections_blocking(2);
        assert_eq!(state.snapshot.phase, UpdatePhase::ReadyToInstall);
        assert_eq!(state.snapshot.active_connection_count, 2);
        assert_eq!(state.snapshot.error_code, ERROR_ACTIVE_CONNECTIONS);

        // Verify exact JSON schema keys including minMacOS
        let v: serde_json::Value = serde_json::from_str(&state.snapshot.to_json()).unwrap();
        assert_eq!(v["name"], "vibe-update-state");
        assert_eq!(v["phase"], "ready_to_install");
        assert!(v.get("minMacOS").is_some());
        assert!(v.get("minMacOs").is_none());
        assert_eq!(v["activeConnectionCount"], 2);
        assert_eq!(v["errorCode"], "ACTIVE_CONNECTIONS");
    }

    #[test]
    fn codesign_requirement_builder_enforces_strict_allowlists() {
        let req = build_developer_id_codesign_requirement("com.viberemote.app-1_0", "A1B2C3D4E5")
            .expect("valid bundle_id and team_id should build requirement");
        assert_eq!(
            req,
            r#"=anchor apple generic and identifier "com.viberemote.app-1_0" and certificate 1[field.1.2.840.113635.100.6.2.6] /* exists */ and certificate leaf[field.1.2.840.113635.100.6.1.13] /* exists */ and certificate leaf[subject.OU] = "A1B2C3D4E5""#
        );

        for bad_bundle in ["", "com.bad\"quote", "com.bad space", "com.bad;cmd", "com.bad$x"] {
            assert!(!is_valid_bundle_identifier(bad_bundle));
            assert!(build_developer_id_codesign_requirement(bad_bundle, "A1B2C3D4E5").is_none());
        }
        for bad_team in ["", "not set", "A1B2-C3D4", "A1B2\"C3", "A1B2.C3"] {
            assert!(!is_valid_team_identifier(bad_team));
            assert!(
                build_developer_id_codesign_requirement("com.viberemote.app", bad_team).is_none()
            );
        }
    }

    #[test]
    fn bounded_stream_handles_interrupted_and_cancel_on_io_error() {
        struct InterruptedOnceReader {
            interrupted: bool,
            inner: Cursor<Vec<u8>>,
        }
        impl Read for InterruptedOnceReader {
            fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
                if !self.interrupted {
                    self.interrupted = true;
                    return Err(std::io::Error::new(
                        std::io::ErrorKind::Interrupted,
                        "EINTR",
                    ));
                }
                self.inner.read(buf)
            }
        }

        let payload = b"hello-viberemote".to_vec();
        let expected_sha = hex::encode(Sha256::digest(&payload));

        // Interrupted without cancel retries cleanly
        let cancel_false = AtomicBool::new(false);
        let mut reader = InterruptedOnceReader {
            interrupted: false,
            inner: Cursor::new(payload.clone()),
        };
        let mut out = Vec::new();
        assert_eq!(
            stream_to_writer_bounded(
                &mut reader,
                &mut out,
                payload.len() as u64,
                &expected_sha,
                &cancel_false,
                |_, _| {},
            ),
            Ok(())
        );
        assert_eq!(out, payload);

        // TimedOut / Interrupted when cancel flips during read returns Cancelled (not Io)
        struct CancelDuringErrorReader<'a> {
            cancel: &'a AtomicBool,
            kind: std::io::ErrorKind,
        }
        impl Read for CancelDuringErrorReader<'_> {
            fn read(&mut self, _buf: &mut [u8]) -> std::io::Result<usize> {
                self.cancel.store(true, Ordering::Release);
                Err(std::io::Error::new(self.kind, "simulated read error"))
            }
        }

        for kind in [std::io::ErrorKind::Interrupted, std::io::ErrorKind::TimedOut] {
            let cancel = AtomicBool::new(false);
            let mut r = CancelDuringErrorReader {
                cancel: &cancel,
                kind,
            };
            let mut sink = Vec::new();
            assert_eq!(
                stream_to_writer_bounded(
                    &mut r,
                    &mut sink,
                    payload.len() as u64,
                    &expected_sha,
                    &cancel,
                    |_, _| {},
                ),
                Err(StreamDownloadError::Cancelled)
            );
        }
    }

    #[test]
    fn stale_check_completion_never_clobbers_downloading_or_installing() {
        let manifest = sample_manifest();
        for is_installing in [false, true] {
            let mut state = UpdaterState::new("1.5.13".to_owned(), 81, String::new());
            state.check_in_flight = true;
            state.latest_manifest = Some(manifest.clone());
            #[cfg(target_os = "macos")]
            {
                state.cached_dmg_path = Some(std::path::PathBuf::from("/tmp/cached.dmg"));
            }
            if is_installing {
                state.install_in_flight = true;
                state.snapshot.phase = UpdatePhase::Installing;
            } else {
                state.download_in_flight = true;
                state.snapshot.phase = UpdatePhase::Downloading;
                state.snapshot.downloaded_bytes = 4096;
            }
            let expected_phase = state.snapshot.phase;

            assert!(!state.finish_check_cancelled_or_error(ERROR_NETWORK, "err"));
            assert!(!state.check_in_flight);
            assert_eq!(state.snapshot.phase, expected_phase);
            assert!(state.snapshot.error_code.is_empty());

            state.check_in_flight = true;
            assert!(!state.finish_check_up_to_date(&manifest));
            assert!(!state.check_in_flight);
            assert_eq!(state.snapshot.phase, expected_phase);
            assert!(state.latest_manifest.is_some());

            state.check_in_flight = true;
            assert!(!state.finish_check_unsupported_macos(&manifest));
            assert!(!state.check_in_flight);
            assert_eq!(state.snapshot.phase, expected_phase);
            assert!(state.snapshot.error_code.is_empty());

            state.check_in_flight = true;
            assert!(!state.finish_check_available(manifest.clone(), None, 0));
            assert!(!state.check_in_flight);
            assert_eq!(state.snapshot.phase, expected_phase);
            #[cfg(target_os = "macos")]
            assert_eq!(
                state.cached_dmg_path.as_deref(),
                Some(Path::new("/tmp/cached.dmg"))
            );
        }
    }

    #[test]
    fn manifest_etag_cache_roundtrip_and_invalidation() {
        let manifest = sample_manifest();
        let mut state = UpdaterState::new("1.5.13".to_owned(), 81, String::new());
        assert!(state.cached_manifest_etag().is_none());

        state.update_manifest_etag(Some("  \"etag-v14\"  ".to_owned()), manifest.clone());
        let (etag, cached) = state
            .cached_manifest_etag()
            .expect("valid etag and manifest should be cached");
        assert_eq!(etag, "\"etag-v14\"");
        assert_eq!(cached.version, manifest.version);

        // Blank or oversized ETag clears cache safely
        state.update_manifest_etag(Some("   ".to_owned()), manifest.clone());
        assert!(state.cached_manifest_etag().is_none());

        state.update_manifest_etag(Some("a".repeat(300)), manifest.clone());
        assert!(state.cached_manifest_etag().is_none());

        state.update_manifest_etag(Some("\"etag-v15\"".to_owned()), manifest.clone());
        assert!(state.cached_manifest_etag().is_some());
        state.update_manifest_etag(None, manifest);
        assert!(state.cached_manifest_etag().is_none());
    }
}

use base::{
    config::keys,
    message_proto::{
        kvm_control, message, misc, KvmControl, KvmDragCancel, KvmDragChunk, KvmDragFileMeta,
        KvmDragStart, KvmEdge, Message, Misc,
    },
};
use hbb_common::{
    config::{Config, LocalConfig},
    log,
};
use serde::{Deserialize, Serialize};
use std::{
    collections::{HashMap, HashSet},
    fs::{self, File, OpenOptions},
    io::{self, Read, Write},
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Condvar, Mutex,
    },
    time::{Duration, Instant, SystemTime},
};

#[cfg(unix)]
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt};

pub const MAX_DRAG_TOP_LEVEL_ITEMS: usize = 64;
pub const MAX_DRAG_TOTAL_FILES: usize = 200;
pub const MAX_DRAG_DIR_DEPTH: usize = 16;
pub const EAGER_TRANSFER_LIMIT_BYTES: u64 = 50 * 1024 * 1024;
pub const MAX_PROMISE_TOTAL_BYTES: u64 = 2 * 1024 * 1024 * 1024;
pub const DRAG_CHUNK_SIZE: usize = 64 * 1024;
pub const MAX_INCOMING_CHUNK_BYTES: usize = 256 * 1024;
pub const MAX_INFLIGHT_DRAG_CHUNKS: usize = 16;
pub const DROP_RETENTION_DURATION: Duration = Duration::from_secs(600);

const MAX_RELATIVE_PATH_BYTES: usize = 512;
const MAX_PATH_SEGMENT_BYTES: usize = 255;
const MIN_DRAG_ID_LEN: usize = 8;
const MAX_DRAG_ID_LEN: usize = 64;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct KvmDragProgressJson {
    pub drag_id: String,
    pub direction: String,
    pub phase: String,
    pub file_count: u32,
    pub primary_file_name: String,
    pub bytes_transferred: u64,
    pub total_bytes: u64,
    pub speed_bps: u64,
    pub eager_transfer: bool,
    pub error_code: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DragError {
    TooManyFiles,
    SizeExceeded,
    FolderTooLarge,
    SymlinkRejected,
    PermissionDenied,
    Cancelled,
    Failed(String),
}

impl DragError {
    pub fn error_code(&self) -> &'static str {
        match self {
            DragError::TooManyFiles => "drag_too_many_files",
            DragError::SizeExceeded => "drag_size_exceeded",
            DragError::FolderTooLarge => "drag_folder_too_large",
            DragError::SymlinkRejected => "drag_symlink_rejected",
            DragError::PermissionDenied => "drag_permission_denied",
            DragError::Cancelled => "drag_cancelled",
            DragError::Failed(_) => "drag_failed",
        }
    }
}

impl std::fmt::Display for DragError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(self.error_code())
    }
}

impl std::error::Error for DragError {}

fn map_io_error(err: &io::Error) -> DragError {
    match err.kind() {
        io::ErrorKind::PermissionDenied => DragError::PermissionDenied,
        _ => {
            #[cfg(unix)]
            if err.raw_os_error() == Some(hbb_common::libc::ELOOP) {
                return DragError::SymlinkRejected;
            }
            DragError::Failed("io_error".to_owned())
        }
    }
}

pub fn is_drag_drop_enabled_in_config() -> bool {
    let local = LocalConfig::get_option(keys::OPTION_VIBE_KVM_DRAG_DROP);
    if !local.trim().is_empty() {
        return local.trim() != "N";
    }
    let global = Config::get_option(keys::OPTION_VIBE_KVM_DRAG_DROP);
    global.trim() != "N"
}

pub fn validate_drag_id(drag_id: &str) -> Result<(), DragError> {
    let bytes = drag_id.as_bytes();
    if bytes.len() < MIN_DRAG_ID_LEN || bytes.len() > MAX_DRAG_ID_LEN {
        return Err(DragError::Failed("invalid_drag_id".to_owned()));
    }
    if !bytes
        .iter()
        .all(|&b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
    {
        return Err(DragError::Failed("invalid_drag_id".to_owned()));
    }
    Ok(())
}

pub fn sanitize_relative_path(raw: &str) -> Result<Vec<String>, DragError> {
    if raw.is_empty() || raw.len() > MAX_RELATIVE_PATH_BYTES {
        return Err(DragError::Failed("invalid_path_length".to_owned()));
    }
    if raw.starts_with('/') || raw.ends_with('/') {
        return Err(DragError::Failed("invalid_path_slashes".to_owned()));
    }
    for b in raw.bytes() {
        if b == b'\\' || b < 0x20 || b == 0x7F {
            return Err(DragError::Failed("invalid_path_char".to_owned()));
        }
    }

    let mut segments = Vec::new();
    for seg in raw.split('/') {
        if seg.is_empty() || seg == "." || seg == ".." || seg.len() > MAX_PATH_SEGMENT_BYTES {
            return Err(DragError::Failed("invalid_path_segment".to_owned()));
        }
        segments.push(seg.to_owned());
    }
    if segments.is_empty() || segments.len() > MAX_DRAG_DIR_DEPTH {
        return Err(DragError::Failed("invalid_path_depth".to_owned()));
    }
    Ok(segments)
}

fn sanitize_single_component(raw: &str) -> Result<String, DragError> {
    let segs = sanitize_relative_path(raw)?;
    if segs.len() != 1 {
        return Err(DragError::Failed("invalid_basename".to_owned()));
    }
    Ok(segs.into_iter().next().unwrap_or_default())
}

pub fn default_drop_cache_root() -> PathBuf {
    #[cfg(target_os = "macos")]
    {
        if let Ok(home) = std::env::var("HOME") {
            let trimmed = home.trim();
            if !trimmed.is_empty() {
                return PathBuf::from(trimmed)
                    .join("Library")
                    .join("Caches")
                    .join("VibeRemote")
                    .join("KvmDrop");
            }
        }
    }
    std::env::temp_dir().join("VibeRemote").join("KvmDrop")
}

fn verify_not_symlink_if_exists(path: &Path) -> Result<Option<fs::Metadata>, DragError> {
    match fs::symlink_metadata(path) {
        Ok(meta) => {
            if meta.file_type().is_symlink() {
                return Err(DragError::SymlinkRejected);
            }
            Ok(Some(meta))
        }
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(map_io_error(&e)),
    }
}

fn create_dir_0700(path: &Path) -> Result<(), DragError> {
    #[cfg(unix)]
    {
        let mut builder = fs::DirBuilder::new();
        builder.mode(0o700);
        builder.create(path).map_err(|e| map_io_error(&e))
    }
    #[cfg(not(unix))]
    {
        fs::create_dir(path).map_err(|e| map_io_error(&e))
    }
}

fn ensure_dir_0700_no_symlink(path: &Path) -> Result<(), DragError> {
    if let Some(meta) = verify_not_symlink_if_exists(path)? {
        if !meta.is_dir() {
            return Err(DragError::Failed("expected_directory".to_owned()));
        }
        #[cfg(unix)]
        {
            let _ = fs::set_permissions(path, fs::Permissions::from_mode(0o700));
        }
        return Ok(());
    }
    create_dir_0700(path)?;
    match verify_not_symlink_if_exists(path)? {
        Some(meta) if meta.is_dir() => Ok(()),
        _ => Err(DragError::Failed("dir_create_verify_failed".to_owned())),
    }
}

/// Ensures `cache_root` exists with `0700` permissions on Unix and verifies `cache_root`
/// (and its parent if named `VibeRemote`) is not a symlink.
pub fn ensure_drop_cache_root(cache_root: &Path) -> Result<(), DragError> {
    if let Some(parent) = cache_root.parent() {
        if parent
            .file_name()
            .and_then(|n| n.to_str())
            .is_some_and(|n| n == "VibeRemote")
        {
            if let Some(grandparent) = parent.parent() {
                if !grandparent.exists() {
                    fs::create_dir_all(grandparent).map_err(|e| map_io_error(&e))?;
                }
            }
            ensure_dir_0700_no_symlink(parent)?;
        } else if !parent.exists() {
            fs::create_dir_all(parent).map_err(|e| map_io_error(&e))?;
        }
    }
    ensure_dir_0700_no_symlink(cache_root)
}

fn ensure_relative_dirs_no_symlink(root_dir: &Path, segments: &[String]) -> Result<PathBuf, DragError> {
    verify_not_symlink_if_exists(root_dir)?
        .filter(|m| m.is_dir())
        .ok_or_else(|| DragError::Failed("missing_drop_root".to_owned()))?;
    let mut current = root_dir.to_path_buf();
    for seg in segments {
        current.push(seg);
        ensure_dir_0700_no_symlink(&current)?;
    }
    Ok(current)
}

fn verify_relative_ancestors_no_symlink(root_dir: &Path, segments: &[String]) -> Result<(), DragError> {
    verify_not_symlink_if_exists(root_dir)?
        .filter(|m| m.is_dir())
        .ok_or_else(|| DragError::Failed("missing_drop_root".to_owned()))?;
    let mut current = root_dir.to_path_buf();
    for seg in segments {
        current.push(seg);
        match verify_not_symlink_if_exists(&current)? {
            Some(meta) if meta.is_dir() => {}
            Some(_) => return Err(DragError::Failed("ancestor_not_dir".to_owned())),
            None => return Err(DragError::Failed("ancestor_missing".to_owned())),
        }
    }
    Ok(())
}

fn remove_dir_all_no_symlink(dir: &Path) {
    let Ok(meta) = fs::symlink_metadata(dir) else {
        return;
    };
    if meta.file_type().is_symlink() || !meta.is_dir() {
        return;
    }
    let Ok(entries) = fs::read_dir(dir) else {
        let _ = fs::remove_dir(dir);
        return;
    };
    for entry in entries.flatten() {
        let child = entry.path();
        let Ok(cmeta) = fs::symlink_metadata(&child) else {
            continue;
        };
        if cmeta.file_type().is_symlink() || cmeta.is_file() {
            let _ = fs::remove_file(&child);
        } else if cmeta.is_dir() {
            remove_dir_all_no_symlink(&child);
        }
    }
    let _ = fs::remove_dir(dir);
}

#[derive(Debug, Clone)]
pub struct OutgoingDragEntry {
    pub file_index: u32,
    pub source_path: PathBuf,
    pub relative_name: String,
    pub size_bytes: u64,
    pub is_dir: bool,
}

#[derive(Debug, Clone)]
pub struct OutgoingDragPlan {
    pub drag_id: String,
    pub entries: Vec<OutgoingDragEntry>,
    pub top_level_count: u32,
    pub primary_file_name: String,
    pub total_bytes: u64,
    pub eager_transfer: bool,
    pub has_directories: bool,
}

impl OutgoingDragPlan {
    pub fn progress(
        &self,
        phase: &str,
        bytes_transferred: u64,
        speed_bps: u64,
        error_code: Option<&str>,
    ) -> KvmDragProgressJson {
        KvmDragProgressJson {
            drag_id: self.drag_id.clone(),
            direction: "outgoing".to_owned(),
            phase: phase.to_owned(),
            file_count: self.top_level_count,
            primary_file_name: self.primary_file_name.clone(),
            bytes_transferred,
            total_bytes: self.total_bytes,
            speed_bps,
            eager_transfer: self.eager_transfer,
            error_code: error_code.map(str::to_owned),
        }
    }
}

fn disambiguate_top_name(
    raw_name: &str,
    is_dir: bool,
    used: &mut HashSet<String>,
) -> Result<String, DragError> {
    let base = sanitize_single_component(raw_name)?;
    if used.insert(base.clone()) {
        return Ok(base);
    }

    let (stem, ext) = if is_dir {
        (base.as_str(), None)
    } else {
        match base.rsplit_once('.') {
            Some((s, e)) if !s.is_empty() && !e.is_empty() => (s, Some(e)),
            _ => (base.as_str(), None),
        }
    };

    for idx in 2..=1000u32 {
        let candidate = match ext {
            Some(e) => format!("{stem} ({idx}).{e}"),
            None => format!("{stem} ({idx})"),
        };
        if candidate.len() <= MAX_PATH_SEGMENT_BYTES && used.insert(candidate.clone()) {
            return Ok(candidate);
        }
    }
    Err(DragError::Failed("name_disambiguation_failed".to_owned()))
}

struct ScanState {
    entries: Vec<OutgoingDragEntry>,
    total_bytes: u64,
    has_directories: bool,
}

fn walk_source_dir(
    dir_path: &Path,
    rel_prefix: &str,
    depth: usize,
    state: &mut ScanState,
) -> Result<(), DragError> {
    if depth >= MAX_DRAG_DIR_DEPTH {
        return Err(DragError::FolderTooLarge);
    }
    let read_dir = fs::read_dir(dir_path).map_err(|e| map_io_error(&e))?;
    let mut children: Vec<(String, PathBuf)> = Vec::new();
    for entry_res in read_dir {
        let entry = entry_res.map_err(|e| map_io_error(&e))?;
        let name = entry
            .file_name()
            .into_string()
            .map_err(|_| DragError::Failed("non_utf8_filename".to_owned()))?;
        let clean = sanitize_single_component(&name)?;
        children.push((clean, entry.path()));
    }
    children.sort_by(|a, b| a.0.cmp(&b.0));

    for (child_name, child_path) in children {
        let meta = fs::symlink_metadata(&child_path).map_err(|e| map_io_error(&e))?;
        if meta.file_type().is_symlink() {
            return Err(DragError::SymlinkRejected);
        }
        let rel = format!("{rel_prefix}/{child_name}");
        let segs = sanitize_relative_path(&rel)?;
        if segs.len() > MAX_DRAG_DIR_DEPTH {
            return Err(DragError::FolderTooLarge);
        }
        if state.entries.len() >= MAX_DRAG_TOTAL_FILES {
            return Err(DragError::TooManyFiles);
        }

        if meta.is_file() {
            let size = meta.len();
            state.total_bytes = state
                .total_bytes
                .checked_add(size)
                .ok_or(DragError::SizeExceeded)?;
            if state.total_bytes > MAX_PROMISE_TOTAL_BYTES {
                return Err(DragError::SizeExceeded);
            }
            if state.total_bytes > EAGER_TRANSFER_LIMIT_BYTES {
                return Err(DragError::FolderTooLarge);
            }
            let file_index = state.entries.len() as u32;
            state.entries.push(OutgoingDragEntry {
                file_index,
                source_path: child_path,
                relative_name: rel,
                size_bytes: size,
                is_dir: false,
            });
        } else if meta.is_dir() {
            let file_index = state.entries.len() as u32;
            state.entries.push(OutgoingDragEntry {
                file_index,
                source_path: child_path.clone(),
                relative_name: rel.clone(),
                size_bytes: 0,
                is_dir: true,
            });
            walk_source_dir(&child_path, &rel, depth + 1, state)?;
        } else {
            return Err(DragError::Failed("unsupported_file_type".to_owned()));
        }
    }
    Ok(())
}

pub fn scan_source_paths(paths: &[PathBuf]) -> Result<OutgoingDragPlan, DragError> {
    if paths.is_empty() {
        return Err(DragError::Failed("empty_paths".to_owned()));
    }
    if paths.len() > MAX_DRAG_TOP_LEVEL_ITEMS {
        return Err(DragError::TooManyFiles);
    }

    let mut used_top_names = HashSet::new();
    let mut primary_file_name = String::new();
    let mut state = ScanState {
        entries: Vec::new(),
        total_bytes: 0,
        has_directories: false,
    };

    for path in paths {
        let meta = fs::symlink_metadata(path).map_err(|e| map_io_error(&e))?;
        if meta.file_type().is_symlink() {
            return Err(DragError::SymlinkRejected);
        }
        let raw_name = path
            .file_name()
            .and_then(|n| n.to_str())
            .ok_or_else(|| DragError::Failed("invalid_basename".to_owned()))?;

        if state.entries.len() >= MAX_DRAG_TOTAL_FILES {
            return Err(DragError::TooManyFiles);
        }

        if meta.is_file() {
            let clean_top = disambiguate_top_name(raw_name, false, &mut used_top_names)?;
            if primary_file_name.is_empty() {
                primary_file_name = clean_top.clone();
            }
            let size = meta.len();
            state.total_bytes = state
                .total_bytes
                .checked_add(size)
                .ok_or(DragError::SizeExceeded)?;
            if state.total_bytes > MAX_PROMISE_TOTAL_BYTES {
                return Err(DragError::SizeExceeded);
            }
            let file_index = state.entries.len() as u32;
            state.entries.push(OutgoingDragEntry {
                file_index,
                source_path: path.clone(),
                relative_name: clean_top,
                size_bytes: size,
                is_dir: false,
            });
        } else if meta.is_dir() {
            state.has_directories = true;
            let clean_top = disambiguate_top_name(raw_name, true, &mut used_top_names)?;
            if primary_file_name.is_empty() {
                primary_file_name = clean_top.clone();
            }
            let file_index = state.entries.len() as u32;
            state.entries.push(OutgoingDragEntry {
                file_index,
                source_path: path.clone(),
                relative_name: clean_top.clone(),
                size_bytes: 0,
                is_dir: true,
            });
            walk_source_dir(path, &clean_top, 1, &mut state)?;
        } else {
            return Err(DragError::Failed("unsupported_file_type".to_owned()));
        }
    }

    if state.has_directories && state.total_bytes > EAGER_TRANSFER_LIMIT_BYTES {
        return Err(DragError::FolderTooLarge);
    }

    let eager_transfer = state.total_bytes <= EAGER_TRANSFER_LIMIT_BYTES;
    let drag_id = uuid::Uuid::new_v4().to_string();

    Ok(OutgoingDragPlan {
        drag_id,
        entries: state.entries,
        top_level_count: paths.len() as u32,
        primary_file_name,
        total_bytes: state.total_bytes,
        eager_transfer,
        has_directories: state.has_directories,
    })
}

pub fn make_drag_start_msg(
    plan: &OutgoingDragPlan,
    entry_edge: KvmEdge,
    axis_ratio: f32,
) -> Message {
    let files = plan
        .entries
        .iter()
        .map(|e| KvmDragFileMeta {
            file_index: e.file_index,
            sanitized_name: e.relative_name.clone(),
            size_bytes: e.size_bytes,
            is_dir: e.is_dir,
            ..Default::default()
        })
        .collect();
    let start = KvmDragStart {
        drag_id: plan.drag_id.clone(),
        files,
        entry_edge: entry_edge.into(),
        axis_ratio: axis_ratio.clamp(0.0, 1.0),
        eager_transfer: plan.eager_transfer,
        ..Default::default()
    };
    let mut ctrl = KvmControl::new();
    ctrl.union = Some(kvm_control::Union::DragStart(start));
    let mut misc = Misc::new();
    misc.set_kvm_control(ctrl);
    let mut msg = Message::new();
    msg.set_misc(misc);
    msg
}

pub fn make_drag_chunk_msg(
    drag_id: &str,
    file_index: u32,
    offset: u64,
    data: Vec<u8>,
    eof: bool,
) -> Message {
    let chunk = KvmDragChunk {
        drag_id: drag_id.to_owned(),
        file_index,
        offset,
        data: data.into(),
        eof,
        ..Default::default()
    };
    let mut ctrl = KvmControl::new();
    ctrl.union = Some(kvm_control::Union::DragChunk(chunk));
    let mut misc = Misc::new();
    misc.set_kvm_control(ctrl);
    let mut msg = Message::new();
    msg.set_misc(misc);
    msg
}

pub fn make_drag_cancel_msg(drag_id: &str, reason: &str) -> Message {
    let cancel = KvmDragCancel {
        drag_id: drag_id.to_owned(),
        reason: reason.to_owned(),
        ..Default::default()
    };
    let mut ctrl = KvmControl::new();
    ctrl.union = Some(kvm_control::Union::DragCancel(cancel));
    let mut misc = Misc::new();
    misc.set_kvm_control(ctrl);
    let mut msg = Message::new();
    msg.set_misc(misc);
    msg
}

pub fn make_drag_ready_msg(drag_id: &str) -> Message {
    let mut ctrl = KvmControl::new();
    ctrl.union = Some(kvm_control::Union::DragReadyId(drag_id.to_owned()));
    let mut misc = Misc::new();
    misc.set_kvm_control(ctrl);
    let mut msg = Message::new();
    msg.set_misc(misc);
    msg
}

#[derive(Debug, Clone)]
pub struct ChunkApplyResult {
    pub completed_file: Option<(u32, PathBuf)>,
    pub all_completed: Option<Vec<PathBuf>>,
}

struct IncomingFileState {
    path: PathBuf,
    ancestor_segments: Vec<String>,
    declared_size: u64,
    written: u64,
    file: Option<File>,
    completed: bool,
}

#[derive(Debug, Clone, Serialize)]
pub struct PromiseFileMetaJson {
    pub file_index: u32,
    pub name: String,
}

pub struct IncomingDragSession {
    drag_id: String,
    root_dir: PathBuf,
    eager_transfer: bool,
    entry_edge: KvmEdge,
    axis_ratio: f32,
    top_level_paths: Vec<PathBuf>,
    promise_metas: Vec<PromiseFileMetaJson>,
    primary_file_name: String,
    top_level_count: u32,
    total_bytes: u64,
    bytes_received: u64,
    started_at: Instant,
    files: HashMap<u32, IncomingFileState>,
    remaining_files: usize,
    cancelled: bool,
    completed: bool,
}

impl IncomingDragSession {
    pub fn new(cache_root: &Path, start: &KvmDragStart) -> Result<Self, DragError> {
        validate_drag_id(&start.drag_id)?;
        if start.files.is_empty() {
            return Err(DragError::Failed("empty_files".to_owned()));
        }
        if start.files.len() > MAX_DRAG_TOTAL_FILES {
            return Err(DragError::TooManyFiles);
        }

        let mut seen_indices = HashSet::new();
        let mut seen_paths = HashSet::new();
        let mut file_paths = HashSet::new();
        let mut top_level_set = HashSet::new();
        let mut top_level_names = Vec::new();
        let mut parsed: Vec<(&KvmDragFileMeta, Vec<String>, String)> =
            Vec::with_capacity(start.files.len());
        let mut has_dirs = false;
        let mut total_bytes: u64 = 0;

        for meta in &start.files {
            if !seen_indices.insert(meta.file_index) {
                return Err(DragError::Failed("duplicate_file_index".to_owned()));
            }
            let segs = sanitize_relative_path(&meta.sanitized_name)?;
            let rel = segs.join("/");
            if !seen_paths.insert(rel.clone()) {
                return Err(DragError::Failed("duplicate_path".to_owned()));
            }
            if meta.is_dir {
                has_dirs = true;
                if meta.size_bytes != 0 {
                    return Err(DragError::Failed("dir_nonzero_size".to_owned()));
                }
            } else {
                file_paths.insert(rel.clone());
                total_bytes = total_bytes
                    .checked_add(meta.size_bytes)
                    .ok_or(DragError::SizeExceeded)?;
            }
            if top_level_set.insert(segs[0].clone()) {
                top_level_names.push(segs[0].clone());
            }
            parsed.push((meta, segs, rel));
        }

        if top_level_names.len() > MAX_DRAG_TOP_LEVEL_ITEMS {
            return Err(DragError::TooManyFiles);
        }

        // Prevent any file from colliding with a directory prefix of another entry.
        for (_, segs, _) in &parsed {
            if segs.len() > 1 {
                let mut prefix = String::new();
                for (i, seg) in segs[..segs.len() - 1].iter().enumerate() {
                    if i > 0 {
                        prefix.push('/');
                    }
                    prefix.push_str(seg);
                    if file_paths.contains(&prefix) {
                        return Err(DragError::Failed("file_dir_collision".to_owned()));
                    }
                }
            }
        }

        if has_dirs && total_bytes > EAGER_TRANSFER_LIMIT_BYTES {
            return Err(DragError::FolderTooLarge);
        }
        if start.eager_transfer {
            if total_bytes > EAGER_TRANSFER_LIMIT_BYTES {
                return Err(DragError::SizeExceeded);
            }
        } else {
            if has_dirs {
                return Err(DragError::FolderTooLarge);
            }
            if total_bytes > MAX_PROMISE_TOTAL_BYTES {
                return Err(DragError::SizeExceeded);
            }
        }

        ensure_drop_cache_root(cache_root)?;
        let root_dir = cache_root.join(&start.drag_id);
        if let Some(meta) = verify_not_symlink_if_exists(&root_dir)? {
            if !meta.is_dir() {
                return Err(DragError::Failed("drop_id_not_dir".to_owned()));
            }
            remove_dir_all_no_symlink(&root_dir);
        }
        ensure_dir_0700_no_symlink(&root_dir)?;

        let mut files = HashMap::new();
        let mut promise_metas = Vec::new();
        for (meta, segs, _) in &parsed {
            if meta.is_dir {
                ensure_relative_dirs_no_symlink(&root_dir, segs)?;
            } else {
                let parent_segs = &segs[..segs.len() - 1];
                let parent_dir = if parent_segs.is_empty() {
                    root_dir.clone()
                } else {
                    ensure_relative_dirs_no_symlink(&root_dir, parent_segs)?
                };
                let full_path = parent_dir.join(&segs[segs.len() - 1]);
                files.insert(
                    meta.file_index,
                    IncomingFileState {
                        path: full_path,
                        ancestor_segments: parent_segs.to_vec(),
                        declared_size: meta.size_bytes,
                        written: 0,
                        file: None,
                        completed: false,
                    },
                );
                promise_metas.push(PromiseFileMetaJson {
                    file_index: meta.file_index,
                    name: segs[segs.len() - 1].clone(),
                });
            }
        }

        let top_level_paths = top_level_names
            .iter()
            .map(|name| root_dir.join(name))
            .collect();
        let primary_file_name = top_level_names.first().cloned().unwrap_or_default();
        let remaining_files = files.len();
        let completed = remaining_files == 0;

        Ok(Self {
            drag_id: start.drag_id.clone(),
            root_dir,
            eager_transfer: start.eager_transfer,
            entry_edge: start
                .entry_edge
                .enum_value()
                .unwrap_or(KvmEdge::KVM_EDGE_UNSPECIFIED),
            axis_ratio: start.axis_ratio.clamp(0.0, 1.0),
            top_level_paths,
            promise_metas,
            primary_file_name,
            top_level_count: top_level_names.len() as u32,
            total_bytes,
            bytes_received: 0,
            started_at: Instant::now(),
            files,
            remaining_files,
            cancelled: false,
            completed,
        })
    }

    pub fn drag_id(&self) -> &str {
        &self.drag_id
    }

    pub fn root_dir(&self) -> &Path {
        &self.root_dir
    }

    pub fn eager_transfer(&self) -> bool {
        self.eager_transfer
    }

    pub fn entry_edge(&self) -> KvmEdge {
        self.entry_edge
    }

    pub fn axis_ratio(&self) -> f32 {
        self.axis_ratio
    }

    pub fn top_level_paths(&self) -> &[PathBuf] {
        &self.top_level_paths
    }

    pub fn promise_metas_json(&self) -> String {
        serde_json::to_string(&self.promise_metas).unwrap_or_else(|_| "[]".to_owned())
    }

    pub fn is_completed(&self) -> bool {
        self.completed
    }

    pub fn file_indices(&self) -> Vec<u32> {
        self.files.keys().copied().collect()
    }

    pub fn apply_chunk(&mut self, chunk: &KvmDragChunk) -> Result<ChunkApplyResult, DragError> {
        if self.cancelled {
            return Err(DragError::Cancelled);
        }
        if chunk.drag_id != self.drag_id {
            return Err(DragError::Failed("drag_id_mismatch".to_owned()));
        }
        if chunk.data.len() > MAX_INCOMING_CHUNK_BYTES {
            return Err(DragError::SizeExceeded);
        }

        let root_dir = self.root_dir.clone();
        let state = self
            .files
            .get_mut(&chunk.file_index)
            .ok_or_else(|| DragError::Failed("unknown_file_index".to_owned()))?;

        if state.completed {
            return Err(DragError::Failed("file_already_completed".to_owned()));
        }
        if chunk.offset != state.written {
            return Err(DragError::Failed("out_of_order_offset".to_owned()));
        }

        let new_written = state
            .written
            .checked_add(chunk.data.len() as u64)
            .ok_or(DragError::SizeExceeded)?;
        if new_written > state.declared_size {
            return Err(DragError::SizeExceeded);
        }

        if state.file.is_none() {
            verify_relative_ancestors_no_symlink(&root_dir, &state.ancestor_segments)?;
            if verify_not_symlink_if_exists(&state.path)?.is_some() {
                return Err(DragError::Failed("file_already_exists".to_owned()));
            }
            let mut opts = OpenOptions::new();
            opts.write(true).create_new(true);
            #[cfg(unix)]
            {
                opts.custom_flags(hbb_common::libc::O_NOFOLLOW).mode(0o600);
            }
            let file = opts.open(&state.path).map_err(|e| map_io_error(&e))?;
            state.file = Some(file);
        }

        if !chunk.data.is_empty() {
            if let Some(ref mut file) = state.file {
                file.write_all(&chunk.data).map_err(|e| map_io_error(&e))?;
            }
        }
        state.written = new_written;
        self.bytes_received = self.bytes_received.saturating_add(chunk.data.len() as u64);

        let mut completed_file = None;
        let mut all_completed = None;
        if chunk.eof {
            if state.written != state.declared_size {
                return Err(DragError::Failed("truncated_file".to_owned()));
            }
            if let Some(mut file) = state.file.take() {
                file.flush().map_err(|e| map_io_error(&e))?;
            }
            state.completed = true;
            completed_file = Some((chunk.file_index, state.path.clone()));
            self.remaining_files = self.remaining_files.saturating_sub(1);
            if self.remaining_files == 0 {
                self.completed = true;
                all_completed = Some(self.top_level_paths.clone());
            }
        }

        Ok(ChunkApplyResult {
            completed_file,
            all_completed,
        })
    }

    pub fn progress(&self, phase: &str, error_code: Option<&str>) -> KvmDragProgressJson {
        let elapsed = self.started_at.elapsed();
        let speed_bps = if elapsed >= Duration::from_millis(50) && self.bytes_received > 0 {
            (self.bytes_received as f64 / elapsed.as_secs_f64()) as u64
        } else {
            0
        };
        KvmDragProgressJson {
            drag_id: self.drag_id.clone(),
            direction: "incoming".to_owned(),
            phase: phase.to_owned(),
            file_count: self.top_level_count,
            primary_file_name: self.primary_file_name.clone(),
            bytes_transferred: self.bytes_received,
            total_bytes: self.total_bytes,
            speed_bps,
            eager_transfer: self.eager_transfer,
            error_code: error_code.map(str::to_owned),
        }
    }

    fn close_open_files(&mut self) {
        for state in self.files.values_mut() {
            state.file = None;
        }
    }

    pub fn cancel_and_cleanup(&mut self) {
        self.cancelled = true;
        self.close_open_files();
        remove_dir_all_no_symlink(&self.root_dir);
    }

    pub fn finish_and_schedule_cleanup(&mut self, delivered: bool) {
        self.close_open_files();
        if !delivered {
            remove_dir_all_no_symlink(&self.root_dir);
            return;
        }
        let dir = self.root_dir.clone();
        let _ = std::thread::Builder::new()
            .name("vibe-kvm-drop-gc".to_owned())
            .spawn(move || {
                std::thread::sleep(DROP_RETENTION_DURATION);
                remove_dir_all_no_symlink(&dir);
            });
    }
}

pub fn sweep_expired_drop_dirs(root: &Path, max_age: Duration, now: SystemTime) -> usize {
    let Ok(root_meta) = fs::symlink_metadata(root) else {
        return 0;
    };
    if root_meta.file_type().is_symlink() || !root_meta.is_dir() {
        return 0;
    }
    let Ok(entries) = fs::read_dir(root) else {
        return 0;
    };
    let mut removed = 0usize;
    for entry in entries.flatten() {
        let path = entry.path();
        let Ok(meta) = fs::symlink_metadata(&path) else {
            continue;
        };
        if meta.file_type().is_symlink() || !meta.is_dir() {
            continue;
        }
        let Ok(modified) = meta.modified() else {
            continue;
        };
        let expired = match now.duration_since(modified) {
            Ok(age) => age >= max_age,
            Err(_) => false,
        };
        if expired {
            remove_dir_all_no_symlink(&path);
            removed += 1;
        }
    }
    removed
}

struct DragTxWindowState {
    in_flight: usize,
    closed: bool,
}

/// Bounded in-flight chunk window providing backpressure over `UnboundedSender` queues so
/// outgoing drag streaming caps RAM usage (`MAX_INFLIGHT_DRAG_CHUNKS * 64 KiB = 1 MiB`),
/// prevents Relay head-of-line heartbeat starvation, and wakes up immediately on cancel.
pub struct DragTxWindow {
    max_inflight: usize,
    state: Mutex<DragTxWindowState>,
    cvar: Condvar,
}

impl DragTxWindow {
    fn new(max_inflight: usize) -> Self {
        Self {
            max_inflight: max_inflight.max(1),
            state: Mutex::new(DragTxWindowState {
                in_flight: 0,
                closed: false,
            }),
            cvar: Condvar::new(),
        }
    }

    pub fn acquire(&self, cancel_flag: &AtomicBool) -> Result<(), DragError> {
        let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
        loop {
            if cancel_flag.load(Ordering::Acquire) {
                return Err(DragError::Cancelled);
            }
            if guard.closed {
                return Err(DragError::Failed("send_closed".to_owned()));
            }
            if guard.in_flight < self.max_inflight {
                guard.in_flight += 1;
                return Ok(());
            }
            let (next_guard, _) = self
                .cvar
                .wait_timeout(guard, Duration::from_millis(20))
                .unwrap_or_else(|e| e.into_inner());
            guard = next_guard;
        }
    }

    pub fn wait_drained(&self, cancel_flag: &AtomicBool) -> Result<(), DragError> {
        let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
        loop {
            if cancel_flag.load(Ordering::Acquire) {
                return Err(DragError::Cancelled);
            }
            if guard.in_flight == 0 {
                return Ok(());
            }
            if guard.closed {
                return Err(DragError::Failed("send_closed".to_owned()));
            }
            let (next_guard, _) = self
                .cvar
                .wait_timeout(guard, Duration::from_millis(20))
                .unwrap_or_else(|e| e.into_inner());
            guard = next_guard;
        }
    }

    pub fn release(&self) {
        let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
        guard.in_flight = guard.in_flight.saturating_sub(1);
        self.cvar.notify_all();
    }

    pub fn close(&self) {
        let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
        guard.closed = true;
        self.cvar.notify_all();
    }
}

pub struct DragTxWindowGuard {
    drag_id: String,
    window: Arc<DragTxWindow>,
}

impl Drop for DragTxWindowGuard {
    fn drop(&mut self) {
        self.window.close();
        let mut map = DRAG_TX_WINDOWS.lock().unwrap_or_else(|e| e.into_inner());
        if map
            .get(&self.drag_id)
            .is_some_and(|w| Arc::ptr_eq(w, &self.window))
        {
            map.remove(&self.drag_id);
        }
    }
}

lazy_static::lazy_static! {
    static ref DRAG_TX_WINDOWS: Mutex<HashMap<String, Arc<DragTxWindow>>> =
        Mutex::new(HashMap::new());
}

pub fn register_drag_tx_window(
    drag_id: &str,
    max_inflight: usize,
) -> (Arc<DragTxWindow>, DragTxWindowGuard) {
    let window = Arc::new(DragTxWindow::new(max_inflight));
    let old = {
        let mut map = DRAG_TX_WINDOWS.lock().unwrap_or_else(|e| e.into_inner());
        map.insert(drag_id.to_owned(), window.clone())
    };
    if let Some(prev) = old {
        prev.close();
    }
    let guard = DragTxWindowGuard {
        drag_id: drag_id.to_owned(),
        window: window.clone(),
    };
    (window, guard)
}

pub fn notify_drag_tx_cancelled(drag_id: &str) {
    let win = {
        let map = DRAG_TX_WINDOWS.lock().unwrap_or_else(|e| e.into_inner());
        map.get(drag_id).cloned()
    };
    if let Some(w) = win {
        w.close();
    }
}

#[inline]
pub fn notify_drag_chunk_written(msg: &Message, ok: bool) {
    let Some(message::Union::Misc(ref misc)) = msg.union else {
        return;
    };
    let Some(misc::Union::KvmControl(ref ctrl)) = misc.union else {
        return;
    };
    let Some(kvm_control::Union::DragChunk(ref chunk)) = ctrl.union else {
        return;
    };
    let win = {
        let map = DRAG_TX_WINDOWS.lock().unwrap_or_else(|e| e.into_inner());
        map.get(&chunk.drag_id).cloned()
    };
    if let Some(w) = win {
        if ok {
            w.release();
        } else {
            w.close();
        }
    }
}

pub fn stream_outgoing_plan<F, P>(
    plan: &OutgoingDragPlan,
    cancel_flag: &Arc<AtomicBool>,
    send_msg: F,
    on_progress: P,
) -> Result<(), DragError>
where
    F: FnMut(Message) -> bool,
    P: FnMut(KvmDragProgressJson),
{
    stream_outgoing_plan_with_window(plan, cancel_flag, None, send_msg, on_progress)
}

pub fn stream_outgoing_plan_with_window<F, P>(
    plan: &OutgoingDragPlan,
    cancel_flag: &Arc<AtomicBool>,
    tx_window: Option<&DragTxWindow>,
    mut send_msg: F,
    mut on_progress: P,
) -> Result<(), DragError>
where
    F: FnMut(Message) -> bool,
    P: FnMut(KvmDragProgressJson),
{
    let started_at = Instant::now();
    let mut bytes_sent: u64 = 0;
    let mut last_progress_at = Instant::now()
        .checked_sub(Duration::from_millis(200))
        .unwrap_or(started_at);
    let mut buf = vec![0u8; DRAG_CHUNK_SIZE];

    for entry in &plan.entries {
        if entry.is_dir {
            continue;
        }
        if cancel_flag.load(Ordering::Acquire) {
            let _ = send_msg(make_drag_cancel_msg(
                &plan.drag_id,
                DragError::Cancelled.error_code(),
            ));
            return Err(DragError::Cancelled);
        }

        let mut opts = OpenOptions::new();
        opts.read(true);
        #[cfg(unix)]
        {
            opts.custom_flags(hbb_common::libc::O_NOFOLLOW);
        }
        let mut file = match opts.open(&entry.source_path) {
            Ok(f) => f,
            Err(e) => {
                let err = map_io_error(&e);
                log::trace!(
                    "KVM drag source open failed drag_id={} file_index={} err={}",
                    plan.drag_id,
                    entry.file_index,
                    err.error_code()
                );
                let _ = send_msg(make_drag_cancel_msg(&plan.drag_id, err.error_code()));
                return Err(err);
            }
        };

        if entry.size_bytes == 0 {
            if let Some(win) = tx_window {
                match win.acquire(cancel_flag) {
                    Ok(()) => {}
                    Err(DragError::Cancelled) => {
                        let _ = send_msg(make_drag_cancel_msg(
                            &plan.drag_id,
                            DragError::Cancelled.error_code(),
                        ));
                        return Err(DragError::Cancelled);
                    }
                    Err(e) => return Err(e),
                }
            }
            if !send_msg(make_drag_chunk_msg(
                &plan.drag_id,
                entry.file_index,
                0,
                Vec::new(),
                true,
            )) {
                if let Some(win) = tx_window {
                    win.release();
                }
                return Err(DragError::Failed("send_failed".to_owned()));
            }
            continue;
        }

        let mut offset: u64 = 0;
        while offset < entry.size_bytes {
            if cancel_flag.load(Ordering::Acquire) {
                let _ = send_msg(make_drag_cancel_msg(
                    &plan.drag_id,
                    DragError::Cancelled.error_code(),
                ));
                return Err(DragError::Cancelled);
            }
            let remaining = (entry.size_bytes - offset) as usize;
            let to_read = remaining.min(buf.len());
            let n = match file.read(&mut buf[..to_read]) {
                Ok(n) => n,
                Err(e) => {
                    let err = map_io_error(&e);
                    let _ = send_msg(make_drag_cancel_msg(&plan.drag_id, err.error_code()));
                    return Err(err);
                }
            };
            if n == 0 {
                let err = DragError::Failed("source_truncated".to_owned());
                let _ = send_msg(make_drag_cancel_msg(&plan.drag_id, err.error_code()));
                return Err(err);
            }
            if let Some(win) = tx_window {
                match win.acquire(cancel_flag) {
                    Ok(()) => {}
                    Err(DragError::Cancelled) => {
                        let _ = send_msg(make_drag_cancel_msg(
                            &plan.drag_id,
                            DragError::Cancelled.error_code(),
                        ));
                        return Err(DragError::Cancelled);
                    }
                    Err(e) => return Err(e),
                }
            }
            let next_offset = offset + n as u64;
            let eof = next_offset >= entry.size_bytes;
            if !send_msg(make_drag_chunk_msg(
                &plan.drag_id,
                entry.file_index,
                offset,
                buf[..n].to_vec(),
                eof,
            )) {
                if let Some(win) = tx_window {
                    win.release();
                }
                return Err(DragError::Failed("send_failed".to_owned()));
            }
            offset = next_offset;
            bytes_sent = bytes_sent.saturating_add(n as u64);

            let now = Instant::now();
            if now.saturating_duration_since(last_progress_at) >= Duration::from_millis(100)
                || bytes_sent >= plan.total_bytes
            {
                last_progress_at = now;
                let elapsed = now.saturating_duration_since(started_at);
                let speed_bps = if elapsed >= Duration::from_millis(50) && bytes_sent > 0 {
                    (bytes_sent as f64 / elapsed.as_secs_f64()) as u64
                } else {
                    0
                };
                on_progress(plan.progress("transferring", bytes_sent, speed_bps, None));
            }
        }
    }

    if let Some(win) = tx_window {
        match win.wait_drained(cancel_flag) {
            Ok(()) => {}
            Err(DragError::Cancelled) => {
                let _ = send_msg(make_drag_cancel_msg(
                    &plan.drag_id,
                    DragError::Cancelled.error_code(),
                ));
                return Err(DragError::Cancelled);
            }
            Err(e) => return Err(e),
        }
    }

    let elapsed = started_at.elapsed();
    let speed_bps = if elapsed >= Duration::from_millis(50) && bytes_sent > 0 {
        (bytes_sent as f64 / elapsed.as_secs_f64()) as u64
    } else {
        0
    };
    let final_phase = if plan.eager_transfer {
        "transferring"
    } else {
        "completed"
    };
    on_progress(plan.progress(final_phase, bytes_sent, speed_bps, None));
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use base::message_proto::{message, misc};
    use sha2::{Digest, Sha256};

    struct TempDirGuard(PathBuf);

    impl TempDirGuard {
        fn new(label: &str) -> Self {
            let dir = std::env::temp_dir().join(format!(
                "vibe_kvm_drag_test_{}_{}",
                label,
                uuid::Uuid::new_v4()
            ));
            fs::create_dir_all(&dir).unwrap();
            Self(dir)
        }

        fn path(&self) -> &Path {
            &self.0
        }
    }

    impl Drop for TempDirGuard {
        fn drop(&mut self) {
            remove_dir_all_no_symlink(&self.0);
        }
    }

    fn sha256_file(path: &Path) -> [u8; 32] {
        let data = fs::read(path).unwrap();
        let mut hasher = Sha256::new();
        hasher.update(&data);
        hasher.finalize().into()
    }

    fn extract_drag_start(msg: &Message) -> KvmDragStart {
        match &msg.union {
            Some(message::Union::Misc(m)) => match &m.union {
                Some(misc::Union::KvmControl(c)) => match &c.union {
                    Some(kvm_control::Union::DragStart(s)) => s.clone(),
                    other => panic!("expected DragStart, got {other:?}"),
                },
                other => panic!("expected KvmControl, got {other:?}"),
            },
            other => panic!("expected Misc, got {other:?}"),
        }
    }

    fn extract_drag_chunk(msg: &Message) -> Option<KvmDragChunk> {
        match &msg.union {
            Some(message::Union::Misc(m)) => match &m.union {
                Some(misc::Union::KvmControl(c)) => match &c.union {
                    Some(kvm_control::Union::DragChunk(ch)) => Some(ch.clone()),
                    _ => None,
                },
                _ => None,
            },
            _ => None,
        }
    }

    #[test]
    fn validate_drag_id_security_cases() {
        assert!(validate_drag_id("12345678").is_ok());
        assert!(validate_drag_id(&uuid::Uuid::new_v4().to_string()).is_ok());
        assert!(validate_drag_id("AbC_09-z").is_ok());
        assert!(validate_drag_id(&"a".repeat(64)).is_ok());

        assert!(validate_drag_id("").is_err());
        assert!(validate_drag_id("1234567").is_err());
        assert!(validate_drag_id(&"a".repeat(65)).is_err());
        assert!(validate_drag_id("../escape1").is_err());
        assert!(validate_drag_id("abc/def123").is_err());
        assert!(validate_drag_id("abc def123").is_err());
        assert!(validate_drag_id("abc\0def123").is_err());
        assert!(validate_drag_id("abc.def123").is_err());
    }

    #[test]
    fn sanitize_relative_path_rejects_all_malicious_inputs() {
        assert_eq!(sanitize_relative_path("hello.txt").unwrap(), vec!["hello.txt"]);
        assert_eq!(
            sanitize_relative_path("dir/sub/file.rs").unwrap(),
            vec!["dir", "sub", "file.rs"]
        );
        assert_eq!(
            sanitize_relative_path("中文/测试 1.pdf").unwrap(),
            vec!["中文", "测试 1.pdf"]
        );

        // Traversal, absolute, trailing slash, backslash, empty segments, NUL, controls
        for bad in [
            "",
            "/",
            "/etc/passwd",
            "foo/",
            "../secret",
            "a/../b",
            "a/..",
            ".",
            "a/./b",
            "a//b",
            r"a\b",
            r"..\secret",
            "foo\0bar",
            "foo\nbar",
            "foo\rbar",
            "foo\tbar",
            "foo\x1fbar",
            "foo\x7fbar",
        ] {
            assert!(
                sanitize_relative_path(bad).is_err(),
                "expected rejection for path: {bad:?}"
            );
        }

        // > 512 bytes
        let over_512 = format!("{}/{}", "a".repeat(250), "b".repeat(263));
        assert!(sanitize_relative_path(&over_512).is_err());

        // Single segment > 255 bytes
        let over_255 = "x".repeat(256);
        assert!(sanitize_relative_path(&over_255).is_err());

        // Depth 16 OK, depth 17 rejected
        let depth_16 = vec!["d"; 16].join("/");
        let depth_17 = vec!["d"; 17].join("/");
        assert_eq!(sanitize_relative_path(&depth_16).unwrap().len(), 16);
        assert!(sanitize_relative_path(&depth_17).is_err());
    }

    #[test]
    fn scan_source_paths_enforces_limits_symlinks_and_disambiguation() {
        let tmp = TempDirGuard::new("scan");

        // 1) Top-level symlink rejected
        #[cfg(unix)]
        {
            let target = tmp.path().join("real.txt");
            fs::write(&target, b"ok").unwrap();
            let link = tmp.path().join("sym.txt");
            std::os::unix::fs::symlink(&target, &link).unwrap();
            assert_eq!(
                scan_source_paths(&[link]).unwrap_err(),
                DragError::SymlinkRejected
            );

            // Nested symlink inside folder rejected
            let folder = tmp.path().join("dir_with_sym");
            fs::create_dir(&folder).unwrap();
            let nested_link = folder.join("inner_sym");
            std::os::unix::fs::symlink(&target, &nested_link).unwrap();
            assert_eq!(
                scan_source_paths(&[folder]).unwrap_err(),
                DragError::SymlinkRejected
            );
        }

        // 2) > 64 top-level items rejected
        let mut many_paths = Vec::new();
        let many_dir = tmp.path().join("many65");
        fs::create_dir(&many_dir).unwrap();
        for i in 0..65 {
            let p = many_dir.join(format!("f{i}.txt"));
            fs::write(&p, b"x").unwrap();
            many_paths.push(p);
        }
        assert_eq!(
            scan_source_paths(&many_paths).unwrap_err(),
            DragError::TooManyFiles
        );

        // 3) > 200 folder entries rejected
        let big_folder = tmp.path().join("folder201");
        fs::create_dir(&big_folder).unwrap();
        for i in 0..201 {
            fs::write(big_folder.join(format!("e{i}.txt")), b"a").unwrap();
        }
        assert_eq!(
            scan_source_paths(&[big_folder]).unwrap_err(),
            DragError::TooManyFiles
        );

        // 4) Folder > 50 MiB rejected (using sparse file)
        let huge_folder = tmp.path().join("huge_folder");
        fs::create_dir(&huge_folder).unwrap();
        let f_in_dir = File::create(huge_folder.join("big.bin")).unwrap();
        f_in_dir.set_len(EAGER_TRANSFER_LIMIT_BYTES + 1).unwrap();
        drop(f_in_dir);
        assert_eq!(
            scan_source_paths(&[huge_folder]).unwrap_err(),
            DragError::FolderTooLarge
        );

        // 5) Single file > 50 MiB => promise mode (eager_transfer = false)
        let promise_file = tmp.path().join("movie.mov");
        let pf = File::create(&promise_file).unwrap();
        pf.set_len(EAGER_TRANSFER_LIMIT_BYTES + 1024).unwrap();
        drop(pf);
        let plan = scan_source_paths(&[promise_file]).unwrap();
        assert!(!plan.eager_transfer);
        assert!(validate_drag_id(&plan.drag_id).is_ok());

        // 6) Single file > 2 GiB rejected
        let giant_file = tmp.path().join("giant.iso");
        let gf = File::create(&giant_file).unwrap();
        gf.set_len(MAX_PROMISE_TOTAL_BYTES + 1).unwrap();
        drop(gf);
        assert_eq!(
            scan_source_paths(&[giant_file]).unwrap_err(),
            DragError::SizeExceeded
        );

        // 7) Colliding top-level basenames disambiguated cleanly
        let d1 = tmp.path().join("sub1");
        let d2 = tmp.path().join("sub2");
        fs::create_dir(&d1).unwrap();
        fs::create_dir(&d2).unwrap();
        let p1 = d1.join("report.pdf");
        let p2 = d2.join("report.pdf");
        fs::write(&p1, b"pdf1").unwrap();
        fs::write(&p2, b"pdf2").unwrap();
        let plan = scan_source_paths(&[p1, p2]).unwrap();
        assert_eq!(plan.entries.len(), 2);
        assert_eq!(plan.entries[0].relative_name, "report.pdf");
        assert_eq!(plan.entries[1].relative_name, "report (2).pdf");
    }

    #[test]
    fn incoming_drag_rejects_bad_headers_chunks_and_receiver_symlinks() {
        let tmp = TempDirGuard::new("incoming_sec");
        let cache_root = tmp.path().join("KvmDrop");

        // Invalid drag_id
        let bad_id = KvmDragStart {
            drag_id: "../bad".to_owned(),
            files: vec![KvmDragFileMeta {
                file_index: 0,
                sanitized_name: "a.txt".to_owned(),
                size_bytes: 1,
                is_dir: false,
                ..Default::default()
            }],
            eager_transfer: true,
            ..Default::default()
        };
        assert!(IncomingDragSession::new(&cache_root, &bad_id).is_err());

        // Duplicate file_index
        let dup_idx = KvmDragStart {
            drag_id: "drag_dup_idx_01".to_owned(),
            files: vec![
                KvmDragFileMeta {
                    file_index: 0,
                    sanitized_name: "a.txt".to_owned(),
                    size_bytes: 1,
                    is_dir: false,
                    ..Default::default()
                },
                KvmDragFileMeta {
                    file_index: 0,
                    sanitized_name: "b.txt".to_owned(),
                    size_bytes: 1,
                    is_dir: false,
                    ..Default::default()
                },
            ],
            eager_transfer: true,
            ..Default::default()
        };
        assert!(IncomingDragSession::new(&cache_root, &dup_idx).is_err());

        // File / dir collision
        let collision = KvmDragStart {
            drag_id: "drag_collision_01".to_owned(),
            files: vec![
                KvmDragFileMeta {
                    file_index: 0,
                    sanitized_name: "foo".to_owned(),
                    size_bytes: 3,
                    is_dir: false,
                    ..Default::default()
                },
                KvmDragFileMeta {
                    file_index: 1,
                    sanitized_name: "foo/bar.txt".to_owned(),
                    size_bytes: 3,
                    is_dir: false,
                    ..Default::default()
                },
            ],
            eager_transfer: true,
            ..Default::default()
        };
        assert!(IncomingDragSession::new(&cache_root, &collision).is_err());

        // Eager > 50 MiB rejected
        let eager_over = KvmDragStart {
            drag_id: "drag_eager_over1".to_owned(),
            files: vec![KvmDragFileMeta {
                file_index: 0,
                sanitized_name: "a.bin".to_owned(),
                size_bytes: EAGER_TRANSFER_LIMIT_BYTES + 1,
                is_dir: false,
                ..Default::default()
            }],
            eager_transfer: true,
            ..Default::default()
        };
        assert_eq!(
            IncomingDragSession::new(&cache_root, &eager_over)
                .err()
                .unwrap(),
            DragError::SizeExceeded
        );

        // Promise > 2 GiB rejected
        let promise_over = KvmDragStart {
            drag_id: "drag_prom_over1".to_owned(),
            files: vec![KvmDragFileMeta {
                file_index: 0,
                sanitized_name: "a.bin".to_owned(),
                size_bytes: MAX_PROMISE_TOTAL_BYTES + 1,
                is_dir: false,
                ..Default::default()
            }],
            eager_transfer: false,
            ..Default::default()
        };
        assert_eq!(
            IncomingDragSession::new(&cache_root, &promise_over)
                .err()
                .unwrap(),
            DragError::SizeExceeded
        );

        // Receiver cache_root symlink rejected
        #[cfg(unix)]
        {
            let real_dir = tmp.path().join("real_target");
            fs::create_dir(&real_dir).unwrap();
            let sym_root = tmp.path().join("sym_drop_root");
            std::os::unix::fs::symlink(&real_dir, &sym_root).unwrap();
            let valid_start = KvmDragStart {
                drag_id: "drag_valid_0001".to_owned(),
                files: vec![KvmDragFileMeta {
                    file_index: 0,
                    sanitized_name: "ok.txt".to_owned(),
                    size_bytes: 2,
                    is_dir: false,
                    ..Default::default()
                }],
                eager_transfer: true,
                ..Default::default()
            };
            assert_eq!(
                IncomingDragSession::new(&sym_root, &valid_start)
                    .err()
                    .unwrap(),
                DragError::SymlinkRejected
            );
        }

        // Chunk security: out-of-order offset, oversize chunk, exceed declared size
        let valid_start = KvmDragStart {
            drag_id: "drag_chunk_sec_1".to_owned(),
            files: vec![KvmDragFileMeta {
                file_index: 0,
                sanitized_name: "ok.bin".to_owned(),
                size_bytes: 4,
                is_dir: false,
                ..Default::default()
            }],
            eager_transfer: true,
            ..Default::default()
        };
        let mut sess = IncomingDragSession::new(&cache_root, &valid_start).unwrap();

        // Out-of-order offset
        assert!(sess
            .apply_chunk(&KvmDragChunk {
                drag_id: "drag_chunk_sec_1".to_owned(),
                file_index: 0,
                offset: 1,
                data: vec![1, 2].into(),
                eof: false,
                ..Default::default()
            })
            .is_err());

        // Oversize chunk > 256 KiB
        assert_eq!(
            sess.apply_chunk(&KvmDragChunk {
                drag_id: "drag_chunk_sec_1".to_owned(),
                file_index: 0,
                offset: 0,
                data: vec![0u8; MAX_INCOMING_CHUNK_BYTES + 1].into(),
                eof: false,
                ..Default::default()
            })
            .unwrap_err(),
            DragError::SizeExceeded
        );

        // Exceeds declared size (4)
        assert_eq!(
            sess.apply_chunk(&KvmDragChunk {
                drag_id: "drag_chunk_sec_1".to_owned(),
                file_index: 0,
                offset: 0,
                data: vec![1, 2, 3, 4, 5].into(),
                eof: true,
                ..Default::default()
            })
            .unwrap_err(),
            DragError::SizeExceeded
        );

        sess.cancel_and_cleanup();
        assert!(!sess.root_dir().exists());
    }

    #[test]
    fn eager_end_to_end_reassembly_empty_multifile_and_nested_folder() {
        let tmp = TempDirGuard::new("reassembly");
        let src = tmp.path().join("src");
        let dst_cache = tmp.path().join("KvmDrop");
        fs::create_dir(&src).unwrap();

        // 1) Empty file
        let empty_src = src.join("empty.txt");
        fs::write(&empty_src, b"").unwrap();

        // 2) Multi-chunk binary file (> 64 KiB)
        let bin_src = src.join("payload.bin");
        let payload: Vec<u8> = (0..150_000u32).map(|i| (i % 251) as u8).collect();
        fs::write(&bin_src, &payload).unwrap();

        // 3) Nested small folder with empty subdir & file
        let folder_src = src.join("project");
        fs::create_dir_all(folder_src.join("nested/empty_sub")).unwrap();
        let nested_file = folder_src.join("nested/hello.rs");
        fs::write(&nested_file, b"fn main() {}\n").unwrap();

        let plan = scan_source_paths(&[empty_src.clone(), bin_src.clone(), folder_src]).unwrap();
        assert!(plan.eager_transfer);
        assert_eq!(plan.top_level_count, 3);
        assert_eq!(plan.primary_file_name, "empty.txt");

        let start_msg = make_drag_start_msg(&plan, KvmEdge::KVM_EDGE_LEFT, 0.5);
        let start = extract_drag_start(&start_msg);
        let mut incoming = IncomingDragSession::new(&dst_cache, &start).unwrap();

        #[cfg(unix)]
        {
            let mode = fs::symlink_metadata(incoming.root_dir())
                .unwrap()
                .permissions()
                .mode()
                & 0o777;
            assert_eq!(mode, 0o700);
        }

        let cancel = Arc::new(AtomicBool::new(false));
        let mut chunks = Vec::new();
        stream_outgoing_plan(
            &plan,
            &cancel,
            |m| {
                if let Some(ch) = extract_drag_chunk(&m) {
                    chunks.push(ch);
                }
                true
            },
            |_| {},
        )
        .unwrap();

        let mut completed_files = Vec::new();
        let mut final_top_paths = None;
        for ch in &chunks {
            let res = incoming.apply_chunk(ch).unwrap();
            if let Some(cf) = res.completed_file {
                completed_files.push(cf);
            }
            if let Some(all) = res.all_completed {
                final_top_paths = Some(all);
            }
        }

        assert_eq!(completed_files.len(), 3);
        let top_paths = final_top_paths.expect("expected all_completed");
        assert_eq!(top_paths.len(), 3);
        assert_eq!(
            fs::read(incoming.root_dir().join("empty.txt")).unwrap(),
            b""
        );
        assert_eq!(
            sha256_file(&incoming.root_dir().join("payload.bin")),
            sha256_file(&bin_src)
        );
        assert_eq!(
            sha256_file(&incoming.root_dir().join("project/nested/hello.rs")),
            sha256_file(&nested_file)
        );
        assert!(incoming
            .root_dir()
            .join("project/nested/empty_sub")
            .is_dir());

        #[cfg(unix)]
        {
            let fmode = fs::symlink_metadata(incoming.root_dir().join("payload.bin"))
                .unwrap()
                .permissions()
                .mode()
                & 0o777;
            assert_eq!(fmode, 0o600);
        }

        // Not delivered => immediate cleanup
        incoming.finish_and_schedule_cleanup(false);
        assert!(!incoming.root_dir().exists());
    }

    #[test]
    fn sweep_expired_drop_dirs_respects_age_and_never_follows_symlinks() {
        let tmp = TempDirGuard::new("sweep");
        let root = tmp.path().join("KvmDrop");
        ensure_drop_cache_root(&root).unwrap();

        let old_dir = root.join("old_drag_123456");
        let fresh_dir = root.join("fresh_drag_1234");
        fs::create_dir(&old_dir).unwrap();
        fs::write(old_dir.join("a.txt"), b"old").unwrap();
        fs::create_dir(&fresh_dir).unwrap();
        fs::write(fresh_dir.join("b.txt"), b"fresh").unwrap();

        // External target behind symlink inside KvmDrop must NEVER be touched
        let outside = tmp.path().join("outside_keep");
        fs::create_dir(&outside).unwrap();
        let outside_file = outside.join("precious.txt");
        fs::write(&outside_file, b"keep").unwrap();
        #[cfg(unix)]
        {
            std::os::unix::fs::symlink(&outside, root.join("sym_drag_123456")).unwrap();
        }

        // Simulate `now` far enough in the future so `old_dir` is expired while `fresh_dir` is kept
        // by touching fresh_dir? Even simpler: sweep with max_age = 0 removes both real dirs
        // while keeping `outside_file` intact; and sweep with max_age = 1 hour keeps both.
        let now = SystemTime::now();
        assert_eq!(
            sweep_expired_drop_dirs(&root, Duration::from_secs(3600), now),
            0
        );
        assert!(old_dir.exists());
        assert!(fresh_dir.exists());

        let future = now + Duration::from_secs(601);
        let removed = sweep_expired_drop_dirs(&root, DROP_RETENTION_DURATION, future);
        assert_eq!(removed, 2);
        assert!(!old_dir.exists());
        assert!(!fresh_dir.exists());
        assert!(outside_file.exists());
    }

    #[test]
    fn promise_mode_per_file_completion_and_mid_stream_cancellation() {
        let tmp = TempDirGuard::new("promise_cancel");
        let cache_root = tmp.path().join("KvmDrop");

        let start = KvmDragStart {
            drag_id: "promise_drag_0001".to_owned(),
            files: vec![
                KvmDragFileMeta {
                    file_index: 0,
                    sanitized_name: "part1.bin".to_owned(),
                    size_bytes: 5,
                    is_dir: false,
                    ..Default::default()
                },
                KvmDragFileMeta {
                    file_index: 1,
                    sanitized_name: "part2.bin".to_owned(),
                    size_bytes: 4,
                    is_dir: false,
                    ..Default::default()
                },
            ],
            eager_transfer: false,
            ..Default::default()
        };

        let mut incoming = IncomingDragSession::new(&cache_root, &start).unwrap();
        assert!(!incoming.eager_transfer());
        let metas_json = incoming.promise_metas_json();
        assert!(metas_json.contains("\"file_index\":0"));
        assert!(metas_json.contains("\"file_index\":1"));

        // Completing file 0 returns per-file completion immediately for NSFilePromiseProvider.
        let r0 = incoming
            .apply_chunk(&KvmDragChunk {
                drag_id: "promise_drag_0001".to_owned(),
                file_index: 0,
                offset: 0,
                data: b"hello".to_vec().into(),
                eof: true,
                ..Default::default()
            })
            .unwrap();
        assert_eq!(
            r0.completed_file,
            Some((0, incoming.root_dir().join("part1.bin")))
        );
        assert!(r0.all_completed.is_none());

        let prog = incoming.progress("transferring", None);
        assert_eq!(prog.direction, "incoming");
        assert_eq!(prog.bytes_transferred, 5);
        assert_eq!(prog.total_bytes, 9);
        assert!(!prog.eager_transfer);

        // Cancel deletes staged dir immediately and rejects subsequent chunks.
        incoming.cancel_and_cleanup();
        assert!(!incoming.root_dir().exists());
        assert_eq!(
            incoming
                .apply_chunk(&KvmDragChunk {
                    drag_id: "promise_drag_0001".to_owned(),
                    file_index: 1,
                    offset: 0,
                    data: b"rest".to_vec().into(),
                    eof: true,
                    ..Default::default()
                })
                .unwrap_err(),
            DragError::Cancelled
        );

        // Verify outgoing stream honors cancel_flag immediately and emits KvmDragCancel.
        let src_file = tmp.path().join("big.bin");
        fs::write(&src_file, vec![42u8; DRAG_CHUNK_SIZE * 2]).unwrap();
        let plan = scan_source_paths(&[src_file]).unwrap();
        let cancel_flag = Arc::new(AtomicBool::new(true));
        let mut saw_cancel = false;
        let res = stream_outgoing_plan(
            &plan,
            &cancel_flag,
            |m| {
                if let Some(message::Union::Misc(misc)) = m.union {
                    if let Some(misc::Union::KvmControl(c)) = misc.union {
                        if matches!(c.union, Some(kvm_control::Union::DragCancel(_))) {
                            saw_cancel = true;
                        }
                    }
                }
                true
            },
            |_| {},
        );
        assert_eq!(res.unwrap_err(), DragError::Cancelled);
        assert!(saw_cancel);
    }

    #[test]
    fn drag_tx_window_enforces_backpressure_and_waits_for_drain_before_completed() {
        let tmp = TempDirGuard::new("tx_window_bp");
        let src_file = tmp.path().join("six_chunks.bin");
        fs::write(&src_file, vec![7u8; DRAG_CHUNK_SIZE * 6]).unwrap();

        // 1) Promise mode (eager_transfer == false): emits "completed" ONLY after wait_drained().
        let mut promise_plan = scan_source_paths(&[src_file.clone()]).unwrap();
        promise_plan.eager_transfer = false;
        let drag_id = promise_plan.drag_id.clone();

        let (tx_msg, rx_msg) = std::sync::mpsc::channel::<Message>();
        let completed_emitted = Arc::new(AtomicBool::new(false));
        let completed_clone = completed_emitted.clone();
        let cancel_flag = Arc::new(AtomicBool::new(false));
        let cancel_clone = cancel_flag.clone();
        let plan_clone = promise_plan.clone();

        let producer = std::thread::spawn(move || {
            let (win, _guard) = register_drag_tx_window(&plan_clone.drag_id, 2);
            stream_outgoing_plan_with_window(
                &plan_clone,
                &cancel_clone,
                Some(&win),
                |m| tx_msg.send(m).is_ok(),
                |prog| {
                    if prog.phase == "completed" {
                        completed_clone.store(true, Ordering::Release);
                    }
                },
            )
        });

        // Producer can enqueue at most 2 chunks before blocking on max_inflight=2.
        let c1 = rx_msg.recv_timeout(Duration::from_secs(2)).unwrap();
        let c2 = rx_msg.recv_timeout(Duration::from_secs(2)).unwrap();
        assert!(
            rx_msg.recv_timeout(Duration::from_millis(80)).is_err(),
            "producer must block once max_inflight=2 chunks are queued"
        );
        assert!(!completed_emitted.load(Ordering::Acquire));

        // Release chunks one by one via notify_drag_chunk_written; verify 6 total chunks arrive.
        let mut received = vec![c1, c2];
        for i in 0..4 {
            notify_drag_chunk_written(&received[i], true);
            let next = rx_msg.recv_timeout(Duration::from_secs(2)).unwrap();
            received.push(next);
            assert!(!completed_emitted.load(Ordering::Acquire));
        }
        assert_eq!(received.len(), 6);

        // Release 5th chunk (1 still in flight): completed must still NOT fire yet.
        notify_drag_chunk_written(&received[4], true);
        std::thread::sleep(Duration::from_millis(40));
        assert!(
            !completed_emitted.load(Ordering::Acquire),
            "completed must wait until final in-flight chunk is written to socket"
        );

        // Release 6th (final) chunk: producer drains and emits completed cleanly.
        notify_drag_chunk_written(&received[5], true);
        producer.join().unwrap().unwrap();
        assert!(completed_emitted.load(Ordering::Acquire));
        // Guard drop must unregister the drag_id cleanly.
        assert!(!DRAG_TX_WINDOWS.lock().unwrap().contains_key(&drag_id));

        // 2) Eager mode (eager_transfer == true): MUST NOT emit premature "completed" after TCP send;
        //    final progress stays "transferring" with bytes_transferred == total_bytes.
        let eager_plan = scan_source_paths(&[src_file]).unwrap();
        assert!(eager_plan.eager_transfer);
        let eager_cancel = Arc::new(AtomicBool::new(false));
        let mut eager_phases: Vec<(String, u64)> = Vec::new();
        stream_outgoing_plan_with_window(
            &eager_plan,
            &eager_cancel,
            None,
            |_| true,
            |prog| eager_phases.push((prog.phase, prog.bytes_transferred)),
        )
        .unwrap();
        assert!(!eager_phases.is_empty());
        assert!(
            eager_phases.iter().all(|(p, _)| p == "transferring"),
            "eager stream must never emit premature completed: {eager_phases:?}"
        );
        assert_eq!(eager_phases.last().unwrap().1, eager_plan.total_bytes);
    }

    #[test]
    fn drag_tx_window_unblocks_and_cancels_within_100ms() {
        let tmp = TempDirGuard::new("tx_window_cancel");
        let src_file = tmp.path().join("cancel_chunks.bin");
        fs::write(&src_file, vec![9u8; DRAG_CHUNK_SIZE * 4]).unwrap();
        let plan = scan_source_paths(&[src_file]).unwrap();
        let drag_id = plan.drag_id.clone();

        let (tx_msg, rx_msg) = std::sync::mpsc::channel::<Message>();
        let cancel_flag = Arc::new(AtomicBool::new(false));
        let cancel_clone = cancel_flag.clone();
        let plan_clone = plan.clone();

        let producer = std::thread::spawn(move || {
            let (win, _guard) = register_drag_tx_window(&plan_clone.drag_id, 1);
            stream_outgoing_plan_with_window(
                &plan_clone,
                &cancel_clone,
                Some(&win),
                |m| tx_msg.send(m).is_ok(),
                |_| {},
            )
        });

        // Wait for the 1st chunk to fill the max_inflight=1 window so producer blocks on chunk 2.
        let _first = rx_msg.recv_timeout(Duration::from_secs(2)).unwrap();
        assert!(rx_msg.recv_timeout(Duration::from_millis(50)).is_err());

        let t0 = Instant::now();
        cancel_flag.store(true, Ordering::Release);
        notify_drag_tx_cancelled(&drag_id);

        let res = producer.join().unwrap();
        let elapsed = t0.elapsed();
        assert_eq!(res.unwrap_err(), DragError::Cancelled);
        assert!(
            elapsed < Duration::from_millis(100),
            "expected cancel unblock < 100ms, got {:?}",
            elapsed
        );

        let cancel_msg = rx_msg.recv_timeout(Duration::from_secs(1)).unwrap();
        assert!(matches!(
            &cancel_msg.union,
            Some(message::Union::Misc(m))
                if matches!(
                    &m.union,
                    Some(misc::Union::KvmControl(c))
                        if matches!(&c.union, Some(kvm_control::Union::DragCancel(_)))
                )
        ));
    }
}

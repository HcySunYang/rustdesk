// https://developer.apple.com/documentation/appkit/nscursor
// https://github.com/servo/core-foundation-rs
// https://github.com/rust-windowing/winit

mod update_temp;
mod verified_dmg;

#[cfg(test)]
#[path = "macos/verified_dmg_tests.rs"]
mod verified_dmg_tests;

#[cfg(test)]
#[path = "macos_vt_tests.rs"]
pub(crate) mod vt_zerocopy_tests;
#[cfg(test)]
#[path = "bench_l2_codec.rs"]
mod bench_l2_codec;
#[cfg(all(test, feature = "e2b0-probe"))]
#[path = "e2b0_static444_probe.rs"]
mod e2b0_static444_probe;

use super::{validate_install_app_name, CursorData, ResultType};
use cocoa::{
    appkit::{NSApp, NSApplication, NSApplicationActivationPolicy::*},
    base::{id, nil, BOOL, NO, YES},
    foundation::{NSDictionary, NSString},
};
use core_foundation::{
    array::{CFArrayGetCount, CFArrayGetValueAtIndex},
    dictionary::CFDictionaryRef,
    string::CFStringRef,
};
use core_graphics::{
    display::{kCGNullWindowID, kCGWindowListOptionOnScreenOnly, CGWindowListCopyWindowInfo},
    window::{kCGWindowName, kCGWindowOwnerPID},
};
use hbb_common::{
    anyhow::anyhow,
    bail, log,
    sysinfo::{Pid, Process, ProcessRefreshKind, System},
};
use base::message_proto::{DisplayInfo, Resolution};
use include_dir::{include_dir, Dir};
use objc::rc::autoreleasepool;
use objc::{class, msg_send, sel, sel_impl};
use scrap::{libc::c_void, quartz::ffi::*};
use std::{
    os::unix::process::CommandExt,
    path::{Path, PathBuf},
    process::{Command, Stdio},
    sync::Mutex,
};
pub use update_temp::try_remove_temp_update_dir;
use update_temp::{copy_dmg_to_update_temp_file, get_update_temp_dir_string};
use verified_dmg::{
    attach_dmg, copy_and_verify_dmg_file, extract_dmg_inner, verified_dmg_path, verify_stored_dmg,
    VerifiedDmg,
};

// macOS boolean_t is defined as `int` in <mach/boolean.h>
type BooleanT = hbb_common::libc::c_int;

static PRIVILEGES_SCRIPTS_DIR: Dir =
    include_dir!("$CARGO_MANIFEST_DIR/src/platform/privileges_scripts");
static mut LATEST_SEED: i32 = 0;
const UPDATE_CLEANUP_FAILED_AFTER_COMMIT: &str = "UPDATE_CLEANUP_FAILED_AFTER_COMMIT";
const UPDATE_DMG_FALLBACK: &str = "UPDATE_DMG_FALLBACK";
// `kill -9` may not work without administrator privileges.
// App-only update transaction used when launchd jobs are absent or intentionally stopped.
// Keep its verification, staging, bundle rollback, and cleanup aligned with update.scpt.
const PRIVILEGED_UPDATE_BODY: &str = r#"
	on run {app_name, cur_pid, source_path, user_name, restore_owner, expected_sha256, expected_bundle_id, expected_team_id}
	    set app_bundle to "/Applications/" & app_name & ".app"
	    set app_bundle_q to quoted form of app_bundle
	    set installed_info_q to quoted form of (app_bundle & "/Contents/Info.plist")
	    set source_path_q to quoted form of source_path
	    set user_name_q to quoted form of user_name
	    set expected_sha256_q to quoted form of expected_sha256
	    set expected_bundle_id_q to quoted form of expected_bundle_id
	    set expected_team_id_q to quoted form of expected_team_id

	    set detach_dmg to "/usr/bin/hdiutil detach \"$dmg_mount\" -force >/dev/null"
	    set attach_dmg to "/usr/bin/hdiutil attach -readonly -nobrowse -mountpoint \"$dmg_mount\" \"$verified_dmg\" >/dev/null"
	    if expected_sha256 is not "" then
	        -- macOS 27.0 deprecates hdiutil; this is not diskutil's minimum supported version.
	        -- Source: hdiutil(1), WHAT'S NEW: https://keith.github.io/xcode-man-pages/hdiutil.1.html
	        set hdiutil_deprecated_macos_version to 27
	        set macos_major to do shell script "set -e; macos_version=$(/usr/bin/sw_vers -productVersion); printf '%s' \"${macos_version%%.*}\""
	        if (macos_major as integer) >= hdiutil_deprecated_macos_version then
	            -- Preserve command-not-found status despite the parent shell's set -e.
	            set detach_dmg to "( set +e; if /usr/sbin/diskutil eject force \"$dmg_mount\" >/dev/null; then exit 0; else detach_status=$?; fi; command_not_found=127; if [ \"$detach_status\" -eq \"$command_not_found\" ] && [ ! -e /usr/sbin/diskutil ]; then echo 'UPDATE_DMG_FALLBACK'; " & detach_dmg & "; else exit \"$detach_status\"; fi )"
	            set attach_dmg to "( set +e; if /usr/sbin/diskutil image attach --readOnly --nobrowse --mountPoint \"$dmg_mount\" \"$verified_dmg\" >/dev/null; then exit 0; else attach_status=$?; fi; command_not_found=127; if [ \"$attach_status\" -eq \"$command_not_found\" ] && [ ! -e /usr/sbin/diskutil ]; then echo 'UPDATE_DMG_FALLBACK'; " & attach_dmg & "; else exit \"$attach_status\"; fi )"
	        end if
	    end if

	    set check_source to "if [ -n " & expected_sha256_q & " ]; then test -f " & source_path_q & "; else test -d " & source_path_q & "; fi;"
	    set kill_others to "pids=$(pgrep -x '" & app_name & "' | grep -vx " & cur_pid & " || true); if [ -n \"$pids\" ]; then echo \"$pids\" | xargs kill -TERM 2>/dev/null || true; i=0; while [ \"$i\" -lt 30 ]; do pids=$(pgrep -x '" & app_name & "' | grep -vx " & cur_pid & " || true); if [ -z \"$pids\" ]; then break; fi; /bin/sleep 0.1; i=$((i + 1)); done; if [ -n \"$pids\" ]; then echo \"$pids\" | xargs kill -9 2>/dev/null || true; fi; fi;"
	    -- Rehash the root-owned copy in a clean environment before staging bytes.
	    set prepare_verified to "verified_dir=$(/usr/bin/mktemp -d /tmp/.rustdeskupdate-verified.XXXXXX); /bin/chmod 0700 \"$verified_dir\"; verified_app=\"$verified_dir/" & app_name & ".app\"; dmg_attached=0; if [ -n " & expected_sha256_q & " ]; then verified_dmg=\"$verified_dir/update.dmg\"; /bin/cp " & source_path_q & " \"$verified_dmg\"; /usr/sbin/chown root:wheel \"$verified_dmg\"; /bin/chmod 0400 \"$verified_dmg\"; actual_sha256=$(/usr/bin/env -i /usr/bin/shasum -a 256 \"$verified_dmg\"); actual_sha256=${actual_sha256%% *}; if [ \"$actual_sha256\" != " & expected_sha256_q & " ]; then echo 'Update DMG SHA256 mismatch' >&2; exit 1; fi; dmg_mount=\"$verified_dir/mount\"; /bin/mkdir \"$dmg_mount\"; dmg_attached=1; " & attach_dmg & "; /usr/bin/ditto \"$dmg_mount/" & app_name & ".app\" \"$verified_app\"; " & detach_dmg & "; dmg_attached=0; /bin/rm -f \"$verified_dmg\"; else /usr/bin/ditto " & source_path_q & " \"$verified_app\"; fi; /usr/sbin/chown -R root:wheel \"$verified_app\"; /bin/chmod -R go-w \"$verified_app\";"
	    set validate_verified_app to "expected_bundle_id_val=" & expected_bundle_id_q & "; candidate_bundle_id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' \"$verified_app/Contents/Info.plist\"); if [ -z \"$expected_bundle_id_val\" ] || [ \"$candidate_bundle_id\" != \"$expected_bundle_id_val\" ]; then echo 'Update app bundle identifier mismatch' >&2; exit 1; fi; if [ -e " & app_bundle_q & " ]; then installed_bundle_id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' " & installed_info_q & "); if [ \"$installed_bundle_id\" != \"$expected_bundle_id_val\" ]; then echo 'Installed app bundle identifier mismatch' >&2; exit 1; fi; fi; expected_team_id_val=" & expected_team_id_q & "; if [ -n \"$expected_team_id_val\" ]; then case \"$expected_bundle_id_val\" in *[!A-Za-z0-9._-]*) echo 'Update app bundle identifier contains invalid characters' >&2; exit 1 ;; esac; case \"$expected_team_id_val\" in *[!A-Za-z0-9]*) echo 'Update app TeamIdentifier contains invalid characters' >&2; exit 1 ;; esac; codesign_req=\"=anchor apple generic and identifier \\\"$expected_bundle_id_val\\\" and certificate 1[field.1.2.840.113635.100.6.2.6] /* exists */ and certificate leaf[field.1.2.840.113635.100.6.1.13] /* exists */ and certificate leaf[subject.OU] = \\\"$expected_team_id_val\\\"\"; /usr/bin/codesign --verify --deep --strict -R \"$codesign_req\" \"$verified_app\" || { echo 'Update app code signature invalid' >&2; exit 1; }; /usr/sbin/spctl --assess --type execute --context context:primary-signature \"$verified_app\" || { echo 'Update app Gatekeeper assessment failed' >&2; exit 1; }; candidate_team_id=$(/usr/bin/codesign -dv --verbose=4 \"$verified_app\" 2>&1 | /usr/bin/awk -F= '/^TeamIdentifier=/{print $2; exit}'); if [ -z \"$candidate_team_id\" ] || [ \"$candidate_team_id\" = \"not set\" ] || [ \"$candidate_team_id\" != \"$expected_team_id_val\" ]; then echo 'Update app TeamIdentifier mismatch' >&2; exit 1; fi; fi;"
	    set prepare_swap_paths to "temp_bundle=" & app_bundle_q & ".new.$$; old_bundle=" & app_bundle_q & ".old.$$;"
	    set cleanup_swap_paths to "rm -rf \"$temp_bundle\" \"$old_bundle\";"
	    set stage_bundle to "ditto \"$verified_app\" \"$temp_bundle\";"
	    set protect_staged_bundle to "chown -R root:wheel \"$temp_bundle\"; chmod -R go-w \"$temp_bundle\"; (xattr -r -d com.apple.quarantine \"$temp_bundle\" || true);"
	    set move_current_bundle to "if [ -e " & app_bundle_q & " ]; then mv " & app_bundle_q & " \"$old_bundle\"; bundle_backed_up=1; fi;"
	    set install_staged_bundle to "mv \"$temp_bundle\" " & app_bundle_q & "; bundle_swapped=1;"
	    set restore_installed_owner to "if [ " & quoted form of restore_owner & " = '1' ]; then chown -R " & user_name_q & ":staff " & app_bundle_q & "; fi;"
	    set rollback_bundle to "if [ \"${bundle_backed_up:-0}\" -eq 1 ]; then if [ ! -e \"$old_bundle\" ]; then rollback_status=1; elif ! rm -rf " & app_bundle_q & "; then rollback_status=1; elif ! mv \"$old_bundle\" " & app_bundle_q & "; then rollback_status=1; fi; elif [ \"${bundle_swapped:-0}\" -eq 1 ]; then rm -rf " & app_bundle_q & " || rollback_status=1; fi;"
	    set cleanup_verified to "if [ \"${dmg_attached:-0}\" -eq 1 ]; then " & detach_dmg & " || cleanup_status=1; fi; if [ -n \"${temp_bundle:-}\" ]; then rm -rf \"$temp_bundle\" || cleanup_status=1; fi; if [ -n \"${verified_dir:-}\" ]; then rm -rf \"$verified_dir\" || cleanup_status=1; fi;"
	    set rollback_update to "status=$?; trap - EXIT; set +e; cleanup_status=0; if [ \"${transaction_started:-0}\" -eq 1 ] && [ \"${transaction_committed:-0}\" -ne 1 ]; then rollback_status=0;" & rollback_bundle & "if [ \"$rollback_status\" -ne 0 ]; then status=1; fi; fi; if [ \"${rollback_status:-0}\" -eq 0 ]; then " & cleanup_verified & "fi; if [ \"$cleanup_status\" -ne 0 ] && [ \"${transaction_committed:-0}\" -ne 1 ]; then status=1; elif [ \"$cleanup_status\" -ne 0 ]; then echo 'UPDATE_CLEANUP_FAILED_AFTER_COMMIT'; fi; exit \"$status\";"
	    set commit_update to "transaction_committed=1; if ! rm -rf \"$old_bundle\"; then echo 'UPDATE_CLEANUP_FAILED_AFTER_COMMIT'; fi;"
	    set copy_files to prepare_swap_paths & cleanup_swap_paths & stage_bundle & protect_staged_bundle & "transaction_started=1;" & move_current_bundle & install_staged_bundle & restore_installed_owner & commit_update
	    set sh to "set -e; transaction_started=0; transaction_committed=0; bundle_backed_up=0; bundle_swapped=0; trap " & quoted form of rollback_update & " EXIT;" & check_source & prepare_verified & validate_verified_app & kill_others & copy_files

	    do shell script sh with prompt app_name & " wants to update itself" with administrator privileges
	end run
	        "#;

/// Global mutex to serialize CoreGraphics cursor operations.
/// This prevents race conditions between cursor visibility (hide depth tracking)
/// and cursor positioning/clipping operations.
static CG_CURSOR_MUTEX: Mutex<()> = Mutex::new(());

extern "C" {
    fn CGSCurrentCursorSeed() -> i32;
    fn CGEventCreate(r: *const c_void) -> *const c_void;
    fn CGEventGetLocation(e: *const c_void) -> CGPoint;
    static kAXTrustedCheckOptionPrompt: CFStringRef;
    fn AXIsProcessTrustedWithOptions(options: CFDictionaryRef) -> BOOL;
    fn InputMonitoringAuthStatus(_: BOOL) -> BOOL;
    fn IsCanScreenRecording(_: BOOL) -> BOOL;
    fn CanUseNewApiForScreenCaptureCheck() -> BOOL;
    fn MacCheckAdminAuthorization() -> BOOL;
    fn MacGetModeNum(display: u32, numModes: *mut u32) -> BOOL;
    fn MacGetModes(
        display: u32,
        widths: *mut u32,
        heights: *mut u32,
        hidpis: *mut BOOL,
        max: u32,
        numModes: *mut u32,
    ) -> BOOL;
    fn majorVersion() -> u32;
    fn MacGetMode(display: u32, width: *mut u32, height: *mut u32) -> BOOL;
    fn MacGetModeEx(
        display: u32,
        width: *mut u32,
        height: *mut u32,
        is_hidpi: *mut bool,
        refresh_rate: *mut f64,
    ) -> bool;
    fn MacSetMode(display: u32, width: u32, height: u32, tryHiDPI: bool) -> BOOL;
    fn MacSetModeEx(
        display: u32,
        width: u32,
        height: u32,
        prefer_hidpi: bool,
        exact_hidpi: bool,
        preferred_refresh_rate: f64,
    ) -> bool;
    fn CGWarpMouseCursorPosition(newCursorPosition: CGPoint) -> CGError;
    fn CGAssociateMouseAndMouseCursorPosition(connected: BooleanT) -> CGError;
    fn MacPostMagnifyGesture(magnification: f64, phase: u32) -> bool;
    fn MacHandleRemoteCapsLockTap() -> bool;
    fn MacGetCurrentCursorRgba2x(
        out_rgba: *mut *mut u8,
        out_len: *mut u32,
        out_w: *mut i32,
        out_h: *mut i32,
        out_hotx: *mut i32,
        out_hoty: *mut i32,
    ) -> bool;
    fn MacFreeCursorRgba(ptr: *mut u8);
    fn MacVirtualDisplayIsSupported() -> bool;
    fn MacVirtualDisplayCreate(
        slot: u32,
        logical_w: u32,
        logical_h: u32,
        hidpi: bool,
        refresh_rate: f64,
        wait_online: bool,
    ) -> u32;
    fn MacVirtualDisplayUpdateResolution(
        display_id: u32,
        logical_w: u32,
        logical_h: u32,
        hidpi: bool,
        refresh_rate: f64,
    ) -> bool;
    fn MacVirtualDisplayDestroy(display_id: u32) -> bool;
    fn MacVirtualDisplayDestroyAll() -> u32;
    fn MacVirtualDisplayDestroyAllSilent();
    fn MacIsVirtualDisplay(display_id: u32) -> bool;
    fn MacVirtualDisplaySetTerminationCallback(cb: Option<extern "C" fn(u32)>);
    fn MacKvmHasAccessibilityPermission() -> bool;
    fn MacKvmTapStart(
        event_cb: Option<extern "C" fn(*const MacKvmEvent, *mut c_void)>,
        display_cb: Option<extern "C" fn(*mut c_void)>,
        user_ctx: *mut c_void,
    ) -> bool;
    fn MacKvmTapStop();
    fn MacKvmTapSetModeRemote(park_x: f64, park_y: f64) -> bool;
    fn MacKvmTapSetModeLocal(warp_x: f64, warp_y: f64, do_warp: bool);
    fn MacKvmTapSetToggleHotkey(enabled: bool, keycode: u16, flags_mask: u64);
    fn MacKvmTapSetDeskSyncHotkey(slot: u32, enabled: bool, keycode: u16, flags_mask: u64);
    fn MacKvmTapSetDragDropEnabled(enabled: bool);
    fn MacKvmEmergencyRestoreSilent();
    fn MacKvmGetOsMajorVersion() -> u32;
    fn MacKvmIsNaturalScrollingEnabled() -> bool;
    fn MacKvmInjectDockSwipe(
        motion: u32,
        phase: u32,
        progress: f32,
        vel_x: f32,
        vel_y: f32,
    );
    fn MacKvmCancelActiveDockSwipe();
    fn MacKvmDragGetPasteboardChangeCount() -> i64;
    fn MacKvmDragCopyPasteboardFileUrlsJson() -> *mut std::os::raw::c_char;
    fn MacKvmDragFreeString(ptr: *mut std::os::raw::c_char);
    fn MacKvmDragSendCancelEsc();
    fn MacKvmDragSynthesizeLeftMouseButton(cg_x: f64, cg_y: f64, down: bool);
    fn MacKvmDragNotifyLeftUp();
    fn MacKvmDragStartSession(
        drag_id: *const std::os::raw::c_char,
        cg_x: f64,
        cg_y: f64,
        paths_json: *const std::os::raw::c_char,
        synthesize_mouse_down: bool,
        end_cb: Option<extern "C" fn(*const std::os::raw::c_char, bool, *mut c_void)>,
        user_ctx: *mut c_void,
    ) -> bool;
    fn MacKvmDragStartPromiseSession(
        drag_id: *const std::os::raw::c_char,
        cg_x: f64,
        cg_y: f64,
        metas_json: *const std::os::raw::c_char,
        synthesize_mouse_down: bool,
        req_cb: Option<extern "C" fn(*const std::os::raw::c_char, *mut c_void)>,
        end_cb: Option<extern "C" fn(*const std::os::raw::c_char, bool, *mut c_void)>,
        user_ctx: *mut c_void,
    ) -> bool;
    fn MacKvmDragFulfillPromiseFile(
        drag_id: *const std::os::raw::c_char,
        file_index: u32,
        staged_path: *const std::os::raw::c_char,
        ok: bool,
        error_msg: *const std::os::raw::c_char,
    );
    fn MacKvmDragCancelSession(drag_id: *const std::os::raw::c_char);
    fn MacIsActiveThunderboltBridge(iface_name: *const std::os::raw::c_char) -> bool;
    fn MacClipboardChangeCount() -> i64;
    fn MacClipboardIsRemoteUniversal() -> bool;
    fn MacClipboardSetFormatsLocalOnly(
        entries: *const MacClipboardEntry,
        count: usize,
        out_change_count: *mut i64,
    ) -> bool;
    #[cfg(test)]
    fn MacClipboardTestUniquePasteboardRoundTrip() -> bool;
}

#[repr(C)]
struct MacClipboardEntry {
    kind: u32,
    data_ptr: *const u8,
    data_len: usize,
    name_ptr: *const u8,
    name_len: usize,
    width: usize,
    height: usize,
}

const MAC_CLIP_TEXT: u32 = 1;
const MAC_CLIP_RTF: u32 = 2;
const MAC_CLIP_HTML: u32 = 3;
const MAC_CLIP_IMAGE_PNG: u32 = 4;
const MAC_CLIP_IMAGE_RGBA: u32 = 5;
const MAC_CLIP_IMAGE_SVG: u32 = 6;
const MAC_CLIP_FILE_URL: u32 = 7;
const MAC_CLIP_SPECIAL: u32 = 8;

pub fn clipboard_change_count() -> i64 {
    unsafe { MacClipboardChangeCount() }
}

pub fn clipboard_is_remote_universal() -> bool {
    unsafe { MacClipboardIsRemoteUniversal() }
}

pub fn clipboard_set_formats_local_only(data: &[arboard::ClipboardData]) -> ResultType<i64> {
    let mut entries = Vec::with_capacity(data.len());
    for item in data {
        match item {
            arboard::ClipboardData::Text(text) => entries.push(MacClipboardEntry {
                kind: MAC_CLIP_TEXT,
                data_ptr: text.as_ptr(),
                data_len: text.len(),
                name_ptr: std::ptr::null(),
                name_len: 0,
                width: 0,
                height: 0,
            }),
            arboard::ClipboardData::Rtf(rtf) => entries.push(MacClipboardEntry {
                kind: MAC_CLIP_RTF,
                data_ptr: rtf.as_ptr(),
                data_len: rtf.len(),
                name_ptr: std::ptr::null(),
                name_len: 0,
                width: 0,
                height: 0,
            }),
            arboard::ClipboardData::Html(html) => entries.push(MacClipboardEntry {
                kind: MAC_CLIP_HTML,
                data_ptr: html.as_ptr(),
                data_len: html.len(),
                name_ptr: std::ptr::null(),
                name_len: 0,
                width: 0,
                height: 0,
            }),
            arboard::ClipboardData::Image(img) => match img {
                arboard::ImageData::Png(png) => entries.push(MacClipboardEntry {
                    kind: MAC_CLIP_IMAGE_PNG,
                    data_ptr: png.as_ptr(),
                    data_len: png.len(),
                    name_ptr: std::ptr::null(),
                    name_len: 0,
                    width: 0,
                    height: 0,
                }),
                arboard::ImageData::Rgba(rgba) => entries.push(MacClipboardEntry {
                    kind: MAC_CLIP_IMAGE_RGBA,
                    data_ptr: rgba.bytes.as_ptr(),
                    data_len: rgba.bytes.len(),
                    name_ptr: std::ptr::null(),
                    name_len: 0,
                    width: rgba.width,
                    height: rgba.height,
                }),
                arboard::ImageData::Svg(svg) => entries.push(MacClipboardEntry {
                    kind: MAC_CLIP_IMAGE_SVG,
                    data_ptr: svg.as_ptr(),
                    data_len: svg.len(),
                    name_ptr: std::ptr::null(),
                    name_len: 0,
                    width: 0,
                    height: 0,
                }),
            },
            arboard::ClipboardData::FileUrl(urls) => {
                for url in urls {
                    entries.push(MacClipboardEntry {
                        kind: MAC_CLIP_FILE_URL,
                        data_ptr: url.as_ptr(),
                        data_len: url.len(),
                        name_ptr: std::ptr::null(),
                        name_len: 0,
                        width: 0,
                        height: 0,
                    });
                }
            }
            arboard::ClipboardData::Special((name, bytes)) => entries.push(MacClipboardEntry {
                kind: MAC_CLIP_SPECIAL,
                data_ptr: bytes.as_ptr(),
                data_len: bytes.len(),
                name_ptr: name.as_ptr(),
                name_len: name.len(),
                width: 0,
                height: 0,
            }),
            arboard::ClipboardData::Unsupported | arboard::ClipboardData::None => {}
        }
    }

    let mut change_count: i64 = 0;
    let ok = unsafe {
        MacClipboardSetFormatsLocalOnly(entries.as_ptr(), entries.len(), &mut change_count)
    };
    if ok {
        Ok(change_count)
    } else {
        bail!("NSPasteboard writeObjects with CurrentHostOnly returned false");
    }
}

#[cfg(test)]
pub(crate) fn clipboard_test_unique_pasteboard_round_trip() -> bool {
    unsafe { MacClipboardTestUniquePasteboardRoundTrip() }
}

pub fn is_active_thunderbolt_bridge(iface_name: &str) -> bool {
    let Ok(c_name) = std::ffi::CString::new(iface_name) else {
        return false;
    };
    unsafe { MacIsActiveThunderboltBridge(c_name.as_ptr()) }
}

pub const MAC_KVM_EVENT_MOUSE_MOVE: u32 = 1;
pub const MAC_KVM_EVENT_MOUSE_DOWN: u32 = 2;
pub const MAC_KVM_EVENT_MOUSE_UP: u32 = 3;
pub const MAC_KVM_EVENT_SCROLL_WHEEL: u32 = 4;
pub const MAC_KVM_EVENT_KEY_DOWN: u32 = 5;
pub const MAC_KVM_EVENT_KEY_UP: u32 = 6;
pub const MAC_KVM_EVENT_FLAGS_CHANGED: u32 = 7;
pub const MAC_KVM_EVENT_HARD_ESCAPE: u32 = 8;
pub const MAC_KVM_EVENT_TOGGLE_HOTKEY: u32 = 9;
pub const MAC_KVM_EVENT_TAP_DISABLED_FALLBACK: u32 = 10;
pub const MAC_KVM_EVENT_DISPLAYS_RECONFIGURED: u32 = 11;
pub const MAC_KVM_EVENT_LOCAL_LEFT_DOWN: u32 = 12;
pub const MAC_KVM_EVENT_LOCAL_LEFT_UP: u32 = 13;
pub const MAC_KVM_EVENT_LOCAL_LEFT_DRAG: u32 = 14;
pub const MAC_KVM_EVENT_DOCK_SWIPE: u32 = 15;
pub const MAC_KVM_EVENT_DESK_SYNC_HOTKEY: u32 = 16;

pub const MAC_KVM_DESK_SYNC_SLOT_LOCK: u32 = 0;
pub const MAC_KVM_DESK_SYNC_SLOT_MEETING: u32 = 1;

#[repr(C)]
#[derive(Debug, Clone, Copy, Default)]
pub struct MacKvmEvent {
    pub kind: u32,
    pub x: i32,
    pub y: i32,
    pub dx: i32,
    pub dy: i32,
    pub button_number: i32,
    pub scroll_delta_x: i32,
    pub scroll_delta_y: i32,
    pub scroll_is_continuous: u32,
    pub scroll_phase: u32,
    pub momentum_phase: u32,
    pub keycode: u16,
    pub is_autorepeat: u8,
    pub scroll_direction_inverted: u8,
    pub flags: u64,
    pub gesture_motion: u32,
    pub gesture_phase: u32,
    pub gesture_progress: f32,
    pub gesture_velocity_x: f32,
    pub gesture_velocity_y: f32,
    pub gesture_inverted: u8,
    pub _pad2: [u8; 3],
}

const _: () = assert!(std::mem::size_of::<MacKvmEvent>() == 80);

pub fn kvm_has_accessibility_permission() -> bool {
    unsafe { MacKvmHasAccessibilityPermission() }
}

pub fn kvm_tap_start(
    event_cb: extern "C" fn(*const MacKvmEvent, *mut c_void),
    display_cb: Option<extern "C" fn(*mut c_void)>,
    user_ctx: *mut c_void,
) -> bool {
    unsafe { MacKvmTapStart(Some(event_cb), display_cb, user_ctx) }
}

pub fn kvm_tap_stop() {
    unsafe { MacKvmTapStop() }
}

pub fn kvm_tap_set_mode_remote(park_x: f64, park_y: f64) -> bool {
    unsafe { MacKvmTapSetModeRemote(park_x, park_y) }
}

pub fn kvm_tap_set_mode_local(warp_x: f64, warp_y: f64, do_warp: bool) {
    unsafe { MacKvmTapSetModeLocal(warp_x, warp_y, do_warp) }
}

pub fn kvm_tap_set_toggle_hotkey(enabled: bool, keycode: u16, flags_mask: u64) {
    unsafe { MacKvmTapSetToggleHotkey(enabled, keycode, flags_mask) }
}

pub fn kvm_tap_set_desk_sync_hotkey(slot: u32, enabled: bool, keycode: u16, flags_mask: u64) {
    unsafe { MacKvmTapSetDeskSyncHotkey(slot, enabled, keycode, flags_mask) }
}

pub fn kvm_tap_set_drag_drop_enabled(enabled: bool) {
    unsafe { MacKvmTapSetDragDropEnabled(enabled) }
}

pub fn kvm_emergency_restore_silent() {
    unsafe { MacKvmEmergencyRestoreSilent() }
}

pub fn kvm_os_major_version() -> u32 {
    unsafe { MacKvmGetOsMajorVersion() }
}

pub fn kvm_is_natural_scrolling_enabled() -> bool {
    unsafe { MacKvmIsNaturalScrollingEnabled() }
}

pub fn kvm_inject_dock_swipe(
    motion: u32,
    phase: u32,
    progress: f32,
    vel_x: f32,
    vel_y: f32,
) {
    unsafe { MacKvmInjectDockSwipe(motion, phase, progress, vel_x, vel_y) }
}

pub fn kvm_cancel_active_dock_swipe() {
    unsafe { MacKvmCancelActiveDockSwipe() }
}

pub fn kvm_drag_get_pasteboard_change_count() -> i64 {
    unsafe { MacKvmDragGetPasteboardChangeCount() }
}

pub fn kvm_drag_probe_file_urls() -> Vec<std::path::PathBuf> {
    let ptr = unsafe { MacKvmDragCopyPasteboardFileUrlsJson() };
    if ptr.is_null() {
        return Vec::new();
    }
    let json_str = unsafe { std::ffi::CStr::from_ptr(ptr) }
        .to_string_lossy()
        .into_owned();
    unsafe { MacKvmDragFreeString(ptr) };
    serde_json::from_str::<Vec<String>>(&json_str)
        .unwrap_or_default()
        .into_iter()
        .filter(|s| !s.is_empty())
        .map(std::path::PathBuf::from)
        .collect()
}

pub fn kvm_drag_send_cancel_esc() {
    unsafe { MacKvmDragSendCancelEsc() }
}

pub fn kvm_drag_synthesize_left_mouse_button(cg_x: f64, cg_y: f64, down: bool) {
    unsafe { MacKvmDragSynthesizeLeftMouseButton(cg_x, cg_y, down) }
}

pub fn kvm_drag_start_session(
    drag_id: &str,
    cg_x: f64,
    cg_y: f64,
    paths: &[std::path::PathBuf],
    synthesize_mouse_down: bool,
    end_cb: Option<extern "C" fn(*const std::os::raw::c_char, bool, *mut c_void)>,
    user_ctx: *mut c_void,
) -> bool {
    let Ok(c_id) = std::ffi::CString::new(drag_id) else {
        return false;
    };
    let path_strings: Vec<String> = paths
        .iter()
        .filter_map(|p| p.to_str().map(str::to_owned))
        .collect();
    if path_strings.is_empty() {
        return false;
    }
    let Ok(json) = serde_json::to_string(&path_strings) else {
        return false;
    };
    let Ok(c_json) = std::ffi::CString::new(json) else {
        return false;
    };
    unsafe {
        MacKvmDragStartSession(
            c_id.as_ptr(),
            cg_x,
            cg_y,
            c_json.as_ptr(),
            synthesize_mouse_down,
            end_cb,
            user_ctx,
        )
    }
}

pub fn kvm_drag_start_promise_session(
    drag_id: &str,
    cg_x: f64,
    cg_y: f64,
    metas_json: &str,
    synthesize_mouse_down: bool,
    req_cb: Option<extern "C" fn(*const std::os::raw::c_char, *mut c_void)>,
    end_cb: Option<extern "C" fn(*const std::os::raw::c_char, bool, *mut c_void)>,
    user_ctx: *mut c_void,
) -> bool {
    let Ok(c_id) = std::ffi::CString::new(drag_id) else {
        return false;
    };
    let Ok(c_json) = std::ffi::CString::new(metas_json) else {
        return false;
    };
    unsafe {
        MacKvmDragStartPromiseSession(
            c_id.as_ptr(),
            cg_x,
            cg_y,
            c_json.as_ptr(),
            synthesize_mouse_down,
            req_cb,
            end_cb,
            user_ctx,
        )
    }
}

pub fn kvm_drag_fulfill_promise_file(
    drag_id: &str,
    file_index: u32,
    staged_path: Option<&std::path::Path>,
    ok: bool,
    error_msg: &str,
) {
    let Ok(c_id) = std::ffi::CString::new(drag_id) else {
        return;
    };
    let c_staged = staged_path
        .and_then(|p| p.to_str())
        .and_then(|s| std::ffi::CString::new(s).ok());
    let c_err = std::ffi::CString::new(error_msg).ok();
    unsafe {
        MacKvmDragFulfillPromiseFile(
            c_id.as_ptr(),
            file_index,
            c_staged.as_ref().map_or(std::ptr::null(), |s| s.as_ptr()),
            ok,
            c_err.as_ref().map_or(std::ptr::null(), |s| s.as_ptr()),
        );
    }
}

pub fn kvm_drag_cancel_session(drag_id: &str) {
    let c_id = if drag_id.is_empty() {
        None
    } else {
        std::ffi::CString::new(drag_id).ok()
    };
    unsafe {
        MacKvmDragCancelSession(c_id.as_ref().map_or(std::ptr::null(), |s| s.as_ptr()));
    }
}

pub fn kvm_drag_notify_left_up() {
    unsafe { MacKvmDragNotifyLeftUp() }
}

#[no_mangle]
pub extern "C" fn vibe_macos_kvm_drag_start_session(
    drag_id: *const std::os::raw::c_char,
    cg_x: f64,
    cg_y: f64,
    paths_json: *const std::os::raw::c_char,
    synthesize_mouse_down: bool,
) -> bool {
    if drag_id.is_null() || paths_json.is_null() {
        return false;
    }
    unsafe {
        MacKvmDragStartSession(
            drag_id,
            cg_x,
            cg_y,
            paths_json,
            synthesize_mouse_down,
            None,
            std::ptr::null_mut(),
        )
    }
}

#[no_mangle]
pub extern "C" fn vibe_macos_kvm_drag_cancel_session(drag_id: *const std::os::raw::c_char) {
    unsafe {
        MacKvmDragCancelSession(drag_id);
    }
}

pub fn virtual_display_is_supported() -> bool {
    unsafe { MacVirtualDisplayIsSupported() }
}

pub fn virtual_display_create(
    slot: u32,
    logical_w: u32,
    logical_h: u32,
    hidpi: bool,
    refresh_rate: f64,
    wait_online: bool,
) -> Option<u32> {
    let id = unsafe {
        MacVirtualDisplayCreate(slot, logical_w, logical_h, hidpi, refresh_rate, wait_online)
    };
    (id != 0).then_some(id)
}

pub fn virtual_display_update_resolution(
    display_id: u32,
    logical_w: u32,
    logical_h: u32,
    hidpi: bool,
    refresh_rate: f64,
) -> bool {
    unsafe { MacVirtualDisplayUpdateResolution(display_id, logical_w, logical_h, hidpi, refresh_rate) }
}

pub fn virtual_display_destroy(display_id: u32) -> bool {
    unsafe { MacVirtualDisplayDestroy(display_id) }
}

pub fn virtual_display_destroy_all() -> u32 {
    unsafe { MacVirtualDisplayDestroyAll() }
}

pub fn virtual_display_destroy_all_silent() {
    unsafe { MacVirtualDisplayDestroyAllSilent() }
}

pub fn is_virtual_display_id(display_id: u32) -> bool {
    unsafe { MacIsVirtualDisplay(display_id) }
}

pub fn virtual_display_set_termination_callback(cb: Option<extern "C" fn(u32)>) {
    unsafe { MacVirtualDisplaySetTerminationCallback(cb) }
}

pub fn local_main_display_logical_resolution() -> Option<(u32, u32)> {
    let display_id = scrap::quartz::Display::primary().id();
    if display_id == 0 {
        return None;
    }
    let (mut width, mut height) = (0u32, 0u32);
    let ok = unsafe { MacGetMode(display_id, &mut width, &mut height) == YES };
    if ok && width > 0 && height > 0 {
        Some((width, height))
    } else {
        None
    }
}

pub fn post_magnify_gesture(magnification: f64, phase: u32) -> bool {
    unsafe { MacPostMagnifyGesture(magnification, phase) }
}

pub fn handle_remote_capslock_tap() -> bool {
    unsafe { MacHandleRemoteCapsLockTap() }
}

pub fn major_version() -> u32 {
    unsafe { majorVersion() }
}

pub(crate) fn is_host_unreachable_error(err: &hbb_common::anyhow::Error) -> bool {
    err.chain().any(|cause| {
        cause
            .downcast_ref::<std::io::Error>()
            .is_some_and(|err| err.raw_os_error() == Some(hbb_common::libc::EHOSTUNREACH))
    })
}

pub fn is_process_trusted(prompt: bool) -> bool {
    autoreleasepool(|| unsafe_is_process_trusted(prompt))
}

fn unsafe_is_process_trusted(prompt: bool) -> bool {
    unsafe {
        let value = if prompt { YES } else { NO };
        let value: id = msg_send![class!(NSNumber), numberWithBool: value];
        let options = NSDictionary::dictionaryWithObject_forKey_(
            nil,
            value,
            kAXTrustedCheckOptionPrompt as _,
        );
        AXIsProcessTrustedWithOptions(options as _) == YES
    }
}

pub fn is_can_input_monitoring(prompt: bool) -> bool {
    unsafe {
        let value = if prompt { YES } else { NO };
        InputMonitoringAuthStatus(value) == YES
    }
}

pub fn is_can_screen_recording(prompt: bool) -> bool {
    autoreleasepool(|| unsafe_is_can_screen_recording(prompt))
}

// macOS >= 10.15
// https://stackoverflow.com/questions/56597221/detecting-screen-recording-settings-on-macos-catalina/
// remove just one app from all the permissions: tccutil reset All com.carriez.rustdesk
fn unsafe_is_can_screen_recording(prompt: bool) -> bool {
    // we got some report that we show no permission even after set it, so we try to use new api for screen recording check
    // the new api is only available on macOS >= 10.15, but on stackoverflow, some people said it works on >= 10.16 (crash on 10.15),
    // but also some said it has bug on 10.16, so we just use it on 11.0.
    unsafe {
        if CanUseNewApiForScreenCaptureCheck() == YES {
            return IsCanScreenRecording(if prompt { YES } else { NO }) == YES;
        }
    }
    let mut can_record_screen: bool = false;
    unsafe {
        let our_pid: i32 = std::process::id() as _;
        let our_pid: id = msg_send![class!(NSNumber), numberWithInteger: our_pid];
        let window_list =
            CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID);
        let n = CFArrayGetCount(window_list);
        let dock = NSString::alloc(nil).init_str("Dock");
        for i in 0..n {
            let w: id = CFArrayGetValueAtIndex(window_list, i) as _;
            let name: id = msg_send![w, valueForKey: kCGWindowName as id];
            if name.is_null() {
                continue;
            }
            let pid: id = msg_send![w, valueForKey: kCGWindowOwnerPID as id];
            let is_me: BOOL = msg_send![pid, isEqual: our_pid];
            if is_me == YES {
                continue;
            }
            let pid: i32 = msg_send![pid, intValue];
            let p: id = msg_send![
                class!(NSRunningApplication),
                runningApplicationWithProcessIdentifier: pid
            ];
            if p.is_null() {
                // ignore processes we don't have access to, such as WindowServer, which manages the windows named "Menubar" and "Backstop Menubar"
                continue;
            }
            let url: id = msg_send![p, executableURL];
            let exe_name: id = msg_send![url, lastPathComponent];
            if exe_name.is_null() {
                continue;
            }
            let is_dock: BOOL = msg_send![exe_name, isEqual: dock];
            if is_dock == YES {
                // ignore the Dock, which provides the desktop picture
                continue;
            }
            can_record_screen = true;
            break;
        }
    }
    if !can_record_screen && prompt {
        use scrap::{Capturer, Display};
        if let Ok(d) = Display::primary() {
            Capturer::new(d).ok();
        }
    }
    can_record_screen
}

pub fn install_service() -> bool {
    is_installed_daemon(false)
}

// Remember to check if `update_daemon_agent()` need to be changed if changing `is_installed_daemon()`.
// No need to merge the existing dup code, because the code in these two functions are too critical.
// New code should be written in a common function.
pub fn is_installed_daemon(prompt: bool) -> bool {
    let daemon = format!("{}_service.plist", crate::get_full_name());
    let agent = format!("{}_server.plist", crate::get_full_name());
    let agent_plist_file = format!("/Library/LaunchAgents/{}", agent);
    if !prompt {
        // in macos 13, there is new way to check if they are running or enabled, https://developer.apple.com/documentation/servicemanagement/updating-helper-executables-from-earlier-versions-of-macos#Respond-to-changes-in-System-Settings
        if !std::path::Path::new(&format!("/Library/LaunchDaemons/{}", daemon)).exists() {
            return false;
        }
        if !std::path::Path::new(&agent_plist_file).exists() {
            return false;
        }
        return true;
    }

    let Some(install_script) = PRIVILEGES_SCRIPTS_DIR.get_file("install.scpt") else {
        return false;
    };
    let Some(install_script_body) = install_script.contents_utf8().map(correct_app_name) else {
        return false;
    };

    let Some(daemon_plist) = PRIVILEGES_SCRIPTS_DIR.get_file("daemon.plist") else {
        return false;
    };
    let Some(daemon_plist_body) = daemon_plist.contents_utf8().map(correct_app_name) else {
        return false;
    };

    let Some(agent_plist) = PRIVILEGES_SCRIPTS_DIR.get_file("agent.plist") else {
        return false;
    };
    let Some(agent_plist_body) = agent_plist.contents_utf8().map(correct_app_name) else {
        return false;
    };

    std::thread::spawn(move || {
        match std::process::Command::new("osascript")
            .arg("-e")
            .arg(install_script_body)
            .arg(daemon_plist_body)
            .arg(agent_plist_body)
            .arg(&get_active_username())
            .status()
        {
            Err(e) => {
                log::error!("run osascript failed: {}", e);
            }
            _ => {
                let installed = std::path::Path::new(&agent_plist_file).exists();
                log::info!("Agent file {} installed: {}", agent_plist_file, installed);
                if installed {
                    remove_legacy_agent_if_needed();
                    log::info!("launch server");
                    std::process::Command::new("launchctl")
                        .args(&["load", "-w", &agent_plist_file])
                        .status()
                        .ok();
                }
            }
        }
    });
    false
}

enum UpdateSource {
    AppDir(String),
    VerifiedDmg {
        path: String,
        expected_sha256: String,
    },
}

fn log_update_cleanup_warning(output: &std::process::Output) {
    if String::from_utf8_lossy(&output.stdout).contains(UPDATE_CLEANUP_FAILED_AFTER_COMMIT) {
        log::warn!("Update committed, but temporary update cleanup failed");
    }
    if String::from_utf8_lossy(&output.stdout).contains(UPDATE_DMG_FALLBACK) {
        log::warn!("/usr/sbin/diskutil not found; fell back to hdiutil for DMG operations");
    }
}

impl UpdateSource {
    fn into_script_args(self) -> (String, String) {
        match self {
            Self::AppDir(path) => (path, String::new()),
            Self::VerifiedDmg {
                path,
                expected_sha256,
            } => (path, expected_sha256),
        }
    }
}

fn update_daemon_agent(agent_plist_file: String, update_source: UpdateSource) -> ResultType<()> {
    let update_script_file = "update.scpt";
    let Some(update_script) = PRIVILEGES_SCRIPTS_DIR.get_file(update_script_file) else {
        bail!("Failed to find {}", update_script_file);
    };
    let Some(update_script_body) = update_script.contents_utf8().map(correct_app_name) else {
        bail!("Failed to read {}", update_script_file);
    };

    let current_pid = std::process::id().to_string();
    let (update_source_path, expected_sha256) = update_source.into_script_args();
    let func = move || -> ResultType<()> {
        let mut binding = std::process::Command::new("osascript");
        let cmd = binding
            .arg("-e")
            .arg(update_script_body)
            .arg(&get_active_username())
            .arg(&current_pid)
            .arg(update_source_path)
            .arg(expected_sha256)
            .arg("");
        match cmd.output() {
            Err(e) => {
                log::error!("run osascript failed: {}", e);
                bail!("run osascript failed: {}", e);
            }
            Ok(output) if !output.status.success() => {
                let stderr = String::from_utf8_lossy(&output.stderr);
                log::warn!(
                    "run osascript failed with status: {}, stderr: {}",
                    output.status,
                    stderr.trim()
                );
                bail!(
                    "run osascript failed with status: {}, stderr: {}",
                    output.status,
                    stderr.trim()
                );
            }
            Ok(output) => {
                log_update_cleanup_warning(&output);
                let installed = std::path::Path::new(&agent_plist_file).exists();
                log::info!("Agent file {} installed: {}", &agent_plist_file, installed);
            }
        }
        Ok(())
    };
    func()
}

fn remove_legacy_agent_if_needed() {
    let legacy_full_name = format!("com.carriez.{}", crate::get_app_name());
    if crate::get_full_name() != legacy_full_name {
        std::process::Command::new("launchctl")
            .args(&["remove", &format!("{legacy_full_name}_server")])
            .status()
            .ok();
    }
}

fn correct_app_name(s: &str) -> String {
    let mut s = s.to_owned();
    s = s.replace("com.carriez.RustDesk", &crate::get_full_name());
    if let Some(bundleid) = get_bundle_id() {
        s = s.replace("com.carriez.rustdesk", &bundleid);
    }
    s = s.replace("rustdesk", &crate::get_app_name().to_lowercase());
    s = s.replace("RustDesk", &crate::get_app_name());
    s
}

fn write_plist_atomically(path: &str, body: &str) -> ResultType<()> {
    use std::io::Write;
    use std::os::unix::fs::PermissionsExt;

    let temporary = format!("{}.tmp.{}", path, std::process::id());
    let result = (|| {
        let mut file = std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&temporary)?;
        file.set_permissions(std::fs::Permissions::from_mode(0o644))?;
        file.write_all(body.as_bytes())?;
        file.sync_all()?;
        std::fs::rename(&temporary, path)?;
        Ok::<(), std::io::Error>(())
    })();
    if result.is_err() {
        let _ = std::fs::remove_file(&temporary);
    }
    result.map_err(Into::into)
}

pub fn write_plists() -> ResultType<()> {
    let full_name = crate::get_full_name();
    let daemon_plist_path = format!("/Library/LaunchDaemons/{}_service.plist", full_name);
    let agent_plist_path = format!("/Library/LaunchAgents/{}_server.plist", full_name);
    let Some(daemon_plist) = PRIVILEGES_SCRIPTS_DIR.get_file("daemon.plist") else {
        bail!("daemon.plist not found in embedded resources");
    };
    let Some(daemon_plist_body) = daemon_plist.contents_utf8().map(correct_app_name) else {
        bail!("Failed to read daemon.plist");
    };
    let Some(agent_plist) = PRIVILEGES_SCRIPTS_DIR.get_file("agent.plist") else {
        bail!("agent.plist not found in embedded resources");
    };
    let Some(agent_plist_body) = agent_plist.contents_utf8().map(correct_app_name) else {
        bail!("Failed to read agent.plist");
    };
    write_plist_atomically(&daemon_plist_path, &daemon_plist_body)?;
    write_plist_atomically(&agent_plist_path, &agent_plist_body)?;
    log::info!("[write-plists] Wrote daemon and agent plists");
    Ok(())
}

fn has_legacy_installed_daemon() -> bool {
    let legacy_full_name = format!("com.carriez.{}", crate::get_app_name());
    if crate::get_full_name() == legacy_full_name {
        return false;
    }
    std::path::Path::new(&format!(
        "/Library/LaunchDaemons/{legacy_full_name}_service.plist"
    ))
    .exists()
        || std::path::Path::new(&format!(
            "/Library/LaunchAgents/{legacy_full_name}_server.plist"
        ))
        .exists()
}

pub fn uninstall_service(show_new_window: bool, sync: bool) -> bool {
    // to-do: do together with win/linux about refactory start/stop service
    if !is_installed_daemon(false) && !has_legacy_installed_daemon() {
        return false;
    }

    let Some(script_file) = PRIVILEGES_SCRIPTS_DIR.get_file("uninstall.scpt") else {
        return false;
    };
    let Some(script_body) = script_file.contents_utf8().map(correct_app_name) else {
        return false;
    };

    let func = move || {
        match std::process::Command::new("osascript")
            .arg("-e")
            .arg(script_body)
            .status()
        {
            Err(e) => {
                log::error!("run osascript failed: {}", e);
            }
            Ok(status) => {
                let agent = format!("{}_server.plist", crate::get_full_name());
                let agent_plist_file = format!("/Library/LaunchAgents/{}", agent);
                let uninstalled = status.success()
                    && !std::path::Path::new(&agent_plist_file).exists()
                    && !has_legacy_installed_daemon();
                log::info!(
                    "Agent file {} uninstalled: {} (status={})",
                    agent_plist_file,
                    uninstalled,
                    status
                );
                if uninstalled {
                    if !show_new_window {
                        let _ = crate::ipc::close_all_instances();
                        // leave ipc a little time
                        std::thread::sleep(std::time::Duration::from_millis(300));
                    }
                    crate::ipc::set_option("stop-service", "Y");
                    std::process::Command::new("launchctl")
                        .args(&["remove", &format!("{}_server", crate::get_full_name())])
                        .status()
                        .ok();
                    remove_legacy_agent_if_needed();
                    if show_new_window {
                        std::process::Command::new("open")
                            .arg("-n")
                            .arg(&format!("/Applications/{}.app", crate::get_app_name()))
                            .spawn()
                            .ok();
                        // leave open a little time
                        std::thread::sleep(std::time::Duration::from_millis(300));
                    }
                    quit_gui();
                }
            }
        }
    };
    if sync {
        func();
    } else {
        std::thread::spawn(func);
    }
    true
}

pub fn get_cursor_pos() -> Option<(i32, i32)> {
    unsafe {
        let e = CGEventCreate(0 as _);
        let point = CGEventGetLocation(e);
        CFRelease(e);
        Some((point.x as _, point.y as _))
    }
    /*
    let mut pt: NSPoint = unsafe { msg_send![class!(NSEvent), mouseLocation] };
    let screen: id = unsafe { msg_send![class!(NSScreen), currentScreenForMouseLocation] };
    let frame: NSRect = unsafe { msg_send![screen, frame] };
    pt.x -= frame.origin.x;
    pt.y -= frame.origin.y;
    Some((pt.x as _, pt.y as _))
    */
}

/// Warp the mouse cursor to the specified screen position.
///
/// # Thread Safety
/// This function affects global cursor state and acquires `CG_CURSOR_MUTEX`.
/// Callers must ensure no nested calls occur while the mutex is held.
///
/// # Arguments
/// * `x` - X coordinate in screen points (macOS uses points, not pixels)
/// * `y` - Y coordinate in screen points
pub fn set_cursor_pos(x: i32, y: i32) -> bool {
    // Acquire lock with deadlock detection in debug builds.
    // In debug builds, try_lock detects re-entrant calls early; on failure we return immediately.
    // In release builds, we use blocking lock() which will wait if contended.
    #[cfg(debug_assertions)]
    let _guard = match CG_CURSOR_MUTEX.try_lock() {
        Ok(guard) => guard,
        Err(std::sync::TryLockError::WouldBlock) => {
            log::error!(
                "[BUG] set_cursor_pos: CG_CURSOR_MUTEX is already held - potential deadlock!"
            );
            debug_assert!(false, "Re-entrant call to set_cursor_pos detected");
            return false;
        }
        Err(std::sync::TryLockError::Poisoned(e)) => e.into_inner(),
    };
    #[cfg(not(debug_assertions))]
    let _guard = CG_CURSOR_MUTEX.lock().unwrap_or_else(|e| e.into_inner());
    unsafe {
        let result = CGWarpMouseCursorPosition(CGPoint {
            x: x as f64,
            y: y as f64,
        });
        if result != CGError::Success {
            log::error!(
                "CGWarpMouseCursorPosition({}, {}) returned error: {:?}",
                x,
                y,
                result
            );
        }
        result == CGError::Success
    }
}

/// Toggle pointer lock (dissociate/associate mouse from cursor position).
///
/// On macOS, cursor clipping is not supported directly like Windows ClipCursor.
/// Instead, we use CGAssociateMouseAndMouseCursorPosition to dissociate mouse
/// movement from cursor position, achieving a "pointer lock" effect.
///
/// # Thread Safety
/// This function affects global cursor state and acquires `CG_CURSOR_MUTEX`.
/// Callers must ensure only one owner toggles pointer lock at a time;
/// nested Some/None transitions from different call sites may cause unexpected behavior.
///
/// # Arguments
/// * `rect` - When `Some(_)`, dissociates mouse from cursor (enables pointer lock).
///            When `None`, re-associates mouse with cursor (disables pointer lock).
///            The rect coordinate values are ignored on macOS; only `Some`/`None` matters.
///            The parameter signature matches Windows for API consistency.
pub fn clip_cursor(rect: Option<(i32, i32, i32, i32)>) -> bool {
    // Acquire lock with deadlock detection in debug builds.
    // In debug builds, try_lock detects re-entrant calls early; on failure we return immediately.
    // In release builds, we use blocking lock() which will wait if contended.
    #[cfg(debug_assertions)]
    let _guard = match CG_CURSOR_MUTEX.try_lock() {
        Ok(guard) => guard,
        Err(std::sync::TryLockError::WouldBlock) => {
            log::error!("[BUG] clip_cursor: CG_CURSOR_MUTEX is already held - potential deadlock!");
            debug_assert!(false, "Re-entrant call to clip_cursor detected");
            return false;
        }
        Err(std::sync::TryLockError::Poisoned(e)) => e.into_inner(),
    };
    #[cfg(not(debug_assertions))]
    let _guard = CG_CURSOR_MUTEX.lock().unwrap_or_else(|e| e.into_inner());
    // CGAssociateMouseAndMouseCursorPosition takes a boolean_t:
    //   1 (true)  = associate mouse with cursor position (normal mode)
    //   0 (false) = dissociate mouse from cursor position (pointer lock mode)
    // When rect is Some, we want pointer lock (dissociate), so associate = false (0).
    // When rect is None, we want normal mode (associate), so associate = true (1).
    let associate: BooleanT = if rect.is_some() { 0 } else { 1 };
    unsafe {
        let result = CGAssociateMouseAndMouseCursorPosition(associate);
        if result != CGError::Success {
            log::warn!(
                "CGAssociateMouseAndMouseCursorPosition({}) returned error: {:?}",
                associate,
                result
            );
        }
        result == CGError::Success
    }
}

pub fn get_focused_display(displays: Vec<DisplayInfo>) -> Option<usize> {
    autoreleasepool(|| unsafe_get_focused_display(displays))
}

fn unsafe_get_focused_display(displays: Vec<DisplayInfo>) -> Option<usize> {
    unsafe {
        let main_screen: id = msg_send![class!(NSScreen), mainScreen];
        let screen: id = msg_send![main_screen, deviceDescription];
        let id: id =
            msg_send![screen, objectForKey: NSString::alloc(nil).init_str("NSScreenNumber")];
        let display_name: u32 = msg_send![id, unsignedIntValue];

        displays
            .iter()
            .position(|d| d.name == display_name.to_string())
    }
}

pub fn get_cursor() -> ResultType<Option<u64>> {
    autoreleasepool(|| unsafe_get_cursor())
}

// The seed names a change of cursor, not a cursor: the shape is named by its content once
// captured, as on every platform. A fingerprint of its size, hotspot and two pixels named the open
// and the closed hand alike, and the arrows with a badge, so a switch between them went unsent.
fn unsafe_get_cursor() -> ResultType<Option<u64>> {
    unsafe {
        let seed = CGSCurrentCursorSeed();
        if seed == LATEST_SEED {
            return Ok(None);
        }
        LATEST_SEED = seed;
        Ok(Some(seed as u32 as u64))
    }
}

pub fn reset_input_cache() {
    unsafe {
        LATEST_SEED = 0;
    }
}

pub fn get_cursor_data(hcursor: u64) -> ResultType<CursorData> {
    autoreleasepool(|| unsafe_get_cursor_data(hcursor))
}

fn unsafe_get_cursor_data(hcursor: u64) -> ResultType<CursorData> {
    let mut ptr: *mut u8 = std::ptr::null_mut();
    let mut len: u32 = 0;
    let mut width: i32 = 0;
    let mut height: i32 = 0;
    let mut hotx: i32 = 0;
    let mut hoty: i32 = 0;
    let ok = unsafe {
        MacGetCurrentCursorRgba2x(
            &mut ptr,
            &mut len,
            &mut width,
            &mut height,
            &mut hotx,
            &mut hoty,
        )
    };
    if !ok || ptr.is_null() || len == 0 || width <= 0 || height <= 0 {
        if !ptr.is_null() {
            unsafe { MacFreeCursorRgba(ptr) };
        }
        bail!("Failed to call MacGetCurrentCursorRgba2x");
    }
    let colors = unsafe {
        let v = std::slice::from_raw_parts(ptr, len as usize).to_vec();
        MacFreeCursorRgba(ptr);
        v
    };
    Ok(CursorData {
        id: hcursor,
        colors: colors.into(),
        hotx,
        hoty,
        width,
        height,
        ..Default::default()
    })
}

fn get_active_user(t: &str) -> String {
    if let Ok(output) = std::process::Command::new("ls")
        .args(vec![t, "/dev/console"])
        .output()
    {
        for line in String::from_utf8_lossy(&output.stdout).lines() {
            if let Some(n) = line.split_whitespace().nth(2) {
                return n.to_owned();
            }
        }
    }
    "".to_owned()
}

pub fn get_active_username() -> String {
    get_active_user("-l")
}

pub fn get_active_userid() -> String {
    get_active_user("-n")
}

/// Return every UID with a login-window/session entry. Fast user switching
/// can leave several GUI bootstrap domains alive at once, so updating only
/// the console user can leave another user's agent on the old bundle.
pub(crate) fn get_logged_in_uids() -> Vec<u32> {
    let mut uids = std::collections::BTreeSet::new();
    if let Ok(output) = std::process::Command::new("/usr/bin/who").output() {
        for line in String::from_utf8_lossy(&output.stdout).lines() {
            let Some(username) = line.split_whitespace().next() else {
                continue;
            };
            let Ok(output) = std::process::Command::new("/usr/bin/id")
                .args(["-u", username])
                .output()
            else {
                continue;
            };
            let Ok(uid) = String::from_utf8_lossy(&output.stdout)
                .trim()
                .parse::<u32>()
            else {
                continue;
            };
            let gui_domain = format!("gui/{}", uid);
            if std::process::Command::new("/bin/launchctl")
                .args(["print", &gui_domain])
                .output()
                .is_ok_and(|output| output.status.success())
            {
                uids.insert(uid);
            }
        }
    }
    if let Ok(active_uid) = get_active_userid().parse::<u32>() {
        if active_uid == 0 {
            // UID 0 owns /dev/console while the LoginWindow session is active.
            // Query that server even when fast-switched GUI domains also exist.
            uids.insert(0);
        } else {
            let gui_domain = format!("gui/{}", active_uid);
            if std::process::Command::new("/bin/launchctl")
                .args(["print", &gui_domain])
                .output()
                .is_ok_and(|output| output.status.success())
            {
                uids.insert(active_uid);
            }
        }
    }
    if uids.is_empty() {
        // The login window has no ordinary gui/0 bootstrap domain.
        uids.insert(0);
    }
    uids.into_iter().collect()
}

pub fn get_active_user_home() -> Option<PathBuf> {
    let username = get_active_username();
    if !username.is_empty() {
        let home = PathBuf::from(format!("/Users/{}", username));
        if home.exists() {
            return Some(home);
        }
    }
    None
}

pub fn is_prelogin() -> bool {
    get_active_userid() == "0"
}

// https://stackoverflow.com/questions/11505255/osx-check-if-the-screen-is-locked
// No "CGSSessionScreenIsLocked" can be found when macOS is not locked.
//
// `ioreg -n Root -d1` returns `"CGSSessionScreenIsLocked"=Yes`
// `ioreg -n Root -d1 -a` returns
// ```
// ...
//    <key>CGSSessionScreenIsLocked</key>
//    <true/>
// ...
// ```
pub fn is_locked() -> bool {
    match std::process::Command::new("ioreg")
        .arg("-n")
        .arg("Root")
        .arg("-d1")
        .output()
    {
        Ok(output) => {
            let output_str = String::from_utf8_lossy(&output.stdout);
            // Although `"CGSSessionScreenIsLocked"=Yes` was printed on my macOS,
            // I also check `"CGSSessionScreenIsLocked"=true` for better compability.
            output_str.contains("\"CGSSessionScreenIsLocked\"=Yes")
                || output_str.contains("\"CGSSessionScreenIsLocked\"=true")
        }
        Err(e) => {
            log::error!("Failed to query ioreg for the lock state: {}", e);
            false
        }
    }
}

pub fn is_logon_screen() -> bool {
    is_prelogin() || is_locked()
}

pub fn is_root() -> bool {
    crate::username() == "root"
}

pub fn run_as_user(arg: Vec<&str>) -> ResultType<Option<std::process::Child>> {
    let uid = get_active_userid();
    let cmd = std::env::current_exe()?;
    let mut args = vec!["asuser", &uid, cmd.to_str().unwrap_or("")];
    args.append(&mut arg.clone());
    let task = std::process::Command::new("launchctl").args(args).spawn()?;
    Ok(Some(task))
}

pub fn lock_screen() {
    std::process::Command::new(
        "/System/Library/CoreServices/Menu Extras/User.menu/Contents/Resources/CGSession",
    )
    .arg("-suspend")
    .output()
    .ok();
}

/// Starts the macOS system service IPC listener and the background
/// silent auto-update thread.
pub fn start_os_service() {
    log::info!("Username: {}", crate::username());
    // Silent auto-update — runs as root via LaunchDaemon, no osascript dialog needed
    crate::updater::start_auto_update_macos();
    if let Err(err) = crate::ipc::start("_service") {
        log::error!("Failed to start ipc_service: {}", err);
    }

    /* // mouse/keyboard works in prelogin now with launchctl asuser.
       // below can avoid multi-users logged in problem, but having its own below problem.
       // Not find a good way to start --cm without root privilege (affect file transfer).
       // one way is to start with `launchctl asuser <uid> open -n -a /Applications/RustDesk.app/ --args --cm`,
       // this way --cm is started with the user privilege, but we will have problem to start another RustDesk.app
       // with open in explorer.
        use std::sync::{
            atomic::{AtomicBool, Ordering},
            Arc,
        };
        let running = Arc::new(AtomicBool::new(true));
        let r = running.clone();
        let mut uid = "".to_owned();
        let mut server: Option<std::process::Child> = None;
        if let Err(err) = ctrlc::set_handler(move || {
            r.store(false, Ordering::SeqCst);
        }) {
            println!("Failed to set Ctrl-C handler: {}", err);
        }
        while running.load(Ordering::SeqCst) {
            let tmp = get_active_userid();
            let mut start_new = false;
            if tmp != uid && !tmp.is_empty() {
                uid = tmp;
                log::info!("active uid: {}", uid);
                if let Some(ps) = server.as_mut() {
                    hbb_common::allow_err!(ps.kill());
                }
            }
            if let Some(ps) = server.as_mut() {
                match ps.try_wait() {
                    Ok(Some(_)) => {
                        server = None;
                        start_new = true;
                    }
                    _ => {}
                }
            } else {
                start_new = true;
            }
            if start_new {
                match run_as_user("--server") {
                    Ok(Some(ps)) => server = Some(ps),
                    Err(err) => {
                        log::error!("Failed to start server: {}", err);
                    }
                    _ => { /*no happen*/ }
                }
            }
            std::thread::sleep(std::time::Duration::from_millis(super::SERVICE_INTERVAL));
        }

        if let Some(ps) = server.take().as_mut() {
            hbb_common::allow_err!(ps.kill());
        }
        log::info!("Exit");
    */
}

pub fn toggle_blank_screen(_v: bool) {
    // https://unix.stackexchange.com/questions/17115/disable-keyboard-mouse-temporarily
}

pub fn block_input(_v: bool) -> (bool, String) {
    (true, "".to_owned())
}

pub type VibeMacZeroCopySetFrameFn =
    unsafe extern "C" fn(handle_id: u64, cv_pixel_buffer: *mut c_void) -> bool;

extern "C" {
    fn MacVtZeroCopyRegisterTextureCb(cb: Option<VibeMacZeroCopySetFrameFn>);
    fn MacVtZeroCopyHasTextureCb() -> bool;
    fn MacVtZeroCopySetTextureFrame(handle_id: u64, cv_pixel_buffer: *mut c_void) -> bool;
}

/// Public C ABI exported by `libviberemote_core.dylib` so the macOS Swift runner can register
/// its `FlutterTexture` zero-copy Metal frame callback without adding any FRB exports.
#[cfg(test)]
pub(crate) static ZEROCOPY_CB_TEST_LOCK: Mutex<()> = Mutex::new(());

#[no_mangle]
pub extern "C" fn vibe_macos_register_zerocopy_texture_cb(
    cb: Option<VibeMacZeroCopySetFrameFn>,
) {
    unsafe { MacVtZeroCopyRegisterTextureCb(cb) }
}

#[no_mangle]
pub extern "C" fn vibe_macos_zerocopy_texture_has_callback() -> bool {
    unsafe { MacVtZeroCopyHasTextureCb() }
}

#[no_mangle]
pub extern "C" fn vibe_macos_zerocopy_texture_set_frame(
    handle_id: u64,
    cv_pixel_buffer: *mut c_void,
) -> bool {
    unsafe { MacVtZeroCopySetTextureFrame(handle_id, cv_pixel_buffer) }
}

pub fn is_installed() -> bool {
    if let Ok(p) = std::env::current_exe() {
        return p
            .to_str()
            .unwrap_or_default()
            .starts_with(&format!("/Applications/{}.app", crate::get_app_name()));
    }
    false
}

pub fn quit_gui() {
    unsafe {
        let () = msg_send!(NSApp(), terminate: nil);
    };
}

pub fn update_me() -> ResultType<()> {
    let cmd = std::env::current_exe()?;
    // RustDesk.app/Contents/MacOS/RustDesk
    let app_dir = cmd
        .parent()
        .and_then(|p| p.parent())
        .and_then(|p| p.parent())
        .map(|d| d.to_string_lossy().to_string());
    let Some(app_dir) = app_dir else {
        bail!("Unknown app directory of current exe file: {:?}", cmd);
    };
    update_me_from_app_dir(app_dir)
}

fn update_me_from_app_dir(app_dir: String) -> ResultType<()> {
    update_me_from_source(UpdateSource::AppDir(app_dir))
}

fn update_me_from_source(update_source: UpdateSource) -> ResultType<()> {
    let app_name = crate::get_app_name();
    validate_install_app_name(&app_name)?;
    let is_installed_daemon = is_installed_daemon(false);
    let option_stop_service = "stop-service";
    let is_service_stopped = hbb_common::config::option2bool(
        option_stop_service,
        &crate::ui_interface::get_option(option_stop_service),
    );

    // Include launchd jobs in the transaction only while the installed service is enabled.
    if is_installed_daemon && !is_service_stopped {
        let agent = format!("{}_server.plist", crate::get_full_name());
        let agent_plist_file = format!("/Library/LaunchAgents/{}", agent);
        update_daemon_agent(agent_plist_file, update_source)?;
    } else {
        let (update_source_path, expected_sha256) = update_source.into_script_args();
        let expected_bundle_id = get_bundle_id()
            .filter(|value| !value.is_empty())
            .ok_or_else(|| anyhow!("client bundle identifier is missing"))?;
        let output = Command::new("osascript")
            .arg("-e")
            .arg(PRIVILEGED_UPDATE_BODY)
            .arg(app_name.to_string())
            .arg(std::process::id().to_string())
            .arg(update_source_path)
            .arg(get_active_username())
            .arg(if is_installed_daemon { "0" } else { "1" })
            .arg(expected_sha256)
            .arg(expected_bundle_id)
            .arg("")
            .output();
        match output {
            Ok(output) if !output.status.success() => {
                let stderr = String::from_utf8_lossy(&output.stderr);
                log::error!(
                    "osascript execution failed with status: {}, stderr: {}",
                    output.status,
                    stderr.trim()
                );
                bail!(
                    "osascript execution failed with status: {}, stderr: {}",
                    output.status,
                    stderr.trim()
                );
            }
            Err(e) => {
                log::error!("run osascript failed: {}", e);
                bail!("run osascript failed: {}", e);
            }
            Ok(output) => log_update_cleanup_warning(&output),
        }
        if crate::common::is_server_running() {
            // This process hosts the backend. A new GUI could reuse our IPC and
            // skip starting its own backend, leaving it "Not ready" when we exit.
            return relaunch_after_update_exit(&app_name);
        }
    }
    match Command::new("open")
        .arg("-n")
        .arg(&format!("/Applications/{}.app", app_name))
        .status()
    {
        Ok(status) if !status.success() => {
            log::warn!("Failed to relaunch updated app: {}", status);
        }
        Err(err) => {
            log::warn!("Failed to relaunch updated app: {}", err);
        }
        _ => {}
    }
    // leave open a little time
    std::thread::sleep(std::time::Duration::from_millis(300));
    Ok(())
}

fn relaunch_after_update_exit(app_name: &str) -> ResultType<()> {
    // The update caller cleans up and quits this GUI after we return. Waiting
    // in a separate process lets that caller finish instead of blocking its exit.
    // The shell's kill -0 only checks whether our PID exists; it does not kill us.
    const RELAUNCH: &str = r#"
poll_interval=0.1
while /bin/kill -0 "$1" 2>/dev/null; do
    /bin/sleep "$poll_interval"
done
if ! output=$(/usr/bin/open -n "$2" 2>&1); then
    /usr/bin/logger -t "$0" "Failed to relaunch updated app: $output"
    exit 1
fi
"#;
    Command::new("/bin/sh")
        .args(["-c", RELAUNCH, app_name])
        .arg(std::process::id().to_string())
        .arg(format!("/Applications/{}.app", app_name))
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        // Children normally inherit their parent's process group, allowing a
        // supervisor to signal the whole group. If launchd cleans up the old
        // app's group on exit, it could kill this helper before it runs `open`.
        // Passing 0 creates a new group whose ID is the child's own PID, so
        // cleanup of the old group does not affect the helper or its children.
        // It remains our child; ordinary parent exit alone does not kill it.
        .process_group(0)
        .spawn()
        .map_err(|err| {
            anyhow!(
                "The new version is installed, but automatic restart failed. Please quit and reopen the application. Error: {}",
                err
            )
        })?;
    Ok(())
}

pub fn update_from_dmg(dmg_path: &str) -> ResultType<()> {
    let update_temp_dir = get_update_temp_dir_string();
    println!("Starting update from DMG: {}", dmg_path);
    let update_result = (|| {
        let copied_dmg = copy_dmg_to_update_temp_file(dmg_path)?;
        let guard = attach_dmg(&copied_dmg.to_string_lossy())?;
        update_me_from_app_dir(format!(
            "{}/{}.app",
            guard.mount_point(),
            crate::get_app_name()
        ))
    })();
    try_remove_temp_update_dir(Some(&update_temp_dir));
    update_result?;
    println!("Update process started");
    Ok(())
}

pub fn update_to_verified_dmg(
    file: &str,
    expected_sha256: &str,
    expected_size: Option<u64>,
) -> ResultType<()> {
    let verified_dmg = copy_and_verify_dmg_file(file, expected_sha256, expected_size)?;
    update_from_verified_dmg(&verified_dmg)?;
    // Remove the private DMG copy before this process exits.
    drop(verified_dmg);
    quit_gui();
    Ok(())
}

fn update_from_verified_dmg(verified_dmg: &VerifiedDmg) -> ResultType<()> {
    println!("Starting update from verified DMG");
    update_me_from_source(verified_dmg_update_source(verified_dmg)?)?;
    println!("Update process started");
    Ok(())
}

fn backup_update_plist(source: &str, backup: &str) -> ResultType<()> {
    match std::fs::symlink_metadata(source) {
        Ok(metadata) => {
            if !metadata.file_type().is_file() {
                bail!("[root-update] plist is not a regular file: {}", source);
            }
            std::fs::copy(source, backup)?;
            Ok(())
        }
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => {
            bail!("[root-update] required installed plist is missing: {}", source)
        }
        Err(err) => Err(err.into()),
    }
}

fn validate_update_tree(path: &Path, framework_root: Option<&Path>) -> ResultType<()> {
    let metadata = std::fs::symlink_metadata(path)?;
    if metadata.file_type().is_symlink() {
        // Frameworks legitimately use internal symlinks (Resources,
        // Versions/Current), but never allow a link to leave its framework.
        let Some(framework_root) = framework_root else {
            bail!("[root-update] symlink outside framework: {}", path.display());
        };
        let target = std::fs::read_link(path)?;
        let target = if target.is_absolute() {
            target
        } else {
            path.parent().unwrap_or(Path::new("/")).join(target)
        };
        let target = std::fs::canonicalize(target)?;
        let framework_root = std::fs::canonicalize(framework_root)?;
        if target.starts_with(&framework_root) {
            return Ok(());
        }
        bail!("[root-update] symlink in update bundle: {}", path.display());
    }
    if metadata.file_type().is_dir() {
        for entry in std::fs::read_dir(path)? {
            let child = entry?.path();
            let child_framework_root = if child
                .file_name()
                .and_then(|name| name.to_str())
                .is_some_and(|name| name.ends_with(".framework"))
                && std::fs::symlink_metadata(&child)?.file_type().is_dir()
            {
                Some(child.as_path())
            } else {
                framework_root
            };
            validate_update_tree(&child, child_framework_root)?;
        }
    } else if !metadata.file_type().is_file() {
        bail!(
            "[root-update] unsupported file in update bundle: {}",
            path.display()
        );
    }
    Ok(())
}

fn read_bundle_plist_value(app: &Path, key: &str) -> ResultType<String> {
    let info_plist = app.join("Contents/Info.plist");
    let plist_command = format!("Print :{key}");
    let output = Command::new("/usr/libexec/PlistBuddy")
        .args(["-c", plist_command.as_str()])
        .arg(info_plist)
        .output()?;
    if !output.status.success() {
        bail!(
            "[root-update] failed to read bundle plist value {key}: {}",
            String::from_utf8_lossy(&output.stderr).trim()
        );
    }
    let value = String::from_utf8(output.stdout)
        .map_err(|err| anyhow!("[root-update] bundle plist value {key} is not UTF-8: {err}"))?;
    if value.trim().is_empty() {
        bail!("[root-update] bundle plist value {key} is empty");
    }
    Ok(value.trim().to_owned())
}

fn verify_update_app_identity(installed: &Path, candidate: &Path) -> ResultType<()> {
    let installed_id = read_bundle_plist_value(installed, "CFBundleIdentifier")?;
    let candidate_id = read_bundle_plist_value(candidate, "CFBundleIdentifier")?;
    if installed_id != candidate_id {
        bail!("[root-update] candidate bundle identifier mismatch");
    }
    Ok(())
}

/// Performs a silent update from a DMG file without any osascript dialog.
/// Must be called from a process running as root (e.g. the service binary).
pub fn update_from_dmg_as_root(dmg_path: &str, expected_version: &str) -> ResultType<()> {
    let app_name = crate::get_app_name();
    validate_install_app_name(&app_name)?;
    let app_bundle = format!("/Applications/{}.app", app_name);
    let tmp_dir_output = std::process::Command::new("/usr/bin/mktemp")
        .args(&["-d", "/tmp/.rustdeskupdate-root-XXXXXX"])
        .output()?;
    let tmp_dir = String::from_utf8(tmp_dir_output.stdout)
        .map_err(|e| anyhow!("[root-update] mktemp output error: {}", e))?
        .trim()
        .to_string();
    if tmp_dir.is_empty() {
        bail!("[root-update] Failed to create temp directory");
    }
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&tmp_dir, std::fs::Permissions::from_mode(0o700))?;
    }
    let full_name = crate::get_full_name();
    let agent_plist = format!("/Library/LaunchAgents/{}_server.plist", full_name);
    let daemon_plist = format!("/Library/LaunchDaemons/{}_service.plist", full_name);

    log::info!("[root-update] Starting silent root update from {}", dmg_path);
    // Check sessions before extracting to avoid unnecessary work
    if !crate::updater::has_no_active_conns_ipc() {
        bail!("[root-update] Active session detected, deferring update.");
    }
    // Extract DMG to temp dir
    extract_dmg_into_existing_dir(dmg_path, &tmp_dir)?;
    let src_app = format!("{}/{}.app", tmp_dir, app_name);
    log::info!("[root-update] DMG extracted to {}", tmp_dir);
    validate_update_tree(Path::new(&src_app), None)?;
    verify_update_app_identity(Path::new(&app_bundle), Path::new(&src_app))?;

    // Bind the downloaded asset to the version returned by the update
    // service before changing plists or executing anything from the staged
    // bundle. A release asset with the right filename but the wrong bundle
    // must not be allowed to replace the installed application.
    let info_plist = format!("{}/Contents/Info.plist", src_app);
    let staged_version_result = (|| -> ResultType<String> {
        let output = Command::new("/usr/libexec/PlistBuddy")
            .args(["-c", "Print :CFBundleShortVersionString", &info_plist])
            .output()?;
        if !output.status.success() {
            bail!(
                "[root-update] failed to read staged bundle version: {}",
                String::from_utf8_lossy(&output.stderr).trim()
            );
        }
        let version = String::from_utf8(output.stdout)
            .map_err(|err| anyhow!("[root-update] staged bundle version is not UTF-8: {}", err))?;
        if version.trim().is_empty() {
            bail!("[root-update] staged bundle version is empty");
        }
        Ok(version.trim().to_owned())
    })();
    let staged_version = match staged_version_result {
        Ok(version) => version,
        Err(err) => {
            if let Err(cleanup_err) = std::fs::remove_dir_all(&tmp_dir) {
                log::warn!(
                    "[root-update] Failed to remove temp dir {}: {}",
                    tmp_dir,
                    cleanup_err
                );
            }
            return Err(err);
        }
    };
    if staged_version != expected_version {
        if let Err(err) = std::fs::remove_dir_all(&tmp_dir) {
            log::warn!(
                "[root-update] Failed to remove temp dir {}: {}",
                tmp_dir,
                err
            );
        }
        bail!(
            "[root-update] staged bundle version mismatch: expected {:?}, found {:?}",
            expected_version,
            staged_version
        );
    }

    // A leftover backup makes `mv app app.bak` nest the live bundle inside
    // the old directory instead of creating a transaction backup. Never
    // overwrite or guess at recovery state left by an earlier interrupted
    // update; require an administrator to inspect it first.
    let app_backup = format!("{}.bak", app_bundle);
    let failed_bundle = format!("{}.failed-update", app_bundle);
    for recovery_path in [&app_backup, &failed_bundle] {
        match std::fs::symlink_metadata(recovery_path) {
            Ok(_) => {
                let _ = std::fs::remove_dir_all(&tmp_dir);
                bail!(
                    "[root-update] stale application recovery path requires inspection: {}",
                    recovery_path
                );
            }
            Err(err) if err.kind() == std::io::ErrorKind::NotFound => {}
            Err(err) => {
                let _ = std::fs::remove_dir_all(&tmp_dir);
                return Err(err.into());
            }
        }
    }

    // Backup current plists before overwriting — needed for restore on reload failure
    let daemon_plist_bak = format!("{}/daemon_plist.bak", tmp_dir);
    let agent_plist_bak = format!("{}/agent_plist.bak", tmp_dir);
    // Backups are part of the update transaction. Do not allow the new
    // service binary to overwrite either live plist unless both installed
    // definitions have been captured successfully.
    backup_update_plist(&daemon_plist, &daemon_plist_bak)?;
    backup_update_plist(&agent_plist, &agent_plist_bak)?;

    // Ensure the staged release contains the service executable before we
    // proceed. Plist generation itself is done in this already-root process;
    // launching a freshly extracted service binary from /tmp is not required.
    let new_service = format!("{}/Contents/MacOS/service", src_app);
    if !std::path::Path::new(&new_service).is_file() {
        bail!("[root-update] staged service binary is missing: {}", new_service);
    }
    // The new binary writes its own plist definitions after the bundle is
    // moved into its final root-owned location.  This avoids executing code
    // directly from /tmp while ensuring the plist matches the new release.

    // Final session check after extraction — minimize race window
    if !crate::updater::has_no_active_conns_ipc() {
        let _ = std::fs::remove_dir_all(&tmp_dir);
        bail!("[root-update] Active session detected after extraction, deferring update.");
    }

    // Let the detached-script launch settle before taking the affected-user
    // snapshot. The final IPC check then happens after the delay and as close
    // as possible to stopping those exact launchd domains.
    std::thread::sleep(std::time::Duration::from_secs(3));
    if !crate::updater::has_no_active_conns_ipc() {
        bail!("[root-update] active session started before update launch");
    }
    let logged_in_uids = get_logged_in_uids();
    // UIDs are parsed as integers before embedding in the root-run shell
    // script, so they cannot alter its command structure.
    let uid_list = logged_in_uids
        .iter()
        .map(u32::to_string)
        .collect::<Vec<_>>()
        .join(" ");

    // Write a shell script that runs detached after this function returns.
    // We cannot directly replace /Applications/RustDesk.app while it is running,
    // so we spawn a script that waits, kills processes, copies, and restarts.
    let daemon_label = format!("{}_service", full_name);
    let agent_label = format!("{}_server", full_name);
    let script_path = format!("{}/rustdesk_update.sh", tmp_dir);
    let script = format!(
        r#"#!/bin/sh
rollback_done=0
bundle_swapped=0
bootstrap_agent() {{
    agent_uid="$1"
    if [ "$agent_uid" != "0" ]; then
        launchctl bootstrap gui/"$agent_uid" "{agent_plist}" 2>/dev/null || \
            launchctl bootstrap user/"$agent_uid" "{agent_plist}" 2>/dev/null || \
            launchctl load -w "{agent_plist}" 2>/dev/null
    else
        # At the login window there is no gui/0 domain.  launchctl load uses
        # the plist's LoginWindow/Aqua session policy instead.
        launchctl load -w -S LoginWindow "{agent_plist}" 2>/dev/null || \
            launchctl load -w "{agent_plist}" 2>/dev/null
    fi
}}
bootstrap_agents() {{
    for agent_uid in {uid_list}; do
        bootstrap_agent "$agent_uid" || return 1
    done
}}
loginwindow_asid() {{
    root_user_info=$(launchctl print user/0 2>/dev/null || true)
    root_login_asid=$(printf '%s\n' "$root_user_info" | \
        awk '/^[[:space:]]*asid = [0-9]+[[:space:]]*$/ {{print $3; exit}}')
    case "$root_login_asid" in
        ''|*[!0-9]*) return 1 ;;
    esac
    printf '%s\n' "$root_login_asid"
}}
bootout_agents() {{
    # Legacy launchctl commands can report success despite operational
    # failure. Treat these as requests; stop_agents verifies the result.
    stopping_loginwindow_asid=""
    for agent_uid in {uid_list}; do
        if [ "$agent_uid" != "0" ]; then
            launchctl bootout gui/"$agent_uid"/{agent_label} 2>/dev/null || true
            launchctl bootout user/"$agent_uid"/{agent_label} 2>/dev/null || true
        else
            # LoginWindow jobs run in a login/<asid> domain even though
            # legacy root `launchctl load` is issued from the system context.
            # Remove every applicable registration before killing the process
            # so KeepAlive cannot immediately respawn it.
            launchctl unload -w -S LoginWindow "{agent_plist}" 2>/dev/null || true
            stopping_loginwindow_asid=$(loginwindow_asid || true)
            if [ -n "$stopping_loginwindow_asid" ]; then
                launchctl bootout login/"$stopping_loginwindow_asid"/{agent_label} 2>/dev/null || true
            fi
            launchctl bootout user/0/{agent_label} 2>/dev/null || true
            launchctl bootout system/{agent_label} 2>/dev/null || true
            launchctl unload -w "{agent_plist}" 2>/dev/null || true
        fi
    done
}}
find_agent_pid() {{
    agent_uid="$1"
    for candidate_pid in $(pgrep -u "$agent_uid" -x {app_name} 2>/dev/null || true); do
        process_args=$(ps -p "$candidate_pid" -o args= 2>/dev/null || true)
        if printf '%s\n' "$process_args" | grep -F "/Applications/{app_name}.app/Contents/MacOS/{app_name}" >/dev/null && \
           printf '%s\n' "$process_args" | grep -E '(^|[[:space:]])--server([[:space:]]|$)' >/dev/null; then
            printf '%s\n' "$candidate_pid"
            return 0
        fi
    done
    return 1
}}
launchd_agent_pid() {{
    agent_uid="$1"
    agent_info=$(launchctl print gui/"$agent_uid"/{agent_label} 2>/dev/null || \
        launchctl print user/"$agent_uid"/{agent_label} 2>/dev/null || true)
    agent_job_pid=$(printf '%s\n' "$agent_info" | awk '/^[[:space:]]*pid = / {{print $3; exit}}')
    if [ -n "$agent_job_pid" ] && \
       printf '%s\n' "$agent_info" | grep -E '^[[:space:]]*state = running[[:space:]]*$' >/dev/null; then
        printf '%s\n' "$agent_job_pid"
        return 0
    fi
    return 1
}}
agent_pid_for_uid() {{
    agent_uid="$1"
    if [ "$agent_uid" = "0" ]; then
        # LoginWindow agents have no ordinary gui/0 bootstrap domain. Locate
        # the root-owned --server process and validate it below instead.
        find_agent_pid "$agent_uid"
    else
        launchd_agent_pid "$agent_uid"
    fi
}}
agent_process_matches() {{
    agent_uid="$1"
    agent_pid="$2"
    process_uid=$(ps -p "$agent_pid" -o uid= 2>/dev/null | tr -d '[:space:]')
    process_args=$(ps -p "$agent_pid" -o args= 2>/dev/null || true)
    [ "$process_uid" = "$agent_uid" ] && \
        printf '%s\n' "$process_args" | grep -F "/Applications/{app_name}.app/Contents/MacOS/{app_name}" >/dev/null && \
        printf '%s\n' "$process_args" | grep -E '(^|[[:space:]])--server([[:space:]]|$)' >/dev/null
}}
capture_stopping_agent_pids() {{
    stopping_agent_pids=""
    for agent_uid in {uid_list}; do
        for candidate_pid in $(pgrep -u "$agent_uid" -x {app_name} 2>/dev/null || true); do
            if agent_process_matches "$agent_uid" "$candidate_pid"; then
                stopping_agent_pids="$stopping_agent_pids $candidate_pid"
            fi
        done
    done
}}
terminate_agent_processes() {{
    for agent_uid in {uid_list}; do
        for candidate_pid in $(pgrep -u "$agent_uid" -x {app_name} 2>/dev/null || true); do
            if agent_process_matches "$agent_uid" "$candidate_pid"; then
                kill -KILL "$candidate_pid" 2>/dev/null || true
            fi
        done
    done
}}
terminate_user_bundle_processes() {{
    for agent_uid in {uid_list}; do
        for candidate_pid in $(pgrep -u "$agent_uid" -x {app_name} 2>/dev/null || true); do
            process_args=$(ps -p "$candidate_pid" -o args= 2>/dev/null || true)
            if printf '%s\n' "$process_args" | grep -F "/Applications/{app_name}.app/" >/dev/null; then
                kill -KILL "$candidate_pid" 2>/dev/null || true
            fi
        done
    done
}}
user_bundle_processes_absent() {{
    for agent_uid in {uid_list}; do
        for candidate_pid in $(pgrep -u "$agent_uid" -x {app_name} 2>/dev/null || true); do
            process_args=$(ps -p "$candidate_pid" -o args= 2>/dev/null || true)
            if printf '%s\n' "$process_args" | grep -F "/Applications/{app_name}.app/" >/dev/null; then
                return 1
            fi
        done
    done
    return 0
}}
stop_user_bundle_processes() {{
    terminate_user_bundle_processes
    for _ in $(/usr/bin/seq 1 30); do
        if user_bundle_processes_absent; then
            sleep 2
            user_bundle_processes_absent && return 0
        fi
        terminate_user_bundle_processes
        sleep 1
    done
    return 1
}}
agent_jobs_absent() {{
    for agent_uid in {uid_list}; do
        if [ "$agent_uid" != "0" ]; then
            if launchctl print gui/"$agent_uid"/{agent_label} >/dev/null 2>&1 || \
               launchctl print user/"$agent_uid"/{agent_label} >/dev/null 2>&1; then
                return 1
            fi
        else
            if launchctl print system/{agent_label} >/dev/null 2>&1 || \
               launchctl print user/0/{agent_label} >/dev/null 2>&1; then
                return 1
            fi
            if [ -n "$stopping_loginwindow_asid" ] && \
               launchctl print login/"$stopping_loginwindow_asid"/{agent_label} >/dev/null 2>&1; then
                return 1
            fi
        fi
        find_agent_pid "$agent_uid" >/dev/null 2>&1 && return 1
    done
    return 0
}}
captured_agent_pids_gone() {{
    for stopped_pid in $stopping_agent_pids; do
        kill -0 "$stopped_pid" 2>/dev/null && return 1
    done
    return 0
}}
agents_stopped() {{
    captured_agent_pids_gone && agent_jobs_absent
}}
stop_agents() {{
    bootout_agents
    terminate_agent_processes
    for _ in $(/usr/bin/seq 1 30); do
        if agents_stopped; then
            sleep 2
            agents_stopped && return 0
        fi
        terminate_agent_processes
        sleep 1
    done
    return 1
}}
capture_agent_snapshot() {{
    agent_pids=""
    for agent_uid in {uid_list}; do
        agent_pid=$(agent_pid_for_uid "$agent_uid" || true)
        [ -n "$agent_pid" ] || return 1
        [ -S "/tmp/{app_name}-$agent_uid/ipc" ] || return 1
        kill -0 "$agent_pid" 2>/dev/null || return 1
        agent_process_matches "$agent_uid" "$agent_pid" || return 1
        agent_pids="$agent_pids $agent_uid:$agent_pid"
    done
    return 0
}}
agent_snapshot_stable() {{
    for agent_entry in $agent_pids; do
        agent_uid=$(printf '%s\n' "$agent_entry" | cut -d: -f1)
        expected_pid=$(printf '%s\n' "$agent_entry" | cut -d: -f2)
        current_pid=$(agent_pid_for_uid "$agent_uid" || true)
        [ -n "$current_pid" ] && [ "$current_pid" = "$expected_pid" ] || return 1
        [ -S "/tmp/{app_name}-$agent_uid/ipc" ] || return 1
        kill -0 "$current_pid" 2>/dev/null || return 1
        agent_process_matches "$agent_uid" "$current_pid" || return 1
    done
    return 0
}}
agent_ready() {{
    for _ in $(/usr/bin/seq 1 30); do
        if capture_agent_snapshot; then
            sleep 2
            agent_snapshot_stable && return 0
        fi
        sleep 1
    done
    return 1
}}
daemon_snapshot_stable() {{
    stable_daemon_info=$(launchctl print system/{daemon_label} 2>/dev/null || true)
    stable_daemon_pid=$(printf '%s\n' "$stable_daemon_info" | awk '/^[[:space:]]*pid = / {{print $3; exit}}')
    [ -n "$daemon_pid" ] && \
        [ "$stable_daemon_pid" = "$daemon_pid" ] && \
        printf '%s\n' "$stable_daemon_info" | grep -E '^[[:space:]]*state = running[[:space:]]*$' >/dev/null && \
        [ -S "/tmp/{app_name}-service/ipc_service" ] && \
        kill -0 "$daemon_pid" 2>/dev/null
}}
daemon_ready() {{
    daemon_pid=""
    for _ in $(/usr/bin/seq 1 30); do
        daemon_info=$(launchctl print system/{daemon_label} 2>/dev/null || true)
        daemon_pid=$(printf '%s\n' "$daemon_info" | awk '/^[[:space:]]*pid = / {{print $3; exit}}')
        if [ -n "$daemon_pid" ] && \
           printf '%s\n' "$daemon_info" | grep -E '^[[:space:]]*state = running[[:space:]]*$' >/dev/null && \
           [ -S "/tmp/{app_name}-service/ipc_service" ] && \
           kill -0 "$daemon_pid" 2>/dev/null; then
            sleep 2
            daemon_snapshot_stable && return 0
        fi
        sleep 1
    done
    return 1
}}
capture_stopping_daemon_pid() {{
    stopping_daemon_info=$(launchctl print system/{daemon_label} 2>/dev/null || true)
    stopping_daemon_pid=$(printf '%s\n' "$stopping_daemon_info" | awk '/^[[:space:]]*pid = / {{print $3; exit}}')
}}
daemon_stopped() {{
    if [ -n "$stopping_daemon_pid" ] && kill -0 "$stopping_daemon_pid" 2>/dev/null; then
        return 1
    fi
    ! launchctl print system/{daemon_label} >/dev/null 2>&1
}}
stop_daemon() {{
    capture_stopping_daemon_pid
    # Command status is advisory. daemon_stopped verifies that both the
    # captured process generation and launchd registration are gone.
    launchctl bootout system/{daemon_label} 2>/dev/null || \
        launchctl unload -w "{daemon_plist}" 2>/dev/null || true
    for _ in $(/usr/bin/seq 1 30); do
        if daemon_stopped; then
            sleep 2
            daemon_stopped && return 0
        fi
        sleep 1
    done
    return 1
}}
write_new_plists() {{
    /Applications/{app_name}.app/Contents/MacOS/service --write-plists \
        >"{tmp_dir}/write-plists.log" 2>&1 &
    write_pid=$!
    for _ in $(/usr/bin/seq 1 60); do
        if ! kill -0 "$write_pid" 2>/dev/null; then
            wait "$write_pid"
            return $?
        fi
        sleep 1
    done
    kill -TERM "$write_pid" 2>/dev/null || true
    sleep 1
    kill -KILL "$write_pid" 2>/dev/null || true
    wait "$write_pid" 2>/dev/null || true
    return 124
}}
restore_old_bundle() {{
    [ "$bundle_swapped" -eq 1 ] || return 0
    if [ ! -d "{app_bundle}.bak" ] || [ -L "{app_bundle}.bak" ]; then
        echo "[root-update] CRITICAL: valid application backup is unavailable" >> {tmp_dir}/rustdesk_root_update.log
        return 1
    fi
    if [ -e "{app_bundle}" ] || [ -L "{app_bundle}" ]; then
        if [ -e "{app_bundle}.failed-update" ] || [ -L "{app_bundle}.failed-update" ] || \
           ! mv "{app_bundle}" "{app_bundle}.failed-update"; then
            echo "[root-update] CRITICAL: could not vacate failed bundle safely" >> {tmp_dir}/rustdesk_root_update.log
            return 1
        fi
    fi
    if ! mv "{app_bundle}.bak" "{app_bundle}"; then
        echo "[root-update] CRITICAL: failed to restore application bundle" >> {tmp_dir}/rustdesk_root_update.log
        if [ ! -e "{app_bundle}" ] && [ ! -L "{app_bundle}" ]; then
            mv "{app_bundle}.failed-update" "{app_bundle}" 2>/dev/null || true
        fi
        return 1
    fi
    rm -rf "{app_bundle}.failed-update" 2>/dev/null || true
    bundle_swapped=0
    return 0
}}
rollback_transaction() {{
    # Rollback restores and verifies unattended service state. It does not
    # guarantee relaunching GUI windows that were stopped by the transaction.
    [ "$rollback_done" -eq 0 ] || return 0
    rollback_done=1
    restore_failed=0
    stop_daemon || restore_failed=1
    capture_stopping_agent_pids
    stop_agents || restore_failed=1
    restore_old_bundle || restore_failed=1
    cp "{daemon_plist_bak}" "{daemon_plist}" || restore_failed=1
    cp "{agent_plist_bak}" "{agent_plist}" || restore_failed=1
    touch /var/root/.rustdeskupdate_failed || restore_failed=1
    if ! launchctl load -w "{daemon_plist}" 2>/dev/null && \
       ! launchctl bootstrap system "{daemon_plist}" 2>/dev/null; then
        restore_failed=1
    fi
    daemon_ready || restore_failed=1
    bootstrap_agents || restore_failed=1
    agent_ready || restore_failed=1
    if [ "$restore_failed" -eq 0 ] && \
       {{ ! daemon_snapshot_stable || ! agent_snapshot_stable; }}; then
        restore_failed=1
    fi
    if [ "$restore_failed" -ne 0 ]; then
        echo "[root-update] CRITICAL: rollback restoration failed" >> {tmp_dir}/rustdesk_root_update.log
    else
        echo "[root-update] Rollback daemon and agents verified healthy" >> {tmp_dir}/rustdesk_root_update.log
    fi
}}
trap rollback_transaction EXIT
gui_uids=""
for agent_uid in {uid_list}; do
    for pid in $(pgrep -u "$agent_uid" -x {app_name} || true); do
        process_args=$(ps -p "$pid" -o args= 2>/dev/null || true)
        if printf '%s\n' "$process_args" | grep -F "/Applications/{app_name}.app/" >/dev/null && \
           ! printf '%s\n' "$process_args" | grep -E "(^|[[:space:]])(--server|--service|--update)([[:space:]]|$)" >/dev/null; then
            gui_uids="$gui_uids $agent_uid"
            break
        fi
    done
done
if ! capture_agent_snapshot; then
    echo "[root-update] old LaunchAgent readiness check failed before shutdown" >> {tmp_dir}/rustdesk_root_update.log
    exit 1
fi
capture_stopping_agent_pids
if ! stop_daemon; then
    echo "[root-update] daemon did not stop before bundle swap" >> {tmp_dir}/rustdesk_root_update.log
    exit 1
fi
if ! stop_agents; then
    echo "[root-update] old LaunchAgent did not stop before bundle swap" >> {tmp_dir}/rustdesk_root_update.log
    exit 1
fi
# Agents have already been verified absent. Stop and verify any remaining GUI
# processes as well so no process keeps the old bundle mapped across the swap.
if ! stop_user_bundle_processes; then
    echo "[root-update] RustDesk GUI process did not stop before bundle swap" >> {tmp_dir}/rustdesk_root_update.log
    exit 1
fi
staged_bundle="{tmp_dir}/staged.app"
if [ -e "$staged_bundle" ] || [ -L "$staged_bundle" ]; then
    echo "[root-update] staged bundle path already exists, aborting" >> {tmp_dir}/rustdesk_root_update.log
    exit 1
fi
if ! ditto {src_app} "$staged_bundle" 2>/dev/null; then
    echo "[root-update] ditto failed, aborting update" >> {tmp_dir}/rustdesk_root_update.log
    rm -rf "$staged_bundle"
    exit 1
fi
# Validate staged bundle before atomic swap
if [ ! -d "$staged_bundle/Contents/MacOS" ] || \
   [ ! -f "$staged_bundle/Contents/MacOS/{app_name}" ] || \
   [ ! -f "$staged_bundle/Contents/MacOS/service" ] || \
   [ ! -f "$staged_bundle/Contents/Info.plist" ]; then
    echo "[root-update] staged bundle validation failed, aborting" >> {tmp_dir}/rustdesk_root_update.log
    rm -rf "$staged_bundle"
    exit 1
fi
if ! mv {app_bundle} {app_bundle}.bak; then
    echo "[root-update] backup mv failed, aborting" >> {tmp_dir}/rustdesk_root_update.log
    rm -rf "$staged_bundle"
    exit 1
fi
bundle_swapped=1
if ! mv "$staged_bundle" {app_bundle}; then
    echo "[root-update] replacement mv failed, restoring backup" >> {tmp_dir}/rustdesk_root_update.log
    exit 1
fi
# Install the entire bundle as root-owned.  The LaunchDaemon executes code
# from this bundle, so no nested framework, helper, or resource may remain
# user-writable.
if ! chown -R root:wheel {app_bundle} || ! chmod -R go-w {app_bundle}; then
    echo "[root-update] chown failed, restoring backup" >> {tmp_dir}/rustdesk_root_update.log
    exit 1
fi
xattr -r -d com.apple.quarantine {app_bundle} || true
# Keep root-executed files AND entire ancestor chain root-owned — prevent privilege escalation
if ! chown root:wheel {app_bundle} || \
   ! chmod 755 {app_bundle} || \
   ! chown root:wheel {app_bundle}/Contents || \
   ! chmod 755 {app_bundle}/Contents || \
   ! chown root:wheel {app_bundle}/Contents/MacOS || \
   ! chmod 755 {app_bundle}/Contents/MacOS || \
   ! chown root:wheel {app_bundle}/Contents/MacOS/service || \
   ! chmod 755 {app_bundle}/Contents/MacOS/service || \
   ! chown root:wheel {app_bundle}/Contents/MacOS/{app_name} || \
   ! chmod 755 {app_bundle}/Contents/MacOS/{app_name}; then
    echo "[root-update] hardening failed, restoring backup" >> {tmp_dir}/rustdesk_root_update.log
    exit 1
fi
# Generate launchd definitions from the new, final-location binary.  The
# subprocess is bounded and its output is retained for diagnosis; failure
# causes the existing bundle/plists to be restored by the EXIT trap.
if ! write_new_plists; then
    echo "[root-update] CRITICAL: new binary failed to write plists" >> {tmp_dir}/rustdesk_root_update.log
    cat "{tmp_dir}/write-plists.log" >> {tmp_dir}/rustdesk_root_update.log 2>/dev/null || true
    exit 1
fi
echo "[root-update] Plist definitions written by new binary" >> {tmp_dir}/rustdesk_root_update.log
# Check daemon registration and readiness BEFORE removing backup.  launchctl
# load/bootstrap only registers the job; the service can still exit immediately.
if ! launchctl load -w {daemon_plist} 2>/dev/null && \
   ! launchctl bootstrap system {daemon_plist} 2>/dev/null; then
    echo "[root-update] CRITICAL: daemon reload failed, restoring backup" >> {tmp_dir}/rustdesk_root_update.log
    exit 1
fi
if ! daemon_ready; then
    echo "[root-update] CRITICAL: daemon failed readiness check, restoring" >> {tmp_dir}/rustdesk_root_update.log
    exit 1
fi
# Bootstrap agent BEFORE removing backup — needed for rollback on failure.
# This also uses launchctl load for the login-window/no-console-user case.
if ! bootstrap_agents || ! agent_ready; then
    echo "[root-update] CRITICAL: agent bootstrap failed, rolling back" >> {tmp_dir}/rustdesk_root_update.log
    exit 1
fi
# Recheck daemon liveness after the agent is restored and immediately before
# deleting the only rollback bundle.
if ! daemon_snapshot_stable || ! agent_snapshot_stable; then
    echo "[root-update] CRITICAL: daemon or agent stopped before commit, restoring" >> {tmp_dir}/rustdesk_root_update.log
    exit 1
fi
# Only remove backup after BOTH daemon AND agent confirmed running
rollback_done=1
bundle_swapped=0
if ! rm -rf "{app_bundle}.bak"; then
    echo "[root-update] WARNING: committed update but could not remove backup" >> {tmp_dir}/rustdesk_root_update.log
fi
for gui_uid in $gui_uids; do
    launchctl asuser "$gui_uid" open -a "{app_bundle}" || true
done
echo "[root-update] Done!" >> {tmp_dir}/rustdesk_root_update.log
rm -rf {tmp_dir}
"#,
        app_name = app_name,
        app_bundle = app_bundle,
        src_app = src_app,
        uid_list = uid_list,
        daemon_plist = daemon_plist,
        agent_plist = agent_plist,
        tmp_dir = tmp_dir,
        daemon_label = daemon_label,
        agent_label = agent_label,
        daemon_plist_bak = daemon_plist_bak,
        agent_plist_bak = agent_plist_bak,
    );

    {
        use std::io::Write;
        if let Err(err) = std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&script_path)
            .and_then(|mut f| f.write_all(script.as_bytes()))
        {
            return Err(err.into());
        }
    }
    match Command::new("/bin/chmod")
        .args(&["+x", &script_path])
        .status()
    {
        Ok(status) if status.success() => {}
        Ok(status) => {
            bail!(
                "[root-update] failed to make update script executable: {}",
                status
            );
        }
        Err(err) => {
            return Err(err.into());
        }
    }
    // Reject session changes observed before launch, but this snapshot is
    // best-effort: it is not atomic with shutdown in the detached script.
    if get_logged_in_uids() != logged_in_uids {
        bail!("[root-update] GUI session set changed before update launch");
    }
    if !crate::updater::has_no_active_conns_ipc() {
        bail!("[root-update] active session started before update launch");
    }
    if let Err(err) = Command::new("/bin/bash")
        .arg(&script_path)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .process_group(0)
        .spawn()
    {
        return Err(err.into());
    }

    log::info!("[root-update] Update script launched.");
    Ok(())
}

fn extract_dmg_into_existing_dir(dmg_path: &str, target_dir: &str) -> ResultType<()> {
    let target_path = Path::new(target_dir);
    if !target_path.exists() {
        bail!(
            "[root-update] Temp directory does not exist: {:?}",
            target_path
        );
    }
    extract_dmg_inner(dmg_path, target_dir)
}

fn verified_dmg_update_source(verified_dmg: &VerifiedDmg) -> ResultType<UpdateSource> {
    verify_stored_dmg(verified_dmg)?;
    Ok(UpdateSource::VerifiedDmg {
        path: verified_dmg_path(verified_dmg)?.to_owned(),
        expected_sha256: verified_dmg.expected_sha256.clone(),
    })
}

pub fn get_double_click_time() -> u32 {
    // to-do: https://github.com/servo/core-foundation-rs/blob/786895643140fa0ee4f913d7b4aeb0c4626b2085/cocoa/src/appkit.rs#L2823
    500 as _
}

pub fn hide_dock() {
    unsafe {
        NSApp().setActivationPolicy_(NSApplicationActivationPolicyAccessory);
    }
}

#[inline]
#[allow(dead_code)]
fn get_server_start_time_of(p: &Process, path: &Path) -> Option<i64> {
    let cmd = p.cmd();
    if cmd.len() <= 1 {
        return None;
    }
    if &cmd[1] != "--server" {
        return None;
    }
    let Ok(cur) = std::fs::canonicalize(p.exe()) else {
        return None;
    };
    if &cur != path {
        return None;
    }
    Some(p.start_time() as _)
}

#[inline]
#[allow(dead_code)]
fn get_server_start_time(sys: &mut System, path: &Path) -> Option<(i64, Pid)> {
    sys.refresh_processes_specifics(ProcessRefreshKind::new());
    for (_, p) in sys.processes() {
        if let Some(t) = get_server_start_time_of(p, path) {
            return Some((t, p.pid() as _));
        }
    }
    None
}

pub fn handle_application_should_open_untitled_file() {
    hbb_common::log::debug!("icon clicked on finder");
    let x = std::env::args().nth(1).unwrap_or_default();
    if x == "--server" || x == "--cm" || x == "--tray" {
        std::thread::spawn(move || crate::handle_url_scheme("".to_lowercase()));
    }
}

/// Get all resolutions of the display. The resolutions are:
/// 1. Sorted by width and height in descending order, with duplicates removed.
/// 2. Filtered out if the width is less than 800 (800x600) if there are too many (e.g., >15).
/// 3. Contain HiDPI resolutions and the real resolutions.
///
/// We don't need to distinguish between HiDPI and real resolutions.
/// When the controlling side changes the resolution, it will call `change_resolution_directly()`.
/// `change_resolution_directly()` will try to use the HiDPI resolution first.
/// This is how teamviewer does it for now.
///
/// If we need to distinguish HiDPI and real resolutions, we can add a flag to the `Resolution` struct.
pub fn resolutions(name: &str) -> Vec<Resolution> {
    let mut v = vec![];
    if let Ok(display) = name.parse::<u32>() {
        let mut num = 0;
        unsafe {
            if YES == MacGetModeNum(display, &mut num) {
                let (mut widths, mut heights, mut _hidpis) =
                    (vec![0; num as _], vec![0; num as _], vec![NO; num as _]);
                let mut real_num = 0;
                if YES
                    == MacGetModes(
                        display,
                        widths.as_mut_ptr(),
                        heights.as_mut_ptr(),
                        _hidpis.as_mut_ptr(),
                        num,
                        &mut real_num,
                    )
                {
                    if real_num <= num {
                        v = (0..real_num)
                            .map(|i| Resolution {
                                width: widths[i as usize] as _,
                                height: heights[i as usize] as _,
                                ..Default::default()
                            })
                            .collect::<Vec<_>>();
                        // Sort by (w, h), desc
                        v.sort_by(|a, b| {
                            if a.width == b.width {
                                b.height.cmp(&a.height)
                            } else {
                                b.width.cmp(&a.width)
                            }
                        });
                        // Remove duplicates
                        v.dedup_by(|a, b| a.width == b.width && a.height == b.height);
                        // Filter out the ones that are less than width 800 (800x600) if there are too many.
                        // We can also do this filtering on the client side, but it is better not to change the client side to reduce the impact.
                        if v.len() > 15 {
                            // Most width > 800, so it's ok to remove the small ones.
                            v.retain(|r| r.width >= 800);
                        }
                        if v.len() > 15 {
                            // Ignore if the length is still too long.
                        }
                    }
                }
            }
        }
    }
    v
}

pub const REFRESH_RATE_TOLERANCE: f64 = 0.5;

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct DisplayModeSnapshot {
    pub width: u32,
    pub height: u32,
    pub is_hidpi: bool,
    pub refresh_rate: f64,
}

impl DisplayModeSnapshot {
    pub fn matches(&self, target: &Self) -> bool {
        if self.width != target.width
            || self.height != target.height
            || self.is_hidpi != target.is_hidpi
        {
            return false;
        }
        if target.refresh_rate > 0.0 {
            (self.refresh_rate - target.refresh_rate).abs() < REFRESH_RATE_TOLERANCE
        } else {
            true
        }
    }
}

pub(crate) fn should_skip_active_change(
    current: &DisplayModeSnapshot,
    width: usize,
    height: usize,
) -> bool {
    current.width as usize == width && current.height as usize == height && current.is_hidpi
}

pub fn current_display_mode(name: &str) -> ResultType<DisplayModeSnapshot> {
    let display = name.parse::<u32>().map_err(|e| anyhow!(e))?;
    unsafe {
        let (mut width, mut height, mut is_hidpi, mut refresh_rate) = (0u32, 0u32, false, 0.0f64);
        if !MacGetModeEx(
            display,
            &mut width,
            &mut height,
            &mut is_hidpi,
            &mut refresh_rate,
        ) {
            bail!("MacGetModeEx failed");
        }
        Ok(DisplayModeSnapshot {
            width,
            height,
            is_hidpi,
            refresh_rate,
        })
    }
}

pub fn restore_display_mode(name: &str, snapshot: &DisplayModeSnapshot) -> ResultType<()> {
    if let Ok(current) = current_display_mode(name) {
        if current.matches(snapshot) {
            return Ok(());
        }
    }
    let display = name.parse::<u32>().map_err(|e| anyhow!(e))?;
    log::info!(
        "Restore display '{}' mode to ({}, {}, hidpi={}, refresh={:.2}Hz)",
        name,
        snapshot.width,
        snapshot.height,
        snapshot.is_hidpi,
        snapshot.refresh_rate
    );
    unsafe {
        if !MacSetModeEx(
            display,
            snapshot.width,
            snapshot.height,
            snapshot.is_hidpi,
            true,
            snapshot.refresh_rate,
        ) {
            bail!(
                "MacSetModeEx failed to restore {}x{} (hidpi={}, refresh={:.2}Hz)",
                snapshot.width,
                snapshot.height,
                snapshot.is_hidpi,
                snapshot.refresh_rate
            );
        }
    }
    Ok(())
}

// Used by atexit shutdown hook: must not log or touch stdout/stderr.
pub(crate) fn restore_display_mode_silent(name: &str, snapshot: &DisplayModeSnapshot) -> bool {
    let Ok(display) = name.parse::<u32>() else {
        return false;
    };
    unsafe {
        let (mut width, mut height, mut is_hidpi, mut refresh_rate) = (0u32, 0u32, false, 0.0f64);
        if MacGetModeEx(
            display,
            &mut width,
            &mut height,
            &mut is_hidpi,
            &mut refresh_rate,
        ) {
            let current = DisplayModeSnapshot {
                width,
                height,
                is_hidpi,
                refresh_rate,
            };
            if current.matches(snapshot) {
                return true;
            }
        }
        MacSetModeEx(
            display,
            snapshot.width,
            snapshot.height,
            snapshot.is_hidpi,
            true,
            snapshot.refresh_rate,
        )
    }
}

pub fn current_resolution(name: &str) -> ResultType<Resolution> {
    let display = name.parse::<u32>().map_err(|e| anyhow!(e))?;
    unsafe {
        let (mut width, mut height) = (0, 0);
        if NO == MacGetMode(display, &mut width, &mut height) {
            bail!("MacGetMode failed");
        }
        Ok(Resolution {
            width: width as _,
            height: height as _,
            ..Default::default()
        })
    }
}

pub fn change_resolution_directly(name: &str, width: usize, height: usize) -> ResultType<()> {
    let display = name.parse::<u32>().map_err(|e| anyhow!(e))?;
    unsafe {
        if NO == MacSetMode(display, width as _, height as _, true) {
            bail!("MacSetMode failed");
        }
    }
    Ok(())
}

pub fn check_super_user_permission() -> ResultType<bool> {
    unsafe { Ok(MacCheckAdminAuthorization() == YES) }
}

pub fn elevate(args: Vec<&str>, prompt: &str) -> ResultType<bool> {
    let cmd = std::env::current_exe()?;
    match cmd.to_str() {
        Some(cmd) => {
            let mut cmd_with_args = cmd.to_string();
            for arg in args {
                cmd_with_args = format!("{} {}", cmd_with_args, arg);
            }
            let script = format!(
                r#"do shell script "{}" with prompt "{}" with administrator privileges"#,
                cmd_with_args, prompt
            );
            match std::process::Command::new("osascript")
                .arg("-e")
                .arg(script)
                .arg(&get_active_username())
                .status()
            {
                Err(e) => {
                    bail!("Failed to run osascript: {}", e);
                }
                Ok(status) => Ok(status.success() && status.code() == Some(0)),
            }
        }
        None => {
            bail!("Failed to get current exe str");
        }
    }
}

pub struct WakeLock(Option<keepawake::AwakeHandle>);

impl WakeLock {
    pub fn new(display: bool, idle: bool, sleep: bool) -> Self {
        WakeLock(
            keepawake::Builder::new()
                .display(display)
                .idle(idle)
                .sleep(sleep)
                .create()
                .ok(),
        )
    }

    pub fn set_display(&mut self, display: bool) -> ResultType<()> {
        self.0
            .as_mut()
            .map(|h| h.set_display(display))
            .ok_or(anyhow!("no AwakeHandle"))?
    }
}

pub(crate) fn get_bundle_id() -> Option<String> {
    unsafe {
        let bundle: id = msg_send![class!(NSBundle), mainBundle];
        if bundle.is_null() {
            return None;
        }

        let bundle_id: id = msg_send![bundle, bundleIdentifier];
        if bundle_id.is_null() {
            return None;
        }

        let c_str: *const std::os::raw::c_char = msg_send![bundle_id, UTF8String];
        if c_str.is_null() {
            return None;
        }

        let bundle_id_str = std::ffi::CStr::from_ptr(c_str)
            .to_string_lossy()
            .to_string();
        Some(bundle_id_str)
    }
}

#[cfg_attr(not(feature = "flutter"), allow(dead_code))]
#[derive(Debug)]
pub(crate) enum VibeInstallError {
    InvalidInstallLocation(String),
    DebugBuildUnsupported(String),
    IntegrityCheckFailed(String),
    PermissionDenied(String),
    InstallFailed(String),
}

pub(crate) fn current_app_bundle_path() -> Option<PathBuf> {
    let exe = std::env::current_exe().ok()?;
    let bundle = exe.parent()?.parent()?.parent()?;
    if bundle.extension().and_then(|e| e.to_str()) == Some("app")
        && bundle.join("Contents/Info.plist").is_file()
    {
        Some(bundle.to_path_buf())
    } else {
        None
    }
}

pub(crate) fn current_bundle_build_number() -> Option<u64> {
    let bundle = current_app_bundle_path()?;
    read_bundle_plist_value(&bundle, "CFBundleVersion")
        .ok()
        .and_then(|v| v.trim().parse::<u64>().ok())
}

#[cfg_attr(not(feature = "flutter"), allow(dead_code))]
pub(crate) fn current_macos_version() -> Option<String> {
    let output = Command::new("/usr/bin/sw_vers")
        .arg("-productVersion")
        .output()
        .ok()?;
    if !output.status.success() {
        return None;
    }
    let ver = String::from_utf8(output.stdout).ok()?;
    let trimmed = ver.trim();
    (!trimmed.is_empty()).then(|| trimmed.to_owned())
}

#[cfg_attr(not(feature = "flutter"), allow(dead_code))]
pub(crate) fn read_bundle_team_identifier(bundle: &Path) -> ResultType<Option<String>> {
    let output = Command::new("/usr/bin/codesign")
        .args(["-dv", "--verbose=4"])
        .arg(bundle)
        .output()?;
    let mut combined = String::from_utf8_lossy(&output.stderr).into_owned();
    if !output.stdout.is_empty() {
        combined.push('\n');
        combined.push_str(&String::from_utf8_lossy(&output.stdout));
    }
    if !output.status.success() {
        if combined.to_ascii_lowercase().contains("not signed") {
            return Ok(None);
        }
        bail!(
            "codesign inspection failed for {}: {}",
            bundle.display(),
            combined.trim()
        );
    }
    Ok(crate::vibe_updater::parse_codesign_team_identifier(&combined))
}

#[cfg_attr(not(feature = "flutter"), allow(dead_code))]
fn verify_codesign_strict(bundle: &Path, bundle_id: &str, team_id: &str) -> ResultType<()> {
    let requirement =
        crate::vibe_updater::build_developer_id_codesign_requirement(bundle_id, team_id)
            .ok_or_else(|| {
                anyhow!("invalid bundle identifier or team identifier for codesign requirement")
            })?;
    let output = Command::new("/usr/bin/codesign")
        .args(["--verify", "--deep", "--strict", "-R", &requirement])
        .arg(bundle)
        .output()?;
    if !output.status.success() {
        bail!(
            "codesign strict requirement verification failed for {}: {}",
            bundle.display(),
            String::from_utf8_lossy(&output.stderr).trim()
        );
    }
    Ok(())
}

#[cfg_attr(not(feature = "flutter"), allow(dead_code))]
fn verify_spctl_notarized(bundle: &Path) -> ResultType<()> {
    let output = Command::new("/usr/sbin/spctl")
        .args([
            "--assess",
            "--type",
            "execute",
            "--context",
            "context:primary-signature",
        ])
        .arg(bundle)
        .output()?;
    if !output.status.success() {
        bail!(
            "spctl Gatekeeper notarization assessment failed for {}: {}",
            bundle.display(),
            String::from_utf8_lossy(&output.stderr).trim()
        );
    }
    Ok(())
}

#[cfg_attr(not(feature = "flutter"), allow(dead_code))]
fn can_use_passwordless_swap(target_bundle: &Path) -> bool {
    use std::{
        ffi::CString,
        os::unix::{ffi::OsStrExt, fs::MetadataExt},
    };

    if is_installed_daemon(false) || has_legacy_installed_daemon() {
        return false;
    }
    let Ok(meta) = std::fs::symlink_metadata(target_bundle) else {
        return false;
    };
    if meta.file_type().is_symlink() || !meta.file_type().is_dir() {
        return false;
    }
    let Some(parent) = target_bundle.parent() else {
        return false;
    };
    let euid = unsafe { hbb_common::libc::geteuid() };
    if meta.uid() != euid {
        return false;
    }
    let Ok(target_cstr) = CString::new(target_bundle.as_os_str().as_bytes()) else {
        return false;
    };
    let Ok(parent_cstr) = CString::new(parent.as_os_str().as_bytes()) else {
        return false;
    };
    unsafe {
        hbb_common::libc::access(target_cstr.as_ptr(), hbb_common::libc::W_OK) == 0
            && hbb_common::libc::access(parent_cstr.as_ptr(), hbb_common::libc::W_OK) == 0
    }
}

#[cfg_attr(not(feature = "flutter"), allow(dead_code))]
struct DirCleanupGuard(Option<PathBuf>);

#[cfg_attr(not(feature = "flutter"), allow(dead_code))]
impl DirCleanupGuard {
    fn new(path: PathBuf) -> Self {
        Self(Some(path))
    }

    fn path(&self) -> Option<&Path> {
        self.0.as_deref()
    }

    fn disarm(&mut self) {
        self.0 = None;
    }
}

impl Drop for DirCleanupGuard {
    fn drop(&mut self) {
        if let Some(path) = self.0.take() {
            let _ = std::fs::remove_dir_all(path);
        }
    }
}

#[cfg_attr(not(feature = "flutter"), allow(dead_code))]
fn create_private_staging_dir() -> ResultType<PathBuf> {
    use std::os::unix::fs::PermissionsExt;

    let output = Command::new("/usr/bin/mktemp")
        .args(["-d", "/tmp/.viberemote-update-stage.XXXXXX"])
        .output()?;
    if !output.status.success() {
        bail!(
            "Failed to create private update staging dir: {}",
            String::from_utf8_lossy(&output.stderr).trim()
        );
    }
    let dir = String::from_utf8(output.stdout)?.trim().to_owned();
    if dir.is_empty() {
        bail!("mktemp returned empty update staging dir");
    }
    let path = PathBuf::from(dir);
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o700))?;
    Ok(path)
}

#[cfg_attr(not(feature = "flutter"), allow(dead_code))]
pub(crate) fn quit_gui_on_main_thread() {
    dispatch::Queue::main().exec_async(quit_gui);
}

#[cfg_attr(not(feature = "flutter"), allow(dead_code))]
const VIBE_PASSWORDLESS_SWAP_SCRIPT: &str = r#"
old_pid="$1"
target_bundle="$2"
staged_bundle="$3"
backup_bundle="$4"
staging_tmp_dir="$5"
cached_dmg="$6"

i=0
while /bin/kill -0 "$old_pid" 2>/dev/null; do
    if [ "$i" -ge 100 ]; then
        /bin/kill -TERM "$old_pid" 2>/dev/null || true
        j=0
        while /bin/kill -0 "$old_pid" 2>/dev/null && [ "$j" -lt 30 ]; do
            /bin/sleep 0.1
            j=$((j + 1))
        done
        break
    fi
    /bin/sleep 0.1
    i=$((i + 1))
done

/bin/rm -rf "$backup_bundle"
if ! /bin/mv "$target_bundle" "$backup_bundle"; then
    /bin/rm -rf "$staged_bundle" "$staging_tmp_dir"
    exit 1
fi
if ! /bin/mv "$staged_bundle" "$target_bundle"; then
    /bin/mv "$backup_bundle" "$target_bundle" 2>/dev/null || true
    /bin/rm -rf "$staged_bundle" "$staging_tmp_dir"
    exit 1
fi

/bin/rm -rf "$backup_bundle" "$staging_tmp_dir"
if [ -n "$cached_dmg" ] && [ -f "$cached_dmg" ]; then
    /bin/rm -f "$cached_dmg"
fi

if ! output=$(/usr/bin/open -n "$target_bundle" 2>&1); then
    /usr/bin/logger -t "VibeRemoteUpdater" "Failed to relaunch updated app: $output"
    exit 1
fi
"#;

#[cfg_attr(not(feature = "flutter"), allow(dead_code))]
const VIBE_USER_RELAUNCH_SCRIPT: &str = r#"
old_pid="$1"
target_bundle="$2"
i=0
while /bin/kill -0 "$old_pid" 2>/dev/null && [ "$i" -lt 100 ]; do
    /bin/sleep 0.1
    i=$((i + 1))
done
if ! output=$(/usr/bin/open -n "$target_bundle" 2>&1); then
    /usr/bin/logger -t "VibeRemoteUpdater" "Failed to relaunch updated app: $output"
    exit 1
fi
"#;

#[cfg_attr(not(feature = "flutter"), allow(dead_code))]
fn spawn_detached_user_relaunch(target_bundle: &Path) -> ResultType<()> {
    let mut helper = Command::new("/bin/sh");
    helper
        .args(["-c", VIBE_USER_RELAUNCH_SCRIPT, "vibe-relaunch-helper"])
        .arg(std::process::id().to_string())
        .arg(target_bundle)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    unsafe {
        helper.pre_exec(|| {
            hbb_common::libc::setsid();
            Ok(())
        });
    }
    helper.spawn()?;
    Ok(())
}

#[cfg_attr(not(feature = "flutter"), allow(dead_code))]
pub(crate) fn install_vibe_update_from_dmg<F>(
    dmg_path: &Path,
    expected_sha256: &str,
    expected_size: u64,
    before_quit: F,
) -> Result<(), VibeInstallError>
where
    F: FnOnce(),
{
    let current_bundle = current_app_bundle_path().ok_or_else(|| {
        VibeInstallError::InvalidInstallLocation(
            "Current process is not running from a macOS .app bundle".to_owned(),
        )
    })?;
    let home_dir = std::env::var_os("HOME").map(PathBuf::from);
    crate::vibe_updater::validate_install_bundle_path(&current_bundle, home_dir.as_deref())
        .map_err(VibeInstallError::InvalidInstallLocation)?;
    let canonical_bundle = std::fs::canonicalize(&current_bundle).map_err(|err| {
        VibeInstallError::InvalidInstallLocation(format!(
            "Failed to canonicalize current bundle path: {err}"
        ))
    })?;
    crate::vibe_updater::validate_install_bundle_path(&canonical_bundle, home_dir.as_deref())
        .map_err(VibeInstallError::InvalidInstallLocation)?;

    let bundle_file_name = canonical_bundle
        .file_name()
        .and_then(|n| n.to_str())
        .ok_or_else(|| {
            VibeInstallError::InvalidInstallLocation("Invalid bundle filename".to_owned())
        })?
        .to_owned();

    let current_bundle_id = read_bundle_plist_value(&canonical_bundle, "CFBundleIdentifier")
        .ok()
        .or_else(get_bundle_id)
        .filter(|v| crate::vibe_updater::is_valid_bundle_identifier(v))
        .ok_or_else(|| {
            VibeInstallError::InstallFailed(
                "Current app CFBundleIdentifier is missing or invalid".to_owned(),
            )
        })?;

    let current_team_id = read_bundle_team_identifier(&canonical_bundle)
        .map_err(|err| {
            VibeInstallError::DebugBuildUnsupported(format!(
                "Failed to read current app TeamIdentifier: {err}"
            ))
        })?
        .filter(|v| crate::vibe_updater::is_valid_team_identifier(v))
        .ok_or_else(|| {
            VibeInstallError::DebugBuildUnsupported(
                "Current app is not signed with an Apple Developer TeamIdentifier".to_owned(),
            )
        })?;

    let dmg_path_str = dmg_path.to_str().ok_or_else(|| {
        VibeInstallError::IntegrityCheckFailed("Invalid UTF-8 path for DMG".to_owned())
    })?;
    let verified_dmg = copy_and_verify_dmg_file(dmg_path_str, expected_sha256, Some(expected_size))
        .map_err(|err| VibeInstallError::IntegrityCheckFailed(err.to_string()))?;

    let staging_dir = create_private_staging_dir()
        .map_err(|err| VibeInstallError::InstallFailed(err.to_string()))?;
    let mut staging_guard = DirCleanupGuard::new(staging_dir.clone());
    let candidate_app = staging_dir.join(&bundle_file_name);

    {
        let verified_path = verified_dmg_path(&verified_dmg)
            .map_err(|err| VibeInstallError::IntegrityCheckFailed(err.to_string()))?;
        let dmg_guard = attach_dmg(verified_path)
            .map_err(|err| VibeInstallError::IntegrityCheckFailed(err.to_string()))?;
        let mount_path = Path::new(dmg_guard.mount_point());
        let src_app = {
            let primary = mount_path.join(&bundle_file_name);
            if primary.is_dir() {
                primary
            } else {
                mount_path.join(format!("{}.app", crate::get_app_name()))
            }
        };
        if !src_app.is_dir() {
            return Err(VibeInstallError::IntegrityCheckFailed(format!(
                "Update DMG does not contain expected app bundle ({})",
                bundle_file_name
            )));
        }
        let copy_status = Command::new("/usr/bin/ditto")
            .arg(&src_app)
            .arg(&candidate_app)
            .status()
            .map_err(|err| VibeInstallError::InstallFailed(format!("ditto failed: {err}")))?;
        if !copy_status.success() {
            return Err(VibeInstallError::IntegrityCheckFailed(format!(
                "Failed to extract candidate app bundle: {copy_status}"
            )));
        }
    }

    validate_update_tree(&candidate_app, None)
        .map_err(|err| VibeInstallError::IntegrityCheckFailed(err.to_string()))?;
    verify_codesign_strict(&candidate_app, &current_bundle_id, &current_team_id)
        .map_err(|err| VibeInstallError::IntegrityCheckFailed(err.to_string()))?;
    verify_spctl_notarized(&candidate_app)
        .map_err(|err| VibeInstallError::IntegrityCheckFailed(err.to_string()))?;
    let candidate_bundle_id = read_bundle_plist_value(&candidate_app, "CFBundleIdentifier")
        .map_err(|err| VibeInstallError::IntegrityCheckFailed(err.to_string()))?;
    if candidate_bundle_id != current_bundle_id {
        return Err(VibeInstallError::IntegrityCheckFailed(format!(
            "Candidate bundle ID mismatch: expected {current_bundle_id}, got {candidate_bundle_id}"
        )));
    }
    let candidate_team_id = read_bundle_team_identifier(&candidate_app)
        .map_err(|err| VibeInstallError::IntegrityCheckFailed(err.to_string()))?
        .ok_or_else(|| {
            VibeInstallError::IntegrityCheckFailed(
                "Candidate app has no valid Apple TeamIdentifier".to_owned(),
            )
        })?;
    if candidate_team_id != current_team_id {
        return Err(VibeInstallError::IntegrityCheckFailed(
            "Candidate app TeamIdentifier does not match current app".to_owned(),
        ));
    }

    if can_use_passwordless_swap(&canonical_bundle) {
        let parent_dir = canonical_bundle.parent().ok_or_else(|| {
            VibeInstallError::InvalidInstallLocation("Bundle has no parent directory".to_owned())
        })?;
        let pid = std::process::id();
        let nonce = hbb_common::rand::random::<u32>();
        let app_stem = canonical_bundle
            .file_stem()
            .and_then(|s| s.to_str())
            .unwrap_or("VibeRemote");
        let staged_bundle = parent_dir.join(format!(".{app_stem}.update.{pid}.{nonce}"));
        let backup_bundle = parent_dir.join(format!(".{bundle_file_name}.old.{pid}.{nonce}"));
        let mut staged_guard = DirCleanupGuard::new(staged_bundle.clone());

        let stage_status = Command::new("/usr/bin/ditto")
            .arg(&candidate_app)
            .arg(&staged_bundle)
            .status()
            .map_err(|err| VibeInstallError::InstallFailed(format!("staging ditto failed: {err}")))?;
        if !stage_status.success() {
            return Err(VibeInstallError::InstallFailed(format!(
                "Failed to stage candidate bundle beside target: {stage_status}"
            )));
        }
        let _ = Command::new("/usr/bin/xattr")
            .args(["-r", "-d", "com.apple.quarantine"])
            .arg(&staged_bundle)
            .status();

        before_quit();

        let mut helper = Command::new("/bin/sh");
        helper
            .args(["-c", VIBE_PASSWORDLESS_SWAP_SCRIPT, "vibe-update-helper"])
            .arg(pid.to_string())
            .arg(&canonical_bundle)
            .arg(&staged_bundle)
            .arg(&backup_bundle)
            .arg(staging_guard.path().unwrap_or(staging_dir.as_path()))
            .arg(dmg_path)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null());
        unsafe {
            helper.pre_exec(|| {
                hbb_common::libc::setsid();
                Ok(())
            });
        }
        helper.spawn().map_err(|err| {
            VibeInstallError::InstallFailed(format!(
                "Failed to spawn passwordless update helper: {err}"
            ))
        })?;

        staged_guard.disarm();
        staging_guard.disarm();
        drop(verified_dmg);
        quit_gui_on_main_thread();
        return Ok(());
    }

    // Path 2: Privileged transactional swap (daemon installed or target/parent not user-writable).
    drop(staging_guard);
    let app_name = crate::get_app_name();
    validate_install_app_name(&app_name)
        .map_err(|err| VibeInstallError::InvalidInstallLocation(err.to_string()))?;
    let expected_system_bundle = PathBuf::from(format!("/Applications/{app_name}.app"));
    if canonical_bundle != expected_system_bundle {
        return Err(VibeInstallError::PermissionDenied(format!(
            "Target bundle {} is not writable and outside /Applications/{app_name}.app",
            canonical_bundle.display()
        )));
    }

    verify_stored_dmg(&verified_dmg)
        .map_err(|err| VibeInstallError::IntegrityCheckFailed(err.to_string()))?;
    let verified_dmg_str = verified_dmg_path(&verified_dmg)
        .map_err(|err| VibeInstallError::IntegrityCheckFailed(err.to_string()))?
        .to_owned();
    let expected_sha256_lower = expected_sha256.trim().to_ascii_lowercase();
    let current_pid = std::process::id().to_string();
    let active_user = get_active_username();
    let is_daemon = is_installed_daemon(false);
    let option_stop_service = "stop-service";
    let is_service_stopped = hbb_common::config::option2bool(
        option_stop_service,
        &crate::ui_interface::get_option(option_stop_service),
    );

    let output = if is_daemon && !is_service_stopped {
        let Some(update_script) = PRIVILEGES_SCRIPTS_DIR.get_file("update.scpt") else {
            return Err(VibeInstallError::InstallFailed(
                "Embedded update.scpt is missing".to_owned(),
            ));
        };
        let Some(update_script_body) = update_script.contents_utf8().map(correct_app_name) else {
            return Err(VibeInstallError::InstallFailed(
                "Failed to read embedded update.scpt".to_owned(),
            ));
        };
        Command::new("osascript")
            .arg("-e")
            .arg(update_script_body)
            .arg(&active_user)
            .arg(&current_pid)
            .arg(&verified_dmg_str)
            .arg(&expected_sha256_lower)
            .arg(&current_team_id)
            .output()
    } else {
        Command::new("osascript")
            .arg("-e")
            .arg(PRIVILEGED_UPDATE_BODY)
            .arg(&app_name)
            .arg(&current_pid)
            .arg(&verified_dmg_str)
            .arg(&active_user)
            .arg(if is_daemon { "0" } else { "1" })
            .arg(&expected_sha256_lower)
            .arg(&current_bundle_id)
            .arg(&current_team_id)
            .output()
    };

    match output {
        Err(err) => Err(VibeInstallError::InstallFailed(format!(
            "Failed to launch osascript: {err}"
        ))),
        Ok(output) if !output.status.success() => {
            let stderr = String::from_utf8_lossy(&output.stderr).trim().to_owned();
            if crate::vibe_updater::is_applescript_user_canceled(&stderr) {
                Err(VibeInstallError::PermissionDenied(stderr))
            } else {
                Err(VibeInstallError::InstallFailed(format!(
                    "Privileged update failed ({}): {}",
                    output.status, stderr
                )))
            }
        }
        Ok(output) => {
            log_update_cleanup_warning(&output);
            drop(verified_dmg);
            let _ = std::fs::remove_file(dmg_path);
            before_quit();
            if let Err(err) = spawn_detached_user_relaunch(&canonical_bundle) {
                log::warn!("Update committed, but detached GUI relaunch failed to spawn: {err}");
            }
            quit_gui_on_main_thread();
            Ok(())
        }
    }
}

#[cfg(test)]
mod network_error_tests {
    use super::is_host_unreachable_error;
    use hbb_common::{anyhow, libc, thiserror};
    use std::io;

    #[derive(Debug, thiserror::Error)]
    #[error("transport error: {0}")]
    struct TransportError(#[source] io::Error);

    #[test]
    fn host_unreachable_matches_direct_and_context_errors() {
        for (code, expected) in [(libc::EHOSTUNREACH, true), (libc::ECONNREFUSED, false)] {
            let err = anyhow::Error::new(io::Error::from_raw_os_error(code));
            assert_eq!(is_host_unreachable_error(&err), expected);
            assert_eq!(is_host_unreachable_error(&err.context("connect")), expected);
        }
    }

    #[test]
    fn host_unreachable_matches_nested_sources() {
        for (code, expected) in [(libc::EHOSTUNREACH, true), (libc::ECONNREFUSED, false)] {
            let err = anyhow::Error::new(TransportError(io::Error::from_raw_os_error(code)))
                .context("connect");
            assert_eq!(is_host_unreachable_error(&err), expected);
        }
    }
}

#[cfg(test)]
mod update_tests {
    use super::*;

    #[test]
    fn update_tree_rejects_framework_root_symlink() {
        let test_dir = std::env::temp_dir().join(format!(
            "rustdesk-update-tree-framework-link-test-{}-{}",
            std::process::id(),
            hbb_common::rand::random::<u64>()
        ));
        let app_dir = test_dir.join("RustDesk.app");
        let frameworks_dir = app_dir.join("Contents/Frameworks");
        let external_framework = test_dir.join("External.framework");
        std::fs::create_dir_all(&frameworks_dir).unwrap();
        std::fs::create_dir_all(&external_framework).unwrap();
        std::os::unix::fs::symlink(
            &external_framework,
            frameworks_dir.join("External.framework"),
        )
        .unwrap();

        let result = validate_update_tree(&app_dir, None);

        std::fs::remove_dir_all(test_dir).unwrap();
        assert!(result.is_err());
    }

    #[test]
    fn update_tree_allows_internal_framework_symlink() {
        let test_dir = std::env::temp_dir().join(format!(
            "rustdesk-update-tree-internal-link-test-{}-{}",
            std::process::id(),
            hbb_common::rand::random::<u64>()
        ));
        let framework_dir = test_dir.join("RustDesk.app/Contents/Frameworks/Test.framework");
        let versions_dir = framework_dir.join("Versions");
        std::fs::create_dir_all(versions_dir.join("A")).unwrap();
        std::os::unix::fs::symlink("A", versions_dir.join("Current")).unwrap();

        let result = validate_update_tree(&test_dir.join("RustDesk.app"), None);

        std::fs::remove_dir_all(test_dir).unwrap();
        assert!(result.is_ok());
    }

    #[test]
    fn update_app_identity_requires_matching_bundles() {
        let test_dir = std::env::temp_dir().join(format!(
            "rustdesk-update-identity-test-{}-{}",
            std::process::id(),
            hbb_common::rand::random::<u64>()
        ));
        let installed = test_dir.join("installed.app");
        let candidate = test_dir.join("candidate.app");
        let info = |bundle_id| {
            format!("<plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>{bundle_id}</string></dict></plist>")
        };
        for app in [&installed, &candidate] {
            std::fs::create_dir_all(app.join("Contents")).unwrap();
        }
        std::fs::write(
            installed.join("Contents/Info.plist"),
            info("com.carriez.rustdesk"),
        )
        .unwrap();

        for (bundle_id, accepted) in [("com.carriez.rustdesk", true), ("example.other", false)] {
            std::fs::write(candidate.join("Contents/Info.plist"), info(bundle_id)).unwrap();
            assert_eq!(
                verify_update_app_identity(&installed, &candidate).is_ok(),
                accepted
            );
        }

        std::fs::remove_dir_all(test_dir).unwrap();
    }
}

#[cfg(test)]
mod display_mode_tests {
    use super::*;

    #[repr(C)]
    struct MacDisplayModeCandidate {
        width: u32,
        height: u32,
        is_hidpi: bool,
        bit_depth: u32,
        refresh_rate: f64,
    }

    extern "C" {
        fn MacSelectDisplayModeIndex(
            modes: *const MacDisplayModeCandidate,
            count: u32,
            target_width: u32,
            target_height: u32,
            prefer_hidpi: bool,
            exact_hidpi: bool,
            preferred_refresh_rate: f64,
            current_bit_depth: u32,
            current_refresh_rate: f64,
        ) -> i32;
    }

    fn select_mode(
        modes: &[MacDisplayModeCandidate],
        w: u32,
        h: u32,
        prefer_hidpi: bool,
        exact_hidpi: bool,
        preferred_refresh: f64,
        current_depth: u32,
        current_refresh: f64,
    ) -> i32 {
        unsafe {
            MacSelectDisplayModeIndex(
                modes.as_ptr(),
                modes.len() as u32,
                w,
                h,
                prefer_hidpi,
                exact_hidpi,
                preferred_refresh,
                current_depth,
                current_refresh,
            )
        }
    }

    fn cand(w: u32, h: u32, is_hidpi: bool, bit_depth: u32, refresh_rate: f64) -> MacDisplayModeCandidate {
        MacDisplayModeCandidate {
            width: w,
            height: h,
            is_hidpi,
            bit_depth,
            refresh_rate,
        }
    }

    #[test]
    fn active_mode_selection_fixes_non_hidpi_bug_and_respects_priority() {
        let modes = [
            cand(1920, 1080, true, 32, 60.0),
            cand(1920, 1080, false, 32, 60.0),
        ];
        // Regression test: previously tryHiDPI=false broke early on HiDPI mode index 0.
        assert_eq!(select_mode(&modes, 1920, 1080, false, false, 0.0, 32, 60.0), 1);
        assert_eq!(select_mode(&modes, 1920, 1080, true, false, 0.0, 32, 60.0), 0);

        // Tier 2 (HiDPI + same depth, different refresh rate on ProMotion) beats Tier 3 (LoDPI + same refresh).
        let promotion_modes = [
            cand(1920, 1080, false, 32, 120.0),
            cand(1920, 1080, true, 32, 60.0),
        ];
        assert_eq!(
            select_mode(&promotion_modes, 1920, 1080, true, false, 0.0, 32, 120.0),
            1
        );

        // Tier 3 (fallback opposite HiDPI + same refresh) beats Tier 4 (opposite HiDPI + different refresh).
        let lodpi_only = [
            cand(1920, 1080, false, 32, 30.0),
            cand(1920, 1080, false, 32, 59.94),
        ];
        assert_eq!(
            select_mode(&lodpi_only, 1920, 1080, true, false, 0.0, 32, 60.0),
            1
        );

        // No matching resolution or depth returns -1.
        let wrong_depth = [cand(1920, 1080, true, 16, 60.0)];
        assert_eq!(
            select_mode(&wrong_depth, 1920, 1080, true, false, 0.0, 32, 60.0),
            -1
        );
    }

    #[test]
    fn exact_restore_mode_selection_prioritizes_hidpi_refresh_and_depth() {
        let modes = [
            cand(2560, 1440, true, 32, 60.0),
            cand(2560, 1440, false, 32, 120.0),
            cand(2560, 1440, false, 32, 59.94),
            cand(2560, 1440, false, 16, 60.0),
        ];
        // Tier 1: exact non-HiDPI + same depth + refresh within 0.5Hz tolerance.
        assert_eq!(select_mode(&modes, 2560, 1440, false, true, 60.0, 32, 120.0), 2);
        // Tier 2: preferredRefreshRate=0 ignores refresh and picks first exact non-HiDPI + same depth.
        assert_eq!(select_mode(&modes, 2560, 1440, false, true, 0.0, 32, 120.0), 1);

        // Tier 3: exact HiDPI at different depth beats Tier 4 (wrong HiDPI at same depth).
        let cross_depth = [
            cand(2560, 1440, true, 32, 60.0),
            cand(2560, 1440, false, 16, 60.0),
        ];
        assert_eq!(
            select_mode(&cross_depth, 2560, 1440, false, true, 60.0, 32, 60.0),
            1
        );

        // Tier 4: only fallback to opposite HiDPI when no exact HiDPI exists.
        let opposite_only = [cand(2560, 1440, true, 32, 60.0)];
        assert_eq!(
            select_mode(&opposite_only, 2560, 1440, false, true, 60.0, 32, 60.0),
            0
        );
    }

    #[test]
    fn same_tier_selection_prefers_closest_or_higher_refresh_rate() {
        // Active switch from 120Hz where target HiDPI only has 30Hz and 60Hz (low-to-high order).
        let active_modes = [
            cand(1920, 1080, true, 32, 30.0),
            cand(1920, 1080, true, 32, 60.0),
        ];
        assert_eq!(
            select_mode(&active_modes, 1920, 1080, true, false, 0.0, 32, 120.0),
            1
        );

        // Equidistant refresh rates from target 60Hz: 70Hz beats 50Hz.
        let equidistant_modes = [
            cand(1920, 1080, true, 32, 50.0),
            cand(1920, 1080, true, 32, 70.0),
        ];
        assert_eq!(
            select_mode(&equidistant_modes, 1920, 1080, true, false, 0.0, 32, 60.0),
            1
        );

        // Exact restore with preferredRefreshRate == 0.0 picks highest refresh in same tier.
        let restore_modes = [
            cand(2560, 1440, false, 32, 24.0),
            cand(2560, 1440, false, 32, 30.0),
            cand(2560, 1440, false, 32, 60.0),
        ];
        assert_eq!(
            select_mode(&restore_modes, 2560, 1440, false, true, 0.0, 32, 120.0),
            2
        );
    }

    #[test]
    fn snapshot_match_and_active_skip_distinguish_hidpi_and_refresh() {
        let target_lodpi_60 = DisplayModeSnapshot {
            width: 1920,
            height: 1080,
            is_hidpi: false,
            refresh_rate: 60.0,
        };
        let cur_hidpi_60 = DisplayModeSnapshot {
            width: 1920,
            height: 1080,
            is_hidpi: true,
            refresh_rate: 60.0,
        };
        let cur_lodpi_5994 = DisplayModeSnapshot {
            width: 1920,
            height: 1080,
            is_hidpi: false,
            refresh_rate: 59.94,
        };
        let cur_lodpi_120 = DisplayModeSnapshot {
            width: 1920,
            height: 1080,
            is_hidpi: false,
            refresh_rate: 120.0,
        };
        let target_lodpi_any_refresh = DisplayModeSnapshot {
            width: 1920,
            height: 1080,
            is_hidpi: false,
            refresh_rate: 0.0,
        };

        assert!(!cur_hidpi_60.matches(&target_lodpi_60));
        assert!(cur_lodpi_5994.matches(&target_lodpi_60));
        assert!(!cur_lodpi_120.matches(&target_lodpi_60));
        assert!(cur_lodpi_120.matches(&target_lodpi_any_refresh));

        // Same logical size: HiDPI skips active change, non-HiDPI does NOT skip.
        assert!(should_skip_active_change(&cur_hidpi_60, 1920, 1080));
        assert!(!should_skip_active_change(&cur_lodpi_5994, 1920, 1080));
        assert!(!should_skip_active_change(&cur_hidpi_60, 1440, 900));
    }
}

#[cfg(test)]
mod sck_capture_tests {
    use super::*;
    use std::{
        sync::{Arc, Condvar, Mutex},
        time::{Duration, Instant},
    };

    struct FrameSlot {
        state: Mutex<Option<(scrap::quartz::Frame, usize)>>,
        ready: Condvar,
    }

    extern "C" fn test_sck_cb(ctx: *mut hbb_common::libc::c_void, surface: scrap::quartz::ffi::IOSurfaceRef) {
        if ctx.is_null() || surface.is_null() {
            return;
        }
        let slot = unsafe { &*(ctx as *const FrameSlot) };
        let plane_count = unsafe { scrap::quartz::ffi::IOSurfaceGetPlaneCount(surface) };
        let frame = unsafe { scrap::quartz::Frame::new(surface) };
        let mut guard = slot.state.lock().unwrap();
        if guard.is_none() {
            *guard = Some((frame, plane_count));
            slot.ready.notify_one();
        }
    }

    #[test]
    fn sck_capturer_captures_real_frame_and_destroys_cleanly() {
        if !is_can_screen_recording(false) {
            eprintln!("Skipping SCK capture test: Screen Recording permission not granted");
            return;
        }

        let display = scrap::quartz::Display::primary();
        let width = display.width();
        let height = display.height();
        if width == 0 || height == 0 {
            eprintln!("Skipping SCK capture test: headless display ({}x{})", width, height);
            return;
        }

        let slot = Arc::new(FrameSlot {
            state: Mutex::new(None),
            ready: Condvar::new(),
        });
        let ctx_ptr = Arc::as_ptr(&slot) as *mut hbb_common::libc::c_void;

        let handle = unsafe {
            scrap::quartz::ffi::MacSckCapturerCreate(
                display.id(),
                width,
                height,
                false,
                0.0,
                3,
                test_sck_cb,
                ctx_ptr,
            )
        };
        if handle.is_null() {
            eprintln!(
                "Skipping SCK capture test: MacSckCapturerCreate returned null (headless or macOS < 12.3)"
            );
            return;
        }

        let deadline = Instant::now() + Duration::from_secs(3);
        let captured = {
            let mut guard = slot.state.lock().unwrap();
            while guard.is_none() {
                let Some(rem) = deadline.checked_duration_since(Instant::now()) else {
                    break;
                };
                let (next_guard, wait_res) = slot.ready.wait_timeout(guard, rem).unwrap();
                guard = next_guard;
                if wait_res.timed_out() {
                    break;
                }
            }
            guard.take()
        };

        // Always destroy SCStream before dropping slot.
        unsafe {
            scrap::quartz::ffi::MacSckCapturerDestroy(handle);
        }

        let (mut frame, plane_count) =
            captured.expect("ScreenCaptureKit should deliver a real frame within 3s");
        frame.surface_to_bgra(height);
        let stride = frame.stride();
        let bgra: &[u8] = &frame;
        assert!(
            stride >= width * 4,
            "stride {} too small for width {}",
            stride,
            width
        );
        assert_eq!(bgra.len(), stride * height);

        // Sample across the frame to verify non-black pixels and compute luminance stats.
        let step_x = (width / 240).max(1);
        let step_y = (height / 240).max(1);
        let mut sampled = 0usize;
        let mut non_black = 0usize;
        let mut luma_sum = 0f64;
        for y in (0..height).step_by(step_y) {
            let row = &bgra[y * stride..y * stride + width * 4];
            for x in (0..width).step_by(step_x) {
                let b = row[x * 4] as f64;
                let g = row[x * 4 + 1] as f64;
                let r = row[x * 4 + 2] as f64;
                sampled += 1;
                if b > 0.0 || g > 0.0 || r > 0.0 {
                    non_black += 1;
                }
                luma_sum += 0.114 * b + 0.587 * g + 0.299 * r;
            }
        }
        let mean_luma = if sampled > 0 {
            luma_sum / sampled as f64
        } else {
            0.0
        };
        eprintln!(
            "[SCK TEST] display={} {}x{} bpr={} plane_count={} non_black={}/{} ({:.1}%) mean_luma={:.2}",
            display.id(),
            width,
            height,
            stride,
            plane_count,
            non_black,
            sampled,
            if sampled > 0 {
                (non_black as f64) * 100.0 / (sampled as f64)
            } else {
                0.0
            },
            mean_luma
        );
        assert!(
            non_black > 0,
            "Captured SCK frame was 100% black (non_black=0/{})",
            sampled
        );

        // Also exercise the full scrap::Capturer -> quartz::Capturer::Backend::ScreenCaptureKit
        // -> TraitCapturer::frame() -> Drop pipeline.
        use scrap::{Capturer, Display, TraitCapturer, TraitPixelBuffer};
        let scrap_display = Display::primary().expect("primary display should exist");
        let mut capturer =
            Capturer::new(scrap_display).expect("scrap::Capturer::new should succeed via SCK");
        let poll_deadline = Instant::now() + Duration::from_secs(3);
        let mut got_high_level_frame = false;
        while Instant::now() < poll_deadline {
            match capturer.frame(Duration::from_millis(50)) {
                Ok(scrap::Frame::PixelBuffer(pb)) => {
                    assert_eq!(pb.width(), width);
                    assert_eq!(pb.height(), height);
                    assert!(!pb.data().is_empty());
                    assert!(pb.data().iter().step_by(64).any(|&b| b != 0));
                    got_high_level_frame = true;
                    break;
                }
                Ok(_) => break,
                Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                    std::thread::sleep(Duration::from_millis(20));
                }
                Err(e) => panic!("scrap::Capturer::frame failed unexpectedly: {}", e),
            }
        }
        drop(capturer);
        assert!(
            got_high_level_frame,
            "scrap::Capturer::frame did not deliver a PixelBuffer frame within 3s"
        );
    }
}

#[cfg(test)]
mod c5_native_input_and_cursor_tests {
    use super::*;

    extern "C" {
        fn MacVerifyMagnifyGestureEvent(
            magnification: f64,
            phase: u32,
            out_mag: *mut f64,
        ) -> bool;
        fn MacTestRenderSyntheticCursorRgba2x(
            out_rgba: *mut *mut u8,
            out_len: *mut u32,
            out_w: *mut i32,
            out_h: *mut i32,
            out_hotx: *mut i32,
            out_hoty: *mut i32,
        ) -> bool;
        fn MacUnpremultiplyRgbaForTest(buf: *mut u8, pixel_count: usize);
    }

    #[test]
    fn appkit_recognizes_magnify_gesture_cgevent() {
        let mut out_mag = 0.0f64;
        let ok = unsafe { MacVerifyMagnifyGestureEvent(0.25, 2, &mut out_mag) };
        assert!(
            ok,
            "AppKit [NSEvent eventWithCGEvent:] must parse CGEventType(29) as NSEventTypeMagnify"
        );
        assert!(
            (out_mag - 0.25).abs() < 1e-6,
            "Expected magnification 0.25, got {}",
            out_mag
        );

        let mut neg_mag = 0.0f64;
        let ok_neg = unsafe { MacVerifyMagnifyGestureEvent(-0.15, 2, &mut neg_mag) };
        assert!(ok_neg);
        assert!((neg_mag - (-0.15)).abs() < 1e-6);
    }

    #[test]
    fn retina_2x_cursor_capture_scales_dimensions_hotspot_and_unpremultiplies() {
        // 1. Deterministic synthetic 16x16 cursor (top half red, bottom half transparent, hotspot (3,2)).
        let mut ptr: *mut u8 = std::ptr::null_mut();
        let mut len: u32 = 0;
        let mut w: i32 = 0;
        let mut h: i32 = 0;
        let mut hotx: i32 = 0;
        let mut hoty: i32 = 0;

        let ok = unsafe {
            MacTestRenderSyntheticCursorRgba2x(
                &mut ptr,
                &mut len,
                &mut w,
                &mut h,
                &mut hotx,
                &mut hoty,
            )
        };
        assert!(ok, "MacTestRenderSyntheticCursorRgba2x must succeed");
        assert!(!ptr.is_null());
        let bytes = unsafe {
            let v = std::slice::from_raw_parts(ptr, len as usize).to_vec();
            MacFreeCursorRgba(ptr);
            v
        };

        assert_eq!(w, 32);
        assert_eq!(h, 32);
        assert_eq!(len as usize, 32 * 32 * 4);
        assert_eq!(hotx, 6);
        assert_eq!(hoty, 4);
        // Top-down row 0 must be red (proving upright orientation without vertical flip).
        assert!(bytes[0] > 200 && bytes[1] < 20 && bytes[2] < 20 && bytes[3] == 255);
        // Bottom row (row 31) must be transparent.
        let bottom_row_start = 31 * 32 * 4;
        assert_eq!(bytes[bottom_row_start + 3], 0);

        // 2. Live production capture via MacGetCurrentCursorRgba2x when WindowServer is active.
        let mut cur_ptr: *mut u8 = std::ptr::null_mut();
        let mut cur_len: u32 = 0;
        let mut cur_w: i32 = 0;
        let mut cur_h: i32 = 0;
        let mut cur_hotx: i32 = 0;
        let mut cur_hoty: i32 = 0;
        if unsafe {
            MacGetCurrentCursorRgba2x(
                &mut cur_ptr,
                &mut cur_len,
                &mut cur_w,
                &mut cur_h,
                &mut cur_hotx,
                &mut cur_hoty,
            )
        } {
            assert!(!cur_ptr.is_null());
            assert!(cur_w > 0 && cur_h > 0);
            assert_eq!(cur_len as usize, (cur_w as usize) * (cur_h as usize) * 4);
            assert!((0..cur_w).contains(&cur_hotx));
            assert!((0..cur_h).contains(&cur_hoty));
            unsafe { MacFreeCursorRgba(cur_ptr) };
        }

        // 3. Verify unpremultiply math directly (50% premultiplied -> straight alpha).
        let mut px = [
            128u8, 64u8, 0u8, 128u8, 255u8, 100u8, 50u8, 255u8, 0u8, 0u8, 0u8, 0u8,
        ];
        unsafe {
            MacUnpremultiplyRgbaForTest(px.as_mut_ptr(), 3);
        }
        assert_eq!(&px[0..4], &[255, 128, 0, 128]);
        assert_eq!(&px[4..8], &[255, 100, 50, 255]);
        assert_eq!(&px[8..12], &[0, 0, 0, 0]);
    }
}

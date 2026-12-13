#[cfg(windows)]
use base::platform::windows::is_windows_version_or_greater;
#[cfg(windows)]
use hbb_common::bail;
use hbb_common::ResultType;

// This string is defined here.
//  https://github.com/rustdesk-org/RustDeskIddDriver/blob/b370aad3f50028b039aad211df60c8051c4a64d6/RustDeskIddDriver/RustDeskIddDriver.inf#LL73C1-L73C40
#[cfg(windows)]
pub const RUSTDESK_IDD_DEVICE_STRING: &'static str = "RustDeskIddDriver Device\0";
#[cfg(windows)]
pub const AMYUNI_IDD_DEVICE_STRING: &'static str = "USB Mobile Monitor Virtual Display\0";

#[cfg(windows)]
const IDD_IMPL: &str = IDD_IMPL_AMYUNI;
#[cfg(windows)]
const IDD_IMPL_RUSTDESK: &str = "rustdesk_idd";
#[cfg(windows)]
const IDD_IMPL_AMYUNI: &str = "amyuni_idd";
#[cfg(windows)]
const IDD_PLUG_OUT_ALL_INDEX: i32 = -1;

#[cfg(windows)]
pub fn is_amyuni_idd() -> bool {
    IDD_IMPL == IDD_IMPL_AMYUNI
}

#[cfg(windows)]
pub fn get_cur_device_string() -> &'static str {
    match IDD_IMPL {
        IDD_IMPL_RUSTDESK => RUSTDESK_IDD_DEVICE_STRING,
        IDD_IMPL_AMYUNI => AMYUNI_IDD_DEVICE_STRING,
        _ => "",
    }
}

pub fn is_virtual_display_supported() -> bool {
    #[cfg(target_os = "windows")]
    {
        is_windows_version_or_greater(10, 0, 19041, 0, 0)
    }
    #[cfg(target_os = "macos")]
    {
        macos::is_supported()
    }
    #[cfg(not(any(target_os = "windows", target_os = "macos")))]
    {
        false
    }
}

pub fn plug_in_headless() -> ResultType<()> {
    #[cfg(windows)]
    match IDD_IMPL {
        IDD_IMPL_RUSTDESK => rustdesk_idd::plug_in_headless(),
        IDD_IMPL_AMYUNI => amyuni_idd::plug_in_headless(),
        _ => bail!("Unsupported virtual display implementation."),
    }
    #[cfg(target_os = "macos")]
    {
        macos::plug_in_headless(None, None).map(|_| ())
    }
}

pub fn get_platform_additions() -> serde_json::Map<String, serde_json::Value> {
    #[cfg(windows)]
    {
        let mut map = serde_json::Map::new();
        if !crate::platform::windows::is_self_service_running() {
            return map;
        }
        map.insert("idd_impl".into(), serde_json::json!(IDD_IMPL));
        match IDD_IMPL {
            IDD_IMPL_RUSTDESK => {
                let virtual_displays = rustdesk_idd::get_virtual_displays();
                if !virtual_displays.is_empty() {
                    map.insert(
                        "rustdesk_virtual_displays".into(),
                        serde_json::json!(virtual_displays),
                    );
                }
            }
            IDD_IMPL_AMYUNI => {
                let c = amyuni_idd::get_monitor_count();
                if c > 0 {
                    map.insert("amyuni_virtual_displays".into(), serde_json::json!(c));
                }
            }
            _ => {}
        }
        map
    }
    #[cfg(target_os = "macos")]
    {
        macos::get_platform_additions()
    }
}

#[cfg(windows)]
#[inline]
pub fn plug_in_monitor(idx: u32, modes: Vec<virtual_display::MonitorMode>) -> ResultType<()> {
    match IDD_IMPL {
        IDD_IMPL_RUSTDESK => rustdesk_idd::plug_in_index_modes(idx, modes),
        IDD_IMPL_AMYUNI => amyuni_idd::plug_in_monitor(),
        _ => bail!("Unsupported virtual display implementation."),
    }
}

#[cfg(windows)]
pub fn plug_out_monitor(index: i32, force_all: bool, force_one: bool) -> ResultType<()> {
    match IDD_IMPL {
        IDD_IMPL_RUSTDESK => {
            let indices = if index == IDD_PLUG_OUT_ALL_INDEX {
                rustdesk_idd::get_virtual_displays()
            } else {
                vec![index as _]
            };
            rustdesk_idd::plug_out_peer_request(&indices)
        }
        IDD_IMPL_AMYUNI => amyuni_idd::plug_out_monitor(index, force_all, force_one),
        _ => bail!("Unsupported virtual display implementation."),
    }
}

#[cfg(windows)]
pub fn plug_in_peer_request(modes: Vec<Vec<virtual_display::MonitorMode>>) -> ResultType<Vec<u32>> {
    match IDD_IMPL {
        IDD_IMPL_RUSTDESK => rustdesk_idd::plug_in_peer_request(modes),
        IDD_IMPL_AMYUNI => {
            amyuni_idd::plug_in_monitor()?;
            Ok(vec![0])
        }
        _ => bail!("Unsupported virtual display implementation."),
    }
}

#[cfg(windows)]
pub fn plug_out_monitor_indices(
    indices: &[u32],
    force_all: bool,
    force_one: bool,
) -> ResultType<()> {
    match IDD_IMPL {
        IDD_IMPL_RUSTDESK => rustdesk_idd::plug_out_peer_request(indices),
        IDD_IMPL_AMYUNI => {
            for _idx in indices.iter() {
                amyuni_idd::plug_out_monitor(0, force_all, force_one)?;
            }
            Ok(())
        }
        _ => bail!("Unsupported virtual display implementation."),
    }
}

pub fn reset_all() -> ResultType<()> {
    #[cfg(windows)]
    match IDD_IMPL {
        IDD_IMPL_RUSTDESK => rustdesk_idd::reset_all(),
        IDD_IMPL_AMYUNI => amyuni_idd::reset_all(),
        _ => bail!("Unsupported virtual display implementation."),
    }
    #[cfg(target_os = "macos")]
    {
        macos::reset_all()
    }
}

#[cfg(target_os = "macos")]
pub fn reset_all_silent() {
    macos::reset_all_silent();
}

#[cfg(windows)]
pub mod rustdesk_idd {
    use super::windows;
    use hbb_common::{allow_err, bail, lazy_static, log, ResultType};
    use std::{
        collections::{HashMap, HashSet},
        sync::{Arc, Mutex},
    };

    // virtual display index range: 0 - 2 are reserved for headless and other special uses.
    const VIRTUAL_DISPLAY_INDEX_FOR_HEADLESS: u32 = 0;
    const VIRTUAL_DISPLAY_START_FOR_PEER: u32 = 1;
    const VIRTUAL_DISPLAY_MAX_COUNT: u32 = 5;

    lazy_static::lazy_static! {
        static ref VIRTUAL_DISPLAY_MANAGER: Arc<Mutex<VirtualDisplayManager>> =
            Arc::new(Mutex::new(VirtualDisplayManager::default()));
    }

    #[derive(Default)]
    struct VirtualDisplayManager {
        headless_index_name: Option<(u32, String)>,
        peer_index_name: HashMap<u32, String>,
        is_driver_installed: bool,
    }

    impl VirtualDisplayManager {
        fn prepare_driver(&mut self) -> ResultType<()> {
            if !self.is_driver_installed {
                self.install_update_driver()?;
            }
            Ok(())
        }

        fn install_update_driver(&mut self) -> ResultType<()> {
            if let Err(e) = virtual_display::create_device() {
                if !e.to_string().contains("Device is already created") {
                    bail!("Create device failed {}", e);
                }
            }
            // Reboot is not required for this case.
            let mut _reboot_required = false;
            virtual_display::install_update_driver(&mut _reboot_required)?;
            self.is_driver_installed = true;
            Ok(())
        }

        fn plug_in_monitor(index: u32, modes: &[virtual_display::MonitorMode]) -> ResultType<()> {
            if let Err(e) = virtual_display::plug_in_monitor(index) {
                bail!("Plug in monitor failed {}", e);
            }
            if let Err(e) = virtual_display::update_monitor_modes(index, &modes) {
                log::error!("Update monitor modes failed {}", e);
            }
            Ok(())
        }
    }

    pub fn install_update_driver() -> ResultType<()> {
        VIRTUAL_DISPLAY_MANAGER
            .lock()
            .unwrap()
            .install_update_driver()
    }

    #[inline]
    fn get_device_names() -> Vec<String> {
        windows::get_device_names(Some(super::RUSTDESK_IDD_DEVICE_STRING))
    }

    pub fn plug_in_headless() -> ResultType<()> {
        let mut manager = VIRTUAL_DISPLAY_MANAGER.lock().unwrap();
        manager.prepare_driver()?;
        let modes = [virtual_display::MonitorMode {
            width: 1920,
            height: 1080,
            sync: 60,
        }];
        let device_names = get_device_names().into_iter().collect();
        VirtualDisplayManager::plug_in_monitor(VIRTUAL_DISPLAY_INDEX_FOR_HEADLESS, &modes)?;
        let device_name = get_new_device_name(&device_names);
        manager.headless_index_name = Some((VIRTUAL_DISPLAY_INDEX_FOR_HEADLESS, device_name));
        Ok(())
    }

    pub fn plug_out_headless() -> bool {
        let mut manager = VIRTUAL_DISPLAY_MANAGER.lock().unwrap();
        if let Some((index, _)) = manager.headless_index_name.take() {
            if let Err(e) = virtual_display::plug_out_monitor(index) {
                log::error!("Plug out monitor failed {}", e);
            }
            true
        } else {
            false
        }
    }

    fn get_new_device_name(device_names: &HashSet<String>) -> String {
        for _ in 0..3 {
            let device_names_af: HashSet<String> = get_device_names().into_iter().collect();
            let diff_names: Vec<_> = device_names_af.difference(&device_names).collect();
            if diff_names.len() == 1 {
                return diff_names[0].clone();
            } else if diff_names.len() > 1 {
                log::error!(
                    "Failed to get diff device names after plugin virtual display, more than one diff names: {:?}",
                    &diff_names
                );
                return "".to_string();
            }
            // Sleep is needed here to wait for the virtual display to be ready.
            std::thread::sleep(std::time::Duration::from_millis(50));
        }
        log::error!("Failed to get diff device names after plugin virtual display",);
        "".to_string()
    }

    pub fn get_virtual_displays() -> Vec<u32> {
        VIRTUAL_DISPLAY_MANAGER
            .lock()
            .unwrap()
            .peer_index_name
            .keys()
            .cloned()
            .collect()
    }

    pub fn plug_in_index_modes(
        idx: u32,
        mut modes: Vec<virtual_display::MonitorMode>,
    ) -> ResultType<()> {
        let mut manager = VIRTUAL_DISPLAY_MANAGER.lock().unwrap();
        manager.prepare_driver()?;
        if !manager.peer_index_name.contains_key(&idx) {
            let device_names = get_device_names().into_iter().collect();
            if modes.is_empty() {
                modes.push(virtual_display::MonitorMode {
                    width: 1920,
                    height: 1080,
                    sync: 60,
                });
            }
            match VirtualDisplayManager::plug_in_monitor(idx, modes.as_slice()) {
                Ok(_) => {
                    let device_name = get_new_device_name(&device_names);
                    manager.peer_index_name.insert(idx, device_name);
                }
                Err(e) => {
                    log::error!("Plug in monitor failed {}", e);
                }
            }
        }
        Ok(())
    }

    pub fn reset_all() -> ResultType<()> {
        if super::is_virtual_display_supported() {
            return Ok(());
        }

        if let Err(e) = plug_out_peer_request(&get_virtual_displays()) {
            log::error!("Failed to plug out virtual displays: {}", e);
        }
        let _ = plug_out_headless();
        Ok(())
    }

    pub fn plug_in_peer_request(
        modes: Vec<Vec<virtual_display::MonitorMode>>,
    ) -> ResultType<Vec<u32>> {
        let mut manager = VIRTUAL_DISPLAY_MANAGER.lock().unwrap();
        manager.prepare_driver()?;

        let mut indices: Vec<u32> = Vec::new();
        for m in modes.iter() {
            for idx in VIRTUAL_DISPLAY_START_FOR_PEER..VIRTUAL_DISPLAY_MAX_COUNT {
                if !manager.peer_index_name.contains_key(&idx) {
                    let device_names = get_device_names().into_iter().collect();
                    match VirtualDisplayManager::plug_in_monitor(idx, m) {
                        Ok(_) => {
                            let device_name = get_new_device_name(&device_names);
                            manager.peer_index_name.insert(idx, device_name);
                            indices.push(idx);
                        }
                        Err(e) => {
                            log::error!("Plug in monitor failed {}", e);
                        }
                    }
                    break;
                }
            }
        }

        Ok(indices)
    }

    pub fn plug_out_peer_request(indices: &[u32]) -> ResultType<()> {
        let mut manager = VIRTUAL_DISPLAY_MANAGER.lock().unwrap();
        for idx in indices.iter() {
            if manager.peer_index_name.contains_key(idx) {
                allow_err!(virtual_display::plug_out_monitor(*idx));
                manager.peer_index_name.remove(idx);
            }
        }
        Ok(())
    }

    pub fn is_virtual_display(name: &str) -> bool {
        let lock = VIRTUAL_DISPLAY_MANAGER.lock().unwrap();
        if let Some((_, device_name)) = &lock.headless_index_name {
            if windows::is_device_name(device_name, name) {
                return true;
            }
        }
        for (_, v) in lock.peer_index_name.iter() {
            if windows::is_device_name(v, name) {
                return true;
            }
        }
        false
    }

    fn change_resolution(index: u32, w: u32, h: u32) -> bool {
        let modes = [virtual_display::MonitorMode {
            width: w,
            height: h,
            sync: 60,
        }];
        match virtual_display::update_monitor_modes(index, &modes) {
            Ok(_) => true,
            Err(e) => {
                log::error!("Update monitor {} modes {:?} failed: {}", index, &modes, e);
                false
            }
        }
    }

    pub fn change_resolution_if_is_virtual_display(name: &str, w: u32, h: u32) -> Option<bool> {
        let lock = VIRTUAL_DISPLAY_MANAGER.lock().unwrap();
        if let Some((index, device_name)) = &lock.headless_index_name {
            if windows::is_device_name(device_name, name) {
                return Some(change_resolution(*index, w, h));
            }
        }

        for (k, v) in lock.peer_index_name.iter() {
            if windows::is_device_name(v, name) {
                return Some(change_resolution(*k, w, h));
            }
        }
        None
    }
}

#[cfg(windows)]
pub mod amyuni_idd {
    use super::windows;
    use crate::platform::{reg_display_settings, win_device};
    use hbb_common::{bail, lazy_static, log, tokio::time::Instant, ResultType};
    use std::{
        ptr::null_mut,
        sync::{atomic, Arc, Mutex},
        time::Duration,
    };
    use winapi::{
        shared::{guiddef::GUID, winerror::ERROR_NO_MORE_ITEMS},
        um::shellapi::ShellExecuteA,
    };

    const INF_PATH: &str = r#"usbmmidd_v2\usbmmIdd.inf"#;
    const INTERFACE_GUID: GUID = GUID {
        Data1: 0xb5ffd75f,
        Data2: 0xda40,
        Data3: 0x4353,
        Data4: [0x8f, 0xf8, 0xb6, 0xda, 0xf6, 0xf1, 0xd8, 0xca],
    };
    const HARDWARE_ID: &str = "usbmmidd";
    const PLUG_MONITOR_IO_CONTROL_CDOE: u32 = 2307084;
    const INSTALLER_EXE_FILE: &str = "deviceinstaller64.exe";
    const DIAGNOSTIC_LOG_INTERVAL: Duration = Duration::from_secs(1);
    const PRIVACY_INITIALIZATION_TIMEOUT: Duration = Duration::from_secs(20);
    // First-install traces show resets after PnP is idle and the monitor is visible.
    // This quiet interval is an empirical margin, not an initialization-complete signal.
    const PRIVACY_DISPLAY_STABLE_FOR: Duration = Duration::from_secs(5);
    const PRIVACY_INITIALIZATION_POLL: Duration = Duration::from_millis(300);
    const PRIVACY_MONITOR_TIMEOUT: Duration = Duration::from_secs(6);
    const PRIVACY_MONITOR_INDEX: u32 = 0;
    // Accessed under PREPARATION_LOCK; failed first-install work must survive retries.
    static PRIVACY_INITIALIZATION_PENDING: atomic::AtomicBool = atomic::AtomicBool::new(false);

    lazy_static::lazy_static! {
        static ref LOCK: Arc<Mutex<()>> = Default::default();
        static ref LAST_PLUG_IN_HEADLESS_TIME: Arc<Mutex<Option<Instant>>> = Arc::new(Mutex::new(None));
    }
    const VIRTUAL_DISPLAY_MAX_COUNT: usize = 4;
    // The count of virtual displays plugged in.
    // This count is not accurate, because:
    // 1. The virtual display driver may also be controlled by other processes.
    // 2. RustDesk may crash and restart, but the virtual displays are kept.
    //
    // to-do: Maybe a better way is to add an option asking the user if plug out all virtual displays on disconnect.
    static VIRTUAL_DISPLAY_COUNT: atomic::AtomicUsize = atomic::AtomicUsize::new(0);

    fn get_deviceinstaller64_work_dir() -> ResultType<Option<Vec<u8>>> {
        let cur_exe = std::env::current_exe()?;
        let Some(cur_dir) = cur_exe.parent() else {
            bail!("Cannot get parent of current exe file.");
        };
        let work_dir = cur_dir.join("usbmmidd_v2");
        if !work_dir.exists() {
            return Ok(None);
        }
        let exe_path = work_dir.join(INSTALLER_EXE_FILE);
        if !exe_path.exists() {
            return Ok(None);
        }

        let Some(work_dir) = work_dir.to_str() else {
            bail!("Cannot convert work_dir to string.");
        };
        let mut work_dir2 = work_dir.as_bytes().to_vec();
        work_dir2.push(0);
        Ok(Some(work_dir2))
    }

    pub fn uninstall_driver() -> ResultType<()> {
        if let Ok(Some(work_dir)) = get_deviceinstaller64_work_dir() {
            if crate::platform::windows::is_x64() {
                log::info!("Uninstalling driver by deviceinstaller64.exe");
                install_if_x86_on_x64(&work_dir, "remove usbmmidd")?;
                // Sleep some time to wait for the driver to be uninstalled.
                std::thread::sleep(Duration::from_secs(2));
                return Ok(());
            }
        }

        log::info!("Uninstalling driver by SetupAPI");
        let mut reboot_required = false;
        let _ = unsafe { win_device::uninstall_driver(HARDWARE_ID, &mut reboot_required)? };
        Ok(())
    }

    // SetupDiCallClassInstaller() will always fail if current_exe() is built as x86 and running on x64.
    // So we need to call another x64 version exe to install and uninstall the driver.
    fn install_if_x86_on_x64(work_dir: &[u8], args: &str) -> ResultType<()> {
        const SW_HIDE: i32 = 0;
        let mut args = args.bytes().collect::<Vec<_>>();
        args.push(0);
        let mut exe_file = INSTALLER_EXE_FILE.bytes().collect::<Vec<_>>();
        exe_file.push(0);
        let hi = unsafe {
            ShellExecuteA(
                null_mut(),
                "open\0".as_ptr() as _,
                exe_file.as_ptr() as _,
                args.as_ptr() as _,
                work_dir.as_ptr() as _,
                SW_HIDE,
            ) as i32
        };
        if hi <= 32 {
            log::error!("Failed to run deviceinstaller: {}", hi);
            bail!("Failed to run deviceinstaller.")
        }
        Ok(())
    }

    // If the driver is installed by "deviceinstaller64.exe", the driver will be installed asynchronously.
    // The caller must wait some time before using the driver.
    // Returns whether this call started driver installation.
    fn check_install_driver(is_async: &mut bool) -> ResultType<bool> {
        let _l = LOCK.lock().unwrap();
        let drivers = windows::get_display_drivers();
        if drivers
            .iter()
            .any(|(s, c)| s == super::AMYUNI_IDD_DEVICE_STRING && *c == 0)
        {
            *is_async = false;
            return Ok(false);
        }

        if let Ok(Some(work_dir)) = get_deviceinstaller64_work_dir() {
            if crate::platform::windows::is_x64() {
                log::info!("Installing driver by deviceinstaller64.exe");
                install_if_x86_on_x64(&work_dir, "install usbmmidd.inf usbmmidd")?;
                *is_async = true;
                return Ok(true);
            }
        }

        let exe_file = std::env::current_exe()?;
        let Some(cur_dir) = exe_file.parent() else {
            bail!("Cannot get parent of current exe file");
        };
        let inf_path = cur_dir.join(INF_PATH);
        if !inf_path.exists() {
            bail!("Driver inf file not found.");
        }
        let inf_path = inf_path.to_string_lossy().to_string();

        log::info!("Installing driver by SetupAPI");
        let mut reboot_required = false;
        let _ =
            unsafe { win_device::install_driver(&inf_path, HARDWARE_ID, &mut reboot_required)? };
        *is_async = false;
        Ok(true)
    }

    pub fn reset_all() -> ResultType<()> {
        let _ = crate::privacy_mode::turn_off_privacy(0, None);
        let _ = plug_out_monitor(super::IDD_PLUG_OUT_ALL_INDEX, true, false);
        *LAST_PLUG_IN_HEADLESS_TIME.lock().unwrap() = None;
        Ok(())
    }

    #[inline]
    fn plug_monitor_(
        add: bool,
        wait_timeout: Option<Duration>,
    ) -> Result<(), win_device::DeviceError> {
        let cmd = if add { 0x10 } else { 0x00 };
        let cmd = [cmd, 0x00, 0x00, 0x00];
        let now = Instant::now();
        let c1 = get_monitor_count();
        unsafe {
            win_device::device_io_control(&INTERFACE_GUID, PLUG_MONITOR_IO_CONTROL_CDOE, &cmd, 0)?;
        }
        if let Some(wait_timeout) = wait_timeout {
            while now.elapsed() < wait_timeout {
                if get_monitor_count() != c1 {
                    break;
                }
                std::thread::sleep(Duration::from_millis(30));
            }
        }
        // No need to consider concurrency here.
        if add {
            // If the monitor is plugged in, increase the count.
            // Though there's already a check of `VIRTUAL_DISPLAY_MAX_COUNT`, it's still better to check here for double ensure.
            if VIRTUAL_DISPLAY_COUNT.load(atomic::Ordering::SeqCst) < VIRTUAL_DISPLAY_MAX_COUNT {
                VIRTUAL_DISPLAY_COUNT.fetch_add(1, atomic::Ordering::SeqCst);
            }
        } else {
            if VIRTUAL_DISPLAY_COUNT.load(atomic::Ordering::SeqCst) > 0 {
                VIRTUAL_DISPLAY_COUNT.fetch_sub(1, atomic::Ordering::SeqCst);
            }
        }
        Ok(())
    }

    // `std::thread::sleep()` with a timeout is acceptable here.
    // Because user can wait for a while to plug in a monitor.
    fn plug_in_monitor_(
        add: bool,
        is_driver_async_installed: bool,
        wait_timeout: Option<Duration>,
    ) -> ResultType<()> {
        let timeout = Duration::from_secs(3);
        let now = Instant::now();
        let reg_connectivity_old = reg_display_settings::read_reg_connectivity();
        loop {
            match plug_monitor_(add, wait_timeout) {
                Ok(_) => {
                    break;
                }
                Err(e) => {
                    if is_driver_async_installed {
                        if let win_device::DeviceError::WinApiLastErr(_, e2) = &e {
                            if e2.raw_os_error() == Some(ERROR_NO_MORE_ITEMS as _) {
                                if now.elapsed() < timeout {
                                    std::thread::sleep(Duration::from_millis(100));
                                    continue;
                                }
                            }
                        }
                    }
                    return Err(e.into());
                }
            }
        }
        // Workaround for the issue that we can't set the default the resolution.
        if let Ok(old_connectivity_old) = reg_connectivity_old {
            std::thread::spawn(move || {
                try_reset_resolution_on_first_plug_in(old_connectivity_old.len(), 1920, 1080);
            });
        }

        Ok(())
    }

    fn try_reset_resolution_on_first_plug_in(
        old_connectivity_len: usize,
        width: usize,
        height: usize,
    ) {
        for _ in 0..10 {
            std::thread::sleep(Duration::from_millis(300));
            if let Ok(reg_connectivity_new) = reg_display_settings::read_reg_connectivity() {
                if reg_connectivity_new.len() != old_connectivity_len {
                    for name in
                        windows::get_device_names(Some(super::AMYUNI_IDD_DEVICE_STRING)).iter()
                    {
                        crate::platform::change_resolution(&name, width, height).ok();
                    }
                    break;
                }
            }
        }
    }

    pub fn plug_in_headless() -> ResultType<()> {
        let mut tm = LAST_PLUG_IN_HEADLESS_TIME.lock().unwrap();
        if let Some(tm) = &mut *tm {
            if tm.elapsed() < Duration::from_secs(3) {
                bail!("Plugging in too frequently.");
            }
        }
        *tm = Some(Instant::now());
        drop(tm);

        let mut is_async = false;
        if let Err(e) = check_install_driver(&mut is_async) {
            log::error!("Failed to install driver: {}", e);
            bail!("Failed to install driver.");
        }

        plug_in_monitor_(true, is_async, Some(Duration::from_millis(3_000)))
    }

    pub fn plug_in_monitor() -> ResultType<()> {
        let mut is_async = false;
        if let Err(e) = check_install_driver(&mut is_async) {
            log::error!("Failed to install driver: {}", e);
            bail!("Failed to install driver.");
        }

        if get_monitor_count() == VIRTUAL_DISPLAY_MAX_COUNT {
            bail!("There are already {VIRTUAL_DISPLAY_MAX_COUNT} monitors plugged in.");
        }

        plug_in_monitor_(true, is_async, None)
    }

    fn privacy_initialization_capturer(reason: &str) -> ResultType<scrap::Capturer> {
        use scrap::TraitCapturer;

        let started = Instant::now();
        // DXGI allows one duplication per output per process. The video service
        // may already own the physical output; observe the monitor we just created.
        let display = scrap::Display::all()?
            .into_iter()
            .find(|display| is_my_display(&display.name()))
            .ok_or_else(|| {
                hbb_common::anyhow::anyhow!("No active Amyuni display during initialization.")
            })?;
        let display_name = display.name();
        let capturer = scrap::Capturer::new(display)?;
        hbb_common::throttled_log!(
            DIAGNOSTIC_LOG_INTERVAL,
            info,
            "First-use DXGI probe created: display={}, reason={}, elapsed={:?}, gdi={}, pixel_readback=false",
            display_name,
            reason,
            started.elapsed(),
            capturer.is_gdi()
        );
        Ok(capturer)
    }

    // Observe independently: session capture may fall back to GDI during initialization.
    fn wait_for_privacy_display_stability() -> ResultType<()> {
        use scrap::TraitCapturer;
        use std::io::ErrorKind;

        let started = Instant::now();
        let mut capturer = privacy_initialization_capturer("initial");
        let mut stable_since = Instant::now();
        while started.elapsed() < PRIVACY_INITIALIZATION_TIMEOUT {
            let capture = match capturer.as_mut() {
                Ok(capture) if !capture.is_gdi() => capture,
                _ => {
                    hbb_common::throttled_log!(
                        DIAGNOSTIC_LOG_INTERVAL, warn,
                        "Cannot observe DXGI initialization (GDI or error: {:?}); retrying within {:?} first-install wait",
                        capturer.as_ref().err(), PRIVACY_INITIALIZATION_TIMEOUT
                    );
                    drop(capturer);
                    std::thread::sleep(PRIVACY_INITIALIZATION_POLL);
                    capturer = privacy_initialization_capturer("retry");
                    stable_since = Instant::now();
                    continue;
                }
            };
            // A static desktop can time out without losing the duplication interface.
            match capture.probe_frame() {
                Ok(()) => {}
                Err(error) if error.kind() == ErrorKind::WouldBlock => {}
                Err(error) if error.kind() == ErrorKind::ConnectionReset => {
                    drop(capturer);
                    capturer = privacy_initialization_capturer("access_lost");
                    stable_since = Instant::now();
                }
                Err(error) => {
                    capturer = Err(error.into());
                    continue;
                }
            }
            if stable_since.elapsed() >= PRIVACY_DISPLAY_STABLE_FOR {
                hbb_common::throttled_log!(
                    DIAGNOSTIC_LOG_INTERVAL,
                    info,
                    "First-use display capture stable for {:?} after {:?}",
                    PRIVACY_DISPLAY_STABLE_FOR,
                    started.elapsed()
                );
                return Ok(());
            }
            std::thread::sleep(PRIVACY_INITIALIZATION_POLL);
        }
        privacy_display_stability_timeout(&capturer)
    }

    fn privacy_display_stability_timeout(capturer: &ResultType<scrap::Capturer>) -> ResultType<()> {
        use scrap::TraitCapturer;

        if matches!(capturer, Ok(capture) if !capture.is_gdi()) {
            bail!("Timed out waiting for display initialization to stabilize.");
        }
        // GDI cannot establish readiness; retain the full-wait fallback only at the deadline.
        hbb_common::throttled_log!(
            DIAGNOSTIC_LOG_INTERVAL, warn,
            "Cannot observe DXGI initialization (GDI or error: {:?}); proceeding after {:?} first-install wait",
            capturer.as_ref().err(), PRIVACY_INITIALIZATION_TIMEOUT
        );
        Ok(())
    }

    fn finish_privacy_initialization() -> ResultType<()> {
        if PRIVACY_INITIALIZATION_PENDING.load(atomic::Ordering::Relaxed) {
            wait_for_privacy_display_stability()?;
            // The full-wait fallback can finish after reset_all removed the output.
            if get_monitor_count() == 0 {
                bail!("No active virtual displays after privacy mode preparation.");
            }
            PRIVACY_INITIALIZATION_PENDING.store(false, atomic::Ordering::Relaxed);
        }
        Ok(())
    }

    fn lock_privacy_preparation<'a>(
        lock: &'a Mutex<()>,
        cancelled: impl Fn() -> bool,
    ) -> ResultType<std::sync::MutexGuard<'a, ()>> {
        // A cancelled first-install worker still finishes initialization. Let retries
        // wait for it, but release cancelled waiters without waiting for the lock.
        loop {
            if cancelled() {
                bail!("Privacy mode preparation cancelled.");
            }
            match lock.try_lock() {
                Ok(preparation) => return Ok(preparation),
                Err(std::sync::TryLockError::WouldBlock) => {
                    std::thread::sleep(PRIVACY_INITIALIZATION_POLL);
                }
                Err(error) => bail!("Privacy mode preparation is unavailable: {}", error),
            }
        }
    }

    fn cleanup_prepared_monitor() -> ResultType<()> {
        let monitor_count = get_monitor_count();
        if monitor_count == 0 {
            // The driver can create an inactive monitor that enumeration misses.
            // Undo its request directly; normal unplug may reject a physical-only layout.
            plug_monitor_(false, None)?;
            return Ok(());
        }
        // Keep single-monitor safety checks here because plug_out_monitor
        // discards driver errors in its bulk-removal loop.
        if VIRTUAL_DISPLAY_COUNT.load(atomic::Ordering::Relaxed) == 0 {
            bail!("The virtual display is managed by other processes.");
        }
        match windows::get_device_names(None).len() {
            0 => return Ok(()),
            1 => bail!("This only virtual display cannot be plugged out."),
            _ => {}
        }
        // Keep preparation serialized until removal is visible to the next attempt.
        plug_monitor_(false, Some(PRIVACY_MONITOR_TIMEOUT))?;
        if get_monitor_count() >= monitor_count {
            bail!("Virtual display count did not decrease after preparation cleanup.");
        }
        Ok(())
    }

    pub fn prepare_privacy_monitor(cancelled: impl Fn() -> bool) -> ResultType<Option<u32>> {
        static PREPARATION_LOCK: Mutex<()> = Mutex::new(());
        let _preparation = lock_privacy_preparation(&PREPARATION_LOCK, &cancelled)?;
        if cancelled() {
            bail!("Privacy mode preparation cancelled.");
        }
        if get_monitor_count() > 0 {
            finish_privacy_initialization()?;
            return Ok(None);
        }
        if windows::get_device_names(None).is_empty() {
            bail!(crate::privacy_mode::NO_PHYSICAL_DISPLAYS);
        }
        let mut is_async = false;
        if check_install_driver(&mut is_async)? {
            PRIVACY_INITIALIZATION_PENDING.store(true, atomic::Ordering::Relaxed);
        }
        if get_monitor_count() == VIRTUAL_DISPLAY_MAX_COUNT {
            bail!("There are already {VIRTUAL_DISPLAY_MAX_COUNT} monitors plugged in.");
        }
        plug_in_monitor_(true, is_async, Some(PRIVACY_MONITOR_TIMEOUT))?;
        // Complete observation even if cancelled, so a retry can reuse the result.
        if let Err(error) = finish_privacy_initialization() {
            let cleanup = cleanup_prepared_monitor();
            hbb_common::throttled_log!(
                DIAGNOSTIC_LOG_INTERVAL,
                error,
                "First-use display initialization failed: {}; cleanup: {:?}",
                error,
                cleanup
            );
            return Err(error);
        }
        if cancelled() {
            cleanup_prepared_monitor()?;
            bail!("Privacy mode preparation cancelled.");
        }
        if get_monitor_count() == 0 {
            if let Err(error) = cleanup_prepared_monitor() {
                bail!(
                    "No active virtual displays; preparation cleanup failed: {}",
                    error
                );
            }
            bail!("No active virtual displays after privacy mode preparation.");
        }
        Ok(Some(PRIVACY_MONITOR_INDEX))
    }

    // `index` the display index to plug out. -1 means plug out all.
    // `force_all` is used to forcibly plug out all virtual displays.
    // `force_one` is used to forcibly plug out one virtual display managed by other processes
    //             if there're no virtual displays managed by RustDesk.
    pub fn plug_out_monitor(index: i32, force_all: bool, force_one: bool) -> ResultType<()> {
        let plug_out_all = index == super::IDD_PLUG_OUT_ALL_INDEX;
        // If `plug_out_all and force_all` is true, forcibly plug out all virtual displays.
        // Though the driver may be controlled by other processes,
        // we still forcibly plug out all virtual displays.
        //
        // 1. RustDesk plug in 2 virtual displays. (RustDesk)
        // 2. Other process plug out all virtual displays. (User manually)
        // 3. Other process plug in 1 virtual display. (User manually)
        // 4. RustDesk plug out all virtual displays in this call. (RustDesk disconnect)
        //
        // This is not a normal scenario, RustDesk will plug out virtual display unexpectedly.
        let mut plug_in_count = VIRTUAL_DISPLAY_COUNT.load(atomic::Ordering::Relaxed);
        let amyuni_count = get_monitor_count();
        if !plug_out_all {
            if plug_in_count == 0 && amyuni_count > 0 {
                if force_one {
                    plug_in_count = 1;
                } else {
                    bail!("The virtual display is managed by other processes.");
                }
            }
        } else {
            // Ignore the message if trying to plug out all virtual displays.
        }

        let all_count = windows::get_device_names(None).len();
        let mut to_plug_out_count = match all_count {
            0 => return Ok(()),
            1 => {
                if plug_in_count == 0 {
                    bail!("No virtual displays to plug out.")
                } else {
                    if force_all {
                        1
                    } else {
                        bail!("This only virtual display cannot be plugged out.")
                    }
                }
            }
            _ => {
                if all_count == plug_in_count {
                    if force_all {
                        all_count
                    } else {
                        all_count - 1
                    }
                } else {
                    plug_in_count
                }
            }
        };
        if to_plug_out_count != 0 && !plug_out_all {
            to_plug_out_count = 1;
        }

        for _i in 0..to_plug_out_count {
            let _ = plug_monitor_(false, None);
        }
        Ok(())
    }

    #[inline]
    pub fn get_monitor_count() -> usize {
        windows::get_device_names(Some(super::AMYUNI_IDD_DEVICE_STRING)).len()
    }

    #[inline]
    pub fn is_my_display(name: &str) -> bool {
        windows::get_device_names(Some(super::AMYUNI_IDD_DEVICE_STRING))
            .iter()
            .any(|s| windows::is_device_name(s, name))
    }

    #[cfg(test)]
    mod tests {
        use super::*;
        use std::sync::mpsc::{channel, RecvTimeoutError};

        #[test]
        fn privacy_preparation_waits_and_can_be_cancelled() {
            const PENDING_CHECK: Duration = Duration::from_millis(100);
            const COMPLETION_TIMEOUT: Duration = Duration::from_secs(2);
            for cancel in [false, true] {
                let lock = Mutex::new(());
                let mut held = Some(lock.lock().unwrap());
                let cancelled = atomic::AtomicBool::new(false);
                let (sender, receiver) = channel();
                std::thread::scope(|scope| {
                    scope.spawn(|| {
                        let result = lock_privacy_preparation(&lock, || {
                            cancelled.load(atomic::Ordering::Relaxed)
                        })
                        .map(|_| ());
                        sender.send(result).unwrap();
                    });
                    assert!(matches!(
                        receiver.recv_timeout(PENDING_CHECK),
                        Err(RecvTimeoutError::Timeout)
                    ));
                    if cancel {
                        cancelled.store(true, atomic::Ordering::Relaxed);
                    } else {
                        drop(held.take());
                    }
                    let result = receiver.recv_timeout(COMPLETION_TIMEOUT).unwrap();
                    if cancel {
                        assert!(result.unwrap_err().to_string().contains("cancelled"));
                    } else {
                        result.unwrap();
                    }
                });
            }
        }
    }
}

#[cfg(windows)]
mod windows {
    use std::ptr::null_mut;
    use winapi::{
        shared::{
            devguid::GUID_DEVCLASS_DISPLAY,
            minwindef::{DWORD, FALSE},
            ntdef::ULONG,
        },
        um::{
            cfgmgr32::{CM_Get_DevNode_Status, CR_SUCCESS},
            cguid::GUID_NULL,
            setupapi::{
                SetupDiEnumDeviceInfo, SetupDiGetClassDevsW, SetupDiGetDeviceRegistryPropertyW,
                SP_DEVINFO_DATA,
            },
            wingdi::{
                DEVMODEW, DISPLAY_DEVICEW, DISPLAY_DEVICE_ACTIVE, DISPLAY_DEVICE_MIRRORING_DRIVER,
            },
            winnt::HANDLE,
            winuser::{EnumDisplayDevicesW, EnumDisplaySettingsExW, ENUM_CURRENT_SETTINGS},
        },
    };

    const DIGCF_PRESENT: DWORD = 0x00000002;
    const SPDRP_DEVICEDESC: DWORD = 0x00000000;
    const INVALID_HANDLE_VALUE: HANDLE = -1isize as HANDLE;

    #[inline]
    pub(super) fn is_device_name(device_name: &str, name: &str) -> bool {
        if name.len() == device_name.len() {
            name == device_name
        } else if name.len() > device_name.len() {
            false
        } else {
            &device_name[..name.len()] == name && device_name.as_bytes()[name.len() as usize] == 0
        }
    }

    pub(super) fn get_device_names(device_string: Option<&str>) -> Vec<String> {
        let mut device_names = Vec::new();
        let mut dd: DISPLAY_DEVICEW = unsafe { std::mem::zeroed() };
        dd.cb = std::mem::size_of::<DISPLAY_DEVICEW>() as DWORD;
        let mut i_dev_num = 0;
        loop {
            let result = unsafe { EnumDisplayDevicesW(null_mut(), i_dev_num, &mut dd, 0) };
            if result == 0 {
                break;
            }
            i_dev_num += 1;

            if 0 == (dd.StateFlags & DISPLAY_DEVICE_ACTIVE)
                || (dd.StateFlags & DISPLAY_DEVICE_MIRRORING_DRIVER) > 0
            {
                continue;
            }

            let mut dm: DEVMODEW = unsafe { std::mem::zeroed() };
            dm.dmSize = std::mem::size_of::<DEVMODEW>() as _;
            dm.dmDriverExtra = 0;
            let ok = unsafe {
                EnumDisplaySettingsExW(
                    dd.DeviceName.as_ptr(),
                    ENUM_CURRENT_SETTINGS,
                    &mut dm as _,
                    0,
                )
            };
            if ok == FALSE {
                continue;
            }
            if dm.dmPelsHeight == 0 || dm.dmPelsWidth == 0 {
                continue;
            }

            if let (Ok(device_name), Ok(ds)) = (
                String::from_utf16(&dd.DeviceName),
                String::from_utf16(&dd.DeviceString),
            ) {
                if let Some(s) = device_string {
                    if ds.len() >= s.len() && &ds[..s.len()] == s {
                        device_names.push(device_name);
                    }
                } else {
                    device_names.push(device_name);
                }
            }
        }
        device_names
    }

    pub(super) fn get_display_drivers() -> Vec<(String, u32)> {
        let mut display_drivers: Vec<(String, u32)> = Vec::new();

        let device_info_set = unsafe {
            SetupDiGetClassDevsW(
                &GUID_DEVCLASS_DISPLAY,
                null_mut(),
                null_mut(),
                DIGCF_PRESENT,
            )
        };

        if device_info_set == INVALID_HANDLE_VALUE {
            println!(
                "Failed to get device information set. Error: {}",
                std::io::Error::last_os_error()
            );
            return display_drivers;
        }

        let mut device_info_data = SP_DEVINFO_DATA {
            cbSize: std::mem::size_of::<SP_DEVINFO_DATA>() as u32,
            ClassGuid: GUID_NULL,
            DevInst: 0,
            Reserved: 0,
        };

        let mut device_index = 0;
        loop {
            let result = unsafe {
                SetupDiEnumDeviceInfo(device_info_set, device_index, &mut device_info_data)
            };
            if result == 0 {
                break;
            }

            let mut data_type: DWORD = 0;
            let mut required_size: DWORD = 0;

            // Get the required buffer size for the driver description
            let mut buffer;
            unsafe {
                SetupDiGetDeviceRegistryPropertyW(
                    device_info_set,
                    &mut device_info_data,
                    SPDRP_DEVICEDESC,
                    &mut data_type,
                    null_mut(),
                    0,
                    &mut required_size,
                );

                buffer = vec![0; required_size as usize / 2];
                SetupDiGetDeviceRegistryPropertyW(
                    device_info_set,
                    &mut device_info_data,
                    SPDRP_DEVICEDESC,
                    &mut data_type,
                    buffer.as_mut_ptr() as *mut u8,
                    required_size,
                    null_mut(),
                );
            }

            let Ok(driver_description) = String::from_utf16(&buffer) else {
                println!("Failed to convert driver description to string");
                device_index += 1;
                continue;
            };

            let mut status: ULONG = 0;
            let mut problem_number: ULONG = 0;
            // Get the device status and problem number
            let config_ret = unsafe {
                CM_Get_DevNode_Status(
                    &mut status,
                    &mut problem_number,
                    device_info_data.DevInst,
                    0,
                )
            };
            if config_ret != CR_SUCCESS {
                println!(
                    "Failed to get device status. Error: {}",
                    std::io::Error::last_os_error()
                );
                device_index += 1;
                continue;
            }
            display_drivers.push((driver_description, problem_number));
            device_index += 1;
        }

        display_drivers
    }
}

#[cfg(target_os = "macos")]
pub mod macos {
    use hbb_common::{anyhow::anyhow, bail, lazy_static, log, ResultType};
    use std::{
        collections::{BTreeMap, HashSet},
        sync::{Mutex, Once},
    };

    pub const MACOS_MAX_MANUAL_VIRTUAL_DISPLAYS: u32 = 3;
    pub const HEADLESS_SLOT: u32 = 0;
    pub const DEFAULT_WIDTH: u32 = 1920;
    pub const DEFAULT_HEIGHT: u32 = 1080;
    pub const MIN_WIDTH: u32 = 800;
    pub const MIN_HEIGHT: u32 = 600;
    pub const MAX_WIDTH: u32 = 5120;
    pub const MAX_HEIGHT: u32 = 2880;
    pub const MAX_HIDPI_PIXEL_WIDTH: u32 = 6144;
    pub const MAX_HIDPI_PIXEL_HEIGHT: u32 = 3456;
    pub const DEFAULT_REFRESH_RATE: f64 = 60.0;
    pub const PLUG_OUT_ALL_SLOT: i32 = -1;

    #[derive(Debug, Clone, PartialEq, Eq, serde::Serialize)]
    pub struct ManagedVirtualDisplay {
        pub slot: u32,
        pub display_id: u32,
        pub name: String,
        pub headless: bool,
        pub width: u32,
        pub height: u32,
        pub hidpi: bool,
    }

    pub fn normalize_virtual_display_mode(
        width: u32,
        height: u32,
        hidpi: bool,
    ) -> (u32, u32, bool) {
        let (raw_w, raw_h) = if width == 0 || height == 0 {
            (DEFAULT_WIDTH, DEFAULT_HEIGHT)
        } else {
            (width, height)
        };
        let w = raw_w.clamp(MIN_WIDTH, MAX_WIDTH) & !1;
        let h = raw_h.clamp(MIN_HEIGHT, MAX_HEIGHT) & !1;
        let effective_hidpi = hidpi
            && w.saturating_mul(2) <= MAX_HIDPI_PIXEL_WIDTH
            && h.saturating_mul(2) <= MAX_HIDPI_PIXEL_HEIGHT;
        (w, h, effective_hidpi)
    }

    pub trait MacVirtualDisplayBackend: Send + Sync {
        fn is_supported(&self) -> bool;
        fn create(
            &self,
            slot: u32,
            width: u32,
            height: u32,
            hidpi: bool,
            refresh_rate: f64,
            wait_online: bool,
        ) -> Option<u32>;
        fn update_resolution(
            &self,
            display_id: u32,
            width: u32,
            height: u32,
            hidpi: bool,
            refresh_rate: f64,
        ) -> bool;
        fn destroy(&self, display_id: u32) -> bool;
        fn destroy_all(&self) -> u32;
        fn destroy_all_silent(&self);
        fn register_hooks(&self) {}
    }

    pub struct RealMacVirtualDisplayBackend;

    impl MacVirtualDisplayBackend for RealMacVirtualDisplayBackend {
        fn is_supported(&self) -> bool {
            crate::platform::macos::virtual_display_is_supported()
        }

        fn create(
            &self,
            slot: u32,
            width: u32,
            height: u32,
            hidpi: bool,
            refresh_rate: f64,
            wait_online: bool,
        ) -> Option<u32> {
            crate::platform::macos::virtual_display_create(
                slot,
                width,
                height,
                hidpi,
                refresh_rate,
                wait_online,
            )
        }

        fn update_resolution(
            &self,
            display_id: u32,
            width: u32,
            height: u32,
            hidpi: bool,
            refresh_rate: f64,
        ) -> bool {
            crate::platform::macos::virtual_display_update_resolution(
                display_id,
                width,
                height,
                hidpi,
                refresh_rate,
            )
        }

        fn destroy(&self, display_id: u32) -> bool {
            crate::platform::macos::virtual_display_destroy(display_id)
        }

        fn destroy_all(&self) -> u32 {
            crate::platform::macos::virtual_display_destroy_all()
        }

        fn destroy_all_silent(&self) {
            crate::platform::macos::virtual_display_destroy_all_silent();
        }

        fn register_hooks(&self) {
            static HOOKS_ONCE: Once = Once::new();
            HOOKS_ONCE.call_once(|| {
                crate::platform::macos::virtual_display_set_termination_callback(Some(
                    on_native_display_terminated,
                ));
                shutdown_hooks::add_shutdown_hook(macos_virtual_display_shutdown_hook);
            });
        }
    }

    extern "C" fn on_native_display_terminated(display_id: u32) {
        if on_display_terminated(display_id) {
            log::warn!(
                "macOS virtual display {} was terminated unexpectedly; notifying display service",
                display_id
            );
            crate::server::display_service::notify_displays_changed();
        }
    }

    extern "C" fn macos_virtual_display_shutdown_hook() {
        reset_all_silent();
    }

    #[derive(Default)]
    struct ManagerState {
        displays: BTreeMap<u32, ManagedVirtualDisplay>,
        pending_slots: HashSet<u32>,
        generation: u64,
    }

    pub struct MacVirtualDisplayManager<B: MacVirtualDisplayBackend> {
        state: Mutex<ManagerState>,
        backend: B,
    }

    impl<B: MacVirtualDisplayBackend> MacVirtualDisplayManager<B> {
        pub fn new(backend: B) -> Self {
            Self {
                state: Mutex::new(ManagerState::default()),
                backend,
            }
        }

        pub fn is_supported(&self) -> bool {
            self.backend.is_supported()
        }

        pub fn plug_in_headless(
            &self,
            preferred_w: Option<u32>,
            preferred_h: Option<u32>,
        ) -> ResultType<u32> {
            if !self.backend.is_supported() {
                bail!("Virtual display is not supported on this macOS version");
            }
            let start_gen = {
                let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
                if let Some(existing) = state.displays.get(&HEADLESS_SLOT) {
                    return Ok(existing.display_id);
                }
                if !state.pending_slots.insert(HEADLESS_SLOT) {
                    bail!("Headless virtual display creation already in progress");
                }
                state.generation
            };

            self.backend.register_hooks();
            let (w, h, hidpi) = normalize_virtual_display_mode(
                preferred_w.unwrap_or(0),
                preferred_h.unwrap_or(0),
                true,
            );
            let created = self
                .backend
                .create(HEADLESS_SLOT, w, h, hidpi, DEFAULT_REFRESH_RATE, true);

            let mut stale_to_destroy = None;
            let result = {
                let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
                state.pending_slots.remove(&HEADLESS_SLOT);
                match created {
                    Some(display_id) if display_id != 0 => {
                        if state.generation != start_gen {
                            stale_to_destroy = Some(display_id);
                            Err(anyhow!("Virtual display creation cancelled by reset"))
                        } else {
                            let entry = ManagedVirtualDisplay {
                                slot: HEADLESS_SLOT,
                                display_id,
                                name: display_id.to_string(),
                                headless: true,
                                width: w,
                                height: h,
                                hidpi,
                            };
                            state.displays.insert(HEADLESS_SLOT, entry);
                            Ok(display_id)
                        }
                    }
                    _ => Err(anyhow!("Failed to create macOS headless virtual display")),
                }
            };
            if let Some(id) = stale_to_destroy {
                let _ = self.backend.destroy(id);
            }
            result
        }

        pub fn plug_in_manual(
            &self,
            requested_slot: i32,
            width: u32,
            height: u32,
            hidpi: bool,
        ) -> ResultType<ManagedVirtualDisplay> {
            if !self.backend.is_supported() {
                bail!("Virtual display is not supported on this macOS version");
            }

            let (slot, start_gen) = {
                let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
                let active_manual = state
                    .displays
                    .keys()
                    .filter(|&&s| s != HEADLESS_SLOT)
                    .count()
                    + state
                        .pending_slots
                        .iter()
                        .filter(|&&s| s != HEADLESS_SLOT)
                        .count();
                if active_manual >= MACOS_MAX_MANUAL_VIRTUAL_DISPLAYS as usize {
                    bail!(
                        "Maximum of {} virtual displays reached",
                        MACOS_MAX_MANUAL_VIRTUAL_DISPLAYS
                    );
                }

                let slot = if requested_slot == 0 {
                    (1..=MACOS_MAX_MANUAL_VIRTUAL_DISPLAYS)
                        .find(|s| {
                            !state.displays.contains_key(s) && !state.pending_slots.contains(s)
                        })
                        .ok_or_else(|| {
                            anyhow!(
                                "Maximum of {} virtual displays reached",
                                MACOS_MAX_MANUAL_VIRTUAL_DISPLAYS
                            )
                        })?
                } else if (1..=(MACOS_MAX_MANUAL_VIRTUAL_DISPLAYS as i32))
                    .contains(&requested_slot)
                {
                    let s = requested_slot as u32;
                    if state.displays.contains_key(&s) || state.pending_slots.contains(&s) {
                        bail!("Virtual display slot {} is already active", s);
                    }
                    s
                } else {
                    bail!("Invalid virtual display slot {}", requested_slot);
                };

                state.pending_slots.insert(slot);
                (slot, state.generation)
            };

            self.backend.register_hooks();
            let (w, h, effective_hidpi) = normalize_virtual_display_mode(width, height, hidpi);
            let created = self.backend.create(
                slot,
                w,
                h,
                effective_hidpi,
                DEFAULT_REFRESH_RATE,
                true,
            );

            let mut stale_to_destroy = None;
            let result = {
                let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
                state.pending_slots.remove(&slot);
                match created {
                    Some(display_id) if display_id != 0 => {
                        if state.generation != start_gen {
                            stale_to_destroy = Some(display_id);
                            Err(anyhow!("Virtual display creation cancelled by reset"))
                        } else {
                            let entry = ManagedVirtualDisplay {
                                slot,
                                display_id,
                                name: display_id.to_string(),
                                headless: false,
                                width: w,
                                height: h,
                                hidpi: effective_hidpi,
                            };
                            state.displays.insert(slot, entry.clone());
                            Ok(entry)
                        }
                    }
                    _ => Err(anyhow!(
                        "Failed to create macOS virtual display on slot {}",
                        slot
                    )),
                }
            };
            if let Some(id) = stale_to_destroy {
                let _ = self.backend.destroy(id);
            }
            result
        }

        pub fn plug_out_slot(&self, slot: i32, has_physical_displays: bool) -> ResultType<bool> {
            let removed_ids: Vec<u32> = if slot == PLUG_OUT_ALL_SLOT {
                let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
                let slots_to_remove: Vec<u32> = state
                    .displays
                    .keys()
                    .copied()
                    .filter(|&s| s != HEADLESS_SLOT || has_physical_displays)
                    .collect();
                slots_to_remove
                    .into_iter()
                    .filter_map(|s| state.displays.remove(&s).map(|d| d.display_id))
                    .collect()
            } else if slot == HEADLESS_SLOT as i32 {
                if !has_physical_displays {
                    bail!("Cannot remove headless virtual display when no physical display is connected");
                }
                let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
                state
                    .displays
                    .remove(&HEADLESS_SLOT)
                    .map(|d| vec![d.display_id])
                    .unwrap_or_default()
            } else if (1..=(MACOS_MAX_MANUAL_VIRTUAL_DISPLAYS as i32)).contains(&slot) {
                let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
                state
                    .displays
                    .remove(&(slot as u32))
                    .map(|d| vec![d.display_id])
                    .unwrap_or_default()
            } else {
                bail!("Invalid virtual display slot {}", slot);
            };

            if removed_ids.is_empty() {
                return Ok(false);
            }
            for id in removed_ids {
                let _ = self.backend.destroy(id);
            }
            Ok(true)
        }

        pub fn change_resolution(
            &self,
            display_name: &str,
            width: u32,
            height: u32,
        ) -> Option<ResultType<()>> {
            let display_id = display_name.parse::<u32>().ok()?;
            let (slot, prev_hidpi) = {
                let state = self.state.lock().unwrap_or_else(|e| e.into_inner());
                state
                    .displays
                    .values()
                    .find(|d| d.display_id == display_id)
                    .map(|d| (d.slot, d.hidpi))?
            };

            let (w, h, effective_hidpi) = normalize_virtual_display_mode(width, height, prev_hidpi);
            if !self.backend.update_resolution(
                display_id,
                w,
                h,
                effective_hidpi,
                DEFAULT_REFRESH_RATE,
            ) {
                return Some(Err(anyhow!(
                    "Failed to update macOS virtual display {} resolution to {}x{}",
                    display_id,
                    w,
                    h
                )));
            }

            let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
            if let Some(entry) = state.displays.get_mut(&slot) {
                if entry.display_id == display_id {
                    entry.width = w;
                    entry.height = h;
                    entry.hidpi = effective_hidpi;
                }
            }
            Some(Ok(()))
        }

        pub fn is_virtual_display(&self, display_name: &str) -> bool {
            let Ok(id) = display_name.parse::<u32>() else {
                return false;
            };
            self.is_virtual_display_id(id)
        }

        pub fn is_virtual_display_id(&self, id: u32) -> bool {
            if id == 0 {
                return false;
            }
            let state = self.state.lock().unwrap_or_else(|e| e.into_inner());
            state.displays.values().any(|d| d.display_id == id)
        }

        pub fn active_displays(&self) -> Vec<ManagedVirtualDisplay> {
            let state = self.state.lock().unwrap_or_else(|e| e.into_inner());
            state.displays.values().cloned().collect()
        }

        pub fn has_any_active(&self) -> bool {
            let state = self.state.lock().unwrap_or_else(|e| e.into_inner());
            !state.displays.is_empty()
        }

        pub fn on_display_terminated(&self, display_id: u32) -> bool {
            if display_id == 0 {
                return false;
            }
            let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
            let slot = state
                .displays
                .iter()
                .find_map(|(&slot, d)| (d.display_id == display_id).then_some(slot));
            if let Some(slot) = slot {
                state.displays.remove(&slot);
                true
            } else {
                false
            }
        }

        pub fn reset_all(&self) -> ResultType<()> {
            let removed_ids: Vec<u32> = {
                let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
                state.generation = state.generation.wrapping_add(1);
                let ids = state.displays.values().map(|d| d.display_id).collect();
                state.displays.clear();
                ids
            };
            for id in removed_ids {
                let _ = self.backend.destroy(id);
            }
            let _ = self.backend.destroy_all();
            Ok(())
        }

        pub fn reset_all_silent(&self) {
            if let Ok(mut state) = self.state.try_lock() {
                state.generation = state.generation.wrapping_add(1);
                state.displays.clear();
            }
            self.backend.destroy_all_silent();
        }

        pub fn get_platform_additions(&self) -> serde_json::Map<String, serde_json::Value> {
            let mut map = serde_json::Map::new();
            let supported = self.backend.is_supported();
            map.insert(
                "support_virtual_display".into(),
                serde_json::json!(supported),
            );
            if supported {
                map.insert(
                    "macos_virtual_displays".into(),
                    serde_json::json!(self.active_displays()),
                );
                map.insert(
                    "macos_virtual_display_max_count".into(),
                    serde_json::json!(MACOS_MAX_MANUAL_VIRTUAL_DISPLAYS),
                );
            }
            map
        }
    }

    impl<B: MacVirtualDisplayBackend> Drop for MacVirtualDisplayManager<B> {
        fn drop(&mut self) {
            let ids: Vec<u32> = {
                let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
                state.generation = state.generation.wrapping_add(1);
                let ids = state.displays.values().map(|d| d.display_id).collect();
                state.displays.clear();
                ids
            };
            for id in ids {
                let _ = self.backend.destroy(id);
            }
        }
    }

    lazy_static::lazy_static! {
        static ref MACOS_VIRTUAL_DISPLAY_MANAGER: MacVirtualDisplayManager<RealMacVirtualDisplayBackend> =
            MacVirtualDisplayManager::new(RealMacVirtualDisplayBackend);
    }

    pub fn is_supported() -> bool {
        MACOS_VIRTUAL_DISPLAY_MANAGER.is_supported()
    }

    pub fn plug_in_headless(
        preferred_w: Option<u32>,
        preferred_h: Option<u32>,
    ) -> ResultType<u32> {
        MACOS_VIRTUAL_DISPLAY_MANAGER.plug_in_headless(preferred_w, preferred_h)
    }

    pub fn plug_in_manual(
        requested_slot: i32,
        width: u32,
        height: u32,
        hidpi: bool,
    ) -> ResultType<ManagedVirtualDisplay> {
        MACOS_VIRTUAL_DISPLAY_MANAGER.plug_in_manual(requested_slot, width, height, hidpi)
    }

    pub fn plug_out_slot(slot: i32, has_physical_displays: bool) -> ResultType<bool> {
        MACOS_VIRTUAL_DISPLAY_MANAGER.plug_out_slot(slot, has_physical_displays)
    }

    pub fn change_resolution(
        display_name: &str,
        width: u32,
        height: u32,
    ) -> Option<ResultType<()>> {
        MACOS_VIRTUAL_DISPLAY_MANAGER.change_resolution(display_name, width, height)
    }

    pub fn is_virtual_display(display_name: &str) -> bool {
        MACOS_VIRTUAL_DISPLAY_MANAGER.is_virtual_display(display_name)
    }

    pub fn is_virtual_display_id(id: u32) -> bool {
        MACOS_VIRTUAL_DISPLAY_MANAGER.is_virtual_display_id(id)
    }

    pub fn active_displays() -> Vec<ManagedVirtualDisplay> {
        MACOS_VIRTUAL_DISPLAY_MANAGER.active_displays()
    }

    pub fn has_any_active() -> bool {
        MACOS_VIRTUAL_DISPLAY_MANAGER.has_any_active()
    }

    pub fn on_display_terminated(display_id: u32) -> bool {
        MACOS_VIRTUAL_DISPLAY_MANAGER.on_display_terminated(display_id)
    }

    pub fn reset_all() -> ResultType<()> {
        MACOS_VIRTUAL_DISPLAY_MANAGER.reset_all()
    }

    pub fn reset_all_silent() {
        MACOS_VIRTUAL_DISPLAY_MANAGER.reset_all_silent();
    }

    pub fn get_platform_additions() -> serde_json::Map<String, serde_json::Value> {
        MACOS_VIRTUAL_DISPLAY_MANAGER.get_platform_additions()
    }

    #[cfg(test)]
    mod tests {
        use super::*;
        use std::sync::{
            atomic::{AtomicBool, AtomicU32, Ordering},
            Arc,
        };

        #[derive(Default)]
        struct MockState {
            supported: bool,
            fail_create: bool,
            fail_update: bool,
            next_id: u32,
            live_ids: HashSet<u32>,
            created_calls: Vec<(u32, u32, u32, bool)>,
            updated_calls: Vec<(u32, u32, u32, bool)>,
            destroyed_ids: Vec<u32>,
            destroy_all_count: u32,
            destroy_all_silent_count: u32,
            hooks_registered: u32,
        }

        #[derive(Clone)]
        struct MockBackend {
            inner: Arc<Mutex<MockState>>,
        }

        impl MockBackend {
            fn new(supported: bool) -> Self {
                Self {
                    inner: Arc::new(Mutex::new(MockState {
                        supported,
                        next_id: 100,
                        ..Default::default()
                    })),
                }
            }
        }

        impl MacVirtualDisplayBackend for MockBackend {
            fn is_supported(&self) -> bool {
                self.inner.lock().unwrap().supported
            }

            fn create(
                &self,
                slot: u32,
                width: u32,
                height: u32,
                hidpi: bool,
                _refresh_rate: f64,
                _wait_online: bool,
            ) -> Option<u32> {
                let mut s = self.inner.lock().unwrap();
                s.created_calls.push((slot, width, height, hidpi));
                if s.fail_create {
                    return None;
                }
                let id = s.next_id;
                s.next_id += 1;
                s.live_ids.insert(id);
                Some(id)
            }

            fn update_resolution(
                &self,
                display_id: u32,
                width: u32,
                height: u32,
                hidpi: bool,
                _refresh_rate: f64,
            ) -> bool {
                let mut s = self.inner.lock().unwrap();
                s.updated_calls.push((display_id, width, height, hidpi));
                !s.fail_update && s.live_ids.contains(&display_id)
            }

            fn destroy(&self, display_id: u32) -> bool {
                let mut s = self.inner.lock().unwrap();
                s.destroyed_ids.push(display_id);
                s.live_ids.remove(&display_id)
            }

            fn destroy_all(&self) -> u32 {
                let mut s = self.inner.lock().unwrap();
                s.destroy_all_count += 1;
                let count = s.live_ids.len() as u32;
                s.live_ids.clear();
                count
            }

            fn destroy_all_silent(&self) {
                let mut s = self.inner.lock().unwrap();
                s.destroy_all_silent_count += 1;
                s.live_ids.clear();
            }

            fn register_hooks(&self) {
                self.inner.lock().unwrap().hooks_registered += 1;
            }
        }

        #[test]
        fn normalize_mode_defaults_clamps_evens_and_hidpi_ceiling() {
            assert_eq!(normalize_virtual_display_mode(0, 0, true), (1920, 1080, true));
            assert_eq!(normalize_virtual_display_mode(0, 1440, false), (1920, 1080, false));
            assert_eq!(normalize_virtual_display_mode(400, 300, true), (800, 600, true));
            assert_eq!(
                normalize_virtual_display_mode(1921, 1081, true),
                (1920, 1080, true)
            );
            // 3072x1728 * 2 == 6144x3456 fits ceiling.
            assert_eq!(
                normalize_virtual_display_mode(3072, 1728, true),
                (3072, 1728, true)
            );
            // 3074x1728 * 2 > 6144 downgrades HiDPI to false.
            assert_eq!(
                normalize_virtual_display_mode(3074, 1728, true),
                (3074, 1728, false)
            );
            // 5120x2880 stays clamped at 1x.
            assert_eq!(
                normalize_virtual_display_mode(9999, 9999, true),
                (5120, 2880, false)
            );
        }

        #[test]
        fn manual_slot_allocation_reuse_limit_and_validation() {
            let backend = MockBackend::new(true);
            let mgr = MacVirtualDisplayManager::new(backend.clone());

            let d1 = mgr.plug_in_manual(0, 1920, 1080, true).unwrap();
            assert_eq!(d1.slot, 1);
            assert_eq!(d1.display_id, 100);
            assert_eq!(d1.name, "100");
            assert!(!d1.headless);

            let d2 = mgr.plug_in_manual(0, 2560, 1440, true).unwrap();
            assert_eq!(d2.slot, 2);
            assert_eq!(d2.display_id, 101);

            // Duplicate slot rejected.
            assert!(mgr.plug_in_manual(2, 1920, 1080, true).is_err());
            // Out-of-range slots rejected.
            assert!(mgr.plug_in_manual(-1, 1920, 1080, true).is_err());
            assert!(mgr.plug_in_manual(4, 1920, 1080, true).is_err());

            let d3 = mgr.plug_in_manual(3, 1680, 1050, false).unwrap();
            assert_eq!(d3.slot, 3);

            // 4th manual display exceeds max limit of 3.
            assert!(mgr.plug_in_manual(0, 1920, 1080, true).is_err());

            // Plug out slot 2, then auto-allocate must reuse slot 2.
            assert!(mgr.plug_out_slot(2, true).unwrap());
            assert!(!mgr.plug_out_slot(2, true).unwrap());
            assert!(!mgr.is_virtual_display("101"));
            assert!(mgr.is_virtual_display("100"));

            let d2_new = mgr.plug_in_manual(0, 1440, 900, true).unwrap();
            assert_eq!(d2_new.slot, 2);
            assert_eq!(d2_new.display_id, 103);
        }

        #[test]
        fn headless_creation_idempotency_and_plug_out_all_protection() {
            let backend = MockBackend::new(true);
            let mgr = MacVirtualDisplayManager::new(backend.clone());

            let id = mgr.plug_in_headless(Some(2560), Some(1440)).unwrap();
            assert_eq!(id, 100);
            // Second call is idempotent and does not invoke backend.create again.
            let id2 = mgr.plug_in_headless(Some(1920), Some(1080)).unwrap();
            assert_eq!(id2, 100);
            assert_eq!(backend.inner.lock().unwrap().created_calls.len(), 1);

            // Headless does not count toward the 3 manual display slots.
            assert_eq!(mgr.plug_in_manual(0, 1920, 1080, true).unwrap().slot, 1);
            assert_eq!(mgr.plug_in_manual(0, 1920, 1080, true).unwrap().slot, 2);
            assert_eq!(mgr.plug_in_manual(0, 1920, 1080, true).unwrap().slot, 3);

            // Direct removal of slot 0 rejected when no physical display exists.
            assert!(mgr.plug_out_slot(0, false).is_err());

            // plug_out(-1, has_physical_displays = false) removes manual slots but keeps headless.
            assert!(mgr.plug_out_slot(PLUG_OUT_ALL_SLOT, false).unwrap());
            let remaining = mgr.active_displays();
            assert_eq!(remaining.len(), 1);
            assert_eq!(remaining[0].slot, HEADLESS_SLOT);
            assert!(remaining[0].headless);

            // plug_out(-1, has_physical_displays = true) removes headless as well.
            assert!(mgr.plug_out_slot(PLUG_OUT_ALL_SLOT, true).unwrap());
            assert!(!mgr.has_any_active());
        }

        #[test]
        fn change_resolution_updates_managed_virtual_display_and_ignores_physical() {
            let backend = MockBackend::new(true);
            let mgr = MacVirtualDisplayManager::new(backend.clone());
            let d = mgr.plug_in_manual(0, 1920, 1080, true).unwrap();

            // Non-virtual display returns None.
            assert!(mgr.change_resolution("99999", 2560, 1440).is_none());
            assert!(mgr.change_resolution("not-a-number", 2560, 1440).is_none());

            // Managed virtual display returns Some(Ok(())) and updates tracked dimensions.
            mgr.change_resolution(&d.name, 2560, 1440).unwrap().unwrap();
            let active = mgr.active_displays();
            assert_eq!(active[0].width, 2560);
            assert_eq!(active[0].height, 1440);
            assert!(active[0].hidpi);

            // Resolution exceeding HiDPI ceiling downgrades hidpi to false.
            mgr.change_resolution(&d.name, 5120, 2880).unwrap().unwrap();
            let active = mgr.active_displays();
            assert_eq!(active[0].width, 5120);
            assert_eq!(active[0].height, 2880);
            assert!(!active[0].hidpi);

            // Backend update failure returns Some(Err(_)) without mutating tracked state.
            backend.inner.lock().unwrap().fail_update = true;
            assert!(mgr.change_resolution(&d.name, 1920, 1080).unwrap().is_err());
            assert_eq!(mgr.active_displays()[0].width, 5120);
        }

        #[test]
        fn unexpected_termination_prunes_display_and_frees_slot() {
            let backend = MockBackend::new(true);
            let mgr = MacVirtualDisplayManager::new(backend.clone());
            let d1 = mgr.plug_in_manual(1, 1920, 1080, true).unwrap();
            assert!(mgr.is_virtual_display_id(d1.display_id));

            assert!(!mgr.on_display_terminated(999));
            assert!(mgr.on_display_terminated(d1.display_id));
            assert!(!mgr.on_display_terminated(d1.display_id));
            assert!(!mgr.is_virtual_display_id(d1.display_id));
            assert!(!mgr.has_any_active());

            // Slot 1 can be allocated again immediately.
            let d1_again = mgr.plug_in_manual(1, 1920, 1080, true).unwrap();
            assert_eq!(d1_again.slot, 1);
        }

        #[test]
        fn reset_all_reset_all_silent_and_drop_cleanup() {
            let backend = MockBackend::new(true);
            {
                let mgr = MacVirtualDisplayManager::new(backend.clone());
                let _ = mgr.plug_in_headless(None, None).unwrap();
                let _ = mgr.plug_in_manual(0, 1920, 1080, true).unwrap();
                mgr.reset_all().unwrap();
                assert!(!mgr.has_any_active());
                assert_eq!(backend.inner.lock().unwrap().destroy_all_count, 1);

                let _ = mgr.plug_in_manual(0, 1920, 1080, true).unwrap();
                mgr.reset_all_silent();
                assert!(!mgr.has_any_active());
                assert_eq!(backend.inner.lock().unwrap().destroy_all_silent_count, 1);

                // Leave one active to verify Drop destroys it.
                let _ = mgr.plug_in_manual(0, 1920, 1080, true).unwrap();
                assert_eq!(backend.inner.lock().unwrap().live_ids.len(), 1);
            }
            assert!(backend.inner.lock().unwrap().live_ids.is_empty());
        }

        #[test]
        fn platform_additions_json_supported_and_unsupported() {
            let unsupported_mgr = MacVirtualDisplayManager::new(MockBackend::new(false));
            let map = unsupported_mgr.get_platform_additions();
            assert_eq!(map.get("support_virtual_display"), Some(&serde_json::json!(false)));
            assert!(!map.contains_key("macos_virtual_displays"));
            assert!(!map.contains_key("macos_virtual_display_max_count"));
            assert!(unsupported_mgr.plug_in_headless(None, None).is_err());
            assert!(unsupported_mgr.plug_in_manual(0, 1920, 1080, true).is_err());

            let supported_mgr = MacVirtualDisplayManager::new(MockBackend::new(true));
            let empty_map = supported_mgr.get_platform_additions();
            assert_eq!(
                empty_map.get("support_virtual_display"),
                Some(&serde_json::json!(true))
            );
            assert_eq!(
                empty_map.get("macos_virtual_displays"),
                Some(&serde_json::json!([]))
            );
            assert_eq!(
                empty_map.get("macos_virtual_display_max_count"),
                Some(&serde_json::json!(3))
            );

            let _ = supported_mgr.plug_in_manual(1, 2560, 1440, true).unwrap();
            let populated = supported_mgr.get_platform_additions();
            let arr = populated["macos_virtual_displays"].as_array().unwrap();
            assert_eq!(arr.len(), 1);
            assert_eq!(arr[0]["slot"], serde_json::json!(1));
            assert_eq!(arr[0]["display_id"], serde_json::json!(100));
            assert_eq!(arr[0]["name"], serde_json::json!("100"));
            assert_eq!(arr[0]["headless"], serde_json::json!(false));
            assert_eq!(arr[0]["width"], serde_json::json!(2560));
            assert_eq!(arr[0]["height"], serde_json::json!(1440));
            assert_eq!(arr[0]["hidpi"], serde_json::json!(true));
        }

        #[test]
        fn reset_during_inflight_create_destroys_stale_display() {
            struct RacingBackend {
                created_id: AtomicU32,
                destroyed_stale: AtomicBool,
                on_create: Mutex<Option<Box<dyn FnOnce() + Send>>>,
            }

            impl MacVirtualDisplayBackend for RacingBackend {
                fn is_supported(&self) -> bool {
                    true
                }
                fn create(
                    &self,
                    _slot: u32,
                    _width: u32,
                    _height: u32,
                    _hidpi: bool,
                    _refresh_rate: f64,
                    _wait_online: bool,
                ) -> Option<u32> {
                    if let Some(cb) = self.on_create.lock().unwrap().take() {
                        cb();
                    }
                    let id = self.created_id.fetch_add(1, Ordering::SeqCst);
                    Some(id)
                }
                fn update_resolution(&self, _: u32, _: u32, _: u32, _: bool, _: f64) -> bool {
                    true
                }
                fn destroy(&self, display_id: u32) -> bool {
                    if display_id == 500 {
                        self.destroyed_stale.store(true, Ordering::SeqCst);
                    }
                    true
                }
                fn destroy_all(&self) -> u32 {
                    0
                }
                fn destroy_all_silent(&self) {}
            }

            let mgr = Arc::new(MacVirtualDisplayManager::new(RacingBackend {
                created_id: AtomicU32::new(500),
                destroyed_stale: AtomicBool::new(false),
                on_create: Mutex::new(None),
            }));
            let mgr_clone = mgr.clone();
            *mgr.backend.on_create.lock().unwrap() = Some(Box::new(move || {
                let _ = mgr_clone.reset_all();
            }));

            assert!(mgr.plug_in_manual(0, 1920, 1080, true).is_err());
            assert!(mgr.backend.destroyed_stale.load(Ordering::SeqCst));
            assert!(!mgr.has_any_active());
        }
    }
}

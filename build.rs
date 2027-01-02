#[cfg(windows)]
fn build_windows() {
    let file = "src/platform/windows.cc";
    let file2 = "src/platform/windows_delete_test_cert.cc";
    let mut build = cc::Build::new();
    if !cfg!(feature = "flutter") {
        build.cpp(true).std("c++17").define("RUSTDESK_SCITER", None);
        println!("cargo:rerun-if-changed=flutter/windows/runner/service_control.h");
    }
    build.file(file).file(file2).compile("windows");
    println!("cargo:rustc-link-lib=WtsApi32");
    println!("cargo:rerun-if-changed={}", file);
    println!("cargo:rerun-if-changed={}", file2);
}

#[cfg(target_os = "macos")]
fn build_mac() {
    let file = "src/platform/macos.mm";
    let mut b = cc::Build::new();
    if let Ok(os_version::OsVersion::MacOS(v)) = os_version::detect() {
        let v = v.version;
        if v.contains("10.14") {
            b.flag("-DNO_InputMonitoringAuthStatus=1");
        }
    }
    b.flag("-std=c++17").file(file).compile("macos");
    println!("cargo:rerun-if-changed={}", file);

    let sck_file = "src/platform/macos_sck.mm";
    cc::Build::new()
        .flag("-std=c++17")
        .flag("-fobjc-arc")
        .file(sck_file)
        .compile("macos_sck");
    println!("cargo:rerun-if-changed={}", sck_file);

    let vt_file = "src/platform/macos_vt_zerocopy.mm";
    cc::Build::new()
        .flag("-std=c++17")
        .flag("-fobjc-arc")
        .file(vt_file)
        .compile("macos_vt_zerocopy");
    println!("cargo:rerun-if-changed={}", vt_file);

    let vd_file = "src/platform/macos_virtual_display.mm";
    cc::Build::new()
        .flag("-std=c++17")
        .flag("-fobjc-arc")
        .file(vd_file)
        .compile("macos_virtual_display");
    println!("cargo:rerun-if-changed={}", vd_file);

    let kvm_file = "src/platform/macos_kvm.mm";
    cc::Build::new()
        .flag("-std=c++17")
        .flag("-fobjc-arc")
        .file(kvm_file)
        .compile("macos_kvm");
    println!("cargo:rerun-if-changed={}", kvm_file);

    let kvm_drag_file = "src/platform/macos_kvm_drag.mm";
    cc::Build::new()
        .flag("-std=c++17")
        .flag("-fobjc-arc")
        .file(kvm_drag_file)
        .compile("macos_kvm_drag");
    println!("cargo:rerun-if-changed={}", kvm_drag_file);

    let clipboard_file = "src/platform/macos_clipboard.mm";
    cc::Build::new()
        .flag("-std=c++17")
        .flag("-fobjc-arc")
        .file(clipboard_file)
        .compile("macos_clipboard");
    println!("cargo:rerun-if-changed={}", clipboard_file);

    let desk_sync_file = "src/platform/macos_desk_sync.mm";
    cc::Build::new()
        .flag("-std=c++17")
        .flag("-fobjc-arc")
        .file(desk_sync_file)
        .compile("macos_desk_sync");
    println!("cargo:rerun-if-changed={}", desk_sync_file);

    if std::env::var_os("CARGO_FEATURE_E2B0_PROBE").is_some() {
        let e2b0_probe_file = "src/platform/macos_e2b0_probe.mm";
        cc::Build::new()
            .flag("-std=c++17")
            .flag("-fobjc-arc")
            .file(e2b0_probe_file)
            .compile("macos_e2b0_probe");
        println!("cargo:rerun-if-changed={}", e2b0_probe_file);
    }
}

#[cfg(all(windows, feature = "inline"))]
fn build_manifest() {
    use std::io::Write;
    if std::env::var("PROFILE").unwrap() == "release" {
        let mut res = winres::WindowsResource::new();
        res.set_icon("res/icon.ico")
            .set_language(winapi::um::winnt::MAKELANGID(
                winapi::um::winnt::LANG_ENGLISH,
                winapi::um::winnt::SUBLANG_ENGLISH_US,
            ))
            .set_manifest_file("res/manifest.xml");
        match res.compile() {
            Err(e) => {
                write!(std::io::stderr(), "{}", e).unwrap();
                std::process::exit(1);
            }
            Ok(_) => {}
        }
    }
}

// bionic only exports getifaddrs()/freeifaddrs() from API 24, while the jniLibs
// are built against the API 21 sysroot (flutter/ndk_*.sh). webrtc-util calls
// them, so without this the android link fails on undefined symbols.
fn build_android_ifaddrs() {
    let file = "src/platform/android_ifaddrs.c";
    cc::Build::new().file(file).compile("android_ifaddrs");
    println!("cargo:rerun-if-changed={}", file);
}

fn build_android_gl_canvas() {
    let file = "src/platform/android_gl_canvas.cpp";
    let header = "src/platform/android_yuv_mailbox.hpp";
    cc::Build::new()
        .cpp(true)
        .flag("-std=c++17")
        .file(file)
        .compile("android_gl_canvas");
    println!("cargo:rustc-link-lib=EGL");
    println!("cargo:rustc-link-lib=GLESv3");
    println!("cargo:rustc-link-lib=android");
    println!("cargo:rustc-link-lib=log");
    println!("cargo:rerun-if-changed={}", file);
    println!("cargo:rerun-if-changed={}", header);
}

fn install_android_deps() {
    let target_os = std::env::var("CARGO_CFG_TARGET_OS").unwrap();
    if target_os != "android" {
        return;
    }
    let mut target_arch = std::env::var("CARGO_CFG_TARGET_ARCH").unwrap();
    if target_arch == "x86_64" {
        target_arch = "x64".to_owned();
    } else if target_arch == "x86" {
        target_arch = "x86".to_owned();
    } else if target_arch == "aarch64" {
        target_arch = "arm64".to_owned();
    } else {
        target_arch = "arm".to_owned();
    }
    let target = format!("{}-android", target_arch);
    let vcpkg_root = std::env::var("VCPKG_ROOT").unwrap();
    let mut path: std::path::PathBuf = vcpkg_root.into();
    if let Ok(vcpkg_root) = std::env::var("VCPKG_INSTALLED_ROOT") {
        path = vcpkg_root.into();
    } else {
        path.push("installed");
    }
    path.push(target);
    println!(
        "cargo:rustc-link-search={}",
        path.join("lib").to_str().unwrap()
    );
    println!("cargo:rustc-link-lib=c++");
    println!("cargo:rustc-link-lib=OpenSLES");
}

fn read_pubspec_build_number() -> String {
    let Ok(content) = std::fs::read_to_string("flutter/pubspec.yaml") else {
        return String::new();
    };
    for line in content.lines() {
        let trimmed = line.trim();
        if let Some(rest) = trimmed.strip_prefix("version:") {
            let value = rest.split('#').next().unwrap_or("").trim();
            if let Some((_, build)) = value.split_once('+') {
                let build = build.trim();
                if !build.is_empty() && build.bytes().all(|b| b.is_ascii_digit()) {
                    return build.to_owned();
                }
            }
            break;
        }
    }
    String::new()
}

fn build_apple_vt_decoder() {
    let file = "src/platform/apple_vt_decoder.mm";
    cc::Build::new()
        .flag("-std=c++17")
        .flag("-fobjc-arc")
        .file(file)
        .compile("apple_vt_decoder");
    println!("cargo:rerun-if-changed={}", file);
}

fn main() {
    hbb_common::gen_version();
    install_android_deps();
    #[cfg(all(windows, feature = "inline"))]
    build_manifest();
    #[cfg(windows)]
    build_windows();
    let target_os = std::env::var("CARGO_CFG_TARGET_OS").unwrap();
    if target_os == "macos" || target_os == "ios" {
        build_apple_vt_decoder();
    }
    if target_os == "macos" {
        #[cfg(target_os = "macos")]
        build_mac();
        println!("cargo:rustc-link-lib=framework=ApplicationServices");
        println!("cargo:rustc-link-lib=framework=Carbon");
        println!("cargo:rustc-link-lib=framework=CoreAudio");
        println!("cargo:rustc-link-lib=framework=ScreenCaptureKit");
        println!("cargo:rustc-link-lib=framework=CoreMedia");
        println!("cargo:rustc-link-lib=framework=CoreVideo");
        println!("cargo:rustc-link-lib=framework=VideoToolbox");
        println!("cargo:rustc-link-lib=framework=IOSurface");
        println!("cargo:rustc-link-lib=framework=CoreGraphics");
        println!("cargo:rustc-link-lib=framework=Foundation");
        println!("cargo:rustc-link-lib=framework=AppKit");
        println!("cargo:rustc-link-lib=framework=UniformTypeIdentifiers");
        println!("cargo:rustc-link-lib=framework=SystemConfiguration");
        println!("cargo:rustc-link-lib=framework=Network");
        println!("cargo:rustc-link-lib=framework=IOKit");
    }
    if target_os == "ios" {
        println!("cargo:rustc-link-lib=framework=Foundation");
        println!("cargo:rustc-link-lib=framework=VideoToolbox");
        println!("cargo:rustc-link-lib=framework=CoreMedia");
        println!("cargo:rustc-link-lib=framework=CoreVideo");
        println!("cargo:rustc-link-lib=framework=IOSurface");
        println!("cargo:rustc-link-lib=framework=Metal");
        println!("cargo:rustc-link-lib=framework=QuartzCore");
        println!("cargo:rustc-link-lib=framework=AVFoundation");
        println!("cargo:rustc-link-lib=framework=AVKit");
        println!("cargo:rustc-link-lib=framework=SafariServices");
        println!("cargo:rustc-link-lib=framework=Network");
        println!("cargo:rustc-link-lib=framework=GameController");
    }
    if target_os == "android" {
        build_android_ifaddrs();
        build_android_gl_canvas();
    } else if target_os == "macos" || target_os == "linux" {
        // Host-only C++17 test shim so `cargo test --offline --lib` directly exercises
        // `VibeAndroidYuvMailbox` concurrency & tight-copy invariants; unreferenced in release builds.
        let file = "src/platform/android_yuv_mailbox_ffi.cpp";
        let header = "src/platform/android_yuv_mailbox.hpp";
        cc::Build::new()
            .cpp(true)
            .flag("-std=c++17")
            .file(file)
            .compile("android_yuv_mailbox_ffi");
        println!("cargo:rerun-if-changed={}", file);
        println!("cargo:rerun-if-changed={}", header);
    }
    for var in [
        "VR_APP_NAME",
        "VR_RENDEZVOUS_SERVER",
        "VR_RELAY_SERVER",
        "VR_API_SERVER",
        "VR_PORTAL_URL",
        "VR_RS_PUB_KEY",
        "VR_WS_PORT",
        "VR_ALLOW_WEBSOCKET",
        "VR_RELAY_FALLBACK_DELAY",
        "VR_ID_WHITELIST",
        "VR_APPROVE_MODE",
        "VR_VERIFICATION_METHOD",
        "VR_ENABLE_TRUSTED_DEVICES",
        "VR_P2P_SIGNAL_ENABLED",
    ] {
        println!("cargo:rerun-if-env-changed={}", var);
    }
    println!("cargo:rerun-if-changed=flutter/pubspec.yaml");
    println!(
        "cargo:rustc-env=VR_APP_BUILD_NUMBER={}",
        read_pubspec_build_number()
    );
    println!("cargo:rerun-if-changed=build.rs");
}

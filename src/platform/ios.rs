use std::ffi::c_void;

pub type VibeIosZeroCopySetFrameFn =
    unsafe extern "C" fn(handle_id: u64, cv_pixel_buffer: *mut c_void) -> bool;

extern "C" {
    fn MacVtZeroCopyRegisterTextureCb(cb: Option<VibeIosZeroCopySetFrameFn>);
    fn MacVtZeroCopyHasTextureCb() -> bool;
    fn MacVtZeroCopySetTextureFrame(handle_id: u64, cv_pixel_buffer: *mut c_void) -> bool;
}

/// Public C ABI exported by `libviberemote_core.a` so the iOS Swift runner can register
/// its native `CAMetalLayer` zero-copy frame callback without adding any FRB exports.
#[no_mangle]
pub extern "C" fn vibe_ios_register_zerocopy_texture_cb(cb: Option<VibeIosZeroCopySetFrameFn>) {
    unsafe { MacVtZeroCopyRegisterTextureCb(cb) }
}

#[no_mangle]
pub extern "C" fn vibe_ios_zerocopy_texture_has_callback() -> bool {
    unsafe { MacVtZeroCopyHasTextureCb() }
}

#[no_mangle]
pub extern "C" fn vibe_ios_zerocopy_texture_set_frame(
    handle_id: u64,
    cv_pixel_buffer: *mut c_void,
) -> bool {
    unsafe { MacVtZeroCopySetTextureFrame(handle_id, cv_pixel_buffer) }
}

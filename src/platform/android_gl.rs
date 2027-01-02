use std::ffi::c_void;
use std::sync::Once;

extern "C" {
    fn vibe_android_gl_has_canvas(handle_id: u64) -> bool;
    fn vibe_android_gl_has_any_canvas() -> bool;
    fn vibe_android_gl_publish_yuv_frame_active(
        y_ptr: *const u8,
        y_stride: u32,
        u_ptr: *const u8,
        u_stride: u32,
        v_ptr: *const u8,
        v_stride: u32,
        width: u32,
        height: u32,
        chroma_width: u32,
        chroma_height: u32,
        ycbcr_matrix: u32,
        gamut_mode: u32,
        full_range: bool,
        is_i444: bool,
    ) -> bool;
    fn vibe_android_gl_request_render_mailbox(handle_id: u64) -> bool;

    fn vibe_android_gl_jni_create_canvas(
        env: *mut c_void,
        handle_id: i64,
        callback_obj: *mut c_void,
    ) -> i64;
    fn vibe_android_gl_jni_get_oes_texture_id(native_ptr: i64) -> i32;
    fn vibe_android_gl_jni_attach_surface(
        env: *mut c_void,
        native_ptr: i64,
        surface: *mut c_void,
        width: i32,
        height: i32,
        wide_color_gamut: u8,
    ) -> u8;
    fn vibe_android_gl_jni_resize_surface(native_ptr: i64, width: i32, height: i32);
    fn vibe_android_gl_jni_detach_surface(native_ptr: i64);
    fn vibe_android_gl_jni_update_layout(
        native_ptr: i64,
        visible: u8,
        viewport_w: f32,
        viewport_h: f32,
        content_offset_x: f32,
        content_offset_y: f32,
        content_w: f32,
        content_h: f32,
        physical_scale: f32,
        backing_scale: f32,
    );
    fn vibe_android_gl_jni_set_shader_options(
        native_ptr: i64,
        filter_mode: i32,
        cas_strength: f32,
    );
    fn vibe_android_gl_jni_on_oes_frame_available(
        env: *mut c_void,
        native_ptr: i64,
        st_matrix_arr: *mut c_void,
        video_w: i32,
        video_h: i32,
        color_standard: i32,
        color_range: i32,
    );
    fn vibe_android_gl_jni_render_mailbox_frame(native_ptr: i64);
    fn vibe_android_gl_jni_destroy_canvas(handle_id: i64, native_ptr: i64);
}

static REGISTER_ONCE: Once = Once::new();

/// Ensures the C++ Triple-Buffered Mailbox publish callback is registered in
/// `scrap::android_mc` before any VP9 I444/I420 frame is decoded.
pub fn ensure_android_gl_registered() {
    REGISTER_ONCE.call_once(|| {
        scrap::android_mc::register_android_yuv_publish_cb(Some(
            vibe_android_gl_publish_yuv_frame_active,
        ));
    });
}

#[inline]
pub fn has_canvas(handle_id: u64) -> bool {
    ensure_android_gl_registered();
    unsafe { vibe_android_gl_has_canvas(handle_id) }
}

#[inline]
pub fn has_any_canvas() -> bool {
    ensure_android_gl_registered();
    unsafe { vibe_android_gl_has_any_canvas() }
}

#[inline]
pub fn request_render_mailbox(handle_id: u64) -> bool {
    ensure_android_gl_registered();
    unsafe { vibe_android_gl_request_render_mailbox(handle_id) }
}

// -----------------------------------------------------------------------------
// Exported ELF `.dynsym` JNI shims for `com.carriez.flutter_hbb.VibeAndroidGlNative`
// -----------------------------------------------------------------------------

#[no_mangle]
pub extern "system" fn Java_com_carriez_flutter_1hbb_VibeAndroidGlNative_nativeCreateCanvas(
    env: *mut c_void,
    _thiz: *mut c_void,
    handle_id: i64,
    callback_obj: *mut c_void,
) -> i64 {
    ensure_android_gl_registered();
    unsafe { vibe_android_gl_jni_create_canvas(env, handle_id, callback_obj) }
}

#[no_mangle]
pub extern "system" fn Java_com_carriez_flutter_1hbb_VibeAndroidGlNative_nativeGetOesTextureId(
    _env: *mut c_void,
    _thiz: *mut c_void,
    native_ptr: i64,
) -> i32 {
    unsafe { vibe_android_gl_jni_get_oes_texture_id(native_ptr) }
}

#[no_mangle]
pub extern "system" fn Java_com_carriez_flutter_1hbb_VibeAndroidGlNative_nativeAttachSurface(
    env: *mut c_void,
    _thiz: *mut c_void,
    native_ptr: i64,
    surface: *mut c_void,
    width: i32,
    height: i32,
    wide_color_gamut: u8,
) -> u8 {
    unsafe {
        vibe_android_gl_jni_attach_surface(
            env,
            native_ptr,
            surface,
            width,
            height,
            wide_color_gamut,
        )
    }
}

#[no_mangle]
pub extern "system" fn Java_com_carriez_flutter_1hbb_VibeAndroidGlNative_nativeResizeSurface(
    _env: *mut c_void,
    _thiz: *mut c_void,
    native_ptr: i64,
    width: i32,
    height: i32,
) {
    unsafe { vibe_android_gl_jni_resize_surface(native_ptr, width, height) }
}

#[no_mangle]
pub extern "system" fn Java_com_carriez_flutter_1hbb_VibeAndroidGlNative_nativeDetachSurface(
    _env: *mut c_void,
    _thiz: *mut c_void,
    native_ptr: i64,
) {
    unsafe { vibe_android_gl_jni_detach_surface(native_ptr) }
}

#[no_mangle]
pub extern "system" fn Java_com_carriez_flutter_1hbb_VibeAndroidGlNative_nativeUpdateLayout(
    _env: *mut c_void,
    _thiz: *mut c_void,
    native_ptr: i64,
    visible: u8,
    viewport_w: f32,
    viewport_h: f32,
    content_offset_x: f32,
    content_offset_y: f32,
    content_w: f32,
    content_h: f32,
    physical_scale: f32,
    backing_scale: f32,
) {
    unsafe {
        vibe_android_gl_jni_update_layout(
            native_ptr,
            visible,
            viewport_w,
            viewport_h,
            content_offset_x,
            content_offset_y,
            content_w,
            content_h,
            physical_scale,
            backing_scale,
        )
    }
}

#[no_mangle]
pub extern "system" fn Java_com_carriez_flutter_1hbb_VibeAndroidGlNative_nativeSetShaderOptions(
    _env: *mut c_void,
    _thiz: *mut c_void,
    native_ptr: i64,
    filter_mode: i32,
    cas_strength: f32,
) {
    unsafe { vibe_android_gl_jni_set_shader_options(native_ptr, filter_mode, cas_strength) }
}

#[no_mangle]
pub extern "system" fn Java_com_carriez_flutter_1hbb_VibeAndroidGlNative_nativeOnOesFrameAvailable(
    env: *mut c_void,
    _thiz: *mut c_void,
    native_ptr: i64,
    st_matrix_arr: *mut c_void,
    video_w: i32,
    video_h: i32,
    color_standard: i32,
    color_range: i32,
) {
    unsafe {
        vibe_android_gl_jni_on_oes_frame_available(
            env,
            native_ptr,
            st_matrix_arr,
            video_w,
            video_h,
            color_standard,
            color_range,
        )
    }
}

#[no_mangle]
pub extern "system" fn Java_com_carriez_flutter_1hbb_VibeAndroidGlNative_nativeRenderMailboxFrame(
    _env: *mut c_void,
    _thiz: *mut c_void,
    native_ptr: i64,
) {
    unsafe { vibe_android_gl_jni_render_mailbox_frame(native_ptr) }
}

#[no_mangle]
pub extern "system" fn Java_com_carriez_flutter_1hbb_VibeAndroidGlNative_nativeDestroyCanvas(
    _env: *mut c_void,
    _thiz: *mut c_void,
    handle_id: i64,
    native_ptr: i64,
) {
    unsafe { vibe_android_gl_jni_destroy_canvas(handle_id, native_ptr) }
}

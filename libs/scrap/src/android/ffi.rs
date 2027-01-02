use base::message_proto::{KeyEvent, MultiClipboards};
use jni::errors::{Error as JniError, Result as JniResult};
use jni::objects::{GlobalRef, JByteBuffer, JClass, JObject, JString, JValue};
use jni::sys::jboolean;
use jni::{JNIEnv, JavaVM};
use lazy_static::lazy_static;
use serde::Deserialize;
use std::ops::Not;
use std::os::raw::c_void;
use std::sync::{Mutex, RwLock};
use std::time::{Duration, Instant};

lazy_static! {
    static ref JVM: RwLock<Option<JavaVM>> = RwLock::new(None);
    static ref MAIN_SERVICE_CTX: RwLock<Option<GlobalRef>> = RwLock::new(None); // MainService -> video service / audio service / info
    static ref APPLICATION_CONTEXT: RwLock<Option<GlobalRef>> = RwLock::new(None);
    static ref DECODER_BRIDGE_CLASS: RwLock<Option<GlobalRef>> = RwLock::new(None);
    static ref VIDEO_RAW: Mutex<FrameRaw> = Mutex::new(FrameRaw::new("video", MAX_VIDEO_FRAME_TIMEOUT));
    static ref AUDIO_RAW: Mutex<FrameRaw> = Mutex::new(FrameRaw::new("audio", MAX_AUDIO_FRAME_TIMEOUT));
    static ref NDK_CONTEXT_INITED: Mutex<bool> = Default::default();
    static ref MEDIA_CODEC_INFOS: RwLock<Option<MediaCodecInfos>> = RwLock::new(None);
    static ref CLIPBOARDS_HOST: Mutex<Option<MultiClipboards>> = Mutex::new(None);
    static ref CLIPBOARDS_CLIENT: Mutex<Option<MultiClipboards>> = Mutex::new(None);
}

const MAX_VIDEO_FRAME_TIMEOUT: Duration = Duration::from_millis(100);
const MAX_AUDIO_FRAME_TIMEOUT: Duration = Duration::from_millis(1000);

struct FrameRaw {
    name: &'static str,
    data: Vec<u8>,
    ready: bool,
    last_update: Instant,
    timeout: Duration,
    enable: bool,
}

impl FrameRaw {
    fn new(name: &'static str, timeout: Duration) -> Self {
        FrameRaw {
            name,
            data: Vec::new(),
            ready: false,
            last_update: Instant::now(),
            timeout,
            enable: false,
        }
    }

    fn set_enable(&mut self, value: bool) {
        self.enable = value;
        self.ready = false;
        self.data = Vec::new();
    }

    fn update(&mut self, data: *mut u8, len: usize) {
        if self.enable.not() || data.is_null() || len == 0 {
            return;
        }
        let src = unsafe { std::slice::from_raw_parts(data, len) };
        self.data.clear();
        self.data.extend_from_slice(src);
        self.ready = true;
        self.last_update = Instant::now();
    }

    fn take(&mut self, dst: &mut Vec<u8>, last: &mut Vec<u8>) -> Option<()> {
        if self.enable.not() || !self.ready {
            return None;
        }
        if self.last_update.elapsed() > self.timeout {
            log::trace!("Failed to take {} raw,timeout!", self.name);
            return None;
        }
        self.ready = false;
        // Never true: `last` starts empty and only `would_block_if_equal` fills it. Left off on
        // purpose: Android sends a frame only when the screen recomposes, so repeats are rare.
        if last.len() == self.data.len() && crate::would_block_if_equal(last, &self.data).is_err()
        {
            return None;
        }
        std::mem::swap(dst, &mut self.data);
        Some(())
    }
}

pub fn get_video_raw(dst: &mut Vec<u8>, last: &mut Vec<u8>) -> Option<()> {
    VIDEO_RAW.lock().ok()?.take(dst, last)
}

pub fn get_audio_raw(dst: &mut Vec<u8>, last: &mut Vec<u8>) -> Option<()> {
    AUDIO_RAW.lock().ok()?.take(dst, last)
}

pub fn get_clipboards(client: bool) -> Option<MultiClipboards> {
    if client {
        CLIPBOARDS_CLIENT.lock().ok()?.take()
    } else {
        CLIPBOARDS_HOST.lock().ok()?.take()
    }
}

#[no_mangle]
pub extern "system" fn Java_ffi_FFI_onVideoFrameUpdate(
    env: JNIEnv,
    _class: JClass,
    buffer: JObject,
) {
    let jb = JByteBuffer::from(buffer);
    if let Ok(data) = env.get_direct_buffer_address(&jb) {
        if let Ok(len) = env.get_direct_buffer_capacity(&jb) {
            if let Ok(mut guard) = VIDEO_RAW.lock() {
                guard.update(data, len);
            }
        }
    }
}

#[no_mangle]
pub extern "system" fn Java_ffi_FFI_onAudioFrameUpdate(
    env: JNIEnv,
    _class: JClass,
    buffer: JObject,
) {
    let jb = JByteBuffer::from(buffer);
    if let Ok(data) = env.get_direct_buffer_address(&jb) {
        if let Ok(len) = env.get_direct_buffer_capacity(&jb) {
            if let Ok(mut guard) = AUDIO_RAW.lock() {
                guard.update(data, len);
            }
        }
    }
}

#[no_mangle]
pub extern "system" fn Java_ffi_FFI_onClipboardTextUpdate(
    mut env: JNIEnv,
    _class: JClass,
    is_client: jboolean,
    text: JString,
) {
    if let Ok(jstr) = env.get_string(&text) {
        let value: String = jstr.into();
        let clips = crate::android_wire::build_text_multi_clipboards(value);
        if is_client != 0 {
            if let Ok(mut guard) = CLIPBOARDS_CLIENT.lock() {
                *guard = Some(clips);
            }
        } else if let Ok(mut guard) = CLIPBOARDS_HOST.lock() {
            *guard = Some(clips);
        }
    }
}

#[no_mangle]
pub extern "system" fn Java_ffi_FFI_setFrameRawEnable(
    mut env: JNIEnv,
    _class: JClass,
    name: JString,
    value: jboolean,
) {
    if let Ok(name) = env.get_string(&name) {
        let name: String = name.into();
        let value = value != 0;
        if name.eq("video") {
            if let Ok(mut guard) = VIDEO_RAW.lock() {
                guard.set_enable(value);
            }
        } else if name.eq("audio") {
            if let Ok(mut guard) = AUDIO_RAW.lock() {
                guard.set_enable(value);
            }
        }
    }
}

#[no_mangle]
pub extern "system" fn Java_ffi_FFI_init(env: JNIEnv, _class: JClass, ctx: JObject) {
    log::debug!("MainService init from java");
    if let Ok(jvm) = env.get_java_vm() {
        if let Ok(mut jvm_lock) = JVM.write() {
            if jvm_lock.is_none() {
                *jvm_lock = Some(jvm);
            }
        }
        if let Ok(context) = env.new_global_ref(ctx) {
            if let Ok(mut service_lock) = MAIN_SERVICE_CTX.write() {
                *service_lock = Some(context);
            }
        }
    }
}

#[derive(Debug, Deserialize, Clone)]
pub struct MediaCodecInfo {
    pub name: String,
    pub is_encoder: bool,
    #[serde(default)]
    pub hw: Option<bool>, // api 29+
    pub mime_type: String,
    pub surface: bool,
    pub nv12: bool,
    #[serde(default)]
    pub low_latency: Option<bool>, // api 30+, decoder
    #[serde(default)]
    pub adaptive_playback: Option<bool>, // decoder FEATURE_AdaptivePlayback
    pub min_bitrate: u32,
    pub max_bitrate: u32,
    pub min_width: usize,
    pub max_width: usize,
    pub min_height: usize,
    pub max_height: usize,
}

#[derive(Debug, Deserialize, Clone)]
pub struct MediaCodecInfos {
    pub version: usize,
    pub w: usize, // aligned
    pub h: usize, // aligned
    pub codecs: Vec<MediaCodecInfo>,
}

#[no_mangle]
pub extern "system" fn Java_ffi_FFI_setCodecInfo(mut env: JNIEnv, _class: JClass, info: JString) {
    if let Ok(info) = env.get_string(&info) {
        let info: String = info.into();
        if let Ok(infos) = serde_json::from_str::<MediaCodecInfos>(&info) {
            if let Ok(mut guard) = MEDIA_CODEC_INFOS.write() {
                *guard = Some(infos);
            }
        }
    }
}

pub fn get_codec_info() -> Option<MediaCodecInfos> {
    MEDIA_CODEC_INFOS.read().ok()?.as_ref().cloned()
}

pub fn clear_codec_info() {
    if let Ok(mut guard) = MEDIA_CODEC_INFOS.write() {
        *guard = None;
    }
}

pub fn call_main_service_pointer_input(kind: &str, mask: i32, x: i32, y: i32) -> JniResult<()> {
    let jvm_guard = JVM.read().map_err(|_| JniError::ThrowFailed(-1))?;
    let ctx_guard = MAIN_SERVICE_CTX
        .read()
        .map_err(|_| JniError::ThrowFailed(-1))?;
    if let (Some(jvm), Some(ctx)) = (jvm_guard.as_ref(), ctx_guard.as_ref()) {
        let mut env = jvm.attach_current_thread_as_daemon()?;
        let kind = if kind == "touch" { 0 } else { 1 };
        env.call_method(
            ctx,
            "rustPointerInput",
            "(IIII)V",
            &[
                JValue::Int(kind),
                JValue::Int(mask),
                JValue::Int(x),
                JValue::Int(y),
            ],
        )?;
        Ok(())
    } else {
        Err(JniError::ThrowFailed(-1))
    }
}

pub fn call_main_service_key_event(event: &KeyEvent) -> JniResult<()> {
    let scalars = crate::android_wire::unpack_key_event_scalars(event);
    let jvm_guard = JVM.read().map_err(|_| JniError::ThrowFailed(-1))?;
    let ctx_guard = MAIN_SERVICE_CTX
        .read()
        .map_err(|_| JniError::ThrowFailed(-1))?;
    if let (Some(jvm), Some(ctx)) = (jvm_guard.as_ref(), ctx_guard.as_ref()) {
        let mut env = jvm.attach_current_thread_as_daemon()?;
        let result = env.with_local_frame(4, |env| -> JniResult<()> {
            let seq = env.new_string(&scalars.seq)?;
            env.call_method(
                ctx,
                "rustKeyEventInput",
                "(ZZIIIILjava/lang/String;)V",
                &[
                    JValue::Bool(jboolean::from(scalars.down)),
                    JValue::Bool(jboolean::from(scalars.press)),
                    JValue::Int(scalars.mode),
                    JValue::Int(scalars.union_kind),
                    JValue::Int(scalars.code),
                    JValue::Int(scalars.modifiers_mask),
                    JValue::Object(&JObject::from(seq)),
                ],
            )?;
            Ok(())
        });
        if result.is_err() && env.exception_check().unwrap_or(false) {
            let _ = env.exception_clear();
        }
        result
    } else {
        Err(JniError::ThrowFailed(-1))
    }
}

pub fn call_host_update_clipboard_text(text: &str) -> JniResult<()> {
    let jvm_guard = JVM.read().map_err(|_| JniError::ThrowFailed(-1))?;
    let ctx_guard = MAIN_SERVICE_CTX
        .read()
        .map_err(|_| JniError::ThrowFailed(-1))?;
    if let (Some(jvm), Some(ctx)) = (jvm_guard.as_ref(), ctx_guard.as_ref()) {
        let mut env = jvm.attach_current_thread_as_daemon()?;
        let result = env.with_local_frame(4, |env| -> JniResult<()> {
            let jtext = env.new_string(text)?;
            env.call_method(
                ctx,
                "rustUpdateClipboardText",
                "(Ljava/lang/String;)V",
                &[JValue::Object(&JObject::from(jtext))],
            )?;
            Ok(())
        });
        if result.is_err() && env.exception_check().unwrap_or(false) {
            let _ = env.exception_clear();
        }
        result
    } else {
        Err(JniError::ThrowFailed(-1))
    }
}

pub fn call_main_service_get_by_name(name: &str) -> JniResult<String> {
    let jvm_guard = JVM.read().map_err(|_| JniError::ThrowFailed(-1))?;
    let ctx_guard = MAIN_SERVICE_CTX
        .read()
        .map_err(|_| JniError::ThrowFailed(-1))?;
    if let (Some(jvm), Some(ctx)) = (jvm_guard.as_ref(), ctx_guard.as_ref()) {
        let mut env = jvm.attach_current_thread_as_daemon()?;
        let res = env.with_local_frame(10, |env| -> JniResult<String> {
            let name = env.new_string(name)?;
            let res = env
                .call_method(
                    ctx,
                    "rustGetByName",
                    "(Ljava/lang/String;)Ljava/lang/String;",
                    &[JValue::Object(&JObject::from(name))],
                )?
                .l()?;
            let res = JString::from(res);
            let res = env.get_string(&res)?;
            let res = res.to_string_lossy().to_string();
            Ok(res)
        })?;
        Ok(res)
    } else {
        Err(JniError::ThrowFailed(-1))
    }
}

pub fn call_main_service_set_by_name(
    name: &str,
    arg1: Option<&str>,
    arg2: Option<&str>,
) -> JniResult<()> {
    let jvm_guard = JVM.read().map_err(|_| JniError::ThrowFailed(-1))?;
    let ctx_guard = MAIN_SERVICE_CTX
        .read()
        .map_err(|_| JniError::ThrowFailed(-1))?;
    if let (Some(jvm), Some(ctx)) = (jvm_guard.as_ref(), ctx_guard.as_ref()) {
        let mut env = jvm.attach_current_thread_as_daemon()?;
        env.with_local_frame(10, |env| -> JniResult<()> {
            let name = env.new_string(name)?;
            let arg1 = env.new_string(arg1.unwrap_or(""))?;
            let arg2 = env.new_string(arg2.unwrap_or(""))?;

            env.call_method(
                ctx,
                "rustSetByName",
                "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;)V",
                &[
                    JValue::Object(&JObject::from(name)),
                    JValue::Object(&JObject::from(arg1)),
                    JValue::Object(&JObject::from(arg2)),
                ],
            )?;
            Ok(())
        })?;
        Ok(())
    } else {
        Err(JniError::ThrowFailed(-1))
    }
}

// Initialize process-wide ndk_context strictly once using the Application GlobalRef
// in `Java_ffi_FFI_onAppStart`. Never initialize with NULL in JNI_OnLoad and never
// overwrite/release from Service lifecycles, preventing cross-thread races in cpal/oboe.
fn init_ndk_context_once(java_vm: *mut c_void, context_jobject: *mut c_void) {
    let Ok(mut lock) = NDK_CONTEXT_INITED.lock() else {
        return;
    };
    if *lock {
        return;
    }
    unsafe {
        ndk_context::initialize_android_context(java_vm, context_jobject);
        #[cfg(feature = "hwcodec")]
        hwcodec::android::ffmpeg_set_java_vm(java_vm);
    }
    *lock = true;
}

fn try_init_rustls_platform_verifier(env: &mut JNIEnv, context_jobject: *mut c_void) {
    use hbb_common::config::ANDROID_RUSTLS_PLATFORM_VERIFIER_INITIALIZED as INITIALIZED;
    use std::sync::atomic::Ordering;
    let initialized = INITIALIZED.load(Ordering::Relaxed);
    if !initialized {
        let ctx_for_rustls = unsafe { JObject::from_raw(context_jobject as jni::sys::jobject) };
        if let Err(e) =
            hbb_common::rustls_platform_verifier::android::init_hosted(env, ctx_for_rustls)
        {
            log::error!("Failed to initialize rustls-platform-verifier: {:?}", e);
        } else {
            INITIALIZED.store(true, Ordering::Relaxed);
            log::info!("rustls-platform-verifier initialized successfully");
        }
    }
}

#[no_mangle]
pub extern "C" fn JNI_OnLoad(_vm: jni::JavaVM, _res: *mut std::os::raw::c_void) -> jni::sys::jint {
    // Intentionally do NOT call ndk_context::initialize_android_context here (`_res` is NULL).
    // `Java_ffi_FFI_onAppStart` performs the one-shot initialization with ApplicationContext.
    jni::JNIVersion::V6.into()
}

#[no_mangle]
pub extern "system" fn Java_ffi_FFI_onAppStart(mut env: JNIEnv, _class: JClass, ctx: JObject) {
    if ctx.is_null() {
        log::error!("application context is null");
        return;
    }
    if APPLICATION_CONTEXT
        .read()
        .map(|g| g.is_some())
        .unwrap_or(false)
    {
        log::info!("application context already initialized");
        return;
    }
    if let Ok(jvm) = env.get_java_vm() {
        if let Ok(context) = env.new_global_ref(ctx) {
            let java_vm = jvm.get_java_vm_pointer() as *mut c_void;
            let context_jobject = context.as_obj().as_raw() as *mut c_void;
            if let Ok(mut app_ctx) = APPLICATION_CONTEXT.write() {
                *app_ctx = Some(context);
            }
            if let Ok(mut jvm_lock) = JVM.write() {
                *jvm_lock = Some(jvm);
            }
            if let Ok(cls) = env.find_class("com/carriez/flutter_hbb/VibeAndroidHardwareDecoderBridge")
            {
                if let Ok(global_cls) = env.new_global_ref(cls) {
                    if let Ok(mut lock) = DECODER_BRIDGE_CLASS.write() {
                        *lock = Some(global_cls);
                    }
                }
            } else if env.exception_check().unwrap_or(false) {
                let _ = env.exception_clear();
            }
            init_ndk_context_once(java_vm, context_jobject);
            if let Err(error) = base::fs::android::initialize(call_document_storage) {
                log::error!("Unable to initialize document storage: {}", error);
            }
            try_init_rustls_platform_verifier(&mut env, context_jobject);
        }
    }
}

fn call_document_storage(request: &str) -> hbb_common::ResultType<String> {
    use hbb_common::anyhow::anyhow;

    const LOCAL_REFS: i32 = 4;
    let context = APPLICATION_CONTEXT
        .read()
        .map_err(|_| anyhow!("Android application context lock poisoned"))?
        .clone()
        .ok_or(anyhow!("Android application context is unavailable"))?;
    let jvm = JVM
        .read()
        .map_err(|_| anyhow!("Android VM lock poisoned"))?;
    let jvm = jvm.as_ref().ok_or(anyhow!("Android VM is unavailable"))?;
    let mut env = jvm.attach_current_thread_as_daemon()?;
    let result = env.with_local_frame(LOCAL_REFS, |env| -> JniResult<String> {
        let request = env.new_string(request)?;
        let value = env
            .call_method(
                &context,
                "rustDocumentStorage",
                "(Ljava/lang/String;)Ljava/lang/String;",
                &[JValue::Object(&JObject::from(request))],
            )?
            .l()?;
        let value = JString::from(value);
        let value = env.get_string(&value)?;
        Ok(value.into())
    });
    if result.is_err() && env.exception_check()? {
        env.exception_clear()?;
    }
    Ok(result?)
}

/// Runs `f` with an attached JNI environment and the cached `GlobalRef` to
/// `com.carriez.flutter_hbb.VibeAndroidHardwareDecoderBridge` (resolved on the
/// app ClassLoader during `onAppStart`).
pub fn with_decoder_bridge_env<R, F>(f: F) -> JniResult<R>
where
    F: FnOnce(&mut JNIEnv, &JClass) -> JniResult<R>,
{
    let bridge_cls = DECODER_BRIDGE_CLASS
        .read()
        .map_err(|_| JniError::ThrowFailed(-1))?
        .clone()
        .ok_or(JniError::ThrowFailed(-1))?;
    let jvm_guard = JVM.read().map_err(|_| JniError::ThrowFailed(-1))?;
    let jvm = jvm_guard.as_ref().ok_or(JniError::ThrowFailed(-1))?;
    let mut env = jvm.attach_current_thread_as_daemon()?;
    let cls_ref: &JClass = bridge_cls.as_obj().into();
    let res = f(&mut env, cls_ref);
    if res.is_err() && env.exception_check().unwrap_or(false) {
        let _ = env.exception_clear();
    }
    res
}

#include "android_yuv_mailbox.hpp"

#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>

#ifdef __ANDROID__

#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES3/gl3.h>
#include <GLES2/gl2ext.h>
#include <android/log.h>
#include <android/native_window_jni.h>
#include <jni.h>

#define VR_GL_TAG "VibeAndroidGlCanvas"
#define VR_GL_LOGI(...) __android_log_print(ANDROID_LOG_INFO, VR_GL_TAG, __VA_ARGS__)
#define VR_GL_LOGW(...) __android_log_print(ANDROID_LOG_WARN, VR_GL_TAG, __VA_ARGS__)
#define VR_GL_LOGE(...) __android_log_print(ANDROID_LOG_ERROR, VR_GL_TAG, __VA_ARGS__)

#ifndef EGL_GL_COLORSPACE_KHR
#define EGL_GL_COLORSPACE_KHR 0x309D
#endif
#ifndef EGL_GL_COLORSPACE_DISPLAY_P3_PASSTHROUGH_EXT
#define EGL_GL_COLORSPACE_DISPLAY_P3_PASSTHROUGH_EXT 0x3490
#endif

namespace {

constexpr uint32_t kFlagOneToOne  = 1u << 0;
constexpr uint32_t kFlagBicubic   = 1u << 1;
constexpr uint32_t kFlagFullRange = 1u << 2;

// Full-screen triangle vertex shader (1:1 match with VibeIosMetalCanvasShaders.metal).
// NDC (-1,-1) maps to bottom-left uv=(0,1); (-1,+1) maps to top-left uv=(0,0).
constexpr const char* kVertexShaderSrc = R"(#version 300 es
precision highp float;
out vec2 vUv;
void main() {
    vec2 positions[3] = vec2[3](
        vec2(-1.0, -1.0),
        vec2( 3.0, -1.0),
        vec2(-1.0,  3.0)
    );
    vec2 uvs[3] = vec2[3](
        vec2(0.0,  1.0),
        vec2(2.0,  1.0),
        vec2(0.0, -1.0)
    );
    gl_Position = vec4(positions[gl_VertexID], 0.0, 1.0);
    vUv = uvs[gl_VertexID];
}
)";

// Common post-processing functions matching VibeIosMetalCanvasShaders.metal 1:1.
constexpr const char* kFragmentCommonHelpers = R"(
vec3 srgbToLinear(vec3 c) {
    c = clamp(c, 0.0, 1.0);
    vec3 lo = c / 12.92;
    vec3 hi = pow((c + 0.055) / 1.055, vec3(2.4));
    return mix(hi, lo, lessThanEqual(c, vec3(0.04045)));
}

vec3 linearToSrgb(vec3 c) {
    c = clamp(c, 0.0, 1.0);
    vec3 lo = c * 12.92;
    vec3 hi = 1.055 * pow(c, vec3(1.0 / 2.4)) - 0.055;
    return mix(hi, lo, lessThanEqual(c, vec3(0.0031308)));
}

// gamutMode:
//   0: Direct passthrough (Display P3 -> P3 or sRGB -> sRGB)
//   1: sRGB / ITU-R BT.709 (D65) -> Display P3 (D65)
//   2: ITU-R BT.2020 (D65) -> Display P3 (D65)
//   3: ITU-R BT.2020 (D65) -> sRGB / BT.709 (D65)
vec3 convertGamut(vec3 rgb, uint gamutMode) {
    if (gamutMode == 0u) {
        return clamp(rgb, 0.0, 1.0);
    }
    vec3 lin = srgbToLinear(rgb);
    vec3 outLin;
    if (gamutMode == 2u) {
        outLin = vec3(
            dot(vec3( 1.3435783, -0.2821797, -0.0613986), lin),
            dot(vec3(-0.0652975,  1.0757879, -0.0104905), lin),
            dot(vec3( 0.0028218, -0.0195985,  1.0167767), lin)
        );
    } else if (gamutMode == 3u) {
        outLin = vec3(
            dot(vec3( 1.6604910, -0.5876411, -0.0728499), lin),
            dot(vec3(-0.1245505,  1.1328999, -0.0083494), lin),
            dot(vec3(-0.0181508, -0.1005789,  1.1187297), lin)
        );
    } else {
        outLin = vec3(
            dot(vec3(0.8224620, 0.1775380, 0.0000000), lin),
            dot(vec3(0.0331942, 0.9668058, 0.0000000), lin),
            dot(vec3(0.0170826, 0.0723974, 0.9105199), lin)
        );
    }
    return linearToSrgb(outLin);
}

vec3 ycbcrToRgb(float ySample, vec2 uvSample, uint ycbcrMatrix, bool isFullRange) {
    float y;
    float cb;
    float cr;
    if (isFullRange) {
        y  = ySample;
        cb = uvSample.x - (128.0 / 255.0);
        cr = uvSample.y - (128.0 / 255.0);
    } else {
        y  = (ySample    - ( 16.0 / 255.0)) * (255.0 / 219.0);
        cb = (uvSample.x - (128.0 / 255.0)) * (255.0 / 224.0);
        cr = (uvSample.y - (128.0 / 255.0)) * (255.0 / 224.0);
    }
    float r;
    float g;
    float b;
    if (ycbcrMatrix == 1u) {
        // ITU-R BT.601
        r = y + 1.4020000 * cr;
        g = y - 0.3441363 * cb - 0.7141363 * cr;
        b = y + 1.7720000 * cb;
    } else if (ycbcrMatrix == 2u) {
        // ITU-R BT.2020
        r = y + 1.4746000 * cr;
        g = y - 0.1645531 * cb - 0.5713531 * cr;
        b = y + 1.8814000 * cb;
    } else {
        // ITU-R BT.709 (default)
        r = y + 1.5748000 * cr;
        g = y - 0.1873243 * cb - 0.4681243 * cr;
        b = y + 1.8556000 * cb;
    }
    return clamp(vec3(r, g, b), 0.0, 1.0);
}

// 5-tap cross-neighborhood FidelityFX Light CAS in output space.
vec3 applyLightCas(
    vec3 center,
    vec3 top,
    vec3 left,
    vec3 right,
    vec3 bottom,
    float casStrength
) {
    vec3 mn = min(min(min(top, left), min(right, bottom)), center);
    vec3 mx = max(max(max(top, left), max(right, bottom)), center);

    vec3 rcpM = 1.0 / max(mx, vec3(1e-5));
    vec3 amp = clamp(min(mn, 1.0 - mx) * rcpM, 0.0, 1.0);
    amp = sqrt(amp);

    float peak = -clamp(casStrength * 2.0, 0.0, 1.0) * 0.20;
    vec3 w = amp * peak;
    vec3 sharpened = (top * w + left * w + right * w + bottom * w + center) / (1.0 + 4.0 * w);
    return clamp(sharpened, 0.0, 1.0);
}
)";

// Fragment shader 0: Single-track Hardware MediaCodec -> SurfaceTexture -> GL_TEXTURE_EXTERNAL_OES.
constexpr const char* kFragmentOesBody = R"(
in vec2 vUv;
out vec4 fragColor;

uniform samplerExternalOES uOesTex;
uniform mat4  uStMatrix;
uniform vec2  uViewportSize;
uniform vec2  uContentOffset;
uniform vec2  uContentSize;
uniform vec2  uInvContentPx;
uniform vec2  uLumaTexSize;
uniform float uCasStrength;
uniform uint  uFlags;
uniform uint  uGamutMode;
uniform vec3  uLetterboxColor;

vec2 mapOesUv(vec2 topLeftUv) {
    vec2 c = clamp(topLeftUv, 0.0, 1.0);
    return (uStMatrix * vec4(c.x, 1.0 - c.y, 0.0, 1.0)).xy;
}

vec3 sampleCatmullRomOes(vec2 uv, vec2 texSize) {
    vec2 invSize = 1.0 / max(texSize, vec2(1.0));
    vec2 pos = uv * texSize - 0.5;
    vec2 f = fract(pos);
    vec2 tc = floor(pos) + 0.5;

    vec2 f2 = f * f;
    vec2 f3 = f2 * f;

    vec2 w0 = -0.5 * f3 + f2 - 0.5 * f;
    vec2 w1 =  1.5 * f3 - 2.5 * f2 + 1.0;
    vec2 w2 = -1.5 * f3 + 2.0 * f2 + 0.5 * f;
    vec2 w3 =  0.5 * f3 - 0.5 * f2;

    vec2 w12 = w1 + w2;
    vec2 tc0  = (tc - 1.0) * invSize;
    vec2 tc12 = (tc + w2 / max(w12, vec2(1e-6))) * invSize;
    vec2 tc3  = (tc + 2.0) * invSize;

    vec3 sum = vec3(0.0);
    sum += texture(uOesTex, mapOesUv(vec2(tc0.x,  tc0.y ))).rgb * (w0.x  * w0.y );
    sum += texture(uOesTex, mapOesUv(vec2(tc12.x, tc0.y ))).rgb * (w12.x * w0.y );
    sum += texture(uOesTex, mapOesUv(vec2(tc3.x,  tc0.y ))).rgb * (w3.x  * w0.y );

    sum += texture(uOesTex, mapOesUv(vec2(tc0.x,  tc12.y))).rgb * (w0.x  * w12.y);
    sum += texture(uOesTex, mapOesUv(vec2(tc12.x, tc12.y))).rgb * (w12.x * w12.y);
    sum += texture(uOesTex, mapOesUv(vec2(tc3.x,  tc12.y))).rgb * (w3.x  * w12.y);

    sum += texture(uOesTex, mapOesUv(vec2(tc0.x,  tc3.y ))).rgb * (w0.x  * w3.y );
    sum += texture(uOesTex, mapOesUv(vec2(tc12.x, tc3.y ))).rgb * (w12.x * w3.y );
    sum += texture(uOesTex, mapOesUv(vec2(tc3.x,  tc3.y ))).rgb * (w3.x  * w3.y );

    return clamp(sum, 0.0, 1.0);
}

vec3 sampleOesBilinearOut(vec2 uv) {
    vec3 rgb = texture(uOesTex, mapOesUv(uv)).rgb;
    return convertGamut(rgb, uGamutMode);
}

void main() {
    vec2 viewPos = vUv * uViewportSize;
    vec2 srcUV = (viewPos - uContentOffset) / uContentSize;
    if (srcUV.x < 0.0 || srcUV.x > 1.0 || srcUV.y < 0.0 || srcUV.y > 1.0) {
        fragColor = vec4(uLetterboxColor, 1.0);
        return;
    }

    bool isOneToOne = (uFlags & 1u) != 0u;
    bool useBicubic = (uFlags & 2u) != 0u;

    vec3 rgb;
    if (isOneToOne) {
        rgb = texture(uOesTex, mapOesUv(srcUV)).rgb;
    } else if (useBicubic) {
        rgb = sampleCatmullRomOes(srcUV, uLumaTexSize);
    } else {
        rgb = texture(uOesTex, mapOesUv(srcUV)).rgb;
    }

    vec3 colorOut = convertGamut(rgb, uGamutMode);

    if (!isOneToOne && uCasStrength > 0.001) {
        vec2 dx = vec2(uInvContentPx.x, 0.0);
        vec2 dy = vec2(0.0, uInvContentPx.y);
        vec3 top    = sampleOesBilinearOut(srcUV - dy);
        vec3 bottom = sampleOesBilinearOut(srcUV + dy);
        vec3 left   = sampleOesBilinearOut(srcUV - dx);
        vec3 right  = sampleOesBilinearOut(srcUV + dx);
        colorOut = applyLightCas(colorOut, top, left, right, bottom, uCasStrength);
    }

    fragColor = vec4(colorOut, 1.0);
}
)";

// Fragment shader 1: Planar Y/U/V 3x GL_R8 (VP9 I444 & I420 via 3-Slot Mailbox + Dual PBO).
constexpr const char* kFragmentYuvBody = R"(
in vec2 vUv;
out vec4 fragColor;

uniform sampler2D uTexY;
uniform sampler2D uTexU;
uniform sampler2D uTexV;
uniform vec2  uViewportSize;
uniform vec2  uContentOffset;
uniform vec2  uContentSize;
uniform vec2  uInvContentPx;
uniform vec2  uLumaTexSize;
uniform float uCasStrength;
uniform uint  uFlags;
uniform uint  uYcbcrMatrix;
uniform uint  uGamutMode;
uniform vec3  uLetterboxColor;

float sampleCatmullRomLuma(sampler2D tex, vec2 uv, vec2 texSize) {
    vec2 invSize = 1.0 / max(texSize, vec2(1.0));
    vec2 pos = uv * texSize - 0.5;
    vec2 f = fract(pos);
    vec2 tc = floor(pos) + 0.5;

    vec2 f2 = f * f;
    vec2 f3 = f2 * f;

    vec2 w0 = -0.5 * f3 + f2 - 0.5 * f;
    vec2 w1 =  1.5 * f3 - 2.5 * f2 + 1.0;
    vec2 w2 = -1.5 * f3 + 2.0 * f2 + 0.5 * f;
    vec2 w3 =  0.5 * f3 - 0.5 * f2;

    vec2 w12 = w1 + w2;
    vec2 tc0  = (tc - 1.0) * invSize;
    vec2 tc12 = (tc + w2 / max(w12, vec2(1e-6))) * invSize;
    vec2 tc3  = (tc + 2.0) * invSize;

    float sum = 0.0;
    sum += texture(tex, clamp(vec2(tc0.x,  tc0.y ), 0.0, 1.0)).r * (w0.x  * w0.y );
    sum += texture(tex, clamp(vec2(tc12.x, tc0.y ), 0.0, 1.0)).r * (w12.x * w0.y );
    sum += texture(tex, clamp(vec2(tc3.x,  tc0.y ), 0.0, 1.0)).r * (w3.x  * w0.y );

    sum += texture(tex, clamp(vec2(tc0.x,  tc12.y), 0.0, 1.0)).r * (w0.x  * w12.y);
    sum += texture(tex, clamp(vec2(tc12.x, tc12.y), 0.0, 1.0)).r * (w12.x * w12.y);
    sum += texture(tex, clamp(vec2(tc3.x,  tc12.y), 0.0, 1.0)).r * (w3.x  * w12.y);

    sum += texture(tex, clamp(vec2(tc0.x,  tc3.y ), 0.0, 1.0)).r * (w0.x  * w3.y );
    sum += texture(tex, clamp(vec2(tc12.x, tc3.y ), 0.0, 1.0)).r * (w12.x * w3.y );
    sum += texture(tex, clamp(vec2(tc3.x,  tc3.y ), 0.0, 1.0)).r * (w3.x  * w3.y );

    return clamp(sum, 0.0, 1.0);
}

vec3 sampleYuvBilinearOut(vec2 uv, bool isFullRange) {
    vec2 c = clamp(uv, 0.0, 1.0);
    float y = texture(uTexY, c).r;
    float u = texture(uTexU, c).r;
    float v = texture(uTexV, c).r;
    vec3 rgb = ycbcrToRgb(y, vec2(u, v), uYcbcrMatrix, isFullRange);
    return convertGamut(rgb, uGamutMode);
}

void main() {
    vec2 viewPos = vUv * uViewportSize;
    vec2 srcUV = (viewPos - uContentOffset) / uContentSize;
    if (srcUV.x < 0.0 || srcUV.x > 1.0 || srcUV.y < 0.0 || srcUV.y > 1.0) {
        fragColor = vec4(uLetterboxColor, 1.0);
        return;
    }

    bool isOneToOne  = (uFlags & 1u) != 0u;
    bool useBicubic  = (uFlags & 2u) != 0u;
    bool isFullRange = (uFlags & 4u) != 0u;

    float ySample;
    vec2 uvSample = vec2(texture(uTexU, srcUV).r, texture(uTexV, srcUV).r);
    if (isOneToOne) {
        ySample = texture(uTexY, srcUV).r;
    } else if (useBicubic) {
        ySample = sampleCatmullRomLuma(uTexY, srcUV, uLumaTexSize);
    } else {
        ySample = texture(uTexY, srcUV).r;
    }

    vec3 rgb = ycbcrToRgb(ySample, uvSample, uYcbcrMatrix, isFullRange);
    vec3 colorOut = convertGamut(rgb, uGamutMode);

    if (!isOneToOne && uCasStrength > 0.001) {
        vec2 dx = vec2(uInvContentPx.x, 0.0);
        vec2 dy = vec2(0.0, uInvContentPx.y);
        vec3 top    = sampleYuvBilinearOut(srcUV - dy, isFullRange);
        vec3 bottom = sampleYuvBilinearOut(srcUV + dy, isFullRange);
        vec3 left   = sampleYuvBilinearOut(srcUV - dx, isFullRange);
        vec3 right  = sampleYuvBilinearOut(srcUV + dx, isFullRange);
        colorOut = applyLightCas(colorOut, top, left, right, bottom, uCasStrength);
    }

    fragColor = vec4(colorOut, 1.0);
}
)";

bool hasEglExtension(const char* extList, const char* target) {
    if (!extList || !target) return false;
    const size_t targetLen = std::strlen(target);
    const char* p = extList;
    while (*p) {
        while (*p == ' ') ++p;
        const char* start = p;
        while (*p && *p != ' ') ++p;
        const size_t len = static_cast<size_t>(p - start);
        if (len == targetLen && std::memcmp(start, target, targetLen) == 0) {
            return true;
        }
    }
    return false;
}

GLuint compileShader(GLenum type, const char* source) {
    GLuint shader = glCreateShader(type);
    if (!shader) return 0;
    glShaderSource(shader, 1, &source, nullptr);
    glCompileShader(shader);
    GLint ok = GL_FALSE;
    glGetShaderiv(shader, GL_COMPILE_STATUS, &ok);
    if (ok != GL_TRUE) {
        char logBuf[512] = {};
        glGetShaderInfoLog(shader, sizeof(logBuf), nullptr, logBuf);
        VR_GL_LOGE("Shader compile failed (type=0x%x): %s", type, logBuf);
        glDeleteShader(shader);
        return 0;
    }
    return shader;
}

GLuint linkProgram(GLuint vert, GLuint frag) {
    GLuint prog = glCreateProgram();
    if (!prog) return 0;
    glAttachShader(prog, vert);
    glAttachShader(prog, frag);
    glLinkProgram(prog);
    GLint ok = GL_FALSE;
    glGetProgramiv(prog, GL_LINK_STATUS, &ok);
    if (ok != GL_TRUE) {
        char logBuf[512] = {};
        glGetProgramInfoLog(prog, sizeof(logBuf), nullptr, logBuf);
        VR_GL_LOGE("Program link failed: %s", logBuf);
        glDeleteProgram(prog);
        return 0;
    }
    return prog;
}

enum class SourceMode : uint8_t {
    None = 0,
    Oes = 1,
    PlanarYuv = 2,
};

struct OesProgramLocations {
    GLuint program = 0;
    GLint uOesTex = -1;
    GLint uStMatrix = -1;
    GLint uViewportSize = -1;
    GLint uContentOffset = -1;
    GLint uContentSize = -1;
    GLint uInvContentPx = -1;
    GLint uLumaTexSize = -1;
    GLint uCasStrength = -1;
    GLint uFlags = -1;
    GLint uGamutMode = -1;
    GLint uLetterboxColor = -1;
};

struct YuvProgramLocations {
    GLuint program = 0;
    GLint uTexY = -1;
    GLint uTexU = -1;
    GLint uTexV = -1;
    GLint uViewportSize = -1;
    GLint uContentOffset = -1;
    GLint uContentSize = -1;
    GLint uInvContentPx = -1;
    GLint uLumaTexSize = -1;
    GLint uCasStrength = -1;
    GLint uFlags = -1;
    GLint uYcbcrMatrix = -1;
    GLint uGamutMode = -1;
    GLint uLetterboxColor = -1;
};

class VibeAndroidGlCanvas {
public:
    explicit VibeAndroidGlCanvas(uint64_t handleId) : handle_id_(handleId) {}

    ~VibeAndroidGlCanvas() {
        destroyGlResources();
        releaseCallbackRef();
    }

    uint64_t handleId() const { return handle_id_; }

    // Must run strictly on the dedicated GL HandlerThread.
    bool initGl(JNIEnv* env, jobject callbackObj) {
        if (env && callbackObj) {
            if (env->GetJavaVM(&jvm_) == JNI_OK) {
                callback_ref_ = env->NewGlobalRef(callbackObj);
                jclass cls = env->GetObjectClass(callbackObj);
                if (cls) {
                    on_mailbox_ready_mid_ =
                        env->GetMethodID(cls, "onNativeMailboxFrameReady", "()V");
                    if (env->ExceptionCheck()) {
                        env->ExceptionClear();
                    }
                    if (!on_mailbox_ready_mid_) {
                        VR_GL_LOGE("Failed to resolve VibeAndroidVideoCanvasManager.onNativeMailboxFrameReady()V");
                    }
                    env->DeleteLocalRef(cls);
                }
            }
        }

        egl_display_ = eglGetDisplay(EGL_DEFAULT_DISPLAY);
        if (egl_display_ == EGL_NO_DISPLAY) {
            VR_GL_LOGE("eglGetDisplay failed");
            return false;
        }
        EGLint major = 0, minor = 0;
        if (!eglInitialize(egl_display_, &major, &minor)) {
            VR_GL_LOGE("eglInitialize failed: 0x%x", eglGetError());
            egl_display_ = EGL_NO_DISPLAY;
            return false;
        }

        const char* exts = eglQueryString(egl_display_, EGL_EXTENSIONS);
        supports_p3_passthrough_ =
            hasEglExtension(exts, "EGL_KHR_gl_colorspace") &&
            hasEglExtension(exts, "EGL_EXT_gl_colorspace_display_p3_passthrough");

        const EGLint configAttribs[] = {
            EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
            EGL_SURFACE_TYPE, EGL_WINDOW_BIT | EGL_PBUFFER_BIT,
            EGL_RED_SIZE, 8,
            EGL_GREEN_SIZE, 8,
            EGL_BLUE_SIZE, 8,
            EGL_ALPHA_SIZE, 8,
            EGL_NONE,
        };
        EGLint numConfigs = 0;
        if (!eglChooseConfig(egl_display_, configAttribs, &egl_config_, 1, &numConfigs) ||
            numConfigs < 1) {
            VR_GL_LOGE("eglChooseConfig GLES3 failed: 0x%x", eglGetError());
            destroyGlResources();
            return false;
        }

        const EGLint ctxAttribs[] = {
            EGL_CONTEXT_CLIENT_VERSION, 3,
            EGL_NONE,
        };
        egl_context_ = eglCreateContext(egl_display_, egl_config_, EGL_NO_CONTEXT, ctxAttribs);
        if (egl_context_ == EGL_NO_CONTEXT) {
            VR_GL_LOGE("eglCreateContext GLES3 failed: 0x%x", eglGetError());
            destroyGlResources();
            return false;
        }

        const EGLint pbufAttribs[] = {
            EGL_WIDTH, 1,
            EGL_HEIGHT, 1,
            EGL_NONE,
        };
        pbuffer_surface_ = eglCreatePbufferSurface(egl_display_, egl_config_, pbufAttribs);
        if (pbuffer_surface_ == EGL_NO_SURFACE) {
            VR_GL_LOGE("eglCreatePbufferSurface failed: 0x%x", eglGetError());
            destroyGlResources();
            return false;
        }

        if (!eglMakeCurrent(egl_display_, pbuffer_surface_, pbuffer_surface_, egl_context_)) {
            VR_GL_LOGE("eglMakeCurrent(pbuffer) failed: 0x%x", eglGetError());
            destroyGlResources();
            return false;
        }

        if (!initShadersAndBuffers()) {
            destroyGlResources();
            return false;
        }

        VR_GL_LOGI(
            "Initialized GLES 3.0 canvas handle=%llu p3_passthrough=%d oesTex=%u",
            static_cast<unsigned long long>(handle_id_),
            supports_p3_passthrough_ ? 1 : 0,
            oes_tex_
        );
        return true;
    }

    GLuint oesTextureId() const { return oes_tex_; }

    // Must run strictly on the dedicated GL HandlerThread.
    bool attachSurface(JNIEnv* env, jobject jSurface, int width, int height, bool wideColorGamut) {
        detachSurface();
        if (!env || !jSurface || egl_display_ == EGL_NO_DISPLAY || egl_context_ == EGL_NO_CONTEXT) {
            return false;
        }
        ANativeWindow* window = ANativeWindow_fromSurface(env, jSurface);
        if (!window) {
            VR_GL_LOGE("ANativeWindow_fromSurface returned null");
            return false;
        }

        EGLSurface surface = EGL_NO_SURFACE;
        surface_is_display_p3_ = false;
        if (wideColorGamut && supports_p3_passthrough_) {
            const EGLint p3Attribs[] = {
                EGL_GL_COLORSPACE_KHR, EGL_GL_COLORSPACE_DISPLAY_P3_PASSTHROUGH_EXT,
                EGL_NONE,
            };
            surface = eglCreateWindowSurface(egl_display_, egl_config_, window, p3Attribs);
            if (surface != EGL_NO_SURFACE) {
                surface_is_display_p3_ = true;
            } else {
                VR_GL_LOGW("Display P3 EGLSurface unavailable (0x%x), falling back to sRGB", eglGetError());
            }
        }
        if (surface == EGL_NO_SURFACE) {
            surface = eglCreateWindowSurface(egl_display_, egl_config_, window, nullptr);
        }
        if (surface == EGL_NO_SURFACE) {
            VR_GL_LOGE("eglCreateWindowSurface failed: 0x%x", eglGetError());
            ANativeWindow_release(window);
            return false;
        }

        native_window_ = window;
        window_surface_ = surface;
        surface_width_ = std::max(width, 1);
        surface_height_ = std::max(height, 1);

        if (!eglMakeCurrent(egl_display_, window_surface_, window_surface_, egl_context_)) {
            VR_GL_LOGE("eglMakeCurrent(window) failed: 0x%x", eglGetError());
            detachSurface();
            return false;
        }
        // Disable swap interval blocking if EGL supports 0/1; use 1 for tear-free vsync.
        eglSwapInterval(egl_display_, 1);

        // Immediately redraw latest cached frame (if any) so surface attach has zero flash.
        redrawActiveSource();
        return true;
    }

    // Must run strictly on the dedicated GL HandlerThread.
    void resizeSurface(int width, int height) {
        surface_width_ = std::max(width, 1);
        surface_height_ = std::max(height, 1);
        if (window_surface_ != EGL_NO_SURFACE) {
            redrawActiveSource();
        }
    }

    // Must run strictly on the dedicated GL HandlerThread (called synchronously
    // from SurfaceHolder.Callback.surfaceDestroyed before ANativeWindow teardown).
    void detachSurface() {
        if (egl_display_ != EGL_NO_DISPLAY && egl_context_ != EGL_NO_CONTEXT) {
            if (window_surface_ != EGL_NO_SURFACE) {
                eglMakeCurrent(egl_display_, window_surface_, window_surface_, egl_context_);
                glFinish();
                if (pbuffer_surface_ != EGL_NO_SURFACE) {
                    eglMakeCurrent(egl_display_, pbuffer_surface_, pbuffer_surface_, egl_context_);
                } else {
                    eglMakeCurrent(egl_display_, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
                }
                eglDestroySurface(egl_display_, window_surface_);
                window_surface_ = EGL_NO_SURFACE;
            }
        }
        if (native_window_) {
            ANativeWindow_release(native_window_);
            native_window_ = nullptr;
        }
        surface_width_ = 0;
        surface_height_ = 0;
        surface_is_display_p3_ = false;
    }

    // Must run strictly on the dedicated GL HandlerThread.
    void updateLayout(
        bool visible,
        float viewportW,
        float viewportH,
        float contentOffsetX,
        float contentOffsetY,
        float contentW,
        float contentH,
        float physicalScale,
        float backingScale
    ) {
        visible_ = visible;
        if (visible) {
            viewport_w_ = viewportW;
            viewport_h_ = viewportH;
            content_offset_x_ = contentOffsetX;
            content_offset_y_ = contentOffsetY;
            content_w_ = contentW;
            content_h_ = contentH;
            physical_scale_ = physicalScale;
            backing_scale_ = std::max(backingScale, 1.0f);
            redrawActiveSource();
        }
    }

    // Must run strictly on the dedicated GL HandlerThread.
    void setShaderOptions(int filterMode, float casStrength) {
        use_bicubic_ = (filterMode != 0);
        cas_strength_ = std::clamp(casStrength, 0.0f, 0.5f);
        redrawActiveSource();
    }

    // Must run strictly on the dedicated GL HandlerThread after SurfaceTexture.updateTexImage().
    void onOesFrameAvailable(
        const float stMatrix[16],
        int videoW,
        int videoH,
        int colorStandard,
        int colorRange
    ) {
        std::memcpy(st_matrix_, stMatrix, sizeof(st_matrix_));
        if (videoW > 0 && videoH > 0) {
            oes_video_w_ = videoW;
            oes_video_h_ = videoH;
        }
        oes_color_standard_ = colorStandard;
        oes_color_range_ = colorRange;
        has_oes_frame_ = true;
        active_source_ = SourceMode::Oes;
        renderOes();
    }

    // Producer side (Rust decode thread, inside last_frame live scope):
    // tightly copies Y/U/V into Triple-Buffered Mailbox Staging.
    bool publishYuvFrame(
        const uint8_t* y_ptr,
        uint32_t y_stride,
        const uint8_t* u_ptr,
        uint32_t u_stride,
        const uint8_t* v_ptr,
        uint32_t v_stride,
        uint32_t width,
        uint32_t height,
        uint32_t chroma_width,
        uint32_t chroma_height,
        uint32_t ycbcr_matrix,
        uint32_t gamut_mode,
        bool full_range,
        bool is_i444
    ) {
        if (destroyed_.load(std::memory_order_acquire)) {
            return false;
        }
        return mailbox_.publish(
            y_ptr, y_stride,
            u_ptr, u_stride,
            v_ptr, v_stride,
            width, height,
            chroma_width, chroma_height,
            ycbcr_matrix, gamut_mode,
            full_range, is_i444
        );
    }

    // Producer side wake-up coalescer: posts single Runnable onto GL HandlerThread.
    bool requestRenderMailbox() {
        if (destroyed_.load(std::memory_order_acquire)) {
            return false;
        }
        if (wake_pending_.exchange(true, std::memory_order_seq_cst)) {
            // GL thread already has a pending wake-up; zero JNI call needed.
            return true;
        }
        std::lock_guard<std::mutex> cbLock(callback_mutex_);
        if (!jvm_ || !callback_ref_ || !on_mailbox_ready_mid_) {
            wake_pending_.store(false, std::memory_order_seq_cst);
            return false;
        }
        JNIEnv* env = nullptr;
        bool attachedHere = false;
        jint status = jvm_->GetEnv(reinterpret_cast<void**>(&env), JNI_VERSION_1_6);
        if (status == JNI_EDETACHED) {
            JavaVMAttachArgs args{JNI_VERSION_1_6, "VibeMailboxWake", nullptr};
            if (jvm_->AttachCurrentThreadAsDaemon(&env, &args) != JNI_OK || !env) {
                wake_pending_.store(false, std::memory_order_seq_cst);
                return false;
            }
            attachedHere = true;
        } else if (status != JNI_OK || !env) {
            wake_pending_.store(false, std::memory_order_seq_cst);
            return false;
        }
        env->CallVoidMethod(callback_ref_, on_mailbox_ready_mid_);
        if (env->ExceptionCheck()) {
            env->ExceptionClear();
        }
        (void)attachedHere; // Daemon thread detaches automatically on thread exit.
        return true;
    }

    // Consumer side (dedicated GL HandlerThread): acquires latest slot from 3-Slot Mailbox,
    // uploads 3x GL_R8 via Dual PBO, and renders via unified GLES 3.0 shader.
    void renderMailboxFrame() {
        // Clear coalescer with seq_cst BEFORE draining so StoreLoad ordering against
        // mailbox_.swap_mutex_ is strictly guaranteed on ARMv8.
        wake_pending_.store(false, std::memory_order_seq_cst);

        const viberemote::VibeAndroidYuvSlot* slot = mailbox_.acquireLatest();
        if (slot) {
            uploadYuvSlotWithDualPbo(*slot);
            active_source_ = SourceMode::PlanarYuv;
        } else {
            slot = mailbox_.currentReaderSlot();
        }
        if (slot && active_source_ == SourceMode::PlanarYuv) {
            renderYuv(*slot);
        }
    }

    // Must run strictly on the dedicated GL HandlerThread.
    void destroy() {
        destroyed_.store(true, std::memory_order_release);
        destroyGlResources();
        releaseCallbackRef();
    }

private:
    bool initShadersAndBuffers() {
        glGenVertexArrays(1, &dummy_vao_);

        // OES external texture for MediaCodec -> SurfaceTexture zero-copy decode.
        glGenTextures(1, &oes_tex_);
        glBindTexture(GL_TEXTURE_EXTERNAL_OES, oes_tex_);
        glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        glBindTexture(GL_TEXTURE_EXTERNAL_OES, 0);

        // 3x GL_R8 textures for planar VP9 I444 / I420.
        GLuint yuvTextures[3] = {0, 0, 0};
        glGenTextures(3, yuvTextures);
        tex_y_ = yuvTextures[0];
        tex_u_ = yuvTextures[1];
        tex_v_ = yuvTextures[2];
        for (GLuint t : yuvTextures) {
            glBindTexture(GL_TEXTURE_2D, t);
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        }
        glBindTexture(GL_TEXTURE_2D, 0);

        // Dual PBOs per plane (6 total) for non-stalling async DMA uploads.
        glGenBuffers(2, pbo_y_);
        glGenBuffers(2, pbo_u_);
        glGenBuffers(2, pbo_v_);

        GLuint vert = compileShader(GL_VERTEX_SHADER, kVertexShaderSrc);
        if (!vert) return false;

        std::string oesFragSrc =
            "#version 300 es\n"
            "#extension GL_OES_EGL_image_external_essl3 : require\n"
            "precision highp float;\n";
        oesFragSrc += kFragmentCommonHelpers;
        oesFragSrc += kFragmentOesBody;

        GLuint oesFrag = compileShader(GL_FRAGMENT_SHADER, oesFragSrc.c_str());
        if (!oesFrag) {
            glDeleteShader(vert);
            return false;
        }
        oes_prog_.program = linkProgram(vert, oesFrag);
        glDeleteShader(oesFrag);
        if (!oes_prog_.program) {
            glDeleteShader(vert);
            return false;
        }

        std::string yuvFragSrc =
            "#version 300 es\n"
            "precision highp float;\n";
        yuvFragSrc += kFragmentCommonHelpers;
        yuvFragSrc += kFragmentYuvBody;

        GLuint yuvFrag = compileShader(GL_FRAGMENT_SHADER, yuvFragSrc.c_str());
        if (!yuvFrag) {
            glDeleteShader(vert);
            return false;
        }
        yuv_prog_.program = linkProgram(vert, yuvFrag);
        glDeleteShader(yuvFrag);
        glDeleteShader(vert);
        if (!yuv_prog_.program) {
            return false;
        }

        // Cache all uniform locations once.
        oes_prog_.uOesTex = glGetUniformLocation(oes_prog_.program, "uOesTex");
        oes_prog_.uStMatrix = glGetUniformLocation(oes_prog_.program, "uStMatrix");
        oes_prog_.uViewportSize = glGetUniformLocation(oes_prog_.program, "uViewportSize");
        oes_prog_.uContentOffset = glGetUniformLocation(oes_prog_.program, "uContentOffset");
        oes_prog_.uContentSize = glGetUniformLocation(oes_prog_.program, "uContentSize");
        oes_prog_.uInvContentPx = glGetUniformLocation(oes_prog_.program, "uInvContentPx");
        oes_prog_.uLumaTexSize = glGetUniformLocation(oes_prog_.program, "uLumaTexSize");
        oes_prog_.uCasStrength = glGetUniformLocation(oes_prog_.program, "uCasStrength");
        oes_prog_.uFlags = glGetUniformLocation(oes_prog_.program, "uFlags");
        oes_prog_.uGamutMode = glGetUniformLocation(oes_prog_.program, "uGamutMode");
        oes_prog_.uLetterboxColor = glGetUniformLocation(oes_prog_.program, "uLetterboxColor");

        yuv_prog_.uTexY = glGetUniformLocation(yuv_prog_.program, "uTexY");
        yuv_prog_.uTexU = glGetUniformLocation(yuv_prog_.program, "uTexU");
        yuv_prog_.uTexV = glGetUniformLocation(yuv_prog_.program, "uTexV");
        yuv_prog_.uViewportSize = glGetUniformLocation(yuv_prog_.program, "uViewportSize");
        yuv_prog_.uContentOffset = glGetUniformLocation(yuv_prog_.program, "uContentOffset");
        yuv_prog_.uContentSize = glGetUniformLocation(yuv_prog_.program, "uContentSize");
        yuv_prog_.uInvContentPx = glGetUniformLocation(yuv_prog_.program, "uInvContentPx");
        yuv_prog_.uLumaTexSize = glGetUniformLocation(yuv_prog_.program, "uLumaTexSize");
        yuv_prog_.uCasStrength = glGetUniformLocation(yuv_prog_.program, "uCasStrength");
        yuv_prog_.uFlags = glGetUniformLocation(yuv_prog_.program, "uFlags");
        yuv_prog_.uYcbcrMatrix = glGetUniformLocation(yuv_prog_.program, "uYcbcrMatrix");
        yuv_prog_.uGamutMode = glGetUniformLocation(yuv_prog_.program, "uGamutMode");
        yuv_prog_.uLetterboxColor = glGetUniformLocation(yuv_prog_.program, "uLetterboxColor");

        return true;
    }

    void uploadPlaneWithPbo(
        GLuint tex,
        GLuint pbo,
        const uint8_t* data,
        uint32_t w,
        uint32_t h,
        uint32_t& allocW,
        uint32_t& allocH
    ) {
        const GLsizeiptr byteSize =
            static_cast<GLsizeiptr>(w) * static_cast<GLsizeiptr>(h);
        glBindTexture(GL_TEXTURE_2D, tex);
        if (allocW != w || allocH != h) {
            glBindBuffer(GL_PIXEL_UNPACK_BUFFER, 0);
            glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
            glTexImage2D(
                GL_TEXTURE_2D,
                0,
                GL_R8,
                static_cast<GLsizei>(w),
                static_cast<GLsizei>(h),
                0,
                GL_RED,
                GL_UNSIGNED_BYTE,
                nullptr
            );
            allocW = w;
            allocH = h;
        }

        glBindBuffer(GL_PIXEL_UNPACK_BUFFER, pbo);
        // Orphan previous buffer storage to avoid GPU pipeline stall.
        glBufferData(GL_PIXEL_UNPACK_BUFFER, byteSize, nullptr, GL_STREAM_DRAW);
        void* mapped = glMapBufferRange(
            GL_PIXEL_UNPACK_BUFFER,
            0,
            byteSize,
            GL_MAP_WRITE_BIT | GL_MAP_INVALIDATE_BUFFER_BIT
        );
        if (mapped) {
            std::memcpy(mapped, data, static_cast<size_t>(byteSize));
            glUnmapBuffer(GL_PIXEL_UNPACK_BUFFER);
        } else {
            glBufferSubData(GL_PIXEL_UNPACK_BUFFER, 0, byteSize, data);
        }
        glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
        glTexSubImage2D(
            GL_TEXTURE_2D,
            0,
            0,
            0,
            static_cast<GLsizei>(w),
            static_cast<GLsizei>(h),
            GL_RED,
            GL_UNSIGNED_BYTE,
            nullptr
        );
        glBindBuffer(GL_PIXEL_UNPACK_BUFFER, 0);
    }

    void uploadYuvSlotWithDualPbo(const viberemote::VibeAndroidYuvSlot& slot) {
        const int idx = pbo_index_;
        uploadPlaneWithPbo(
            tex_y_, pbo_y_[idx], slot.y.data(), slot.width, slot.height,
            tex_luma_w_, tex_luma_h_
        );
        uploadPlaneWithPbo(
            tex_u_, pbo_u_[idx], slot.u.data(), slot.chroma_width, slot.chroma_height,
            tex_u_w_, tex_u_h_
        );
        uploadPlaneWithPbo(
            tex_v_, pbo_v_[idx], slot.v.data(), slot.chroma_width, slot.chroma_height,
            tex_v_w_, tex_v_h_
        );
        glBindTexture(GL_TEXTURE_2D, 0);
        pbo_index_ ^= 1;
    }

    bool canDrawToWindow() const {
        return visible_ &&
            window_surface_ != EGL_NO_SURFACE &&
            surface_width_ >= 1 &&
            surface_height_ >= 1 &&
            viewport_w_ >= 1.0f &&
            viewport_h_ >= 1.0f &&
            content_w_ >= 1.0f &&
            content_h_ >= 1.0f;
    }

    void resolveLetterboxAndGamut(uint32_t sourceGamutMode, uint32_t& outGamutMode, float outBg[3]) const {
        if (surface_is_display_p3_) {
            // #0E1320 pre-converted from sRGB to Display P3 (matches Metal shader).
            outBg[0] = 0.058734f;
            outBg[1] = 0.073925f;
            outBg[2] = 0.121546f;
            outGamutMode = sourceGamutMode;
        } else {
            // #0E1320 in sRGB space.
            outBg[0] = 14.0f / 255.0f;
            outBg[1] = 19.0f / 255.0f;
            outBg[2] = 32.0f / 255.0f;
            // On sRGB displays: passthrough sRGB/709 (0u), or BT.2020 -> sRGB (3u).
            outGamutMode = (sourceGamutMode == 2u) ? 3u : 0u;
        }
    }

    void renderOes() {
        if (!has_oes_frame_ || !canDrawToWindow()) {
            return;
        }
        if (eglGetCurrentSurface(EGL_DRAW) != window_surface_) {
            if (!eglMakeCurrent(egl_display_, window_surface_, window_surface_, egl_context_)) {
                return;
            }
        }

        const bool isOneToOne =
            physical_scale_ >= 0.999f && physical_scale_ <= 1.001f;
        uint32_t flags = 0u;
        if (isOneToOne) flags |= kFlagOneToOne;
        if (use_bicubic_) flags |= kFlagBicubic;

        // Android MediaFormat.COLOR_STANDARD_BT2020 = 6; others default to sRGB/BT.709 (1u).
        const uint32_t srcGamut = (oes_color_standard_ == 6) ? 2u : 1u;
        uint32_t gamutMode = 0u;
        float bg[3] = {};
        resolveLetterboxAndGamut(srcGamut, gamutMode, bg);

        const float contentPxW = std::max(content_w_ * backing_scale_, 1.0f);
        const float contentPxH = std::max(content_h_ * backing_scale_, 1.0f);

        glViewport(0, 0, surface_width_, surface_height_);
        glClearColor(bg[0], bg[1], bg[2], 1.0f);
        glClear(GL_COLOR_BUFFER_BIT);

        glUseProgram(oes_prog_.program);
        glActiveTexture(GL_TEXTURE0);
        glBindTexture(GL_TEXTURE_EXTERNAL_OES, oes_tex_);
        const GLint filter = isOneToOne ? GL_NEAREST : GL_LINEAR;
        if (last_oes_filter_ != filter) {
            glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_MIN_FILTER, filter);
            glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_MAG_FILTER, filter);
            last_oes_filter_ = filter;
        }

        glUniform1i(oes_prog_.uOesTex, 0);
        glUniformMatrix4fv(oes_prog_.uStMatrix, 1, GL_FALSE, st_matrix_);
        glUniform2f(oes_prog_.uViewportSize, viewport_w_, viewport_h_);
        glUniform2f(oes_prog_.uContentOffset, content_offset_x_, content_offset_y_);
        glUniform2f(oes_prog_.uContentSize, content_w_, content_h_);
        glUniform2f(oes_prog_.uInvContentPx, 1.0f / contentPxW, 1.0f / contentPxH);
        glUniform2f(
            oes_prog_.uLumaTexSize,
            static_cast<float>(std::max(oes_video_w_, 1)),
            static_cast<float>(std::max(oes_video_h_, 1))
        );
        glUniform1f(oes_prog_.uCasStrength, isOneToOne ? 0.0f : cas_strength_);
        glUniform1ui(oes_prog_.uFlags, flags);
        glUniform1ui(oes_prog_.uGamutMode, gamutMode);
        glUniform3f(oes_prog_.uLetterboxColor, bg[0], bg[1], bg[2]);

        glBindVertexArray(dummy_vao_);
        glDrawArrays(GL_TRIANGLES, 0, 3);
        glBindVertexArray(0);
        glBindTexture(GL_TEXTURE_EXTERNAL_OES, 0);

        eglSwapBuffers(egl_display_, window_surface_);
    }

    void renderYuv(const viberemote::VibeAndroidYuvSlot& slot) {
        if (!canDrawToWindow() || slot.width == 0 || slot.height == 0) {
            return;
        }
        if (eglGetCurrentSurface(EGL_DRAW) != window_surface_) {
            if (!eglMakeCurrent(egl_display_, window_surface_, window_surface_, egl_context_)) {
                return;
            }
        }

        const bool isOneToOne =
            physical_scale_ >= 0.999f && physical_scale_ <= 1.001f;
        uint32_t flags = 0u;
        if (isOneToOne) flags |= kFlagOneToOne;
        if (use_bicubic_) flags |= kFlagBicubic;
        if (slot.full_range) flags |= kFlagFullRange;

        uint32_t gamutMode = 0u;
        float bg[3] = {};
        resolveLetterboxAndGamut(slot.gamut_mode, gamutMode, bg);

        const float contentPxW = std::max(content_w_ * backing_scale_, 1.0f);
        const float contentPxH = std::max(content_h_ * backing_scale_, 1.0f);

        glViewport(0, 0, surface_width_, surface_height_);
        glClearColor(bg[0], bg[1], bg[2], 1.0f);
        glClear(GL_COLOR_BUFFER_BIT);

        glUseProgram(yuv_prog_.program);

        const GLint lumaFilter = isOneToOne ? GL_NEAREST : GL_LINEAR;
        const GLint chromaFilter = (isOneToOne && slot.is_i444) ? GL_NEAREST : GL_LINEAR;

        glActiveTexture(GL_TEXTURE0);
        glBindTexture(GL_TEXTURE_2D, tex_y_);
        if (last_y_filter_ != lumaFilter) {
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, lumaFilter);
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, lumaFilter);
            last_y_filter_ = lumaFilter;
        }

        glActiveTexture(GL_TEXTURE1);
        glBindTexture(GL_TEXTURE_2D, tex_u_);
        if (last_uv_filter_ != chromaFilter) {
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, chromaFilter);
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, chromaFilter);
        }

        glActiveTexture(GL_TEXTURE2);
        glBindTexture(GL_TEXTURE_2D, tex_v_);
        if (last_uv_filter_ != chromaFilter) {
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, chromaFilter);
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, chromaFilter);
            last_uv_filter_ = chromaFilter;
        }

        glUniform1i(yuv_prog_.uTexY, 0);
        glUniform1i(yuv_prog_.uTexU, 1);
        glUniform1i(yuv_prog_.uTexV, 2);
        glUniform2f(yuv_prog_.uViewportSize, viewport_w_, viewport_h_);
        glUniform2f(yuv_prog_.uContentOffset, content_offset_x_, content_offset_y_);
        glUniform2f(yuv_prog_.uContentSize, content_w_, content_h_);
        glUniform2f(yuv_prog_.uInvContentPx, 1.0f / contentPxW, 1.0f / contentPxH);
        glUniform2f(
            yuv_prog_.uLumaTexSize,
            static_cast<float>(slot.width),
            static_cast<float>(slot.height)
        );
        glUniform1f(yuv_prog_.uCasStrength, isOneToOne ? 0.0f : cas_strength_);
        glUniform1ui(yuv_prog_.uFlags, flags);
        glUniform1ui(yuv_prog_.uYcbcrMatrix, slot.ycbcr_matrix);
        glUniform1ui(yuv_prog_.uGamutMode, gamutMode);
        glUniform3f(yuv_prog_.uLetterboxColor, bg[0], bg[1], bg[2]);

        glBindVertexArray(dummy_vao_);
        glDrawArrays(GL_TRIANGLES, 0, 3);
        glBindVertexArray(0);

        glActiveTexture(GL_TEXTURE2);
        glBindTexture(GL_TEXTURE_2D, 0);
        glActiveTexture(GL_TEXTURE1);
        glBindTexture(GL_TEXTURE_2D, 0);
        glActiveTexture(GL_TEXTURE0);
        glBindTexture(GL_TEXTURE_2D, 0);

        eglSwapBuffers(egl_display_, window_surface_);
    }

    void redrawActiveSource() {
        if (active_source_ == SourceMode::Oes) {
            renderOes();
        } else if (active_source_ == SourceMode::PlanarYuv) {
            if (const auto* slot = mailbox_.currentReaderSlot()) {
                renderYuv(*slot);
            }
        }
    }

    void destroyGlResources() {
        detachSurface();
        if (egl_display_ != EGL_NO_DISPLAY && egl_context_ != EGL_NO_CONTEXT) {
            if (pbuffer_surface_ != EGL_NO_SURFACE) {
                eglMakeCurrent(egl_display_, pbuffer_surface_, pbuffer_surface_, egl_context_);
            }
            if (oes_prog_.program) {
                glDeleteProgram(oes_prog_.program);
                oes_prog_.program = 0;
            }
            if (yuv_prog_.program) {
                glDeleteProgram(yuv_prog_.program);
                yuv_prog_.program = 0;
            }
            if (oes_tex_) {
                glDeleteTextures(1, &oes_tex_);
                oes_tex_ = 0;
            }
            GLuint yuvTextures[3] = {tex_y_, tex_u_, tex_v_};
            if (tex_y_ || tex_u_ || tex_v_) {
                glDeleteTextures(3, yuvTextures);
                tex_y_ = tex_u_ = tex_v_ = 0;
            }
            if (pbo_y_[0] || pbo_y_[1]) {
                glDeleteBuffers(2, pbo_y_);
                pbo_y_[0] = pbo_y_[1] = 0;
            }
            if (pbo_u_[0] || pbo_u_[1]) {
                glDeleteBuffers(2, pbo_u_);
                pbo_u_[0] = pbo_u_[1] = 0;
            }
            if (pbo_v_[0] || pbo_v_[1]) {
                glDeleteBuffers(2, pbo_v_);
                pbo_v_[0] = pbo_v_[1] = 0;
            }
            if (dummy_vao_) {
                glDeleteVertexArrays(1, &dummy_vao_);
                dummy_vao_ = 0;
            }
            glFinish();
            eglMakeCurrent(egl_display_, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
            if (pbuffer_surface_ != EGL_NO_SURFACE) {
                eglDestroySurface(egl_display_, pbuffer_surface_);
                pbuffer_surface_ = EGL_NO_SURFACE;
            }
            eglDestroyContext(egl_display_, egl_context_);
            egl_context_ = EGL_NO_CONTEXT;
            eglTerminate(egl_display_);
            egl_display_ = EGL_NO_DISPLAY;
        }
    }

    void releaseCallbackRef() {
        std::lock_guard<std::mutex> cbLock(callback_mutex_);
        if (callback_ref_ && jvm_) {
            JNIEnv* env = nullptr;
            if (jvm_->GetEnv(reinterpret_cast<void**>(&env), JNI_VERSION_1_6) == JNI_OK && env) {
                env->DeleteGlobalRef(callback_ref_);
            }
        }
        callback_ref_ = nullptr;
        on_mailbox_ready_mid_ = nullptr;
        jvm_ = nullptr;
    }

    uint64_t handle_id_;
    std::atomic<bool> destroyed_{false};
    std::atomic<bool> wake_pending_{false};
    viberemote::VibeAndroidYuvMailbox mailbox_;

    std::mutex callback_mutex_;
    JavaVM* jvm_ = nullptr;
    jobject callback_ref_ = nullptr;
    jmethodID on_mailbox_ready_mid_ = nullptr;

    // EGL / GL state — strictly accessed on the dedicated GL HandlerThread.
    EGLDisplay egl_display_ = EGL_NO_DISPLAY;
    EGLConfig egl_config_ = nullptr;
    EGLContext egl_context_ = EGL_NO_CONTEXT;
    EGLSurface pbuffer_surface_ = EGL_NO_SURFACE;
    EGLSurface window_surface_ = EGL_NO_SURFACE;
    ANativeWindow* native_window_ = nullptr;
    bool supports_p3_passthrough_ = false;
    bool surface_is_display_p3_ = false;
    int surface_width_ = 0;
    int surface_height_ = 0;

    GLuint dummy_vao_ = 0;
    GLuint oes_tex_ = 0;
    GLuint tex_y_ = 0;
    GLuint tex_u_ = 0;
    GLuint tex_v_ = 0;
    uint32_t tex_luma_w_ = 0;
    uint32_t tex_luma_h_ = 0;
    uint32_t tex_u_w_ = 0;
    uint32_t tex_u_h_ = 0;
    uint32_t tex_v_w_ = 0;
    uint32_t tex_v_h_ = 0;
    GLuint pbo_y_[2] = {0, 0};
    GLuint pbo_u_[2] = {0, 0};
    GLuint pbo_v_[2] = {0, 0};
    int pbo_index_ = 0;

    OesProgramLocations oes_prog_;
    YuvProgramLocations yuv_prog_;
    GLint last_oes_filter_ = GL_LINEAR;
    GLint last_y_filter_ = GL_LINEAR;
    GLint last_uv_filter_ = GL_LINEAR;

    SourceMode active_source_ = SourceMode::None;
    bool has_oes_frame_ = false;
    float st_matrix_[16] = {
        1, 0, 0, 0,
        0, 1, 0, 0,
        0, 0, 1, 0,
        0, 0, 0, 1,
    };
    int oes_video_w_ = 1920;
    int oes_video_h_ = 1080;
    int oes_color_standard_ = 1; // BT.709
    int oes_color_range_ = 2;    // Limited

    bool visible_ = false;
    float viewport_w_ = 0.0f;
    float viewport_h_ = 0.0f;
    float content_offset_x_ = 0.0f;
    float content_offset_y_ = 0.0f;
    float content_w_ = 0.0f;
    float content_h_ = 0.0f;
    float physical_scale_ = 1.0f;
    float backing_scale_ = 2.0f;
    bool use_bicubic_ = true;
    float cas_strength_ = 0.0f;
};

std::mutex g_registry_mutex;
std::unordered_map<uint64_t, std::shared_ptr<VibeAndroidGlCanvas>> g_canvases;
std::atomic<uint64_t> g_active_handle_id{0};

std::shared_ptr<VibeAndroidGlCanvas> lookupCanvas(uint64_t handleId) {
    std::lock_guard<std::mutex> lock(g_registry_mutex);
    auto it = g_canvases.find(handleId);
    return it != g_canvases.end() ? it->second : nullptr;
}

std::shared_ptr<VibeAndroidGlCanvas> lookupActiveCanvas() {
    const uint64_t activeId = g_active_handle_id.load(std::memory_order_acquire);
    if (activeId == 0) {
        return nullptr;
    }
    return lookupCanvas(activeId);
}

} // namespace

// -----------------------------------------------------------------------------
// C ABI called by Rust Core (`src/platform/android_gl.rs` & `scrap::android_mc`)
// -----------------------------------------------------------------------------

extern "C" {

bool vibe_android_gl_has_canvas(uint64_t handle_id) {
    return lookupCanvas(handle_id) != nullptr;
}

bool vibe_android_gl_has_any_canvas() {
    return lookupActiveCanvas() != nullptr;
}

bool vibe_android_gl_publish_yuv_frame_active(
    const uint8_t* y_ptr,
    uint32_t y_stride,
    const uint8_t* u_ptr,
    uint32_t u_stride,
    const uint8_t* v_ptr,
    uint32_t v_stride,
    uint32_t width,
    uint32_t height,
    uint32_t chroma_width,
    uint32_t chroma_height,
    uint32_t ycbcr_matrix,
    uint32_t gamut_mode,
    bool full_range,
    bool is_i444
) {
    auto canvas = lookupActiveCanvas();
    if (!canvas) {
        return false;
    }
    return canvas->publishYuvFrame(
        y_ptr, y_stride,
        u_ptr, u_stride,
        v_ptr, v_stride,
        width, height,
        chroma_width, chroma_height,
        ycbcr_matrix, gamut_mode,
        full_range, is_i444
    );
}

bool vibe_android_gl_request_render_mailbox(uint64_t handle_id) {
    auto canvas = lookupCanvas(handle_id);
    if (!canvas) {
        return false;
    }
    return canvas->requestRenderMailbox();
}

// -----------------------------------------------------------------------------
// C ABI entrypoints forwarded by `#[no_mangle]` Rust JNI shims in `android_gl.rs`
// (ensures ELF cdylib `.dynsym` exports every `Java_com_carriez_flutter_1hbb_VibeAndroidGlNative_*`).
// -----------------------------------------------------------------------------

int64_t vibe_android_gl_jni_create_canvas(
    JNIEnv* env,
    int64_t handleId,
    jobject callbackObj
) {
    const uint64_t id = static_cast<uint64_t>(handleId);
    auto canvas = std::make_shared<VibeAndroidGlCanvas>(id);
    if (!canvas->initGl(env, callbackObj)) {
        return 0;
    }
    {
        std::lock_guard<std::mutex> lock(g_registry_mutex);
        g_canvases[id] = canvas;
        g_active_handle_id.store(id, std::memory_order_release);
    }
    return reinterpret_cast<int64_t>(canvas.get());
}

int32_t vibe_android_gl_jni_get_oes_texture_id(int64_t nativePtr) {
    auto* canvas = reinterpret_cast<VibeAndroidGlCanvas*>(nativePtr);
    return canvas ? static_cast<int32_t>(canvas->oesTextureId()) : 0;
}

uint8_t vibe_android_gl_jni_attach_surface(
    JNIEnv* env,
    int64_t nativePtr,
    jobject surface,
    int32_t width,
    int32_t height,
    uint8_t wideColorGamut
) {
    auto* canvas = reinterpret_cast<VibeAndroidGlCanvas*>(nativePtr);
    if (!canvas) return 0;
    return canvas->attachSurface(env, surface, width, height, wideColorGamut != 0) ? 1 : 0;
}

void vibe_android_gl_jni_resize_surface(int64_t nativePtr, int32_t width, int32_t height) {
    auto* canvas = reinterpret_cast<VibeAndroidGlCanvas*>(nativePtr);
    if (canvas) {
        canvas->resizeSurface(width, height);
    }
}

void vibe_android_gl_jni_detach_surface(int64_t nativePtr) {
    auto* canvas = reinterpret_cast<VibeAndroidGlCanvas*>(nativePtr);
    if (canvas) {
        canvas->detachSurface();
    }
}

void vibe_android_gl_jni_update_layout(
    int64_t nativePtr,
    uint8_t visible,
    float viewportW,
    float viewportH,
    float contentOffsetX,
    float contentOffsetY,
    float contentW,
    float contentH,
    float physicalScale,
    float backingScale
) {
    auto* canvas = reinterpret_cast<VibeAndroidGlCanvas*>(nativePtr);
    if (canvas) {
        canvas->updateLayout(
            visible != 0,
            viewportW,
            viewportH,
            contentOffsetX,
            contentOffsetY,
            contentW,
            contentH,
            physicalScale,
            backingScale
        );
    }
}

void vibe_android_gl_jni_set_shader_options(
    int64_t nativePtr,
    int32_t filterMode,
    float casStrength
) {
    auto* canvas = reinterpret_cast<VibeAndroidGlCanvas*>(nativePtr);
    if (canvas) {
        canvas->setShaderOptions(filterMode, casStrength);
    }
}

void vibe_android_gl_jni_on_oes_frame_available(
    JNIEnv* env,
    int64_t nativePtr,
    jfloatArray stMatrixArr,
    int32_t videoW,
    int32_t videoH,
    int32_t colorStandard,
    int32_t colorRange
) {
    auto* canvas = reinterpret_cast<VibeAndroidGlCanvas*>(nativePtr);
    if (!canvas || !env || !stMatrixArr) return;
    if (env->GetArrayLength(stMatrixArr) < 16) return;
    float mtx[16];
    env->GetFloatArrayRegion(stMatrixArr, 0, 16, mtx);
    if (env->ExceptionCheck()) {
        env->ExceptionClear();
        return;
    }
    canvas->onOesFrameAvailable(mtx, videoW, videoH, colorStandard, colorRange);
}

void vibe_android_gl_jni_render_mailbox_frame(int64_t nativePtr) {
    auto* canvas = reinterpret_cast<VibeAndroidGlCanvas*>(nativePtr);
    if (canvas) {
        canvas->renderMailboxFrame();
    }
}

void vibe_android_gl_jni_destroy_canvas(int64_t handleId, int64_t nativePtr) {
    const uint64_t id = static_cast<uint64_t>(handleId);
    std::shared_ptr<VibeAndroidGlCanvas> removed;
    {
        std::lock_guard<std::mutex> lock(g_registry_mutex);
        auto it = g_canvases.find(id);
        if (it != g_canvases.end()) {
            removed = std::move(it->second);
            g_canvases.erase(it);
        }
        if (g_active_handle_id.load(std::memory_order_acquire) == id) {
            uint64_t nextActive = g_canvases.empty() ? 0 : g_canvases.begin()->first;
            g_active_handle_id.store(nextActive, std::memory_order_release);
        }
    }
    if (removed) {
        removed->destroy();
    } else if (nativePtr != 0) {
        reinterpret_cast<VibeAndroidGlCanvas*>(nativePtr)->destroy();
    }
}

} // extern "C"

#endif // __ANDROID__

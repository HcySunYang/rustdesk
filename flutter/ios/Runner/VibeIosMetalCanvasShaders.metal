#include <metal_stdlib>
using namespace metal;

struct VibeIosMetalCanvasUniforms {
    float2 viewportSize;   // Logical viewport size in points
    float2 contentOffset;  // Logical top-left content offset within viewport
    float2 contentSize;    // Logical content size in points
    float2 invContentPx;   // 1.0 / (contentSize * backingScale) for output-space CAS step
    float2 lumaTexSize;    // Source luma / BGRA texture dimensions in texels
    float  casStrength;    // Clamped to [0.0, 0.5]
    uint   flags;          // bit 0: isOneToOne, bit 1: useBicubic, bit 2: isFullRange
    uint   ycbcrMatrix;    // 0: BT.709, 1: BT.601, 2: BT.2020
    uint   gamutMode;      // 0: Display P3 passthrough, 1: sRGB/709 -> P3, 2: BT.2020 -> P3
};

constant uint kFlagOneToOne  = 1u << 0;
constant uint kFlagBicubic   = 1u << 1;
constant uint kFlagFullRange = 1u << 2;

// #0E1320 (dark canvas background) pre-converted from sRGB to Display P3.
constant float3 kLetterboxP3 = float3(0.058734f, 0.073925f, 0.121546f);

struct VibeIosMetalVertexOut {
    float4 position [[position]];
    float2 uv;
};

vertex VibeIosMetalVertexOut vibeIosMetalCanvasVertex(uint vertexId [[vertex_id]]) {
    // Full-screen triangle covering clip space [-1, 1] with top-left UV (0, 0).
    constexpr float2 positions[3] = {
        float2(-1.0f, -1.0f),
        float2( 3.0f, -1.0f),
        float2(-1.0f,  3.0f),
    };
    constexpr float2 uvs[3] = {
        float2(0.0f,  1.0f),
        float2(2.0f,  1.0f),
        float2(0.0f, -1.0f),
    };
    VibeIosMetalVertexOut out;
    out.position = float4(positions[vertexId], 0.0f, 1.0f);
    out.uv = uvs[vertexId];
    return out;
}

static inline float3 srgbToLinear(float3 c) {
    c = clamp(c, 0.0f, 1.0f);
    float3 lo = c / 12.92f;
    float3 hi = pow((c + 0.055f) / 1.055f, float3(2.4f));
    return select(hi, lo, c <= 0.04045f);
}

static inline float3 linearToSrgb(float3 c) {
    c = clamp(c, 0.0f, 1.0f);
    float3 lo = c * 12.92f;
    float3 hi = 1.055f * pow(c, float3(1.0f / 2.4f)) - 0.055f;
    return select(hi, lo, c <= 0.0031308f);
}

static inline float3 convertGamutToDisplayP3(float3 rgb, uint gamutMode) {
    if (gamutMode == 0u) {
        return clamp(rgb, 0.0f, 1.0f);
    }
    float3 lin = srgbToLinear(rgb);
    float3 p3Lin;
    if (gamutMode == 2u) {
        // Linear ITU-R BT.2020 (D65) -> Linear Display P3 (D65)
        p3Lin = float3(
            dot(float3( 1.3435783f, -0.2821797f, -0.0613986f), lin),
            dot(float3(-0.0652975f,  1.0757879f, -0.0104905f), lin),
            dot(float3( 0.0028218f, -0.0195985f,  1.0167767f), lin)
        );
    } else {
        // Linear sRGB / ITU-R BT.709 (D65) -> Linear Display P3 (D65)
        p3Lin = float3(
            dot(float3(0.8224620f, 0.1775380f, 0.0000000f), lin),
            dot(float3(0.0331942f, 0.9668058f, 0.0000000f), lin),
            dot(float3(0.0170826f, 0.0723974f, 0.9105199f), lin)
        );
    }
    return linearToSrgb(p3Lin);
}

static inline float3 ycbcrToRgb(float ySample, float2 uvSample, uint ycbcrMatrix, bool isFullRange) {
    float y;
    float cb;
    float cr;
    if (isFullRange) {
        y  = ySample;
        cb = uvSample.x - (128.0f / 255.0f);
        cr = uvSample.y - (128.0f / 255.0f);
    } else {
        y  = (ySample    - ( 16.0f / 255.0f)) * (255.0f / 219.0f);
        cb = (uvSample.x - (128.0f / 255.0f)) * (255.0f / 224.0f);
        cr = (uvSample.y - (128.0f / 255.0f)) * (255.0f / 224.0f);
    }

    float r;
    float g;
    float b;
    if (ycbcrMatrix == 1u) {
        // ITU-R BT.601
        r = y + 1.4020000f * cr;
        g = y - 0.3441363f * cb - 0.7141363f * cr;
        b = y + 1.7720000f * cb;
    } else if (ycbcrMatrix == 2u) {
        // ITU-R BT.2020
        r = y + 1.4746000f * cr;
        g = y - 0.1645531f * cb - 0.5713531f * cr;
        b = y + 1.8814000f * cb;
    } else {
        // ITU-R BT.709 (default)
        r = y + 1.5748000f * cr;
        g = y - 0.1873243f * cb - 0.4681243f * cr;
        b = y + 1.8556000f * cb;
    }
    return clamp(float3(r, g, b), 0.0f, 1.0f);
}

// 9-tap bilinear-optimized Catmull-Rom Bicubic (exact 4x4 cubic convolution).
static inline float sampleCatmullRomLuma(
    texture2d<float, access::sample> tex,
    sampler linearSampler,
    float2 uv,
    float2 texSize
) {
    float2 invSize = 1.0f / texSize;
    float2 pos = uv * texSize - 0.5f;
    float2 f = fract(pos);
    float2 tc = floor(pos) + 0.5f;

    float2 f2 = f * f;
    float2 f3 = f2 * f;

    float2 w0 = -0.5f * f3 + f2 - 0.5f * f;
    float2 w1 =  1.5f * f3 - 2.5f * f2 + 1.0f;
    float2 w2 = -1.5f * f3 + 2.0f * f2 + 0.5f * f;
    float2 w3 =  0.5f * f3 - 0.5f * f2;

    float2 w12 = w1 + w2;
    float2 tc0  = (tc - 1.0f) * invSize;
    float2 tc12 = (tc + w2 / max(w12, float2(1e-6f))) * invSize;
    float2 tc3  = (tc + 2.0f) * invSize;

    float sum = 0.0f;
    sum += tex.sample(linearSampler, float2(tc0.x,  tc0.y )).r * (w0.x  * w0.y );
    sum += tex.sample(linearSampler, float2(tc12.x, tc0.y )).r * (w12.x * w0.y );
    sum += tex.sample(linearSampler, float2(tc3.x,  tc0.y )).r * (w3.x  * w0.y );

    sum += tex.sample(linearSampler, float2(tc0.x,  tc12.y)).r * (w0.x  * w12.y);
    sum += tex.sample(linearSampler, float2(tc12.x, tc12.y)).r * (w12.x * w12.y);
    sum += tex.sample(linearSampler, float2(tc3.x,  tc12.y)).r * (w3.x  * w12.y);

    sum += tex.sample(linearSampler, float2(tc0.x,  tc3.y )).r * (w0.x  * w3.y );
    sum += tex.sample(linearSampler, float2(tc12.x, tc3.y )).r * (w12.x * w3.y );
    sum += tex.sample(linearSampler, float2(tc3.x,  tc3.y )).r * (w3.x  * w3.y );

    return clamp(sum, 0.0f, 1.0f);
}

static inline float3 sampleCatmullRomRgb(
    texture2d<float, access::sample> tex,
    sampler linearSampler,
    float2 uv,
    float2 texSize
) {
    float2 invSize = 1.0f / texSize;
    float2 pos = uv * texSize - 0.5f;
    float2 f = fract(pos);
    float2 tc = floor(pos) + 0.5f;

    float2 f2 = f * f;
    float2 f3 = f2 * f;

    float2 w0 = -0.5f * f3 + f2 - 0.5f * f;
    float2 w1 =  1.5f * f3 - 2.5f * f2 + 1.0f;
    float2 w2 = -1.5f * f3 + 2.0f * f2 + 0.5f * f;
    float2 w3 =  0.5f * f3 - 0.5f * f2;

    float2 w12 = w1 + w2;
    float2 tc0  = (tc - 1.0f) * invSize;
    float2 tc12 = (tc + w2 / max(w12, float2(1e-6f))) * invSize;
    float2 tc3  = (tc + 2.0f) * invSize;

    float3 sum = float3(0.0f);
    sum += tex.sample(linearSampler, float2(tc0.x,  tc0.y )).rgb * (w0.x  * w0.y );
    sum += tex.sample(linearSampler, float2(tc12.x, tc0.y )).rgb * (w12.x * w0.y );
    sum += tex.sample(linearSampler, float2(tc3.x,  tc0.y )).rgb * (w3.x  * w0.y );

    sum += tex.sample(linearSampler, float2(tc0.x,  tc12.y)).rgb * (w0.x  * w12.y);
    sum += tex.sample(linearSampler, float2(tc12.x, tc12.y)).rgb * (w12.x * w12.y);
    sum += tex.sample(linearSampler, float2(tc3.x,  tc12.y)).rgb * (w3.x  * w12.y);

    sum += tex.sample(linearSampler, float2(tc0.x,  tc3.y )).rgb * (w0.x  * w3.y );
    sum += tex.sample(linearSampler, float2(tc12.x, tc3.y )).rgb * (w12.x * w3.y );
    sum += tex.sample(linearSampler, float2(tc3.x,  tc3.y )).rgb * (w3.x  * w3.y );

    return clamp(sum, 0.0f, 1.0f);
}

// 5-tap cross-neighborhood FidelityFX CAS in Display P3 output space.
static inline float3 applyLightCas(
    float3 center,
    float3 top,
    float3 left,
    float3 right,
    float3 bottom,
    float casStrength
) {
    float3 mn = min(min(min(top, left), min(right, bottom)), center);
    float3 mx = max(max(max(top, left), max(right, bottom)), center);

    float3 rcpM = 1.0f / max(mx, float3(1e-5f));
    float3 amp = clamp(min(mn, 1.0f - mx) * rcpM, 0.0f, 1.0f);
    amp = sqrt(amp);

    // Map casStrength in [0.0, 0.5] gently to FidelityFX negative lobe peak [0.0, -0.20].
    float peak = -clamp(casStrength * 2.0f, 0.0f, 1.0f) * 0.20f;
    float3 w = amp * peak;
    float3 sharpened = (top * w + left * w + right * w + bottom * w + center) / (1.0f + 4.0f * w);
    return clamp(sharpened, 0.0f, 1.0f);
}

static inline float3 sampleNv12BilinearP3(
    texture2d<float, access::sample> yTex,
    texture2d<float, access::sample> uvTex,
    sampler linearSampler,
    float2 uv,
    constant VibeIosMetalCanvasUniforms& u
) {
    float2 clampedUv = clamp(uv, 0.0f, 1.0f);
    float y = yTex.sample(linearSampler, clampedUv).r;
    float2 c = uvTex.sample(linearSampler, clampedUv).rg;
    float3 rgb = ycbcrToRgb(y, c, u.ycbcrMatrix, (u.flags & kFlagFullRange) != 0u);
    return convertGamutToDisplayP3(rgb, u.gamutMode);
}

fragment float4 vibeIosMetalCanvasFragmentNV12(
    VibeIosMetalVertexOut in [[stage_in]],
    texture2d<float, access::sample> yTex [[texture(0)]],
    texture2d<float, access::sample> uvTex [[texture(1)]],
    constant VibeIosMetalCanvasUniforms& u [[buffer(0)]]
) {
    constexpr sampler pointSampler(coord::normalized, address::clamp_to_edge, filter::nearest);
    constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);

    float2 viewPos = in.uv * u.viewportSize;
    float2 srcUV = (viewPos - u.contentOffset) / u.contentSize;
    if (srcUV.x < 0.0f || srcUV.x > 1.0f || srcUV.y < 0.0f || srcUV.y > 1.0f) {
        return float4(kLetterboxP3, 1.0f);
    }

    bool isOneToOne = (u.flags & kFlagOneToOne) != 0u;
    bool useBicubic = (u.flags & kFlagBicubic) != 0u;
    bool isFullRange = (u.flags & kFlagFullRange) != 0u;

    float ySample;
    float2 uvSample = uvTex.sample(linearSampler, srcUV).rg;
    if (isOneToOne) {
        ySample = yTex.sample(pointSampler, srcUV).r;
    } else if (useBicubic) {
        ySample = sampleCatmullRomLuma(yTex, linearSampler, srcUV, u.lumaTexSize);
    } else {
        ySample = yTex.sample(linearSampler, srcUV).r;
    }

    float3 rgb = ycbcrToRgb(ySample, uvSample, u.ycbcrMatrix, isFullRange);
    float3 colorP3 = convertGamutToDisplayP3(rgb, u.gamutMode);

    if (!isOneToOne && u.casStrength > 0.001f) {
        float2 dx = float2(u.invContentPx.x, 0.0f);
        float2 dy = float2(0.0f, u.invContentPx.y);
        float3 top    = sampleNv12BilinearP3(yTex, uvTex, linearSampler, srcUV - dy, u);
        float3 bottom = sampleNv12BilinearP3(yTex, uvTex, linearSampler, srcUV + dy, u);
        float3 left   = sampleNv12BilinearP3(yTex, uvTex, linearSampler, srcUV - dx, u);
        float3 right  = sampleNv12BilinearP3(yTex, uvTex, linearSampler, srcUV + dx, u);
        colorP3 = applyLightCas(colorP3, top, left, right, bottom, u.casStrength);
    }

    return float4(colorP3, 1.0f);
}

static inline float3 sampleBgraBilinearP3(
    texture2d<float, access::sample> bgraTex,
    sampler linearSampler,
    float2 uv,
    constant VibeIosMetalCanvasUniforms& u
) {
    float3 rgb = bgraTex.sample(linearSampler, clamp(uv, 0.0f, 1.0f)).rgb;
    return convertGamutToDisplayP3(rgb, u.gamutMode);
}

fragment float4 vibeIosMetalCanvasFragmentBGRA(
    VibeIosMetalVertexOut in [[stage_in]],
    texture2d<float, access::sample> bgraTex [[texture(0)]],
    constant VibeIosMetalCanvasUniforms& u [[buffer(0)]]
) {
    constexpr sampler pointSampler(coord::normalized, address::clamp_to_edge, filter::nearest);
    constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);

    float2 viewPos = in.uv * u.viewportSize;
    float2 srcUV = (viewPos - u.contentOffset) / u.contentSize;
    if (srcUV.x < 0.0f || srcUV.x > 1.0f || srcUV.y < 0.0f || srcUV.y > 1.0f) {
        return float4(kLetterboxP3, 1.0f);
    }

    bool isOneToOne = (u.flags & kFlagOneToOne) != 0u;
    bool useBicubic = (u.flags & kFlagBicubic) != 0u;

    float3 rgb;
    if (isOneToOne) {
        rgb = bgraTex.sample(pointSampler, srcUV).rgb;
    } else if (useBicubic) {
        rgb = sampleCatmullRomRgb(bgraTex, linearSampler, srcUV, u.lumaTexSize);
    } else {
        rgb = bgraTex.sample(linearSampler, srcUV).rgb;
    }

    float3 colorP3 = convertGamutToDisplayP3(rgb, u.gamutMode);

    if (!isOneToOne && u.casStrength > 0.001f) {
        float2 dx = float2(u.invContentPx.x, 0.0f);
        float2 dy = float2(0.0f, u.invContentPx.y);
        float3 top    = sampleBgraBilinearP3(bgraTex, linearSampler, srcUV - dy, u);
        float3 bottom = sampleBgraBilinearP3(bgraTex, linearSampler, srcUV + dy, u);
        float3 left   = sampleBgraBilinearP3(bgraTex, linearSampler, srcUV - dx, u);
        float3 right  = sampleBgraBilinearP3(bgraTex, linearSampler, srcUV + dx, u);
        colorP3 = applyLightCas(colorP3, top, left, right, bottom, u.casStrength);
    }

    return float4(colorP3, 1.0f);
}

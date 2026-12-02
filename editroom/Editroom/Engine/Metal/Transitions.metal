#include <metal_stdlib>
using namespace metal;

struct TransitionUniforms {
    float progress;
    float intensity;
    uint kind;
    uint flags;
    float4 outRect;   // CI extent (x, y, w, h) for output.metalTexture
    float4 in0Rect;   // CI extent for outgoing texture
    float4 in1Rect;   // CI extent for incoming texture
    float4 fullRect;  // Full composited transition frame extent
};

constexpr sampler kTransitionSampler(coord::normalized, address::clamp_to_edge, filter::linear);

static inline float2 transition_uv(float ciX, float ciY, float4 rect) {
    float u = (ciX - rect.x) / max(1.0f, rect.z);
    float v = 1.0f - (ciY - rect.y) / max(1.0f, rect.w);
    return clamp(float2(u, v), float2(0.0005f), float2(0.9995f));
}

static inline float smooth_curve(float t) {
    float x = clamp(t, 0.0f, 1.0f);
    return x * x * (3.0f - 2.0f * x);
}

/// 1. GPU Cross Dissolve (S-curve smooth mix).
kernel void transition_cross_dissolve(
    texture2d<float, access::sample> fromTex [[texture(0)]],
    texture2d<float, access::sample> toTex [[texture(1)]],
    texture2d<float, access::write> outTex [[texture(2)]],
    constant TransitionUniforms &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = outTex.get_width();
    uint h = outTex.get_height();
    if (gid.x >= w || gid.y >= h) { return; }

    float ciX = u.outRect.x + float(gid.x) + 0.5f;
    float ciY = u.outRect.y + u.outRect.w - (float(gid.y) + 0.5f);

    float4 a = fromTex.sample(kTransitionSampler, transition_uv(ciX, ciY, u.in0Rect));
    float4 b = toTex.sample(kTransitionSampler, transition_uv(ciX, ciY, u.in1Rect));
    float k = smooth_curve(u.progress);
    outTex.write(mix(a, b, k), gid);
}

/// 2. GPU Exposure Flash (bloom luminance surge at transition midpoint).
kernel void transition_exposure_flash(
    texture2d<float, access::sample> fromTex [[texture(0)]],
    texture2d<float, access::sample> toTex [[texture(1)]],
    texture2d<float, access::write> outTex [[texture(2)]],
    constant TransitionUniforms &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = outTex.get_width();
    uint h = outTex.get_height();
    if (gid.x >= w || gid.y >= h) { return; }

    float ciX = u.outRect.x + float(gid.x) + 0.5f;
    float ciY = u.outRect.y + u.outRect.w - (float(gid.y) + 0.5f);

    float4 a = fromTex.sample(kTransitionSampler, transition_uv(ciX, ciY, u.in0Rect));
    float4 b = toTex.sample(kTransitionSampler, transition_uv(ciX, ciY, u.in1Rect));

    float t = clamp(u.progress, 0.0f, 1.0f);
    float cutBlend = smoothstep(0.22f, 0.78f, t);
    float4 base = mix(a, b, cutBlend);

    float env = sin(3.14159265f * t);
    float flash = env * env * clamp(u.intensity, 0.2f, 2.5f) * 1.45f;
    float3 warmFlash = float3(1.0f, 0.97f, 0.92f) * flash;
    float3 rgb = clamp(base.rgb + warmFlash * max(base.a, 0.5f), float3(0.0f), float3(4.0f));
    outTex.write(float4(rgb, max(base.a, 1.0f)), gid);
}

/// 3. GPU Whip Pan (horizontal push + directional speed-blur).
kernel void transition_whip_pan(
    texture2d<float, access::sample> fromTex [[texture(0)]],
    texture2d<float, access::sample> toTex [[texture(1)]],
    texture2d<float, access::write> outTex [[texture(2)]],
    constant TransitionUniforms &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = outTex.get_width();
    uint h = outTex.get_height();
    if (gid.x >= w || gid.y >= h) { return; }

    float ciX = u.outRect.x + float(gid.x) + 0.5f;
    float ciY = u.outRect.y + u.outRect.w - (float(gid.y) + 0.5f);
    float fullW = max(1.0f, u.fullRect.z);
    float t = smooth_curve(u.progress);

    float shiftPx = t * fullW;
    float blurBell = sin(3.14159265f * clamp(u.progress, 0.0f, 1.0f));
    float blurSpan = (0.045f * clamp(u.intensity, 0.2f, 2.0f)) * fullW * blurBell;

    float4 accum = float4(0.0f);
    constexpr float offsets[9] = { -1.0f, -0.75f, -0.5f, -0.25f, 0.0f, 0.25f, 0.5f, 0.75f, 1.0f };
    for (int i = 0; i < 9; ++i) {
        float sx = ciX + shiftPx + offsets[i] * blurSpan;
        // Continuous virtual panoramic space [0, 2*fullW]: [0, fullW) = outgoing, [fullW, 2*fullW] = incoming
        float relX = sx - u.fullRect.x;
        if (relX < fullW) {
            float sampleX = u.fullRect.x + clamp(relX, 0.5f, fullW - 0.5f);
            accum += fromTex.sample(kTransitionSampler, transition_uv(sampleX, ciY, u.in0Rect));
        } else {
            float sampleX = u.fullRect.x + clamp(relX - fullW, 0.5f, fullW - 0.5f);
            accum += toTex.sample(kTransitionSampler, transition_uv(sampleX, ciY, u.in1Rect));
        }
    }
    outTex.write(accum * (1.0f / 9.0f), gid);
}

/// 4. GPU Zoom Blur (radial burst zooming out outgoing & snapping into incoming).
kernel void transition_zoom_blur(
    texture2d<float, access::sample> fromTex [[texture(0)]],
    texture2d<float, access::sample> toTex [[texture(1)]],
    texture2d<float, access::write> outTex [[texture(2)]],
    constant TransitionUniforms &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = outTex.get_width();
    uint h = outTex.get_height();
    if (gid.x >= w || gid.y >= h) { return; }

    float ciX = u.outRect.x + float(gid.x) + 0.5f;
    float ciY = u.outRect.y + u.outRect.w - (float(gid.y) + 0.5f);

    float2 center = float2(u.fullRect.x + u.fullRect.z * 0.5f, u.fullRect.y + u.fullRect.w * 0.5f);
    float2 delta = float2(ciX, ciY) - center;

    float t = clamp(u.progress, 0.0f, 1.0f);
    float bell = sin(3.14159265f * t);
    float zoomAmt = 0.22f * clamp(u.intensity, 0.2f, 2.0f) * bell;

    float4 sumFrom = float4(0.0f);
    float4 sumTo = float4(0.0f);
    for (int i = 0; i < 8; ++i) {
        float stepF = float(i) / 7.0f;
        float scaleFrom = 1.0f - stepF * zoomAmt * (0.4f + 0.6f * t);
        float scaleTo = 1.0f + stepF * zoomAmt * (1.0f - 0.6f * t);

        float2 pFrom = center + delta * scaleFrom;
        float2 pTo = center + delta * scaleTo;

        sumFrom += fromTex.sample(kTransitionSampler, transition_uv(pFrom.x, pFrom.y, u.in0Rect));
        sumTo += toTex.sample(kTransitionSampler, transition_uv(pTo.x, pTo.y, u.in1Rect));
    }

    float4 blurFrom = sumFrom * 0.125f;
    float4 blurTo = sumTo * 0.125f;
    float k = smooth_curve(t);
    outTex.write(mix(blurFrom, blurTo, k), gid);
}

/// 5. GPU Slide Push (crisp eased push from right to left with subtle divider shading).
kernel void transition_slide_push(
    texture2d<float, access::sample> fromTex [[texture(0)]],
    texture2d<float, access::sample> toTex [[texture(1)]],
    texture2d<float, access::write> outTex [[texture(2)]],
    constant TransitionUniforms &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = outTex.get_width();
    uint h = outTex.get_height();
    if (gid.x >= w || gid.y >= h) { return; }

    float ciX = u.outRect.x + float(gid.x) + 0.5f;
    float ciY = u.outRect.y + u.outRect.w - (float(gid.y) + 0.5f);
    float fullW = max(1.0f, u.fullRect.z);

    float t = smooth_curve(u.progress);
    float splitX = u.fullRect.x + (1.0f - t) * fullW;

    float4 color;
    if (ciX < splitX) {
        float shiftedX = ciX + t * fullW;
        color = fromTex.sample(kTransitionSampler, transition_uv(shiftedX, ciY, u.in0Rect));
    } else {
        float shiftedX = ciX - (1.0f - t) * fullW;
        color = toTex.sample(kTransitionSampler, transition_uv(shiftedX, ciY, u.in1Rect));
    }

    // Subtle soft seam vignette along the moving edge while actively pushing
    float seamDist = abs(ciX - splitX);
    float edgeMask = sin(3.14159265f * t) * exp(-seamDist / max(4.0f, fullW * 0.008f));
    color.rgb *= (1.0f - 0.14f * edgeMask);
    outTex.write(color, gid);
}

#include <metal_stdlib>
using namespace metal;

struct FilterUniforms {
    float intensity;
    float param1;
    float4 outRect;
    float4 inRect;
    float4 fullRect;
};

constexpr sampler kFilterSampler(coord::normalized, address::clamp_to_edge, filter::linear);

static inline float2 filter_uv(float ciX, float ciY, float4 rect) {
    float u = (ciX - rect.x) / max(1.0f, rect.z);
    float v = 1.0f - (ciY - rect.y) / max(1.0f, rect.w);
    return clamp(float2(u, v), float2(0.0005f), float2(0.9995f));
}

/// 1. GPU Cinematic Glow (highlight halation bloom + gentle tonal lift).
kernel void filter_cinematic_glow(
    texture2d<float, access::sample> inTex [[texture(0)]],
    texture2d<float, access::write> outTex [[texture(1)]],
    constant FilterUniforms &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = outTex.get_width();
    uint h = outTex.get_height();
    if (gid.x >= w || gid.y >= h) { return; }

    float ciX = u.outRect.x + float(gid.x) + 0.5f;
    float ciY = u.outRect.y + u.outRect.w - (float(gid.y) + 0.5f);

    float4 base = inTex.sample(kFilterSampler, filter_uv(ciX, ciY, u.inRect));
    float radius = max(3.0f, min(20.0f, u.fullRect.z * 0.006f));

    float4 bloomSum = float4(0.0f);
    constexpr float2 taps[8] = {
        float2(-1.0f, 0.0f), float2(1.0f, 0.0f), float2(0.0f, -1.0f), float2(0.0f, 1.0f),
        float2(-0.7f, -0.7f), float2(0.7f, -0.7f), float2(-0.7f, 0.7f), float2(0.7f, 0.7f)
    };
    for (int i = 0; i < 8; ++i) {
        float2 p = float2(ciX, ciY) + taps[i] * radius;
        float4 s = inTex.sample(kFilterSampler, filter_uv(p.x, p.y, u.inRect));
        float luma = dot(s.rgb, float3(0.2126f, 0.7152f, 0.0722f));
        float hlWeight = smoothstep(0.50f, 1.0f, luma);
        bloomSum += s * hlWeight;
    }

    float4 bloom = bloomSum * 0.125f;
    float k = clamp(u.intensity, 0.0f, 1.5f);
    float3 rgb = base.rgb * (1.0f + 0.04f * k) + bloom.rgb * (0.48f * k);
    outTex.write(float4(clamp(rgb, float3(0.0f), float3(4.0f)), base.a), gid);
}

/// 2. GPU Crisp Vignette (fast 5-tap micro-sharpen + smooth radial corner darkening).
kernel void filter_crisp_vignette(
    texture2d<float, access::sample> inTex [[texture(0)]],
    texture2d<float, access::write> outTex [[texture(1)]],
    constant FilterUniforms &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = outTex.get_width();
    uint h = outTex.get_height();
    if (gid.x >= w || gid.y >= h) { return; }

    float ciX = u.outRect.x + float(gid.x) + 0.5f;
    float ciY = u.outRect.y + u.outRect.w - (float(gid.y) + 0.5f);

    float4 centerPx = inTex.sample(kFilterSampler, filter_uv(ciX, ciY, u.inRect));
    float4 n = inTex.sample(kFilterSampler, filter_uv(ciX, ciY + 1.5f, u.inRect));
    float4 s = inTex.sample(kFilterSampler, filter_uv(ciX, ciY - 1.5f, u.inRect));
    float4 e = inTex.sample(kFilterSampler, filter_uv(ciX + 1.5f, ciY, u.inRect));
    float4 wt = inTex.sample(kFilterSampler, filter_uv(ciX - 1.5f, ciY, u.inRect));

    float k = clamp(u.intensity, 0.0f, 1.5f);
    float4 avg = (n + s + e + wt) * 0.25f;
    float3 crisp = centerPx.rgb + (centerPx.rgb - avg.rgb) * (0.45f * k);

    float2 norm = float2(
        (ciX - u.fullRect.x) / max(1.0f, u.fullRect.z) - 0.5f,
        (ciY - u.fullRect.y) / max(1.0f, u.fullRect.w) - 0.5f
    );
    float dist = length(norm) * 1.4142135f;
    float vig = 1.0f - smoothstep(0.45f, 1.05f, dist) * (0.38f * k);

    outTex.write(float4(clamp(crisp * vig, float3(0.0f), float3(4.0f)), centerPx.a), gid);
}

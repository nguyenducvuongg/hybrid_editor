#include <metal_stdlib>
using namespace metal;

static inline void accumulate_hsv_luma_spatial(
    float r,
    float g,
    float b,
    float yLuma,
    uint2 gid,
    uint width,
    uint height,
    device atomic_uint *bins
) {
    float cMax = max(r, max(g, b));
    float cMin = min(r, min(g, b));
    float delta = cMax - cMin;

    float hue = 0.0f;
    if (delta > 1e-4f) {
        if (cMax == r) {
            hue = fmod((g - b) / delta + 6.0f, 6.0f);
        } else if (cMax == g) {
            hue = ((b - r) / delta) + 2.0f;
        } else {
            hue = ((r - g) / delta) + 4.0f;
        }
        hue /= 6.0f;
    }
    float sat = cMax > 1e-4f ? (delta / cMax) : 0.0f;

    uint hBin = min(7u, uint(clamp(hue, 0.0f, 0.9999f) * 8.0f));
    uint sBin = min(3u, uint(clamp(sat, 0.0f, 0.9999f) * 4.0f));
    uint lBin = min(15u, uint(clamp(yLuma, 0.0f, 0.9999f) * 16.0f));

    uint gx = min(3u, (gid.x * 4u) / max(1u, width));
    uint gy = min(3u, (gid.y * 4u) / max(1u, height));

    atomic_fetch_add_explicit(&bins[hBin * 4u + sBin], 1u, memory_order_relaxed);
    atomic_fetch_add_explicit(&bins[32u + lBin], 1u, memory_order_relaxed);
    atomic_fetch_add_explicit(&bins[48u + gy * 4u + gx], uint(clamp(yLuma, 0.0f, 1.0f) * 255.0f), memory_order_relaxed);
}

/// Zero-copy NV12 bi-planar compute kernel (plane 0: R8 Y, plane 1: RG8 CbCr).
/// Halves memory bandwidth compared to BGRA conversion on Apple Silicon Unified Memory.
kernel void nv12_hsv_histogram(
    texture2d<float, access::read> yTex [[texture(0)]],
    texture2d<float, access::read> cbcrTex [[texture(1)]],
    device atomic_uint *bins [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint width = yTex.get_width();
    uint height = yTex.get_height();
    if (gid.x >= width || gid.y >= height) { return; }

    float yRaw = yTex.read(gid).r;
    uint2 chromaCoord = uint2(min(cbcrTex.get_width() - 1u, gid.x >> 1),
                              min(cbcrTex.get_height() - 1u, gid.y >> 1));
    float2 cbcr = cbcrTex.read(chromaCoord).rg;

    // Rec.709 video-range YUV -> RGB
    float y = clamp((yRaw - (16.0f / 255.0f)) * (255.0f / 219.0f), 0.0f, 1.0f);
    float cb = cbcr.x - 0.5f;
    float cr = cbcr.y - 0.5f;

    float r = clamp(y + 1.5748f * cr, 0.0f, 1.0f);
    float g = clamp(y - 0.1873f * cb - 0.4681f * cr, 0.0f, 1.0f);
    float b = clamp(y + 1.8556f * cb, 0.0f, 1.0f);

    accumulate_hsv_luma_spatial(r, g, b, y, gid, width, height, bins);
}

/// BGRA fallback compute kernel emitting the identical 64-bin descriptor.
kernel void bgra_hsv_histogram(
    texture2d<float, access::read> rgbaTex [[texture(0)]],
    device atomic_uint *bins [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint width = rgbaTex.get_width();
    uint height = rgbaTex.get_height();
    if (gid.x >= width || gid.y >= height) { return; }

    float4 px = rgbaTex.read(gid);
    float y = clamp(0.2126f * px.r + 0.7152f * px.g + 0.0722f * px.b, 0.0f, 1.0f);
    accumulate_hsv_luma_spatial(clamp(px.r, 0.0f, 1.0f), clamp(px.g, 0.0f, 1.0f), clamp(px.b, 0.0f, 1.0f), y, gid, width, height, bins);
}

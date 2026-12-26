/// Metal source compiled at run time, so SwiftPM and Xcode builds need no shader build step.
enum MergeShaders {
    static let source = #"""
#include <metal_stdlib>
using namespace metal;

constant float3 lumaWeights = float3(0.2289746f, 0.6917385f, 0.0792869f);

struct WarpParams { float4 row0; float4 row1; float4 row2; uint width; uint height; uint identity; uint pad; };
struct WeightParams { float exposurePower; float sharpnessPower; uint isReference; uint pad; };
struct MotionParams { uint base; uint useFineBand; uint radius; uint pad; };
struct LevelParams { uint width; uint height; uint level; uint isLast; float detailGain; uint pad0; uint pad1; uint pad2; };

static float3 encodeSRGB(float3 v) {
    float3 a = abs(v);
    float3 low = a * 12.92f;
    float3 high = 1.055f * pow(max(a, float3(0.0031308f)), float3(1.0f / 2.4f)) - 0.055f;
    return select(high, low, a <= float3(0.0031308f)) * sign(v);
}

static float cubicWeight(float t) {
    t = fabs(t);
    if (t < 1.0f) { return ((1.5f * t - 2.5f) * t) * t + 1.0f; }
    if (t < 2.0f) { return ((-0.5f * t + 2.5f) * t - 4.0f) * t + 2.0f; }
    return 0.0f;
}

/// Resample a linear frame into reference coordinates; alpha records coverage.
kernel void mergeWarp(device const half4 *source [[buffer(0)]],
                      constant WarpParams &p [[buffer(1)]],
                      texture2d<float, access::write> output [[texture(0)]],
                      uint2 gid [[thread_position_in_grid]]) {
    int w = int(p.width), h = int(p.height);
    if (p.identity != 0) {
        float3 c = float3(source[gid.y * p.width + gid.x].xyz);
        output.write(float4(encodeSRGB(clamp(c, 0.0f, 8.0f)), 1.0f), gid);
        return;
    }
    float3 q = float3(float(gid.x) + 0.5f, float(gid.y) + 0.5f, 1.0f);
    float d = dot(p.row2.xyz, q);
    float2 s = float2(dot(p.row0.xyz, q), dot(p.row1.xyz, q)) / d - 0.5f;
    if (!(s.x >= 0.0f && s.y >= 0.0f && s.x <= float(w - 1) && s.y <= float(h - 1))) {
        s = clamp(s, float2(0.0f), float2(float(w - 1), float(h - 1)));
        float3 edge = float3(source[uint(s.y + 0.5f) * p.width + uint(s.x + 0.5f)].xyz);
        output.write(float4(encodeSRGB(clamp(edge, 0.0f, 8.0f)), 0.0f), gid);
        return;
    }
    float2 base = floor(s), f = s - base;
    float3 sum = float3(0.0f), low = float3(1e6f), high = float3(-1e6f);
    float total = 0.0f;
    for (int j = -1; j <= 2; j++) {
        int y = clamp(int(base.y) + j, 0, h - 1);
        float wy = cubicWeight(float(j) - f.y);
        for (int i = -1; i <= 2; i++) {
            int x = clamp(int(base.x) + i, 0, w - 1);
            float3 c = float3(source[uint(y) * p.width + uint(x)].xyz);
            float k = wy * cubicWeight(float(i) - f.x);
            sum += c * k; total += k;
            low = min(low, c); high = max(high, c);
        }
    }
    float3 value = clamp(sum / total, low, high);
    output.write(float4(encodeSRGB(clamp(value, 0.0f, 8.0f)), 1.0f), gid);
}

/// Band-pass energy. It skips the finest octave so sensor noise is not mistaken for detail.
kernel void mergeDetail(texture2d<float, access::sample> image [[texture(0)]],
                        texture2d<float, access::write> output [[texture(1)]],
                        uint2 gid [[thread_position_in_grid]]) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::nearest);
    float2 uv = (float2(gid) + 0.5f) / float2(float(output.get_width()), float(output.get_height()));
    float fine = dot(image.sample(s, uv, level(1.0f)).rgb, lumaWeights);
    float coarse = dot(image.sample(s, uv, level(3.0f)).rgb, lumaWeights);
    output.write(float4(fabs(fine - coarse), 0.0f, 0.0f, 0.0f), gid);
}

/// Movement check, step 1. Both frames have matched exposure. Stores what is needed for a local
/// correlation of texture (xyz) and the largest channel difference in tone (w), at reduced size.
kernel void mergeCompare(texture2d<float, access::sample> matched [[texture(0)]],
                         texture2d<float, access::sample> reference [[texture(1)]],
                         texture2d<float, access::write> output [[texture(2)]],
                         constant MotionParams &p [[buffer(0)]],
                         uint2 gid [[thread_position_in_grid]]) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::nearest);
    float2 uv = (float2(gid) + 0.5f) / float2(float(output.get_width()), float(output.get_height()));
    // Fine bands see small movements. Crisp uses coarse ones, because focus blur also changes fine detail.
    float first = float(p.base) + (p.useFineBand != 0 ? 1.0f : 3.0f);
    float m = dot(clamp(matched.sample(s, uv, level(first)).rgb, 0.0f, 1.0f), lumaWeights)
            - dot(clamp(matched.sample(s, uv, level(first + 2.0f)).rgb, 0.0f, 1.0f), lumaWeights);
    float r = dot(clamp(reference.sample(s, uv, level(first)).rgb, 0.0f, 1.0f), lumaWeights)
            - dot(clamp(reference.sample(s, uv, level(first + 2.0f)).rgb, 0.0f, 1.0f), lumaWeights);
    float toneLevel = float(p.base) + (p.useFineBand != 0 ? 1.0f : 4.0f);
    float3 a = clamp(matched.sample(s, uv, level(toneLevel)).rgb, 0.0f, 1.0f);
    float3 b = clamp(reference.sample(s, uv, level(toneLevel)).rgb, 0.0f, 1.0f);
    float3 d = abs(a - b);
    // RAW highlight roll-off differs with exposure, so near-white tones need more room.
    float tolerance = (p.useFineBand != 0 ? 1.0f : 1.5f) + 2.0f * smoothstep(0.85f, 1.0f, max(b.x, max(b.y, b.z)));
    // Scaled up to keep small products precise in half-float storage.
    output.write(float4(m * r * 256.0f, m * m * 256.0f, r * r * 256.0f, max(d.x, max(d.y, d.z)) / tolerance), gid);
}

/// Step 2: 1 where the frames disagree. Correlation catches fur over fur, where tone barely changes.
kernel void mergeMotion(texture2d<float, access::sample> compared [[texture(0)]],
                        texture2d<float, access::write> output [[texture(1)]],
                        uint2 gid [[thread_position_in_grid]]) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::nearest);
    float2 uv = (float2(gid) + 0.5f) / float2(float(output.get_width()), float(output.get_height()));
    float4 c = compared.sample(s, uv, level(4.0f));
    float noise = 0.005f * 0.005f * 256.0f;
    float correlation = (c.x + noise) / (sqrt(max(c.y * c.z, 0.0f)) + noise);
    // Faint texture is mostly noise, and noise never correlates.
    float textured = smoothstep(0.006f, 0.012f, sqrt(max(c.y, c.z) / 256.0f));
    float tone = compared.sample(s, uv, level(2.0f)).w;
    float motion = max(smoothstep(0.05f, 0.10f, tone), (1.0f - smoothstep(0.45f, 0.70f, correlation)) * textured);
    output.write(float4(motion, 0.0f, 0.0f, 0.0f), gid);
}

/// Step 3: grow and join moved areas so a subject is taken whole. Run twice.
kernel void mergeGrow(texture2d<float, access::sample> motion [[texture(0)]],
                      texture2d<float, access::write> output [[texture(1)]],
                      constant MotionParams &p [[buffer(0)]],
                      uint2 gid [[thread_position_in_grid]]) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::nearest);
    float2 size = float2(float(output.get_width()), float(output.get_height()));
    float2 uv = (float2(gid) + 0.5f) / size;
    float value = motion.sample(s, uv, level(1.0f)).x;
    for (int ring = 1; ring <= 2; ring++) {
        for (int i = 0; i < 8; i++) {
            float angle = (float(i) + 0.5f * float(ring)) * 0.78539816f;
            float2 offset = float2(cos(angle), sin(angle)) * float(p.radius) * 0.5f * float(ring);
            value = max(value, motion.sample(s, uv + offset / size, level(1.0f)).x);
        }
    }
    value = max(value, smoothstep(0.35f, 0.60f, motion.sample(s, uv, level(5.0f)).x));
    output.write(float4(value, 0.0f, 0.0f, 0.0f), gid);
}

/// Replace moved or uncovered areas with the reference photo, developed at this frame's exposure.
/// Alpha is how far this frame itself was used.
kernel void mergeCompose(texture2d<float, access::sample> frame [[texture(0)]],
                         texture2d<float, access::sample> replacement [[texture(1)]],
                         texture2d<float, access::sample> motion [[texture(2)]],
                         texture2d<float, access::write> output [[texture(3)]],
                         uint2 gid [[thread_position_in_grid]]) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::nearest);
    float2 uv = (float2(gid) + 0.5f) / float2(float(output.get_width()), float(output.get_height()));
    float4 c = frame.sample(s, uv, level(0.0f));
    float trust = c.w * (1.0f - smoothstep(0.05f, 0.50f, motion.sample(s, uv, level(2.0f)).x));
    output.write(float4(mix(replacement.sample(s, uv, level(0.0f)).rgb, c.rgb, trust), trust), gid);
}

/// composed: frame at its own exposure, with moved areas already replaced.
kernel void mergeWeight(texture2d<float, access::sample> composed [[texture(0)]],
                        texture2d<float, access::sample> reference [[texture(1)]],
                        texture2d<float, access::sample> detail [[texture(2)]],
                        texture2d<float, access::sample> referenceDetail [[texture(3)]],
                        texture2d<float, access::write> output [[texture(4)]],
                        constant WeightParams &p [[buffer(0)]],
                        uint2 gid [[thread_position_in_grid]]) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::nearest);
    float2 uv = (float2(gid) + 0.5f) / float2(float(output.get_width()), float(output.get_height()));
    float weight = 1.0f;
    if (p.exposurePower > 0.0f) {
        float3 c = composed.sample(s, uv, level(1.0f)).rgb;
        float centered = (dot(c, lumaWeights) - 0.5f) / 0.22f;
        float exposed = exp(-0.5f * centered * centered);
        exposed *= 1.0f - 0.98f * smoothstep(0.90f, 1.0f, max(c.x, max(c.y, c.z)));
        weight = pow(max(exposed, 1e-4f), p.exposurePower);
    }
    if (p.isReference != 0) {
        weight = max(weight, 1e-3f);
    } else {
        float trust = composed.sample(s, uv, level(2.0f)).w;
        // A clipped reference has no detail to lend, and would turn gray when darkened.
        float3 r = reference.sample(s, uv, level(1.0f)).rgb;
        weight *= 1.0f - 0.98f * (1.0f - trust) * smoothstep(0.95f, 1.0f, max(r.x, max(r.y, r.z)));
        if (p.sharpnessPower > 0.0f) {
            float a = detail.sample(s, uv, level(4.0f)).x + 0.004f;
            float b = referenceDetail.sample(s, uv, level(4.0f)).x + 0.004f;
            weight *= clamp(pow(mix(1.0f, a / b, trust), p.sharpnessPower), 1e-3f, 1e3f);
        }
    }
    output.write(float4(weight, 0.0f, 0.0f, 0.0f), gid);
}

/// Add one frame's weighted Laplacian level to the running sum.
kernel void mergeAccumulate(texture2d<float, access::sample> image [[texture(0)]],
                            texture2d<float, access::sample> weights [[texture(1)]],
                            device float4 *sum [[buffer(0)]],
                            constant LevelParams &p [[buffer(1)]],
                            uint2 gid [[thread_position_in_grid]]) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::nearest);
    float2 uv = (float2(gid) + 0.5f) / float2(float(p.width), float(p.height));
    float3 value = image.sample(s, uv, level(float(p.level))).rgb;
    if (p.isLast == 0) { value -= image.sample(s, uv, level(float(p.level + 1))).rgb; }
    float weight = weights.sample(s, uv, level(float(p.level))).x;
    sum[gid.y * p.width + gid.x] += float4(value * weight, weight);
}

/// Rebuild from coarse to fine. `coarser` is ignored for the last level.
kernel void mergeCollapse(device const float4 *sum [[buffer(0)]],
                          constant LevelParams &p [[buffer(1)]],
                          texture2d<float, access::sample> coarser [[texture(0)]],
                          texture2d<float, access::write> output [[texture(1)]],
                          uint2 gid [[thread_position_in_grid]]) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float4 a = sum[gid.y * p.width + gid.x];
    float3 value = a.xyz / max(a.w, 1e-9f);
    if (p.isLast == 0) {
        float2 uv = (float2(gid) + 0.5f) / float2(float(p.width), float(p.height));
        value = value * p.detailGain + coarser.sample(s, uv).rgb;
    }
    output.write(float4(value, 1.0f), gid);
}

kernel void mergeStore(texture2d<float, access::read> image [[texture(0)]],
                       device ushort4 *output [[buffer(0)]],
                       constant LevelParams &p [[buffer(1)]],
                       uint2 gid [[thread_position_in_grid]]) {
    float3 c = clamp(image.read(gid).rgb, 0.0f, 1.0f);
    output[gid.y * p.width + gid.x] = ushort4(ushort3(c * 65535.0f + 0.5f), ushort(65535));
}
"""#
}

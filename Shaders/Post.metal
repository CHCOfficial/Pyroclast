#include "Shared.h"

kernel void resolveVolume(texture2d<half> current [[texture(0)]],
                          texture2d<half> currentMeta [[texture(1)]],
                          texture2d<half> history [[texture(2)]],
                          texture2d<half> historyMeta [[texture(3)]],
                          texture2d<half, access::write> result [[texture(4)]],
                          array<texture3d<half>, MaxVolumes> velocities [[texture(5)]],
                          constant Frame &frame [[buffer(0)]],
                          constant Volume *volumes [[buffer(1)]],
                          uint2 id [[thread_position_in_grid]]) {
    uint2 dimensions = frame.viewport.xy;
    if (any(id >= dimensions)) return;
    float4 value = float4(current.read(id));
    float4 meta = float4(currentMeta.read(id));
    if (!enabled(frame, HistoryValid) || meta.x >= 998.0f || (value.a < 0.012f && meta.z < 0.02f)) {
        result.write(half4(value), id);
        return;
    }
    float2 uv = (float2(id) + 0.5f) / float2(dimensions);
    float3 world = frame.eyeTime.xyz + viewRay(uv, frame) * meta.x;
    float3 previousWorld = world;
    bool track = enabled(frame, SmokeMotionEnabled);
    if (track && frame.previousEye.w > 0.0f && meta.w >= 1.0f) {
        uint index = uint(meta.w) - 1u;
        constant Volume &volume = volumes[index];
        float3 position = gridUV(world, volume);
        if (all(position >= 0.0f) && all(position <= 1.0f)) {
            float3 velocity = float3(velocities[index].sample(LinearEdge, position).xyz);
            float influence = mix(1.0f, 0.30f, saturate(meta.z * 1.8f));
            previousWorld -= velocity * (frame.previousEye.w * influence);
        }
    }
    float4 projected = frame.previousViewProjection * float4(previousWorld, 1);
    float2 previous = (projected.xy / max(0.01f, projected.w)) * float2(0.5f, -0.5f) + 0.5f;
    if (projected.w <= 0 || any(previous < 0) || any(previous > 1)) {
        result.write(half4(value), id);
        return;
    }
    float4 oldMeta = float4(historyMeta.sample(PointEdge, previous));
    float4 oldValue = float4(history.sample(LinearEdge, previous));
    float depth = distance(previousWorld, frame.previousEye.xyz);
    float opacityDelta = abs(value.a - oldValue.a);
    float positionDelta = abs(depth - oldMeta.x);
    float heatDelta = abs(meta.z - oldMeta.z);
    bool sameVolume = !track || oldMeta.w == meta.w;
    bool visible = sameVolume && oldMeta.y + 0.13f >= depth && meta.y + 0.13f >= meta.x;
    float threshold = 0.21f + 0.018f * depth;
    if (visible && positionDelta < threshold && opacityDelta < 0.17f && heatDelta < 0.15f) {
        float4 lo = value, hi = value;
        for (uint i = 0; i < 4u; ++i) {
            constexpr int2 offsets[4] = { int2(-1, 0), int2(1, 0), int2(0, -1), int2(0, 1) };
            uint2 neighbor = uint2(clamp(int2(id) + offsets[i], int2(0), int2(dimensions) - 1));
            float4 n = float4(current.read(neighbor));
            lo = min(lo, n);
            hi = max(hi, n);
        }
        float confidence = (1.0f - opacityDelta / 0.17f) * (1.0f - positionDelta / threshold);
        float alpha = confidence * mix(0.70f, 0.21f, saturate(meta.z * 1.7f));
        value = mix(value, clamp(oldValue, lo, hi), alpha);
    }
    result.write(half4(value), id);
}

struct Reconstruction {
    float4 volume;
    float heat;
    float representative;
};

inline Reconstruction upsampleVolume(texture2d<half> color, texture2d<half> metadata,
                                      float2 uv, float opaqueDepth, constant Frame &frame) {
    uint2 size = frame.viewport.xy;
    float2 p = uv * float2(size) - 0.5f;
    int2 start = int2(floor(p));
    float2 f = fract(p);
    float4 integrated = 0;
    float heat = 0.0f;
    float distanceSum = 0.0f;
    float distanceWeight = 0.0f;
    float weight = 0.0f;
    for (uint i = 0; i < 4u; ++i) {
        int2 d = int2(i & 1u, i >> 1u);
        uint2 coord = uint2(clamp(start + d, int2(0), int2(size) - 1));
        float4 meta = float4(metadata.read(coord));
        float4 volume = float4(color.read(coord));
        float2 factor = mix(1.0f - f, f, float2(d));
        float geometryDelta = abs(opaqueDepth - meta.y);
        float behind = meta.x - opaqueDepth;
        if (behind > 0.27f && meta.x < 998.0f) continue;
        float tap = factor.x * factor.y * (geometryDelta < (0.16f + 0.032f * opaqueDepth) ? 1.0f : 0.016f);
        integrated += volume * tap;
        heat += meta.z * tap;
        if (meta.x < 998.0f) {
            distanceSum += meta.x * tap;
            distanceWeight += tap;
        }
        weight += tap;
    }
    return { integrated / max(weight, 0.007f), heat / max(weight, 0.007f),
             distanceWeight > 0.0f ? distanceSum / distanceWeight : SceneInfinity };
}

fragment half4 compositeFragment(Fullscreen input [[stage_in]],
                                 constant Frame &frame [[buffer(0)]],
                                 constant Volume *events [[buffer(1)]],
                                 texture2d<half> scene [[texture(0)]],
                                 texture2d<float> geometry [[texture(1)]],
                                 texture2d<half> volume [[texture(2)]],
                                 texture2d<half> metadata [[texture(3)]]) {
    float2 uv = input.uv;
    float depth = geometry.sample(PointEdge, uv).r;
    uint debugMode = frame.options.w;
    float4 medium = 0;
    float2 offset = 0;
    float3 ray = viewRay(uv, frame);
    if (frame.options.x > 0) {
        if (enabled(frame, VolumesEnabled) && debugMode != 10u) {
            Reconstruction reconstructed = upsampleVolume(volume, metadata, uv, depth, frame);
            medium = reconstructed.volume;
            if (enabled(frame, HeatEnabled) && debugMode == 0u && reconstructed.heat > 0.018f) {
                float3 p = frame.eyeTime.xyz + ray * reconstructed.representative;
                float time = frame.eyeTime.w;
                float2 movement = sin(p.xy * float2(8.1f, 8.4f) + p.z * 3.6f + time * float2(2.8f, -3.9f))
                    + 0.33f * cos(p.zy * 16.6f - time * 2.0f);
                offset += movement * (0.0019f * min(1.2f, reconstructed.heat) * (1.0f - medium.a));
            }
        }
        if (enabled(frame, ShockEnabled) && debugMode == 0u) {
            for (uint i = 0; i < frame.options.x; ++i) {
                constant Volume &event = events[i];
                float age = event.maximum.w;
                if (age <= 0 || age >= 0.63f || event.appearance.y < 0.25f) continue;
                float3 center = event.originSize.xyz + float3(0, 0.7f, 0) * event.originSize.w;
                float3 relative = center - frame.eyeTime.xyz;
                float along = dot(ray, relative);
                if (along < 0 || along > depth) continue;
                float3 normal = ray * along - relative;
                float radius = (1.0f + age * 24.0f) * event.originSize.w * (0.74f + event.dynamics.x * 0.26f);
                float band = (length(normal) - radius) / (0.23f + age * 0.55f);
                float effect = exp(-band * band * 0.95f) * (1.0f - smoothstep(0.08f, 0.63f, age));
                float2 sideways = float2(dot(normal, frame.rightTanY.xyz), -dot(normal, frame.upExposure.xyz));
                offset += sideways * (0.0050f * event.appearance.y * effect / max(radius, 0.25f));
            }
        }
    }

    float2 refracted = uv + offset;
    if (dot(offset, offset) > 1e-8f && abs(geometry.sample(PointEdge, refracted).r - depth) > (0.5f + depth * 0.04f)) {
        refracted = uv;
    }
    float3 background = float3(scene.sample(LinearEdge, refracted).rgb);
    if (debugMode != 0u) background = background * 0.19f + 0.012f;
    float3 color = medium.rgb + background * (1.0f - medium.a);
    if (enabled(frame, ShowMarker) && debugMode == 0u && ray.y < -0.001f) {
        float hit = (frame.marker.y - frame.eyeTime.y) / ray.y;
        if (hit > 0.0f && hit < depth + 0.16f) {
            float2 d = (frame.eyeTime.xyz + ray * hit - frame.marker.xyz).xz;
            float r = length(d);
            float ring = (1.0f - smoothstep(0.018f, 0.046f, abs(r - 0.55f)))
                * step(0.32f, fract((atan2(d.y, d.x) + Pi) * (2.0f / Pi)));
            float center = (1.0f - smoothstep(0.020f, 0.042f, min(abs(d.x), abs(d.y)))) * (1.0f - smoothstep(0.10f, 0.15f, r));
            color += float3(0.38f, 0.21f, 0.10f) * max(ring, center) * (1.0f - medium.a);
        }
    }
    return half4(half3(color), 1);
}

kernel void bloomExtract(texture2d<half> image [[texture(0)]],
                         texture2d<half, access::write> target [[texture(1)]],
                         uint2 id [[thread_position_in_grid]]) {
    uint2 size = uint2(target.get_width(), target.get_height());
    if (any(id >= size)) return;
    float2 texel = 1.0f / float2(image.get_width(), image.get_height());
    float2 uv = (float2(id) + 0.5f) / float2(size);
    half3 col = 0;
    for (uint i = 0; i < 4u; ++i) {
        float2 delta = (float2(i & 1u, i >> 1u) * 2.0f - 1.0f) * texel;
        half3 point = image.sample(LinearEdge, uv + delta).rgb;
        half bright = max(point.r, max(point.g, point.b));
        col += point * (max(0.0h, bright - 1.18h) / max(bright, 0.01h));
    }
    target.write(half4(col * 0.25h, 0), id);
}

kernel void bloomBlur(texture2d<half> source [[texture(0)]],
                      texture2d<half, access::write> target [[texture(1)]],
                      constant uint &vertical [[buffer(0)]],
                      uint2 id [[thread_position_in_grid]]) {
    uint2 size = uint2(target.get_width(), target.get_height());
    if (any(id >= size)) return;
    float2 pos = (float2(id) + 0.5f) / float2(size);
    float2 direction = (vertical != 0 ? float2(0, 1.0f / size.y) : float2(1.0f / size.x, 0)) * 1.33f;
    half4 c = source.sample(LinearEdge, pos) * 0.227027h;
    c += (source.sample(LinearEdge, pos + direction * 1.384615f)
          + source.sample(LinearEdge, pos - direction * 1.384615f)) * 0.316216h;
    c += (source.sample(LinearEdge, pos + direction * 3.230769f)
          + source.sample(LinearEdge, pos - direction * 3.230769f)) * 0.070270h;
    target.write(c, id);
}

fragment half4 toneFragment(Fullscreen input [[stage_in]], constant Frame &frame [[buffer(0)]],
                             texture2d<half> hdr [[texture(0)]], texture2d<half> bloom [[texture(1)]]) {
    float3 c = float3(hdr.sample(LinearEdge, input.uv).rgb);
    if (enabled(frame, BloomEnabled) && frame.options.w == 0u) c += float3(bloom.sample(LinearEdge, input.uv).rgb) * 0.073f;
    c *= exp2(frame.upExposure.w);
    // Neutral shoulder with a restrained luminance-based highlight desaturation.
    float peak = max(c.r, max(c.g, c.b));
    float luminance = dot(c, float3(0.2126f, 0.7152f, 0.0722f));
    c = mix(c, float3(luminance), 0.28f * smoothstep(1.4f, 9.0f, peak));
    c = saturate((c * (2.51f * c + 0.03f)) / (c * (2.43f * c + 0.59f) + 0.14f));
    float vignette = 1.0f - dot(input.uv - 0.5f, input.uv - 0.5f) * 0.115f;
    return half4(half3(c * vignette), 1);
}

#include "Shared.h"

constant bool MultipleVolumes [[function_constant(0)]];

struct Medium {
    float extinction;
    float3 source;
    float heat;
};

inline Medium sampleMedium(float4 field, float4 cached, float3 broad, float3 detail,
                           constant Volume &volume, constant Frame &frame, float phase, uint debugMode) {
    float age = volume.maximum.w;
    float density = field.x;
    float temperature = field.y;
    float fuel = field.z;
    float dusty = volume.appearance.x;
    float fade = 1.0f - smoothstep(volume.appearance.z * 0.80f, volume.appearance.z, age);
    float combustionVein = 1.0f;
    if (enabled(frame, DetailEnabled) && debugMode != 11u) {
        float billows = broad.y * 0.66f + detail.y * 0.25f + detail.z * 0.09f;
        float cavity = 1.0f - smoothstep(0.23f, 0.63f, billows);
        float shield = smoothstep(0.25f, 0.92f, density);
        density = max(0.0f, density * (1.25f + billows * 0.73f) - cavity * (0.23f + dusty * 0.10f))
            * mix(0.70f, 1.35f, shield);
        float hotDetail = detail.x * 0.61f + broad.x * 0.19f + detail.y * 0.20f;
        combustionVein = smoothstep(0.39f, 0.65f, hotDetail);
        temperature *= mix(0.58f, 1.33f, combustionVein);
        fuel *= mix(0.51f, 1.19f, detail.y);
    }

    float heat = max(0.0f, temperature - 0.49f);
    float reaction = smoothstep(0.016f, 0.27f, fuel) * smoothstep(0.55f, 1.20f, temperature);
    float soot = density * fade * (1.0f - 0.71f * reaction * combustionVein * (1.0f - dusty));
    float3 pigment = mix(float3(0.49f, 0.53f, 0.60f), float3(0.77f, 0.57f, 0.39f), dusty);
    float3 ambient = float3(0.082f, 0.097f, 0.125f) * (0.52f + cached.x * 0.65f);
    float3 sun = float3(0.62f, 0.71f, 0.83f) * cached.x * frame.sunLight.w * phase;
    float3 bounce = float3(1.0f, 0.26f, 0.054f) * min(0.66f, cached.y * 0.28f) * frame.optical.z;
    float lit = soot * (0.65f + 0.47f * frame.optical.y) * frame.optical.x;
    float extinction = soot * frame.optical.y * (1.57f + 0.31f * dusty) + heat * 0.22f;
    float initial = exp(-age * age * 30.0f);
    float emission = min(8.0f, heat * heat * (0.22f + 2.42f * reaction + 0.97f * initial))
        * (0.085f + 1.12f * sq(combustionVein)) * fade * frame.optical.z * (1.0f - 0.81f * dusty);
    float3 source = lit * pigment * (ambient + sun + bounce) + hotColor(temperature * 0.83f) * emission;

    switch (debugMode) {
        case 1: source = extinction * (heatmap(density * 0.55f) * 0.8f + 0.05f); break;
        case 2: extinction = max(extinction, heat * 0.70f); source = extinction * heatmap(temperature * 0.36f); break;
        case 3: extinction = max(extinction, fuel * 0.87f); source = extinction * mix(float3(0.1f, 0.43f, 0.22f), hotColor(temperature), saturate(fuel)); break;
        case 7: source = extinction * (cached.x * float3(0.41f, 0.81f, 1.0f) + bounce); break;
        case 11: source = extinction * mix(float3(0.16f, 0.32f, 0.52f), float3(1.0f, 0.51f, 0.14f), saturate(temperature * 0.45f)); break;
        default: break;
    }
    return { extinction, source, heat * fade };
}

inline float phaseWeight(float cosine, float g) {
    float bottom = max(0.14f, 1.0f + g * g - 2.0f * g * cosine);
    return (1.0f - g * g) * rsqrt(bottom) / bottom;
}

kernel void projectOccupiedBounds(constant Frame &frame [[buffer(0)]],
                                  constant Volume *volumes [[buffer(1)]],
                                  const device uint *bounds [[buffer(2)]],
                                  device float4 *rects [[buffer(3)]],
                                  uint index [[thread_position_in_grid]]) {
    constant Volume &volume = volumes[index];
    uint base = uint(volume.minimum.w) * 6;
    if (bounds[base] == 0xffffffffu) {
        rects[index] = float4(-2, -2, -1, -1);
        return;
    }
    uint cells = volume.state.y / 2;
    uint3 lo = uint3(bounds[base], bounds[base + 1], bounds[base + 2]);
    uint3 hi = uint3(bounds[base + 3], bounds[base + 4], bounds[base + 5]) + 1u;
    float3 span = volume.maximum.xyz - volume.minimum.xyz;
    float3 first = volume.minimum.xyz + span * (float3(lo) / float(cells));
    float3 last = volume.minimum.xyz + span * (float3(hi) / float(cells));
    float2 dimensions = float2(frame.viewport.xy);
    float2 minimum = float2(1e8f);
    float2 maximum = float2(-1e8f);
    for (uint corner = 0; corner < 8; ++corner) {
        float3 point = select(first, last, bool3(corner & 1u, corner & 2u, corner & 4u));
        float4 clip = frame.viewProjection * float4(point, 1.0f);
        // A bound that crosses the near plane can cover the entire viewport.
        if (clip.z <= 0.0f || clip.w <= 0.0f) {
            rects[index] = float4(0.0f, 0.0f, dimensions);
            return;
        }
        float2 pixels = (clip.xy / clip.w * float2(0.5f, -0.5f) + 0.5f) * dimensions;
        minimum = min(minimum, pixels);
        maximum = max(maximum, pixels);
    }
    rects[index] = float4(minimum - 1.0f, maximum + 1.0f);
}

kernel void classifyVolumeTiles(constant Frame &frame [[buffer(0)]],
                                const device float4 *rects [[buffer(3)]],
                                device uint *masks [[buffer(4)]],
                                uint2 tile [[thread_position_in_grid]]) {
    float2 lo = float2(tile * VolumeTileSize);
    float2 hi = lo + float2(VolumeTileSize);
    uint mask = 0;
    for (uint index = 0; index < frame.options.x; ++index) {
        float4 rect = rects[index];
        if (all(rect.xy <= hi) && all(rect.zw >= lo)) mask |= 1u << index;
    }
    uint columns = (frame.viewport.x + VolumeTileSize.x - 1u) / VolumeTileSize.x;
    masks[tile.y * columns + tile.x] = mask;
}

kernel void marchVolume(array<texture3d<half>, MaxVolumes> fields [[texture(0)]],
                        array<texture3d<half>, MaxVolumes> lighting [[texture(10)]],
                        array<texture3d<half>, MaxVolumes> velocities [[texture(20)]],
                        texture2d<float> geometry [[texture(30)]],
                        texture3d<half> noise [[texture(31)]],
                        texture2d<half, access::write> output [[texture(32)]],
                        texture2d<half, access::write> metadata [[texture(33)]],
                        constant Frame &frame [[buffer(0)]],
                        constant Volume *volumes [[buffer(1)]],
                        const device uint *tileMasks [[buffer(2)]],
                        uint2 id [[thread_position_in_grid]]) {
    uint2 dimensions = frame.viewport.xy;
    if (any(id >= dimensions)) return;
    float2 uv = (float2(id) + 0.5f) / float2(dimensions);
    float sceneDepth = geometry.sample(PointEdge, uv).r;
    uint tileMask = 0xffffffffu;
    if (enabled(frame, CullVolumeTiles)) {
        uint2 tile = id / VolumeTileSize;
        uint columns = (dimensions.x + VolumeTileSize.x - 1u) / VolumeTileSize.x;
        tileMask = tileMasks[tile.y * columns + tile.x];
        if (tileMask == 0u) {
            output.write(half4(0), id);
            metadata.write(half4(half(SceneInfinity), half(sceneDepth), 0, 0), id);
            return;
        }
    }
    float3 eye = frame.eyeTime.xyz;
    float3 ray = viewRay(uv, frame);
    float2 intervals[MaxVolumes];
    uint hitIndices[MaxVolumes];
    uint hitCount = 0;
    float begin = SceneInfinity;
    float finish = 0;
    float size = 32.0f;
    float3 edgeColor = 0;
    uint count = MultipleVolumes ? frame.options.x : 1;
    uint mode = frame.options.w;

    for (uint i = 0; i < count; ++i) {
        constant Volume &volume = volumes[i];
        float2 range = boxInterval(eye, ray, volume.minimum.xyz, volume.maximum.xyz);
        range.y = min(range.y, sceneDepth);
        if (range.y <= range.x) continue;
        intervals[hitCount] = range;
        hitIndices[hitCount++] = i;
        begin = min(begin, range.x);
        finish = max(finish, range.y);
        size = min(size, volume.originSize.w);
        if (mode == 5u) {
            float3 p = gridUV(eye + ray * (range.x + 0.002f), volume);
            float3 q = min(abs(p), abs(1.0f - p));
            float m = min(max(q.x, q.y), min(max(q.x, q.z), max(q.y, q.z)));
            edgeColor += float3(0.08f, 0.65f, 0.45f) * (1.0f - smoothstep(0.004f, 0.011f, m));
        }
    }
    if (hitCount == 0) {
        output.write(half4(0), id);
        metadata.write(half4(half(SceneInfinity), half(sceneDepth), 0, 0), id);
        return;
    }

    float step = max(0.093f * size, 16.4f * size / float(frame.options.y));
    float jitter = randomUnit(id.x * 8837u ^ id.y * 9419u ^
                               (enabled(frame, TemporalEnabled) ? (frame.viewport.z % 16u) * 5197u : 0u));
    float t = begin;
    float phase = phaseWeight(dot(ray, frame.sunLight.xyz), frame.optical.w);
    float transmittance = 1.0f;
    float3 light = 0;
    float representative = 0;
    float weight = 0;
    float heat = 0;
    float peak = 0;
    uint dominant = 0;
    uint executed = 0;

    // Measure steps only where a ray overlaps a domain. Empty intervals jump to the next entry.
    for (uint iteration = 0; iteration < frame.options.y * (MultipleVolumes ? 3u : 1u)
         && t < finish && transmittance > 0.014f; ++iteration) {
        float nextEntry = finish;
        float lengthOfStep = min(step, finish - t);
        float at = t + lengthOfStep * (0.12f + 0.76f * jitter);
        float3 p = eye + ray * at;
        float extinction = 0;
        float3 source = 0;
        float sampleHeat = 0;
        bool inVolume = false;
        bool occupied = false;
        for (uint j = 0; j < hitCount; ++j) {
            float2 segment = intervals[j];
            if (at < segment.x) {
                nextEntry = min(nextEntry, segment.x);
                continue;
            }
            if (at >= segment.y) continue;
            inVolume = true;
            uint i = MultipleVolumes ? hitIndices[j] : 0u;
            // Keep the original intervals and step phase for every remaining ray.
            if (MultipleVolumes && (tileMask & (1u << i)) == 0u) continue;
            constant Volume &volume = volumes[i];
            float3 pos = gridUV(p, volume);
            float occupancy = float(lighting[i].sample(PointEdge, pos).z);
            if (occupancy < OccupiedThreshold && mode != 6u) continue;
            occupied = true;
            float3 broad = 0.5f, detail = 0.5f;
            float3 local = (p - volume.originSize.xyz) / volume.originSize.w;
            float age = volume.maximum.w;
            float3 drift = float3(volume.dynamics.z * 0.035f, 0.049f, -0.013f) * age;
            if (enabled(frame, DetailEnabled) && mode != 11u) {
                broad = float3(noise.sample(RepeatNoise, local * 0.129f - drift + 0.33f).rgb);
                float3 warp = (broad.zxy - 0.5f) * float3(1.65f, 1.51f, 1.76f);
                pos += warp * (volume.originSize.w / (volume.maximum.xyz - volume.minimum.xyz));
                detail = float3(noise.sample(RepeatNoise, (local + warp) * 0.340f - drift * 1.41f).rgb);
            }
            float4 raw = float4(fields[i].sample(LinearEdge, pos));
            if (raw.x + 0.24f * raw.y + 0.09f * raw.z < 0.0085f && mode != 6u) continue;
            float4 cached = float4(lighting[i].sample(LinearEdge, pos));
            Medium m = sampleMedium(raw, cached, broad, detail, volume, frame, phase, mode);
            if (mode == 4u) {
                m.source = m.extinction * heatmap(length(float3(velocities[i].sample(LinearEdge, pos).xyz)) * 0.14f);
            } else if (mode == 6u) {
                m.extinction = occupancy * 1.85f;
                m.source = m.extinction * heatmap(occupancy * 0.82f);
            }
            extinction += m.extinction;
            source += m.source;
            sampleHeat += m.heat;
            if (MultipleVolumes && enabled(frame, SmokeMotionEnabled)) {
                float contribution = transmittance * (m.extinction + m.heat * 0.19f);
                if (contribution > peak) {
                    dominant = i;
                    peak = contribution;
                }
            }
        }
        if (!inVolume) {
            t = max(t + lengthOfStep, nextEntry);
            continue;
        }
        if (!occupied) {
            t += min(lengthOfStep * 1.78f, max(lengthOfStep, nextEntry - t));
            continue;
        }

        ++executed;
        float opacity = 1.0f - exp(-max(extinction, 0.0f) * lengthOfStep);
        float response = extinction > 0.0002f ? opacity / extinction : lengthOfStep;
        light += transmittance * source * response;
        float importance = transmittance * opacity + min(0.9f, sampleHeat * 0.17f) * response * transmittance;
        representative += at * importance;
        weight += importance;
        heat += sampleHeat * response * transmittance;
        transmittance *= (1.0f - opacity);
        t += lengthOfStep;
    }

    float alpha = 1.0f - transmittance;
    if (mode == 5u) {
        light = edgeColor + light * 0.19f;
        alpha = max(alpha * 0.35f, saturate(edgeColor.y));
    } else if (mode == 8u) {
        light = mix(float3(0.80f, 0.16f, 0.065f), float3(0.07f, 0.55f, 0.92f), transmittance) * alpha;
    } else if (mode == 9u) {
        light = heatmap(float(executed) / max(1.0f, float(frame.options.y) * 0.65f)) * 0.78f;
        alpha = 0.78f;
    }
    float distance = weight > 1e-5f ? representative / weight : SceneInfinity;
    output.write(half4(half3(min(light, 100.0f)), half(alpha)), id);
    // Keep an exact small integer in the half-precision metadata for the representative velocity lookup.
    float historyVolume = weight > 1e-5f ? float(dominant + 1u) : 0.0f;
    metadata.write(half4(half(distance), half(sceneDepth), half(min(heat, 8.0f)), half(historyVolume)), id);
}

kernel void verifyVolumeMath(device float *output [[buffer(0)]],
                             uint index [[thread_position_in_grid]]) {
    if (index != 0) return;
    float2 outside = boxInterval(float3(0, 0, 4), float3(0, 0, -1), float3(-1), float3(1));
    float2 inside = boxInterval(float3(0), float3(1, 0, 0), float3(-1), float3(1));
    float2 miss = boxInterval(float3(2, 0, 4), float3(0, 0, -1), float3(-1), float3(1));
    output[0] = outside.x;
    output[1] = outside.y;
    output[2] = inside.x;
    output[3] = inside.y;
    output[4] = miss.x > miss.y ? 1.0f : 0.0f;
    output[5] = 1.0f - exp(-0.0f * 2.0f);
    output[6] = exp(-0.6f) * exp(-0.4f);
    output[7] = phaseWeight(0.4f, 0.0f);
}

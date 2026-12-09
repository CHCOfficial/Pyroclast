#include "Shared.h"

inline float3 coherentFlow(float3 p, float age, float seed) {
    // Each component is independent of its corresponding axis and has zero divergence.
    float3 phase = p * 1.25f + float3(0.47f, -0.65f, 0.37f) * age + seed;
    float3 a = sin(phase.yzx) - cos(phase.zxy * 1.13f);
    float3 b = cos(phase.zxy * 2.12f - age * 0.64f) + sin(phase.yzx * 2.49f);
    return a * 0.63f + b * 0.27f;
}

inline float solidDistance(float3 point, constant BoxInstance *props, uint count) {
    float nearest = 80.0f;
    for (uint i = 0; i < count; ++i) {
        float3 q = abs(point - props[i].centerMaterial.xyz) - props[i].extentVariant.xyz;
        float distance = length(max(q, 0.0f)) + min(0.0f, max(q.x, max(q.y, q.z)));
        nearest = min(nearest, distance);
    }
    return nearest;
}

inline float clearTraceFraction(float startDistance, float endDistance) {
    return 0.86f * saturate(startDistance / max(0.001f, startDistance - endDistance));
}

inline float3 surfaceNormal(texture3d<half> motion, float3 uv, float3 span, float dimension) {
    float h = 1.0f / dimension;
    float3 dx = float3(h, 0, 0);
    float3 dy = float3(0, h, 0);
    float3 dz = float3(0, 0, h);
    float3 difference = float3(
        float(motion.sample(LinearEdge, uv + dx).w) - float(motion.sample(LinearEdge, uv - dx).w),
        float(motion.sample(LinearEdge, uv + dy).w) - float(motion.sample(LinearEdge, uv - dy).w),
        float(motion.sample(LinearEdge, uv + dz).w) - float(motion.sample(LinearEdge, uv - dz).w)) / span;
    return difference * rsqrt(max(dot(difference, difference), 1e-8f));
}

kernel void advanceMedia(texture3d<half> media [[texture(0)]],
                         texture3d<half> motion [[texture(1)]],
                         texture3d<half, access::write> nextMedia [[texture(2)]],
                         texture3d<half, access::write> nextMotion [[texture(3)]],
                         texture3d<half> noise [[texture(4)]],
                         constant Volume &volume [[buffer(0)]],
                         constant Lobe *lobes [[buffer(1)]],
                         constant BoxInstance *props [[buffer(2)]],
                         constant uint &propCount [[buffer(3)]],
                         constant BlastPulse *pulses [[buffer(4)]],
                         constant uint &pulseMask [[buffer(5)]],
                         uint3 id [[thread_position_in_grid]]) {
    const float dt = 1.0f / 60.0f;
    uint dimension = volume.state.y;
    if (any(id >= dimension)) return;

    const bool initialize = (volume.state.z & 1u) != 0;
    const bool collision = (volume.state.z & 2u) != 0;
    const bool propCollision = (volume.state.z & 4u) != 0;
    float3 uv = (float3(id) + 0.5f) / float(dimension);
    float3 span = volume.maximum.xyz - volume.minimum.xyz;
    float3 world = volume.minimum.xyz + uv * span;
    float size = volume.originSize.w;
    float3 local = (world - volume.originSize.xyz) / size;
    float age = volume.maximum.w;
    float dust = volume.appearance.x;
    float4 centerMotion = initialize ? float4(0) : float4(motion.read(id));
    // The fourth channel is static per event and travels with the velocity ping-pong buffers.
    float clearance = initialize ? solidDistance(world, props, propCount) : centerMotion.w;
    if ((collision && world.y < 0.0f) || (propCollision && clearance < 0.0f)) {
        nextMedia.write(half4(0), id);
        nextMotion.write(half4(0, 0, 0, half(clearance)), id);
        return;
    }

    float4 previous = float4(0);
    float3 velocity = float3(0);
    if (!initialize) {
        float3 mid = world - centerMotion.xyz * (0.5f * dt);
        if (collision) mid.y = max(mid.y, 0.055f);
        float4 midpoint = float4(motion.sample(LinearEdge, gridUV(mid, volume)));
        if (propCollision && midpoint.w < 0.0f) {
            mid = mix(world, mid, clearTraceFraction(clearance, midpoint.w));
            midpoint = float4(motion.sample(LinearEdge, gridUV(mid, volume)));
        }
        float3 from = world - midpoint.xyz * dt;
        if (collision) from.y = max(from.y, 0.065f);
        float3 back = gridUV(from, volume);
        if (all(back >= 0.0f) && all(back <= 1.0f)) {
            float4 originMotion = float4(motion.sample(LinearEdge, back));
            if (propCollision && originMotion.w < 0.0f) {
                back = mix(uv, back, clearTraceFraction(clearance, originMotion.w));
                originMotion = float4(motion.sample(LinearEdge, back));
                if (originMotion.w < 0.0f) {
                    back = uv;
                    originMotion = centerMotion;
                }
            }
            previous = float4(media.sample(LinearEdge, back));
            velocity = originMotion.xyz;
        }
    }

    // Burn advected fuel through a bounded reaction, then produce soot from consumption.
    float activation = smoothstep(0.17f, 0.62f, previous.y);
    float burned = min(previous.z, previous.z * activation * (1.3f + 1.08f * volume.chemistry.y) * dt);
    float density = previous.x * exp(-0.40f * volume.chemistry.w * dt);
    float temperature = previous.y * exp(-(1.16f + 0.25f * dust) * volume.controls.w * dt);
    float fuel = (previous.z - burned) * (1.0f - 0.31f * dt);
    density += burned * volume.chemistry.z * 1.08f;
    temperature += burned * 0.71f;

    // Spatially displaced lobes supply a coherent expanding crown. Feed timing varies per lobe.
    float source = 0.0f;
    float feed = volume.chemistry.x;
    if (age < feed + 0.30f && dot(local * float3(0.7f, 0.75f, 0.7f),
                                  local * float3(0.7f, 0.75f, 0.7f)) < sq(2.65f + age)) {
        float texelNoise = float(noise.sample(RepeatNoise, local * 0.155f + 0.29f).x);
        for (uint i = 0; i < LobeCount; ++i) {
            float emissionAge = age - lobes[i].motionDelay.w;
            if (emissionAge < 0 || emissionAge >= feed) continue;
            float phase = emissionAge / feed;
            float envelope = (1.0f - phase) * (1.0f - 0.44f * phase);
            float3 center = lobes[i].centerRadius.xyz + lobes[i].motionDelay.xyz * emissionAge * 1.2f;
            float radius = lobes[i].centerRadius.w * (0.88f + 0.22f * phase);
            float3 delta = (local - center) / radius;
            delta.y *= mix(1.0f, 2.60f, dust);
            float influence = sq(saturate(1.13f - dot(delta, delta) + (texelNoise - 0.5f) * 0.78f));
            source += envelope * influence * (i == 0 ? 0.82f : 0.58f);
        }
        source = min(source, 2.15f) * volume.dynamics.w;
        float feedRate = 8.8f / (0.62f + feed);
        density += source * feedRate * (0.37f + 1.22f * dust) * dt;
        temperature += source * feedRate * volume.chemistry.y * (0.57f + texelNoise * 0.78f) * dt;
        fuel += source * feedRate * (1.25f - 0.99f * dust) * dt;
    }

    if (age > 0.07f && age < 0.57f && local.y < 0.40f && dust > 0.2f) {
        float radius = length(local.xz);
        float front = (radius - (0.95f + age * 9.0f)) / 0.62f;
        float dustLift = exp(-front * front) * exp(-max(0.0f, local.y) * 8.0f);
        density += dustLift * dust * volume.appearance.y * (1.0f - age / 0.57f) * 5.8f * dt;
    }

    float material = density + fuel + temperature * 0.22f;
    float live = smoothstep(0.018f, 0.25f, material);
    float3 radial = local - float3(0.0f, 0.25f + 0.35f * volume.dynamics.y, 0.0f);
    radial.y = radial.y * (1.05f - 0.69f * dust) + 0.28f * volume.dynamics.y;
    radial.xz *= volume.appearance.w;
    float radius = max(length(radial), 0.27f);
    float driven = max(live, 0.77f * (1.0f - smoothstep(3.2f + age, 5.1f + age, radius)));
    float3 axis = radial / radius;
    float frontVariation = 0.98f + 0.32f * coherentFlow(axis * 1.5f, age, float(volume.state.x % 31u)).z;
    float kick = 43.0f * frontVariation * volume.dynamics.x * exp(-age * (5.6f - 1.35f * feed))
                 * driven * (0.40f + 0.60f * saturate(radius));
    float3 force = axis * kick;
    float ringRadius = 1.1f + (1.0f - exp(-age * 1.25f)) * 2.35f;
    float2 plane = local.xz;
    float planeRadius = max(length(plane), 0.10f);
    float2 section = float2(planeRadius - ringRadius, local.y - (1.5f + age * 0.73f));
    float ring = 4.4f * volume.controls.z * live * exp(-dot(section, section) * 0.40f)
                 * smoothstep(0.10f, 0.5f, age) * exp(-age * 0.36f);
    float2 roll = float2(section.y, -section.x) * ring;
    force += float3(plane.x / planeRadius * roll.x, roll.y, plane.y / planeRadius * roll.x);
    float seed = 8.0f * randomUnit(volume.state.x);
    force += coherentFlow(local, age, seed) * (5.15f * volume.controls.y * live);
    force.y += 1.85f * volume.controls.x * volume.dynamics.y * min(2.65f, temperature) - dust * 0.69f * live;
    force.x += volume.dynamics.z * 1.3f * (0.25f + 0.75f * live);
    velocity = velocity * exp(-dt * (0.93f + 0.52f * dust)) + force * (dt * size);
    if (pulseMask != 0u && material > 0.002f) velocity += blastImpulse(world, pulses, pulseMask);
    float limit = 16.0f * size;
    velocity *= min(1.0f, limit / max(length(velocity), 0.001f));
    if (collision && world.y < 0.23f * size) velocity.y = max(velocity.y, 0.0f);
    float cells = float(dimension);
    float contact = max(span.x, span.y) * (1.45f / cells);
    if (propCollision && !initialize && clearance < contact && live > 0.0f) {
        float3 normal = surfaceNormal(motion, uv, span, cells);
        float inward = min(0.0f, dot(velocity, normal));
        float blend = 1.0f - smoothstep(contact * 0.25f, contact, clearance);
        velocity -= normal * inward * blend;
    }

    float3 edge = min(uv, 1.0f - uv);
    if (collision && volume.minimum.y < 0) edge.y = min(uv.y + 0.19f, 1.0f - uv.y);
    float fade = smoothstep(0.002f, 0.10f, min(edge.x, min(edge.y, edge.z)));
    float freshAge = source > 0.04f ? 0.0f : min(18.0f, previous.w + dt);
    nextMedia.write(half4(clamp(float4(density * fade, temperature * fade, fuel * fade, freshAge),
                                0.0f, float4(4, 4.6f, 3.2f, 18))), id);
    nextMotion.write(half4(half3(velocity * fade), half(clearance)), id);
}

kernel void clearOccupiedBounds(device uint *bounds [[buffer(2)]],
                                constant uint &dirty [[buffer(3)]],
                                uint slot [[thread_position_in_grid]]) {
    if ((dirty & (1u << slot)) == 0) return;
    for (uint axis = 0; axis < 3; ++axis) {
        bounds[slot * 6 + axis] = 0xffffffffu;
        bounds[slot * 6 + 3 + axis] = 0;
    }
}

kernel void cacheLight(texture3d<half> media [[texture(0)]],
                       texture3d<half, access::write> target [[texture(1)]],
                       constant Volume &volume [[buffer(0)]],
                       constant Frame &frame [[buffer(1)]],
                       device atomic_uint *bounds [[buffer(2)]],
                       uint lane [[thread_index_in_simdgroup]],
                       uint3 id [[thread_position_in_grid]]) {
    uint n = target.get_width();
    if (any(id >= n)) return;
    float3 uv = (float3(id) + 0.5f) / float(n);
    float3 span = volume.maximum.xyz - volume.minimum.xyz;
    float4 field = float4(media.sample(LinearEdge, uv));

    // Take the maximum over a padded footprint to avoid skipping thin filaments.
    float occupancy = field.x + field.y * 0.19f + field.z * 0.10f;
    float nearbyHeat = 0;
    for (uint i = 0; i < 8; ++i) {
        float3 corner = select(float3(-1), float3(1), bool3(i & 1u, i & 2u, i & 4u));
        float4 neighbour = float4(media.sample(LinearEdge, uv + corner * (0.85f / float(n))));
        occupancy = max(occupancy, neighbour.x + neighbour.y * 0.19f + neighbour.z * 0.10f);
        nearbyHeat += sq(max(neighbour.y - 0.38f, 0.0f)) * 0.125f;
    }
    float transmission = 1.0f;
    if (occupancy > 0.013f && enabled(frame, ShadowsEnabled)) {
        float3 dir = frame.sunLight.xyz / span;
        float t = min(span.x, span.y) / float(n) * 0.91f;
        float stride = t;
        float opticalDepth = 0;
        for (uint tap = 0; tap < uint(frame.atmosphere.y); ++tap) {
            float3 sampleP = uv + dir * t;
            if (any(sampleP > 1.0f) || any(sampleP < 0.0f) || opticalDepth > 5.4f) break;
            float4 matter = float4(media.sample(LinearEdge, sampleP));
            opticalDepth += matter.x * stride * 1.83f;
            if (tap < 5) nearbyHeat += sq(max(matter.y - 0.49f, 0.0f)) * 0.13f / (1.0f + t * 1.1f);
            stride *= 1.26f;
            t += stride;
        }
        transmission = exp(-opticalDepth * frame.optical.y);
    }
    half storedOccupancy = half(occupancy);
    target.write(half4(half(transmission), half(nearbyHeat), storedOccupancy, 1.0h), id);
    if (enabled(frame, CullVolumeTiles)) {
        bool live = float(storedOccupancy) >= OccupiedThreshold;
        uint3 lo = live ? id : uint3(0xffffffffu);
        uint3 hi = live ? id : uint3(0);
        uint3 first = uint3(simd_min(lo.x), simd_min(lo.y), simd_min(lo.z));
        uint3 last = uint3(simd_max(hi.x), simd_max(hi.y), simd_max(hi.z));
        if (lane == 0 && first.x != 0xffffffffu) {
            uint base = uint(volume.minimum.w) * 6;
            for (uint axis = 0; axis < 3; ++axis) {
                atomic_fetch_min_explicit(bounds + base + axis, first[axis], memory_order_relaxed);
                atomic_fetch_max_explicit(bounds + base + 3 + axis, last[axis], memory_order_relaxed);
            }
        }
    }
}

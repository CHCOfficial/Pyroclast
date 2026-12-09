#include "Shared.h"

inline float3 boxFaceNormal(float3 point, float3 extent) {
    float3 gap = abs(point) - extent;
    uint axis = gap.x >= gap.y && gap.x >= gap.z ? 0u : (gap.y >= gap.z ? 1u : 2u);
    float3 normal = 0.0f;
    normal[axis] = point[axis] < 0.0f ? -1.0f : 1.0f;
    return normal;
}

inline bool collideWithProps(float3 start, thread float3 &end, thread float3 &velocity,
                            float radius, bool debris, constant BoxInstance *props, uint count) {
    float earliest = 1.0f;
    float3 contact = end;
    float3 normal = 0.0f;
    float3 travel = end - start;
    bool hit = false;
    for (uint i = 0; i < count; ++i) {
        float3 center = props[i].centerMaterial.xyz;
        float3 extent = props[i].extentVariant.xyz + radius;
        float3 lo = center - extent;
        float3 hi = center + extent;
        if (any(max(start, end) < lo) || any(min(start, end) > hi)) continue;
        float3 local = start - center;
        if (all(abs(local) < extent)) {
            normal = boxFaceNormal(local, extent);
            contact = start + normal * dot(abs(normal), extent - abs(local));
            hit = true;
            break;
        }
        float2 intersection = boxInterval(start, travel, lo, hi);
        if (intersection.y <= intersection.x || intersection.x >= earliest) continue;
        float3 point = start + travel * intersection.x;
        float3 face = boxFaceNormal(point - center, extent);
        if (dot(travel, face) >= 0.0f) continue;
        earliest = intersection.x;
        contact = point;
        normal = face;
        hit = true;
    }
    if (!hit) return false;
    end = contact + normal * 0.008f;
    float speed = dot(velocity, normal);
    if (speed < 0.0f) {
        velocity = (velocity - speed * normal) * 0.73f - speed * normal * (debris ? 0.43f : 0.24f);
    }
    return true;
}

kernel void advanceParticles(device Particle *particles [[buffer(0)]],
                             constant Volume &volume [[buffer(1)]],
                             constant BoxInstance *props [[buffer(2)]],
                             constant uint &propCount [[buffer(3)]],
                             constant BlastPulse *pulses [[buffer(4)]],
                             constant uint &pulseMask [[buffer(5)]],
                             uint id [[thread_position_in_grid]]) {
    if (id >= volume.state.w) return;
    const float dt = 1.0f / 60.0f;
    bool debris = (id % 23u) == 0u;
    bool propCollision = (volume.state.z & 4u) != 0u;
    float dust = volume.appearance.x;
    if ((volume.state.z & 1u) != 0u) {
        uint seed = hash32(id ^ volume.state.x);
        float a = randomUnit(seed ^ 0x917b) * 2.0f * Pi;
        float h = mix(0.03f, 0.87f, pow(randomUnit(seed ^ 0xc15b), 1.22f));
        float radius = sqrt(max(0.0f, 1.0f - h * h));
        float3 direction = float3(cos(a) * radius, h, sin(a) * radius);
        direction.y *= (1.0f - dust * 0.42f);
        float size = volume.originSize.w;
        float start = 0.2f + randomUnit(seed ^ 0x71d1) * 0.95f;
        float fast = pow(randomUnit(seed ^ 0x6577), 2.1f);
        float speed = (1.8f + 17.5f * fast) * (0.6f + 0.4f * volume.dynamics.x);
        float duration = 0.48f + randomUnit(seed ^ 0x4043) * (debris ? 4.15f : 2.85f);
        float width = debris ? (0.019f + sq(randomUnit(seed ^ 0x1309)) * 0.077f)
            : (0.004f + sq(randomUnit(seed ^ 0x1309)) * 0.010f);
        float3 position = volume.originSize.xyz + float3(0, 0.61f - dust * 0.45f, 0) * size + direction * start * size;
        float3 velocity = direction * speed * size + float3(0, 1.10f + volume.dynamics.y, 0);
        if (propCollision) collideWithProps(position, position, velocity, width * size, debris, props, propCount);
        particles[id] = { float4(position, duration), float4(velocity, duration),
                          float4(randomUnit(seed), randomUnit(seed ^ 2377u), randomUnit(seed ^ 7753u), width * size) };
        return;
    }

    Particle p = particles[id];
    if (p.positionLife.w <= 0) return;
    float3 velocity = p.velocityDuration.xyz;
    float3 position = p.positionLife.xyz;
    velocity *= exp(-dt * (debris ? 0.62f : 1.35f + p.spinSize.y * 1.85f));
    velocity.y -= (debris ? 9.81f : mix(0.8f, 5.5f, p.spinSize.z)) * dt;
    velocity.x += volume.dynamics.z * dt * (debris ? 0.33f : 1.4f);
    if (pulseMask != 0u) velocity += blastImpulse(position, pulses, pulseMask) * (debris ? 0.35f : 1.15f);
    position += velocity * dt;
    if (propCollision && collideWithProps(p.positionLife.xyz, position, velocity, p.spinSize.w,
                                          debris, props, propCount) && !debris) {
        p.positionLife.w -= 0.065f;
    }
    if ((volume.state.z & 2u) != 0u && position.y < 0.055f) {
        position.y = 0.055f;
        velocity.y = abs(velocity.y) * (debris ? 0.30f : 0.15f);
        velocity.xz *= 0.65f;
        if (!debris) p.positionLife.w -= 0.04f;
    }
    p.positionLife = float4(position, p.positionLife.w - dt);
    p.velocityDuration.xyz = velocity;
    particles[id] = p;
}

struct ParticleVertex {
    float4 position [[position]];
    float2 uv;
    float3 radiance;
    float distance;
    float life;
};

constant float3 fragmentCorners[4] = {
    float3(0.3f, 0.8f, 0.06f), float3(-0.74f, -0.27f, 0.47f),
    float3(0.72f, -0.44f, 0.31f), float3(-0.21f, -0.44f, -0.67f)
};

constant ushort fragmentIndices[12] = {0,1,2, 0,3,1, 0,2,3, 1,3,2};

vertex ParticleVertex particleVertex(uint vid [[vertex_id]], uint index [[instance_id]],
                                     constant Frame &frame [[buffer(0)]],
                                     const device Particle *particles [[buffer(1)]],
                                     constant uint &renderDebris [[buffer(2)]],
                                     constant Volume &volume [[buffer(3)]]) {
    bool debris = renderDebris != 0u;
    uint id = debris ? index * 23u : index;
    Particle p = particles[id];
    if (p.positionLife.w <= 0 || (!debris && id % 23u == 0u)) {
        return { float4(2, 2, 2, 1), float2(0), float3(0), 0, 0 };
    }
    float life = p.positionLife.w / max(0.001f, p.velocityDuration.w);
    float3 world = p.positionLife.xyz;
    float3 rgb;
    float2 uv = 0;
    if (debris) {
        float3 corner = fragmentCorners[fragmentIndices[vid]];
        float angle = (1.0f - life) * mix(3.0f, 24.0f, p.spinSize.z) + 25.0f * p.spinSize.x;
        float2 u = float2(cos(angle), sin(angle));
        float3 offset = float3(corner.x * u.x - corner.z * u.y,
                               corner.y + 0.42f * corner.x * u.y, corner.z * u.x + corner.x * u.y);
        world += offset * p.spinSize.w;
        rgb = mix(float3(0.10f, 0.075f, 0.053f), float3(0.30f, 0.20f, 0.11f), p.spinSize.z)
            * (0.44f + saturate(offset.y) * 1.2f + frame.sunLight.w * 0.21f);
    } else {
        constexpr float2 corners[6] = {
            float2(-1, -1), float2(1, -1), float2(-1, 1), float2(-1, 1), float2(1, -1), float2(1, 1)
        };
        uv = corners[vid];
        float3 projected = p.velocityDuration.xyz - dot(p.velocityDuration.xyz, frame.forwardTanX.xyz) * frame.forwardTanX.xyz;
        float speed = length(projected);
        float3 tangent = speed > 0.035f ? projected / speed : frame.upExposure.xyz;
        float3 crossAxis = normalize(cross(frame.forwardTanX.xyz, tangent));
        float pixelWidth = distance(frame.eyeTime.xyz, world) * 0.00038f;
        float width = max(pixelWidth, p.spinSize.w) * (0.48f + life * 0.52f);
        float streak = width + min(0.19f, speed * 0.010f) * (0.29f + 0.71f * life);
        world += tangent * (uv.y * streak) + crossAxis * (uv.x * width);
        float hot = 0.47f + life * (1.5f + p.spinSize.y * 0.61f) - volume.appearance.x * 0.31f;
        rgb = hotColor(hot) * (0.52f + sq(life) * 2.8f) * (0.46f + p.spinSize.x * 0.56f)
            * (1.0f - volume.appearance.x * 0.71f);
    }
    return { frame.viewProjection * float4(world, 1), uv, rgb, distance(frame.eyeTime.xyz, world), life };
}

inline float smokeVisibility(float2 position, float distance, constant Frame &frame,
                             texture2d<half> volume, texture2d<half> metadata) {
    if (!enabled(frame, VolumesEnabled) || frame.options.w == 10u || frame.options.x == 0u) return 1.0f;
    float2 uv = position / frame.atmosphere.zw;
    float representative = float(metadata.sample(PointEdge, uv).x);
    float opacity = float(volume.sample(LinearEdge, uv).w);
    return 1.0f - opacity * smoothstep(-0.45f, 0.71f, distance - representative);
}

fragment half4 sparkFragment(ParticleVertex input [[stage_in]], constant Frame &frame [[buffer(0)]],
                             texture2d<half> volume [[texture(0)]], texture2d<half> metadata [[texture(1)]]) {
    float mask = saturate(1.0f - abs(input.uv.x)) * saturate(1.0f - abs(input.uv.y));
    float opacity = mask * smoothstep(0.0f, 0.18f, input.life)
        * smokeVisibility(input.position.xy, input.distance, frame, volume, metadata);
    return half4(half3(input.radiance * opacity), 0);
}

fragment half4 debrisFragment(ParticleVertex input [[stage_in]], constant Frame &frame [[buffer(0)]],
                              texture2d<half> volume [[texture(0)]], texture2d<half> metadata [[texture(1)]]) {
    float opacity = smoothstep(0.0f, 0.23f, input.life)
        * smokeVisibility(input.position.xy, input.distance, frame, volume, metadata);
    return half4(half3(input.radiance * opacity), half(opacity));
}

kernel void countParticles(const device Particle *particles [[buffer(0)]],
                           device atomic_uint &total [[buffer(1)]],
                           constant uint &count [[buffer(2)]],
                           constant uint &flags [[buffer(3)]],
                           uint id [[thread_position_in_grid]], uint lane [[thread_index_in_simdgroup]]) {
    uint kind = id % 23u == 0u ? 2u : 1u;
    uint live = id < count && (flags & kind) != 0u && particles[id].positionLife.w > 0 ? 1u : 0u;
    uint groupTotal = simd_sum(live);
    if (lane == 0 && groupTotal > 0) atomic_fetch_add_explicit(&total, groupTotal, memory_order_relaxed);
}

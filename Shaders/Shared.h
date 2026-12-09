#ifndef PYROCLAST_SHARED
#define PYROCLAST_SHARED
#include <metal_stdlib>
using namespace metal;

constant uint MaxVolumes = 10;
constant uint LobeCount = 8;
constant float SceneInfinity = 1000.0f;
constant float Pi = 3.14159265359f;

constant uint VolumesEnabled = 1u << 0;
constant uint ShadowsEnabled = 1u << 1;
constant uint DetailEnabled = 1u << 2;
constant uint TemporalEnabled = 1u << 3;
constant uint HistoryValid = 1u << 4;
constant uint SparksEnabled = 1u << 5;
constant uint DebrisEnabled = 1u << 6;
constant uint ShockEnabled = 1u << 7;
constant uint HeatEnabled = 1u << 8;
constant uint BloomEnabled = 1u << 9;
constant uint ShowMarker = 1u << 10;
constant uint CullVolumeTiles = 1u << 11;
constant uint SmokeMotionEnabled = 1u << 12;
constant uint2 VolumeTileSize = uint2(16, 8);
constant float OccupiedThreshold = 0.0076f;

struct Frame {
    float4x4 viewProjection;
    float4x4 previousViewProjection;
    float4x4 lightViewProjection;
    float4 eyeTime;
    float4 forwardTanX;
    float4 rightTanY;
    float4 upExposure;
    float4 previousEye;   // w = simulated seconds advanced since the last frame
    float4 sunLight;
    float4 optical;       // scattering, extinction, emission, anisotropy
    float4 atmosphere;   // fog, lighting taps, volume detail, active depth edge threshold
    float4 marker;
    uint4 options;       // volume count, march budget, bit flags, diagnostic
    uint4 viewport;      // internal width, height, jitter index, ground material
};

struct Volume {
    float4 minimum;      // world bounds, w = slot index
    float4 maximum;      // w = simulation age (seconds)
    float4 originSize;
    float4 dynamics;     // expansion, lift, wind, intensity
    float4 controls;     // buoyancy, turbulent force, toroidal force, cooling
    float4 chemistry;    // feed time, heat, soot, dissipation
    float4 appearance;   // dust, shock, total duration, horizontal spread
    uint4 state;         // seed, grid size, reset/collision flags, particle count
};

struct Lobe {
    float4 centerRadius;
    float4 motionDelay;
};

struct BlastPulse {
    float4 centerRadius; // world center and expanding front radius
    float4 response;     // inverse half-width, impulse, squared inner and outer radii
};

struct Particle {
    float4 positionLife;
    float4 velocityDuration;
    float4 spinSize;
};

struct BoxInstance {
    float4 centerMaterial;
    float4 extentVariant;
};

constexpr sampler LinearEdge(coord::normalized, address::clamp_to_edge, filter::linear);
constexpr sampler PointEdge(coord::normalized, address::clamp_to_edge, filter::nearest);
constexpr sampler RepeatNoise(coord::normalized, address::repeat, filter::linear);

inline bool enabled(constant Frame &frame, uint flag) {
    return (frame.options.z & flag) != 0;
}

inline uint hash32(uint s) {
    s ^= s >> 16;
    s *= 0x7feb352du;
    s ^= s >> 15;
    s *= 0x846ca68bu;
    return s ^ (s >> 16);
}

inline float randomUnit(uint s) { return float(hash32(s) >> 8) * (1.0f / 16777216.0f); }
inline float sq(float x) { return x * x; }

inline float3 blastImpulse(float3 position, constant BlastPulse *pulses, uint mask) {
    float3 impulse = 0.0f;
    for (; mask != 0; mask &= mask - 1u) {
        constant BlastPulse &pulse = pulses[ctz(mask)];
        float3 delta = position - pulse.centerRadius.xyz;
        float distanceSquared = dot(delta, delta);
        if (distanceSquared < pulse.response.z || distanceSquared > pulse.response.w) continue;
        float distance = sqrt(distanceSquared);
        float weight = saturate(1.0f - abs(distance - pulse.centerRadius.w) * pulse.response.x);
        weight *= weight * (3.0f - 2.0f * weight);
        impulse += delta * (pulse.response.y * weight / max(0.1f, distance));
    }
    return impulse * min(1.0f, 5.0f * rsqrt(max(dot(impulse, impulse), 1.0e-6f)));
}

inline float3 viewRay(float2 uv, constant Frame &frame) {
    float2 screen = uv * float2(2.0f, -2.0f) + float2(-1.0f, 1.0f);
    return normalize(frame.forwardTanX.xyz + screen.x * frame.forwardTanX.w * frame.rightTanY.xyz
                    + screen.y * frame.rightTanY.w * frame.upExposure.xyz);
}

inline float3 gridUV(float3 p, constant Volume &volume) {
    return (p - volume.minimum.xyz) / (volume.maximum.xyz - volume.minimum.xyz);
}

inline float2 boxInterval(float3 origin, float3 direction, float3 lo, float3 hi) {
    // Handle parallel rays without an infinity times zero at the face.
    if (any((abs(direction) < 1e-7f) & ((origin < lo) | (origin > hi)))) return float2(1, -1);
    float3 safe = select(direction, select(float3(-1e-7f), float3(1e-7f), direction >= 0), abs(direction) < 1e-7f);
    float3 a = (lo - origin) / safe;
    float3 b = (hi - origin) / safe;
    float3 nearT = min(a, b);
    float3 farT = max(a, b);
    return float2(max(0.0f, max(nearT.x, max(nearT.y, nearT.z))), min(farT.x, min(farT.y, farT.z)));
}

inline float3 hotColor(float temperature) {
    float3 red = float3(1.0f, 0.085f, 0.018f);
    float3 orange = float3(1.0f, 0.37f, 0.061f);
    float3 yellow = float3(1.0f, 0.76f, 0.27f);
    float3 cream = float3(1.0f, 0.94f, 0.76f);
    float3 c = mix(red, orange, smoothstep(0.39f, 0.94f, temperature));
    c = mix(c, yellow, smoothstep(0.87f, 1.75f, temperature));
    return mix(c, cream, smoothstep(1.68f, 3.2f, temperature));
}

inline float3 heatmap(float n) {
    n = saturate(n);
    const float3 cool = float3(0.03f, 0.40f, 0.82f);
    const float3 warm = float3(1.0f, 0.27f, 0.055f);
    return mix(cool, warm, smoothstep(0.25f, 1.0f, n)) * (0.25f + 1.6f * n);
}

struct Fullscreen {
    float4 position [[position]];
    float2 uv;
};
#endif

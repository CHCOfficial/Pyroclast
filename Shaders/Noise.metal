#include "Shared.h"

inline uint cellHash(int3 v, int period) {
    v = ((v % period) + period) % period;
    return hash32(uint(v.x) * 0x9e3779b9u ^ uint(v.y) * 0x85ebca6bu ^ uint(v.z) * 0xc2b2ae35u);
}

inline float cellValue(int3 v, int period) {
    return float(cellHash(v, period) >> 8) / 16777216.0f;
}

inline float valueNoise(float3 uv, int period) {
    float3 p = uv * float(period);
    int3 c = int3(floor(p));
    float3 f = fract(p);
    float3 u = f * f * (3.0f - 2.0f * f);
    float a = mix(cellValue(c, period), cellValue(c + int3(1, 0, 0), period), u.x);
    float b = mix(cellValue(c + int3(0, 1, 0), period), cellValue(c + int3(1, 1, 0), period), u.x);
    float d = mix(cellValue(c + int3(0, 0, 1), period), cellValue(c + int3(1, 0, 1), period), u.x);
    float e = mix(cellValue(c + int3(0, 1, 1), period), cellValue(c + int3(1, 1, 1), period), u.x);
    return mix(mix(a, b, u.y), mix(d, e, u.y), u.z);
}

inline float cellBillow(float3 uv, int period) {
    float3 p = uv * float(period);
    int3 c = int3(floor(p));
    float3 f = fract(p);
    float closest = 4;
    for (int z = -1; z <= 1; ++z)
        for (int y = -1; y <= 1; ++y)
            for (int x = -1; x <= 1; ++x) {
                int3 d = int3(x, y, z);
                uint id = cellHash(c + d, period);
                float3 feature = 0.13f + 0.74f * float3(randomUnit(id), randomUnit(id ^ 31573u),
                                                      randomUnit(id ^ 10709u));
                float3 delta = float3(d) + feature - f;
                closest = min(closest, dot(delta, delta));
            }
    return saturate(1.0f - sqrt(closest));
}

kernel void bakeNoise(texture3d<half, access::write> output [[texture(0)]],
                      uint3 id [[thread_position_in_grid]]) {
    uint n = output.get_width();
    if (any(id >= n)) return;
    float3 p = (float3(id) + 0.5f) / float(n);
    float broad = 0.68f * valueNoise(p, 5) + 0.23f * valueNoise(p, 11) + 0.09f * valueNoise(p, 23);
    float billows = cellBillow(p, 7);
    float granules = 0.67f * valueNoise(p, 16) + 0.33f * valueNoise(p, 29);
    output.write(half4(half(broad), half(billows), half(granules), 1.0h), id);
}

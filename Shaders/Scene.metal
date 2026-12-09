#include "Shared.h"

vertex Fullscreen fullscreenTriangle(uint id [[vertex_id]]) {
    float2 p = float2((id << 1u) & 2u, id & 2u);
    return { float4(p * float2(2, -2) + float2(-1, 1), 0, 1), p };
}

struct ScenePixel {
    half4 color [[color(0)]];
    float distance [[color(1)]];
};

inline float skyGrain(float2 p) {
    return fract(sin(dot(p, float2(127.1f, 311.7f))) * 43758.5453f);
}

inline float skyNoise(float2 p) {
    float2 c = floor(p);
    float2 f = fract(p);
    f = f * f * (3.0f - 2.0f * f);
    return mix(mix(skyGrain(c), skyGrain(c + float2(1, 0)), f.x),
               mix(skyGrain(c + float2(0, 1)), skyGrain(c + float2(1)), f.x), f.y);
}

inline float3 horizonLight(constant Frame &frame) {
    return float3(0.275f, 0.332f, 0.416f) * (0.77f + 0.23f * frame.sunLight.w);
}

inline float3 skyColor(float3 ray, constant Frame &frame) {
    float height = max(ray.y, 0.0f);
    float rim = exp(-height * 5.35f);
    float3 upper = float3(0.035f, 0.066f, 0.124f);
    float3 sky = mix(upper, horizonLight(frame), rim);
    float facing = max(0.0f, dot(ray, frame.sunLight.xyz));
    sky += float3(0.22f, 0.122f, 0.069f) * pow(facing, 10.0f) * frame.sunLight.w;
    float2 p = ray.xz / (0.24f + height);
    float clouds = skyNoise(p * 7.0f + 1.4f) * 0.72f + skyNoise(p * 17.0f) * 0.28f;
    sky *= 1.0f - smoothstep(0.43f, 0.77f, clouds) * smoothstep(0.01f, 0.21f, height) * 0.19f;
    return sky;
}

fragment ScenePixel skyFragment(Fullscreen input [[stage_in]], constant Frame &frame [[buffer(0)]]) {
    float3 ray = viewRay(input.uv, frame);
    float3 sky = skyColor(ray, frame);
    float2 bearing = normalize(ray.xz + float2(0.00001f, 0));
    float mountains = 0.018f + skyNoise(bearing * 6.1f + 4.7f) * 0.062f
                        + skyNoise(bearing * 19.0f + 9.2f) * 0.021f;
    float nearer = 0.008f + skyNoise(bearing * 8.3f + 21.1f) * 0.037f;
    sky = mix(sky * 0.61f, sky, smoothstep(mountains - 0.004f, mountains + 0.002f, ray.y));
    sky = mix(sky * 0.76f, sky, smoothstep(nearer - 0.002f, nearer + 0.001f, ray.y));
    return { half4(half3(sky), 1), SceneInfinity };
}

constant float3 faceNormals[6] = {
    float3(1, 0, 0), float3(-1, 0, 0), float3(0, 1, 0),
    float3(0, -1, 0), float3(0, 0, 1), float3(0, 0, -1)
};
constant float3 faceSides[6] = {
    float3(0, 0, -1), float3(0, 0, 1), float3(1, 0, 0),
    float3(1, 0, 0), float3(1, 0, 0), float3(-1, 0, 0)
};
constant float2 quadCorners[6] = {
    float2(-1, -1), float2(1, -1), float2(-1, 1),
    float2(-1, 1), float2(1, -1), float2(1, 1)
};

inline float3 boxCorner(uint vid, thread float3 &normal) {
    uint side = vid / 6;
    float3 axis = faceSides[side];
    normal = faceNormals[side];
    float3 up = cross(normal, axis);
    float2 uv = quadCorners[vid % 6];
    return normal + axis * uv.x + up * uv.y;
}

struct Geometry {
    float4 position [[position]];
    float3 world;
    float3 local;
    float3 normal [[flat]];
    uint material [[flat]];
    float variant [[flat]];
};

vertex Geometry sceneVertex(uint vid [[vertex_id]], uint index [[instance_id]],
                            constant Frame &frame [[buffer(0)]],
                            const device BoxInstance *objects [[buffer(1)]]) {
    BoxInstance object = objects[index];
    float3 normal;
    float3 local = boxCorner(vid, normal) * object.extentVariant.xyz;
    float3 world = local + object.centerMaterial.xyz;
    return { frame.viewProjection * float4(world, 1), world, local, normal,
             uint(object.centerMaterial.w), object.extentVariant.w };
}

vertex float4 shadowVertex(uint vid [[vertex_id]], uint index [[instance_id]],
                          constant Frame &frame [[buffer(0)]],
                          const device BoxInstance *objects [[buffer(1)]]) {
    BoxInstance object = objects[index + 1];
    float3 normal;
    float3 world = boxCorner(vid, normal) * object.extentVariant.xyz + object.centerMaterial.xyz;
    return frame.lightViewProjection * float4(world, 1);
}

inline float flashPower(constant Volume &event) {
    float age = event.maximum.w;
    return event.dynamics.w * (3.55f * exp(-age * age * 17.0f)
              + 1.08f * exp(-max(0.0f, age - event.chemistry.x * 0.54f) * 2.35f))
              * (1.0f - event.appearance.x * 0.77f) * smoothstep(0, 0.055f, age)
              * min(1.4f, event.chemistry.y * 0.43f);
}

fragment ScenePixel sceneFragment(Geometry g [[stage_in]],
                                   constant Frame &frame [[buffer(0)]],
                                   constant Volume *events [[buffer(2)]],
                                   depth2d<float> shadow [[texture(0)]]) {
    float3 world = g.world;
    float3 normal = g.normal;
    float3 view = normalize(frame.eyeTime.xyz - world);
    float3 light = frame.sunLight.xyz;
    float3 base = float3(0.20f, 0.22f, 0.24f);
    float roughness = 0.62f;
    float emission = 0;
    float wet = 0;
    if (g.material == 0u) {
        float2 p = world.xz;
        float noise = skyNoise(p * 1.3f) * 0.72f + skyNoise(p * 8.4f) * 0.28f;
        float micro = skyGrain(floor(p * 43.0f));
        float rangeFade = 1.0f - smoothstep(13.0f, 25.0f, max(abs(p.x), abs(p.y)));
        float2 tile = abs(fract((p + float2(2.1f, 1.2f)) / float2(5.2f, 4.4f)) - 0.5f);
        float seam = smoothstep(0.482f, 0.497f, max(tile.x, tile.y));
        float staging = smoothstep(0.0f, 0.025f, abs(length(p) - 4.9f));
        float dashes = step(0.23f, fract(atan2(p.y, p.x) / Pi * 12.0f));
        base = float3(0.089f, 0.101f, 0.112f) * (0.62f + 0.55f * noise + 0.15f * micro);
        base *= (1.0f - 0.26f * seam * rangeFade);
        base = mix(base, float3(0.46f, 0.44f, 0.36f), (1.0f - staging) * dashes * 0.44f);
        float2 lane = abs(p + float2(0.05f, 0.0f));
        float laneMark = (1.0f - smoothstep(0.017f, 0.046f, abs(lane.x - 5.75f)))
                         * step(0.43f, fract(p.y * 0.33f + 0.4f));
        base = mix(base, float3(0.52f, 0.39f, 0.17f), laneMark * rangeFade * 0.58f);
        wet = smoothstep(0.25f, 0.58f, skyNoise(p * 0.52f + 3.0f)) * 0.68f;
        roughness = mix(0.60f, 0.26f, wet);
        if (frame.viewport.w == 1u) {
            wet = 0.0f;
            roughness = 0.82f;
            base = base * 1.25f + 0.058f;
        } else if (frame.viewport.w == 2u) {
            wet = 0.0f;
            roughness = 0.94f;
            base *= 0.44f + 0.56f * step(0.4f, micro);
        }
    } else if (g.material == 1u) {
        float mottling = skyNoise(world.xz * 8.7f + g.local.xy * 2.0f);
        base = float3(0.27f, 0.28f, 0.27f) * (0.68f + 0.49f * mottling);
        base *= 0.64f + 0.36f * smoothstep(0.015f, 0.36f, world.y);
    } else if (g.material == 2u || g.material == 3u) {
        float seam = abs(fract(dot(g.local, abs(normal.x) > 0.5f ? float3(0, 0, 3.1f) : float3(3.1f, 0, 0))) - 0.5f);
        float ridge = smoothstep(0.19f, 0.42f, seam) * (1.0f - abs(normal.y));
        float worn = skyNoise(float2(g.local.x + g.local.z, g.local.y) * 2.8f + g.variant);
        base = (g.material == 2u ? float3(0.074f, 0.116f, 0.133f) : float3(0.245f, 0.080f, 0.048f));
        base *= 0.66f + 0.23f * worn + 0.33f * ridge;
        roughness = 0.49f;
    } else if (g.material == 4u) {
        base = g.variant < 0.5f ? float3(0.35f, 0.31f, 0.20f) : float3(0.064f, 0.068f, 0.067f);
    } else if (g.material == 5u) {
        base = float3(0.055f, 0.069f, 0.079f);
        roughness = 0.39f;
    } else if (g.material == 6u) {
        base = float3(0.86f, 0.56f, 0.23f);
        emission = 2.0f;
    }

    constexpr sampler ShadowSampler(coord::normalized, address::clamp_to_edge, filter::linear,
                                     compare_func::less_equal);
    float4 lp = frame.lightViewProjection * float4(world + normal * 0.035f, 1.0f);
    float3 q = lp.xyz / lp.w;
    float2 shadowUV = q.xy * float2(0.5f, -0.5f) + 0.5f;
    float visibility = 1.0f;
    if (all(shadowUV > 0.0f) && all(shadowUV < 1.0f) && q.z > 0.0f && q.z < 1.0f) {
        visibility = shadow.sample_compare(ShadowSampler, shadowUV, q.z - 0.00085f);
    }

    float3 blastLight = 0;
    for (uint i = 0; i < frame.options.x; ++i) {
        constant Volume &event = events[i];
        if (event.maximum.w > 4.5f) continue;
        float3 hot = event.originSize.xyz + float3(0, 1.12f + event.maximum.w * 1.72f, 0) * event.originSize.w;
        float3 delta = hot - world;
        float r2 = dot(delta, delta);
        if (r2 > 250.0f) continue;
        float3 direction = delta * rsqrt(max(r2, 0.05f));
        float intensity = flashPower(event) * 8.0f * event.originSize.w / (1.8f + r2);
        float specular = pow(saturate(dot(normal, normalize(direction + view))), 8.0f + (1.0f - roughness) * 27.0f);
        blastLight += float3(1.0f, 0.43f, 0.12f) * intensity
            * (saturate(dot(normal, direction)) * base + specular * (0.05f + wet * 0.40f));
        if (enabled(frame, ShadowsEnabled) && g.material == 0u) {
            float3 offset = hot - light * (delta.y / max(light.y, 0.13f));
            float2 difference = (world.xz - offset.xz) / ((1.42f + min(2.4f, event.maximum.w * 1.15f)) * event.originSize.w);
            visibility *= 1.0f - 0.45f * exp(-dot(difference, difference))
                * smoothstep(0.17f, 0.75f, event.maximum.w) * exp(-event.maximum.w * 0.19f);
        }
    }

    float lambert = saturate(dot(normal, light));
    float3 reflection = reflect(-view, normal);
    float fresnel = pow(1.0f - saturate(dot(normal, view)), 4.0f);
    float3 ambient = float3(0.25f, 0.32f, 0.43f) * (0.64f + 0.36f * saturate(normal.y));
    float3 direct = float3(1.03f, 0.91f, 0.74f) * lambert * visibility * frame.sunLight.w * 0.77f;
    float3 color = base * (ambient + direct + emission) + blastLight;
    color += mix(float3(0.09f, 0.13f, 0.19f), horizonLight(frame) * 0.65f,
                 exp(-max(reflection.y, 0.0f) * 5.0f)) * wet * (0.045f + fresnel * 0.23f);
    float distance = length(world - frame.eyeTime.xyz);
    float fog = 1.0f - exp(-distance * 0.019f * frame.atmosphere.x);
    color = mix(color, horizonLight(frame) * 0.66f, fog);
    return { half4(half3(color), 1.0h), distance };
}

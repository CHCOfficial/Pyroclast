import Foundation
import Metal
import simd

struct GPUFrame {
    var viewProjection: simd_float4x4
    var previousViewProjection: simd_float4x4
    var lightViewProjection: simd_float4x4
    var eyeTime: SIMD4<Float>
    var forwardTanX: SIMD4<Float>
    var rightTanY: SIMD4<Float>
    var upExposure: SIMD4<Float>
    var previousEye: SIMD4<Float>
    var sunLight: SIMD4<Float>
    var optical: SIMD4<Float>
    var atmosphere: SIMD4<Float>
    var marker: SIMD4<Float>
    var options: SIMD4<UInt32>
    var viewport: SIMD4<UInt32>

    static let volumes: UInt32 = 1 << 0
    static let shadows: UInt32 = 1 << 1
    static let detail: UInt32 = 1 << 2
    static let temporal: UInt32 = 1 << 3
    static let validHistory: UInt32 = 1 << 4
    static let sparks: UInt32 = 1 << 5
    static let debris: UInt32 = 1 << 6
    static let shock: UInt32 = 1 << 7
    static let heat: UInt32 = 1 << 8
    static let bloom: UInt32 = 1 << 9
    static let showMarker: UInt32 = 1 << 10
    static let tileCulling: UInt32 = 1 << 11
    static let smokeMotion: UInt32 = 1 << 12
}

struct GPUVolume {
    var minimum = SIMD4<Float>.zero
    var maximum = SIMD4<Float>.zero
    var originSize = SIMD4<Float>.zero
    var dynamics = SIMD4<Float>.zero
    var controls = SIMD4<Float>.zero
    var chemistry = SIMD4<Float>.zero
    var appearance = SIMD4<Float>.zero
    var state = SIMD4<UInt32>.zero

    // Metal validates the size of the first element even when the visible count is zero.
    static let inactive = GPUVolume()

    private init() {}

    init(event: BurstEvent, settings: SimulationSettings, dimension: Int, particles: Int, slot: Int,
         initialize: Bool = false, propCollisions: Bool = false) {
        let p = event.parameters
        let style = event.kind.source
        minimum = SIMD4(event.bounds.min, Float(slot))
        maximum = SIMD4(event.bounds.max, event.age)
        originSize = SIMD4(event.position, p.size)
        dynamics = SIMD4(p.expansion, style.lift, settings.wind, p.intensity)
        controls = SIMD4(settings.buoyancy, settings.turbulence, settings.vorticity, settings.cooling)
        chemistry = SIMD4(style.feed, style.heat, style.soot, settings.dissipation)
        appearance = SIMD4(style.dust, style.wave, p.duration, style.spread)
        let flags: UInt32 = (initialize ? 1 : 0) | (settings.collisions ? 2 : 0) | (propCollisions ? 4 : 0)
        state = SIMD4(p.seed, UInt32(dimension), flags, UInt32(particles))
    }
}

struct GPUBlastPulse {
    let centerRadius: SIMD4<Float>
    let response: SIMD4<Float>

    static let inactive = GPUBlastPulse(centerRadius: .zero, response: .zero)

    private init(centerRadius: SIMD4<Float>, response: SIMD4<Float>) {
        self.centerRadius = centerRadius
        self.response = response
    }

    init?(event: BurstEvent, strength: Float) {
        let age = Float(event.ticks + 1) * Float(FixedStepper.step)
        let duration: Float = 0.63
        let burst = event.parameters
        guard age < duration && age < burst.duration else { return nil }

        // The front tracks the ignition center and expanding ring in the compositor.
        let center = event.position + SIMD3(0, 0.7 * burst.size, 0)
        let radius = (1 + age * 24) * burst.size * (0.74 + burst.expansion * 0.26)
        let halfWidth = max(0.45, burst.size * (0.78 + age * 1.25))
        let inner = max(0, radius - halfWidth)
        let outer = radius + halfWidth
        let decay = clamped((duration - age) / 0.20, 0...1) / (1 + age * 3.6)
        let wave = 0.35 + 0.65 * event.kind.source.wave
        let impulse = min(4.5, 2.25 * strength * burst.size * burst.intensity * wave * decay)
        centerRadius = SIMD4(center, radius)
        response = SIMD4(1 / halfWidth, impulse, inner * inner, outer * outer)
    }

    func intersects(_ bounds: Bounds) -> Bool {
        let center = centerRadius.xyz
        let closest = simd_clamp(center, bounds.min, bounds.max)
        let furthest = simd_max(abs(center - bounds.min), abs(center - bounds.max))
        return simd_length_squared(closest - center) <= response.w && simd_length_squared(furthest) >= response.z
    }
}

struct BoxInstance {
    var centerMaterial: SIMD4<Float>
    var extentVariant: SIMD4<Float>

    var bounds: Bounds {
        .init(min: centerMaterial.xyz - extentVariant.xyz, max: centerMaterial.xyz + extentVariant.xyz)
    }
}

extension SIMD4 where Scalar == Float {
    var xyz: SIMD3<Float> { SIMD3(x, y, z) }
}

func verifyLayouts() throws {
    guard MemoryLayout<GPUFrame>.stride == 368,
          MemoryLayout<GPUFrame>.offset(of: \GPUFrame.eyeTime) == 192,
          MemoryLayout<GPUFrame>.offset(of: \GPUFrame.options) == 336,
          MemoryLayout<GPUVolume>.stride == 128,
          MemoryLayout<GPUVolume>.offset(of: \GPUVolume.state) == 112,
          MemoryLayout<GPUBlastPulse>.stride == 32,
          MemoryLayout<GPUBlastPulse>.offset(of: \GPUBlastPulse.response) == 16,
          MemoryLayout<BoxInstance>.stride == 32,
          MemoryLayout<Lobe>.stride == 32,
          MemoryLayout<Lobe>.offset(of: \Lobe.motionDelay) == 16 else {
        throw LabError("The Swift and Metal buffer layouts differ.")
    }
}

extension MTLComputeCommandEncoder {
    func bind<T>(_ value: T, at index: Int) {
        var value = value
        withUnsafeBytes(of: &value) { bytes in
            setBytes(bytes.baseAddress!, length: bytes.count, index: index)
        }
    }

    func dispatch(_ pipeline: MTLComputePipelineState, width: Int, height: Int = 1, depth: Int = 1) {
        let simd = pipeline.threadExecutionWidth
        let group: MTLSize
        if depth > 1 {
            group = MTLSize(width: max(1, simd / 4), height: 4, depth: 2)
        } else if height > 1 {
            group = MTLSize(width: max(1, simd / 2), height: 4, depth: 1)
        } else {
            group = MTLSize(width: simd, height: 1, depth: 1)
        }
        setComputePipelineState(pipeline)
        dispatchThreads(MTLSize(width: width, height: height, depth: depth), threadsPerThreadgroup: group)
    }
}

extension MTLRenderCommandEncoder {
    func vertex<T>(_ value: T, at index: Int) {
        var value = value
        withUnsafeBytes(of: &value) { bytes in
            setVertexBytes(bytes.baseAddress!, length: bytes.count, index: index)
        }
    }

    func fragment<T>(_ value: T, at index: Int) {
        var value = value
        withUnsafeBytes(of: &value) { bytes in
            setFragmentBytes(bytes.baseAddress!, length: bytes.count, index: index)
        }
    }
}

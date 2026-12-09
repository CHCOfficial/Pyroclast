import Foundation
import Metal
import simd

final class TestRange {
    let objects: [BoxInstance]
    let colliders: [BoxInstance]
    let buffer: MTLBuffer

    init(device: MTLDevice) throws {
        var boxes: [BoxInstance] = []
        func add(_ center: SIMD3<Float>, _ halfSize: SIMD3<Float>, _ material: Float, _ variant: Float = 0) {
            boxes.append(.init(centerMaterial: SIMD4(center, material), extentVariant: SIMD4(halfSize, variant)))
        }
        add([0, -0.20, 0], [120, 0.20, 120], 0)
        // Storage containers, a service gantry, and low foreground barriers establish scale.
        add([-6.2, 0.97, -2.55], [1.91, 0.97, 1.08], 2, 0.2)
        add([-6.3, 2.91, -2.55], [1.91, 0.97, 1.07], 3, 0.5)
        add([-7.9, 0.96, -5.02], [2.38, 0.96, 1.11], 2, 0.8)
        add([6.33, 1.03, -6.1], [2.27, 1.03, 1.19], 3, 1.0)
        add([8.95, 0.57, -4.31], [0.68, 0.57, 0.67], 2, 0.3)
        add([5.07, 0.51, 1.76], [1.15, 0.51, 0.31], 1)
        add([6.94, 0.45, 1.76], [0.62, 0.45, 0.28], 1)
        add([-4.95, 0.35, 3.12], [1.34, 0.35, 0.26], 1)
        add([3.95, 0.60, -1.4], [0.56, 0.60, 0.55], 5)
        for i in 0..<11 {
            let x = Float(i - 5) * 3.58
            add([x, 0.75, -14.1], [1.76, 0.75, 0.29], 1, Float(i))
            add([x - 1.77, 1.13, -14.1], [0.07, 1.13, 0.35], 5)
        }
        for x: Float in [-10.75, 9.0] {
            let z: Float = x < 0 ? -7.6 : -9.8
            add([x, 2.8, z], [0.079, 2.8, 0.079], 5)
            add([x + 0.32, 5.6, z], [0.38, 0.10, 0.12], 5)
            add([x + 0.60, 5.52, z + 0.025], [0.15, 0.038, 0.097], 6)
            add([x, 0.20, z], [0.23, 0.20, 0.23], 1)
        }
        for x: Float in [-7.42, 7.66] {
            for i in 0..<4 {
                let y = Float(i) * 0.12 + 0.1
                add([x, y, 4.46], [0.065, 0.062, 0.065], 4, Float(i % 2))
            }
        }
        for x: Float in [-6.7, 6.7] {
            add([x, 0.009, -0.4], [0.17, 0.009, 5.5], 4, 1)
            for i in 0..<12 {
                add([x, 0.020, Float(i) * 0.84 - 5.2], [0.154, 0.007, 0.022], 5)
            }
        }
        let bytes = MemoryLayout<BoxInstance>.stride * boxes.count
        guard let storage = boxes.withUnsafeBytes({
            device.makeBuffer(bytes: $0.baseAddress!, length: bytes, options: .storageModeShared)
        }) else { throw LabError("Could not allocate the scene geometry.") }
        storage.label = "Test range · box instances"
        objects = boxes
        colliders = boxes.dropFirst().filter {
            let extent = $0.extentVariant.xyz
            return min(extent.x, extent.y, extent.z) >= 0.23
        }
        buffer = storage
    }

    func pick(_ uv: SIMD2<Float>, pose: CameraPose, lift: Float) -> SIMD3<Float>? {
        let ray = pose.ray(uv)
        var hit: Float = 60
        if ray.y < -0.0001 { hit = min(hit, -pose.eye.y / ray.y) }
        for object in objects.dropFirst() {
            if let entry = object.bounds.interval(origin: pose.eye, ray: ray)?.lowerBound, entry > 0 {
                hit = min(hit, entry)
            }
        }
        guard hit > 0, hit < 60 else { return nil }
        let p = pose.eye + ray * hit
        return SIMD3(clamped(p.x, -35...35), max(0, p.y) + lift, clamped(p.z, -35...35))
    }

    static func sunProjection(_ sun: SIMD3<Float>) -> simd_float4x4 {
        let focus = SIMD3<Float>(0, 1, -3)
        let eye = focus + sun * 42
        let f = -sun
        let r = simd_normalize(simd_cross(f, SIMD3(0, 1, 0)))
        let u = simd_cross(r, f)
        let view = simd_float4x4(columns: (
            SIMD4(r.x, u.x, f.x, 0), SIMD4(r.y, u.y, f.y, 0), SIMD4(r.z, u.z, f.z, 0),
            SIMD4(-simd_dot(r, eye), -simd_dot(u, eye), -simd_dot(f, eye), 1)))
        let scale: Float = 1 / 21
        let depth: Float = 1 / 84
        let ortho = simd_float4x4(diagonal: SIMD4(scale, scale, depth, 1))
        return ortho * view
    }
}

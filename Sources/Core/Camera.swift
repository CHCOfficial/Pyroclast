import Foundation
import simd

enum CameraMode: String, CaseIterable, Identifiable {
    case orbit = "Orbit"
    case flight = "Free flight"
    var id: Self { self }
}

struct CameraPose {
    let eye, forward, right, up: SIMD3<Float>
    let tangents: SIMD2<Float>
    let viewProjection: simd_float4x4

    func ray(_ uv: SIMD2<Float>) -> SIMD3<Float> {
        simd_normalize(forward + right * ((2 * uv.x - 1) * tangents.x)
            + up * ((1 - 2 * uv.y) * tangents.y))
    }

    func project(_ point: SIMD3<Float>) -> SIMD2<Float>? {
        let clip = viewProjection * SIMD4(point, 1)
        guard clip.w > 0 else { return nil }
        return SIMD2(0.5 + 0.5 * clip.x / clip.w, 0.5 - 0.5 * clip.y / clip.w)
    }
}

struct Camera {
    var mode: CameraMode = .orbit
    var target: SIMD3<Float> = SIMD3(0, 3.0, -0.25)
    var yaw: Float = 0.44
    var pitch: Float = 0.18
    var distance: Float = 15.7
    var fieldOfView: Float = 43
    private var flightPosition = SIMD3<Float>.zero

    private var forward: SIMD3<Float> {
        -SIMD3(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch))
    }

    var eye: SIMD3<Float> {
        mode == .orbit ? target - forward * distance : flightPosition
    }

    mutating func setMode(_ mode: CameraMode) {
        guard self.mode != mode else { return }
        let position = eye
        if mode == .orbit { target = position + forward * distance }
        else { flightPosition = position }
        self.mode = mode
    }

    mutating func place(_ eye: SIMD3<Float>, lookingAt focus: SIMD3<Float>) {
        let delta = eye - focus
        distance = max(0.5, simd_length(delta))
        let direction = simd_normalize(delta)
        yaw = atan2(direction.x, direction.z)
        pitch = asin(clamped(direction.y, -0.98...0.98))
        target = focus
        flightPosition = eye
    }

    mutating func rotate(dx: Float, dy: Float, sensitivity: Float) {
        yaw = (yaw - dx * 0.005 * sensitivity).truncatingRemainder(dividingBy: 2 * .pi)
        pitch = clamped(pitch + dy * 0.005 * sensitivity, -1.24...1.36)
    }

    mutating func zoom(_ delta: Float) {
        if mode == .orbit { distance = clamped(distance * exp(-delta * 0.025), 1.1...90) }
        else {
            flightPosition += forward * delta * 0.11
            flightPosition.y = max(0.15, flightPosition.y)
        }
    }

    mutating func move(_ axes: SIMD3<Float>, seconds: Float, speed: Float) {
        let direction = forward
        let right = simd_normalize(simd_cross(direction, SIMD3(0, 1, 0)))
        let travel = mode == .flight ? direction : simd_normalize(SIMD3(direction.x, 0, direction.z))
        let delta = (right * axes.x + SIMD3(0, axes.y, 0) + travel * axes.z) * (seconds * speed)
        if mode == .flight {
            flightPosition += delta
            flightPosition.y = max(0.15, flightPosition.y)
        } else {
            target += delta
            target.y = max(0.15, target.y)
        }
    }

    func pose(aspect: Float) -> CameraPose {
        let f = forward
        let r = simd_normalize(simd_cross(f, SIMD3(0, 1, 0)))
        let u = simd_cross(r, f)
        let position = eye
        let tanHalf = tan(fieldOfView * .pi / 360)
        let near: Float = 0.045
        let far: Float = 280
        let q = far / (far - near)
        let view = simd_float4x4(columns: (
            SIMD4(r.x, u.x, f.x, 0), SIMD4(r.y, u.y, f.y, 0), SIMD4(r.z, u.z, f.z, 0),
            SIMD4(-simd_dot(r, position), -simd_dot(u, position), -simd_dot(f, position), 1)))
        let projection = simd_float4x4(columns: (
            SIMD4(1 / (aspect * tanHalf), 0, 0, 0), SIMD4(0, 1 / tanHalf, 0, 0),
            SIMD4(0, 0, q, 1), SIMD4(0, 0, -near * q, 0)))
        return .init(eye: position, forward: f, right: r, up: u,
                     tangents: SIMD2(aspect * tanHalf, tanHalf), viewProjection: projection * view)
    }
}

struct Bounds {
    var min, max: SIMD3<Float>

    func interval(origin: SIMD3<Float>, ray: SIMD3<Float>) -> ClosedRange<Float>? {
        var entry: Float = 0
        var exit: Float = .infinity
        for axis in 0..<3 {
            if abs(ray[axis]) < 1e-7 {
                if origin[axis] < min[axis] || origin[axis] > max[axis] { return nil }
                continue
            }
            let a = (min[axis] - origin[axis]) / ray[axis]
            let b = (max[axis] - origin[axis]) / ray[axis]
            entry = Swift.max(entry, Swift.min(a, b))
            exit = Swift.min(exit, Swift.max(a, b))
            if exit < entry { return nil }
        }
        return entry...exit
    }
}

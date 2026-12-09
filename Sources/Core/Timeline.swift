import Foundation
import simd

struct FixedStepper {
    static let step: Double = 1.0 / 60.0
    private(set) var remainder: Double = 0

    mutating func consume(_ elapsed: Double, rate: Double, paused: Bool, requestedSteps: Int) -> Int {
        if paused { return clamped(requestedSteps, 0...4) }
        guard elapsed.isFinite, rate.isFinite else { return 0 }
        remainder += clamped(elapsed, 0...0.15) * clamped(rate, 0...2)
        let available = Int((remainder + 1e-10) / Self.step)
        remainder = max(0, remainder - Double(available) * Self.step)
        return min(available, 4)
    }
}

struct SeededGenerator {
    private var state: UInt32
    init(seed: UInt32) { state = seed }
    mutating func next() -> Float {
        state &+= 0x9E3779B9
        var value = state
        value = (value ^ (value >> 16)) &* 0x21F0AAAD
        value = (value ^ (value >> 15)) &* 0x735A2D97
        return Float((value ^ (value >> 15)) >> 8) / 16_777_216
    }
}

struct BurstCue: Equatable {
    let kind: Burst
    let parameters: BurstSettings
    let position: SIMD3<Float>
}

struct DetonationSequence {
    static let containerSide = SIMD3<Float>(-6.7, 0, -0.8)

    private var nextAtContainers = false
    private var loopIndex: UInt32 = 0

    func nextPoint(_ settings: DetonationSettings) -> DetonationPoint {
        guard settings.point == .alternate else { return settings.point }
        return nextAtContainers ? .containerSide : .center
    }

    func nextPosition(_ settings: DetonationSettings) -> SIMD3<Float> {
        let surface: SIMD3<Float>
        switch nextPoint(settings) {
        case .center, .alternate: surface = .zero
        case .containerSide: surface = Self.containerSide
        case .placed: surface = settings.placedSurface ?? .zero
        }
        return surface + SIMD3(0, settings.altitude, 0)
    }

    mutating func resetPoint() { nextAtContainers = false }
    mutating func resetLoop() { loopIndex = 0 }

    mutating func next(_ config: LabConfiguration, looping: Bool) -> BurstCue {
        let position = nextPosition(config.detonation)
        if config.detonation.point == .alternate { nextAtContainers.toggle() }

        var kind = config.preset
        if looping && config.detonation.cyclePresets {
            let presets = Burst.allCases
            let first = presets.firstIndex(of: kind) ?? 0
            kind = presets[(first + Int(loopIndex)) % presets.count]
        }
        var parameters = kind == config.preset ? config.burst : kind.defaults
        if looping {
            if config.detonation.varySeed { parameters.seed &+= loopIndex &* 0x9E3779B9 }
            loopIndex &+= 1
        }
        return BurstCue(kind: kind, parameters: parameters, position: position)
    }
}

// Positions, velocities, and measurements are in virtual metres and seconds.
struct Lobe {
    var centerRadius: SIMD4<Float>
    var motionDelay: SIMD4<Float>
}

struct BurstEvent {
    static let lobeCount = 8
    let kind: Burst
    let parameters: BurstSettings
    let position: SIMD3<Float>
    let lobes: [Lobe]
    var ticks = 0

    var age: Float { Float(ticks) / 60 }
    var expired: Bool { age >= parameters.duration }
    var bounds: Bounds {
        let size = parameters.size
        return .init(min: position + SIMD3(-7.8, -1.1, -7.8) * size,
                     max: position + SIMD3(7.8, 13.2, 7.8) * size)
    }

    init(kind: Burst, parameters: BurstSettings, position: SIMD3<Float>) {
        self.kind = kind
        self.parameters = parameters
        self.position = position
        var random = SeededGenerator(seed: parameters.seed)
        let angle = random.next() * 2 * .pi
        var lobes: [Lobe] = []
        for index in 0..<Self.lobeCount {
            let a = angle + Float(index) * (.pi * 0.763) + (random.next() - 0.5) * 0.48
            var radius = 0.70 + random.next() * 0.63
            var offset = 0.55 + random.next() * 1.17
            var height = 0.38 + random.next() * 1.55
            var delay = random.next() * kind.source.feed * 0.44
            if index == 0 {
                offset = 0
                radius = 1.05
                height = 0.95
                delay = 0
            }
            switch kind {
            case .impact:
                height *= 0.27
                offset *= 1.19
            case .industrial:
                offset *= 1.60
                delay += index >= 4 ? 0.25 : 0
            case .fuel:
                height *= 1.25
                offset *= 1.14
            case .fireball:
                height *= 1.32
                radius *= 1.09
            case .detonation:
                break
            }
            let direction = SIMD3<Float>(cos(a), 0, sin(a))
            let center = direction * offset + SIMD3(0, height, 0)
            let travel = direction * (0.65 + random.next() * 0.8)
                + SIMD3(0, (0.5 + random.next() * 0.9) * kind.source.lift, 0)
            lobes.append(.init(centerRadius: SIMD4(center, radius), motionDelay: SIMD4(travel, delay)))
        }
        self.lobes = lobes
    }
}

func preferredSlot(in events: [BurstEvent?], protecting priority: Int, for position: SIMD3<Float>,
                   eye: SIMD3<Float>) -> Int? {
    guard !events.isEmpty else { return nil }
    let close = simd_distance(position, eye) < 28
    let fitting = close ? Array(events.indices) : Array(events.indices.dropFirst(priority))
    let candidates = fitting.isEmpty ? Array(events.indices) : fitting
    if let empty = candidates.first(where: { events[$0] == nil }) { return empty }
    if let empty = events.firstIndex(where: { $0 == nil }) { return empty }

    // Repeated triggers retire the least prominent event. The priority slots retain their allocation.
    return candidates.max { a, b in
        func cost(_ index: Int) -> Float {
            guard let event = events[index] else { return .infinity }
            return event.age / event.parameters.duration * 4
                + simd_distance(event.position, eye) * 0.07 - (index < priority ? 1.8 : 0)
        }
        return cost(a) < cost(b)
    }
}

import Foundation
import simd

func clamped<T: Comparable>(_ value: T, _ range: ClosedRange<T>) -> T {
    min(max(value, range.lowerBound), range.upperBound)
}

private func finite(_ value: Float, _ range: ClosedRange<Float>, fallback: Float) -> Float {
    value.isFinite ? clamped(value, range) : fallback
}

enum Burst: String, Codable, CaseIterable, Identifiable {
    case detonation, fuel, impact, industrial, fireball

    var id: Self { self }
    var title: String {
        switch self {
        case .detonation: return "High-Explosive Detonation"
        case .fuel: return "Large Fuel Explosion"
        case .impact: return "Ground Impact"
        case .industrial: return "Industrial Explosion"
        case .fireball: return "Cinematic Fireball"
        }
    }

    var subtitle: String {
        switch self {
        case .detonation: return "Fast ignition · rolling soot"
        case .fuel: return "Sustained flame · rising smoke"
        case .impact: return "Low dust front · heavy fragments"
        case .industrial: return "Staggered ignition · linked plumes"
        case .fireball: return "Broad fire crown · slow cooling"
        }
    }

    var source: SourceStyle {
        switch self {
        case .detonation: return .init(feed: 0.25, heat: 2.8, soot: 1.22, spread: 0.95, lift: 0.9, dust: 0.12, wave: 0.95)
        case .fuel: return .init(feed: 1.03, heat: 2.45, soot: 0.83, spread: 1.08, lift: 1.16, dust: 0.06, wave: 0.20)
        case .impact: return .init(feed: 0.34, heat: 1.22, soot: 1.80, spread: 1.38, lift: 0.31, dust: 1.0, wave: 1.0)
        case .industrial: return .init(feed: 0.91, heat: 2.5, soot: 1.48, spread: 1.05, lift: 0.97, dust: 0.19, wave: 0.53)
        case .fireball: return .init(feed: 0.54, heat: 3.12, soot: 1.02, spread: 1.13, lift: 1.22, dust: 0.08, wave: 0.31)
        }
    }

    var defaults: BurstSettings {
        switch self {
        case .detonation: return .init()
        case .fuel: return .init(size: 1.18, intensity: 1.08, expansion: 0.68, duration: 9.0, seed: 1827)
        case .impact: return .init(size: 1.05, intensity: 1.10, expansion: 1.18, duration: 7.4, seed: 2921)
        case .industrial: return .init(size: 1.25, intensity: 1.16, expansion: 0.82, duration: 10, seed: 12008)
        case .fireball: return .init(size: 1.18, intensity: 1.24, expansion: 0.87, duration: 8.8, seed: 6046)
        }
    }
}

struct SourceStyle {
    let feed, heat, soot, spread, lift, dust, wave: Float
}

struct BurstSettings: Codable, Equatable {
    var size: Float = 1
    var intensity: Float = 1
    var expansion: Float = 1
    var duration: Float = 7
    var seed: UInt32 = 6283

    mutating func validate() {
        size = finite(size, 0.28...2.1, fallback: 1)
        intensity = finite(intensity, 0.15...2.5, fallback: 1)
        expansion = finite(expansion, 0.25...1.7, fallback: 1)
        duration = finite(duration, 2...14, fallback: 7)
    }
}

struct SimulationSettings: Codable, Equatable {
    var buoyancy: Float = 1.0
    var turbulence: Float = 0.93
    var vorticity: Float = 0.90
    var wind: Float = 0.28
    var dissipation: Float = 0.93
    var cooling: Float = 1.0
    var collisions = true

    mutating func validate() {
        buoyancy = finite(buoyancy, 0...2.3, fallback: 1)
        turbulence = finite(turbulence, 0...2.5, fallback: 1)
        vorticity = finite(vorticity, 0...2.5, fallback: 1)
        wind = finite(wind, -2...2, fallback: 0.28)
        dissipation = finite(dissipation, 0.2...2.6, fallback: 1)
        cooling = finite(cooling, 0.25...2.4, fallback: 1)
    }
}

enum Diagnostic: UInt32, Codable, CaseIterable, Identifiable {
    case composite, density, temperature, fuel, velocity, bounds, occupancy, lighting, transmittance, steps
    case particles, simulation

    var id: Self { self }
    var title: String {
        switch self {
        case .composite: return "Final composite"
        case .density: return "Smoke density"
        case .temperature: return "Temperature"
        case .fuel: return "Fuel / combustion"
        case .velocity: return "Velocity magnitude"
        case .bounds: return "Volume bounds"
        case .occupancy: return "Volume occupancy"
        case .lighting: return "Volumetric lighting"
        case .transmittance: return "Transmittance"
        case .steps: return "Ray-march samples"
        case .particles: return "Particles only"
        case .simulation: return "Raw simulation"
        }
    }
}

struct RenderSettings: Codable, Equatable {
    var volumes = true
    var scattering: Float = 1.0
    var absorption: Float = 1.0
    var emission: Float = 1.0
    var anisotropy: Float = 0.22
    var shadows = true
    var detail = true
    var temporal = true
    var sparks = true
    var debris = true
    var shockwave = true
    var heatDistortion = true
    var bloom = true
    var diagnostic: Diagnostic = .composite

    mutating func validate() {
        scattering = finite(scattering, 0...2, fallback: 1)
        absorption = finite(absorption, 0.15...2.8, fallback: 1)
        emission = finite(emission, 0...3, fallback: 1)
        anisotropy = finite(anisotropy, -0.55...0.65, fallback: 0.22)
    }
}

enum Ground: UInt32, Codable, CaseIterable, Identifiable {
    case wet, concrete, gravel
    var id: Self { self }
    var title: String {
        switch self {
        case .wet: return "Wet asphalt"
        case .concrete: return "Dry concrete"
        case .gravel: return "Dark gravel"
        }
    }
}

struct EnvironmentSettings: Codable, Equatable {
    var azimuth: Float = -139
    var elevation: Float = 25
    var light: Float = 1.0
    var exposure: Float = -0.18
    var fog: Float = 0.72
    var ground: Ground = .wet

    var sun: SIMD3<Float> {
        let theta = azimuth * .pi / 180
        let phi = elevation * .pi / 180
        return SIMD3(sin(theta) * cos(phi), sin(phi), cos(theta) * cos(phi))
    }

    mutating func validate() {
        azimuth = finite(azimuth, -180...180, fallback: -139)
        elevation = finite(elevation, 5...85, fallback: 25)
        light = finite(light, 0...3, fallback: 1)
        exposure = finite(exposure, -3...3, fallback: 0)
        fog = finite(fog, 0...2, fallback: 0.72)
    }
}

enum Quality: String, Codable, CaseIterable, Identifiable {
    case performance, balanced, high, cinematic, reference, custom

    var id: Self { self }
    var title: String { rawValue.capitalized }

    var settings: QualitySettings {
        switch self {
        case .performance: return .init(grid: 40, scale: 0.41, steps: 44, lightTaps: 5, particles: 1200, slots: 6, prioritySlots: 1, target: 90)
        case .balanced: return .init(grid: 56, scale: 0.50, steps: 62, lightTaps: 8, particles: 2500, slots: 10, prioritySlots: 2, target: 60)
        case .high, .custom: return .init(grid: 72, scale: 0.60, steps: 82, lightTaps: 10, particles: 4100, slots: 10, prioritySlots: 3, target: 60)
        case .cinematic: return .init(grid: 88, scale: 0.76, steps: 116, lightTaps: 13, particles: 5900, slots: 10, prioritySlots: 3, target: 30)
        case .reference: return .init(grid: 96, scale: 1, steps: 176, lightTaps: 18, particles: 5900, slots: 10, prioritySlots: 3, target: 30)
        }
    }
}

struct QualitySettings: Codable, Equatable {
    var grid: Int
    var scale: Float
    var steps: Int
    var lightTaps: Int
    var particles: Int
    var slots: Int
    var prioritySlots: Int
    var target: Int

    mutating func validate() {
        grid = clamped(grid / 8 * 8, 24...104)
        scale = finite(scale, 0.30...1, fallback: 0.60)
        steps = clamped(steps, 24...200)
        lightTaps = clamped(lightTaps, 3...20)
        particles = clamped(particles, 0...12000)
        slots = clamped(slots, 1...10)
        prioritySlots = clamped(prioritySlots, 1...slots)
        target = clamped(target, 24...120)
    }

    func resolution(for slot: Int) -> Int {
        slot < prioritySlots ? grid : max(24, (grid * 5 / 8) / 8 * 8)
    }

    func particleCapacity(for slot: Int) -> Int {
        slot < prioritySlots ? particles : particles / 3
    }
}

enum MetalFXMode: String, Codable, CaseIterable, Identifiable {
    case off, spatial

    var id: Self { self }
    var title: String { self == .off ? "Off" : "Spatial" }
}

struct MetalFXSettings: Codable, Equatable {
    static let scaleRange: ClosedRange<Float> = 0.50...0.95
    var mode: MetalFXMode = .off
    var scale: Float = 0.75

    mutating func validate() {
        scale = finite(scale, Self.scaleRange, fallback: 0.75)
    }
}

struct EffectsSettings: Codable, Equatable {
    static let interactionRange: ClosedRange<Float> = 0...2

    var tileCulling = true
    var smokeMotion = true
    var propCollisions = true
    var burstInteraction = true
    var interactionStrength: Float = 1

    private enum CodingKeys: String, CodingKey {
        case tileCulling, smokeMotion, propCollisions, burstInteraction, interactionStrength
    }

    init() {}

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        tileCulling = try fields.decode(Bool.self, forKey: .tileCulling)
        smokeMotion = try fields.decode(Bool.self, forKey: .smokeMotion)
        propCollisions = try fields.decode(Bool.self, forKey: .propCollisions)
        burstInteraction = try fields.decodeIfPresent(Bool.self, forKey: .burstInteraction) ?? true
        interactionStrength = try fields.decodeIfPresent(Float.self, forKey: .interactionStrength) ?? 1
    }

    mutating func validate() {
        interactionStrength = finite(interactionStrength, Self.interactionRange, fallback: 1)
    }
}

enum DetonationPoint: String, Codable, CaseIterable, Identifiable {
    case alternate, center, containerSide, placed

    var id: Self { self }
    var title: String {
        switch self {
        case .alternate: return "Alternate"
        case .center: return "Center"
        case .containerSide: return "Container side"
        case .placed: return "Placed marker"
        }
    }
}

struct DetonationSettings: Codable, Equatable {
    static let altitudeRange: ClosedRange<Float> = 0...8
    static let pauseRange: ClosedRange<Float> = 0...5

    var point: DetonationPoint = .alternate
    var placedSurface: SIMD3<Float>?
    var altitude: Float = 0
    var cyclePresets = false
    var varySeed = false
    var loopPause: Float = 0

    mutating func validate() {
        altitude = finite(altitude, Self.altitudeRange, fallback: 0)
        loopPause = finite(loopPause, Self.pauseRange, fallback: 0)
        if let surface = placedSurface {
            placedSurface = SIMD3(finite(surface.x, -35...35, fallback: 0),
                                  finite(surface.y, 0...8, fallback: 0),
                                  finite(surface.z, -35...35, fallback: 0))
        } else if point == .placed {
            point = .center
        }
    }
}

struct LabConfiguration: Codable, Equatable {
    private(set) var version = 1
    var preset: Burst = .detonation
    var burst: BurstSettings = .init()
    var simulation: SimulationSettings = .init()
    var render: RenderSettings = .init()
    var environment: EnvironmentSettings = .init()
    var quality: Quality = .balanced
    var custom: QualitySettings = Quality.high.settings
    var dynamicResolution = false
    var targetFrameRate = 60
    var metalFX = MetalFXSettings()
    var effects = EffectsSettings()
    var detonation = DetonationSettings()

    private enum CodingKeys: String, CodingKey {
        case version, preset, burst, simulation, render, environment, quality, custom
        case dynamicResolution, targetFrameRate, metalFX, effects, detonation
    }

    init() {}

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        version = try fields.decode(Int.self, forKey: .version)
        preset = try fields.decode(Burst.self, forKey: .preset)
        burst = try fields.decode(BurstSettings.self, forKey: .burst)
        simulation = try fields.decode(SimulationSettings.self, forKey: .simulation)
        render = try fields.decode(RenderSettings.self, forKey: .render)
        environment = try fields.decode(EnvironmentSettings.self, forKey: .environment)
        quality = try fields.decode(Quality.self, forKey: .quality)
        custom = try fields.decode(QualitySettings.self, forKey: .custom)
        dynamicResolution = try fields.decode(Bool.self, forKey: .dynamicResolution)
        targetFrameRate = try fields.decode(Int.self, forKey: .targetFrameRate)
        metalFX = try fields.decodeIfPresent(MetalFXSettings.self, forKey: .metalFX) ?? MetalFXSettings()
        effects = try fields.decodeIfPresent(EffectsSettings.self, forKey: .effects) ?? EffectsSettings()
        detonation = try fields.decodeIfPresent(DetonationSettings.self, forKey: .detonation) ?? DetonationSettings()
    }

    var budget: QualitySettings { quality == .custom ? custom : quality.settings }

    mutating func select(_ preset: Burst) {
        self.preset = preset
        burst = preset.defaults
    }

    mutating func validate() throws {
        guard version == 1 else { throw LabError("Unsupported preset version \(version).") }
        burst.validate()
        simulation.validate()
        render.validate()
        environment.validate()
        custom.validate()
        metalFX.validate()
        effects.validate()
        detonation.validate()
        targetFrameRate = clamped(targetFrameRate, 24...120)
    }

    static func load(_ url: URL) throws -> Self {
        let data = try Data(contentsOf: url)
        var config = try JSONDecoder().decode(Self.self, from: data)
        try config.validate()
        return config
    }

    func save(_ url: URL) throws {
        var config = self
        try config.validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(config).write(to: url, options: .atomic)
    }
}

struct LabError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

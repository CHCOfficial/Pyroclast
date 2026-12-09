import Foundation
import Metal
import simd

struct ToolOptions {
    private let values: [String: String]

    init(_ args: ArraySlice<String>) throws {
        guard args.count % 2 == 0 else { throw LabError("Options require a value. Run --help for usage.") }
        var values: [String: String] = [:]
        var i = args.startIndex
        while i < args.endIndex {
            let key = args[i]
            guard key.hasPrefix("--"), values[key] == nil else { throw LabError("Invalid or repeated option \(key).") }
            values[key] = args[i + 1]
            i += 2
        }
        self.values = values
    }

    func check(_ accepted: Set<String>) throws {
        if let invalid = values.keys.first(where: { !accepted.contains($0) }) {
            throw LabError("Unknown option \(invalid). Run --help for usage.")
        }
    }

    subscript(_ key: String) -> String? { values[key] }

    func integer(_ key: String, default fallback: Int, within range: ClosedRange<Int>) throws -> Int {
        guard let raw = values[key] else { return fallback }
        guard let result = Int(raw), range.contains(result) else {
            throw LabError("\(key) requires an integer between \(range.lowerBound) and \(range.upperBound).")
        }
        return result
    }

    func finite(_ key: String, default fallback: Float, within range: ClosedRange<Float>) throws -> Float {
        guard let raw = values[key] else { return fallback }
        guard let result = Float(raw), result.isFinite, range.contains(result) else {
            throw LabError("\(key) requires a number between \(range.lowerBound) and \(range.upperBound).")
        }
        return result
    }

    func size(default fallback: String) throws -> (width: Int, height: Int) {
        let raw = values["--resolution"] ?? fallback
        let pieces = raw.lowercased().split(separator: "x")
        guard pieces.count == 2, let width = Int(pieces[0]), let height = Int(pieces[1]),
              (64...8192).contains(width), (64...8192).contains(height) else {
            throw LabError("Resolution must use WIDTHxHEIGHT (64 to 8192 pixels per side).")
        }
        return (width, height)
    }

    private func toggle(_ key: String, default fallback: Bool) throws -> Bool {
        switch values[key] {
        case "on": return true
        case "off": return false
        case nil: return fallback
        default: throw LabError("\(key) accepts on or off.")
        }
    }

    func configuration(_ starting: LabConfiguration = LabConfiguration()) throws -> LabConfiguration {
        var config = starting
        if let path = values["--config"] { config = try .load(URL(fileURLWithPath: path)) }
        if let label = values["--preset"] {
            guard let preset = Burst(rawValue: label) else { throw LabError("Unknown burst preset \(label).") }
            config.select(preset)
        }
        if let label = values["--quality"] {
            guard let quality = Quality(rawValue: label) else { throw LabError("Unknown quality profile \(label).") }
            config.quality = quality
        }
        if let raw = values["--seed"] {
            guard let seed = UInt32(raw) else { throw LabError("--seed requires a 32-bit unsigned integer.") }
            config.burst.seed = seed
        }
        config.render.temporal = try toggle("--temporal", default: config.render.temporal)
        config.effects.tileCulling = try toggle("--tile-culling", default: config.effects.tileCulling)
        config.effects.smokeMotion = try toggle("--smoke-motion", default: config.effects.smokeMotion)
        config.effects.propCollisions = try toggle("--prop-collisions", default: config.effects.propCollisions)
        config.effects.burstInteraction = try toggle("--burst-interaction", default: config.effects.burstInteraction)
        config.effects.interactionStrength = try finite("--interaction-strength", default: config.effects.interactionStrength,
                                                        within: EffectsSettings.interactionRange)
        if let raw = values["--metalfx"] {
            guard let mode = MetalFXMode(rawValue: raw) else { throw LabError("--metalfx accepts off or spatial.") }
            config.metalFX.mode = mode
        }
        config.metalFX.scale = try finite("--scene-scale", default: config.metalFX.scale, within: MetalFXSettings.scaleRange)
        if let light = values["--lighting"] {
            switch light {
            case "front": config.environment.azimuth = 30
            case "side": config.environment.azimuth = -76
            case "back": config.environment.azimuth = -155
            default: throw LabError("--lighting accepts front, side or back.")
            }
        }
        // Offscreen measurements use a fixed render scale.
        config.dynamicResolution = false
        try config.validate()
        return config
    }
}

enum LabCommandLine {
    static let shared: Set<String> = ["--config", "--preset", "--quality", "--seed", "--resolution",
                                     "--scale", "--temporal", "--lighting", "--output", "--metalfx",
                                     "--scene-scale", "--tile-culling", "--smoke-motion", "--prop-collisions",
                                     "--burst-interaction", "--interaction-strength"]

    static func run(_ args: [String]) throws {
        let options = try ToolOptions(args.dropFirst())
        switch args[0] {
        case "--help":
            print("""
            Pyroclast · Metal effects lab
              --cpu-test
              --validate [--reference PATH] [--write-reference PATH]
              --snapshot --output DIRECTORY [--ages 0.28,0.48,1.8] [--position 0,0,0]
              --benchmark [--scenario single-medium] [--warmup 90] [--frames 420]
                          [--seconds 120] [--trace FILE.gputrace] [--output FILE.json]

            Common options
              --quality performance|balanced|high|cinematic|reference|custom
              --preset detonation|fuel|impact|industrial|fireball
              --config FILE.json    --seed INTEGER    --resolution 2560x1440
              --scale 0.3…1         --temporal on|off  --lighting front|side|back
              --metalfx off|spatial --scene-scale 0.50…0.95
              --tile-culling on|off --smoke-motion on|off --prop-collisions on|off
              --burst-interaction on|off --interaction-strength 0…2

            Benchmark scenarios
              single-small, single-medium, single-large, triple, ten, smoke, fire,
              inside, rapid, sustained
            """)
        case "--cpu-test":
            try options.check([])
            try EngineChecks.cpu()
        case "--validate":
            try options.check(["--reference", "--write-reference"])
            try EngineChecks.gpu(options)
        case "--snapshot":
            try options.check(shared.union(["--ages", "--position"]))
            try snapshots(options)
        case "--benchmark":
            try options.check(shared.union(["--scenario", "--warmup", "--frames", "--seconds", "--trace"]))
            try Benchmark.run(options)
        default:
            throw LabError("Unknown command \(args[0]). Run --help for usage.")
        }
    }

    private static func snapshots(_ options: ToolOptions) throws {
        guard let path = options["--output"] else { throw LabError("--snapshot requires an output directory.") }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        let rawAges = (options["--ages"] ?? "0.28,0.48,1.8").split(separator: ",")
        let ticks = rawAges.compactMap { Float($0) }.compactMap { age -> Int? in
            guard age.isFinite, (0.016...14).contains(age) else { return nil }
            return max(1, Int((age * 60).rounded()))
        }.sorted()
        guard ticks.count == rawAges.count, !ticks.isEmpty else {
            throw LabError("--ages requires comma-separated times from 0.016 to 14 seconds.")
        }
        let size = try options.size(default: "1440x900")
        let config = try options.configuration()
        let scale = try options.finite("--scale", default: config.budget.scale, within: 0.3...1)
        let offscreen = try Offscreen(configuration: config, width: size.width, height: size.height)
        let pieces = (options["--position"] ?? "0,0,0").split(separator: ",", omittingEmptySubsequences: false)
        let coordinates = pieces.compactMap { Float($0) }
        guard coordinates.count == 3, coordinates.count == pieces.count,
              (-35...35).contains(coordinates[0]), (0...16).contains(coordinates[1]),
              (-35...35).contains(coordinates[2]) else {
            throw LabError("--position takes x,y,z in the test range (x/z ±35, y 0–16).")
        }
        let position = SIMD3(coordinates[0], coordinates[1], coordinates[2])
        var camera = Camera()
        camera.target += position
        let request = RenderRequest(camera: camera, configuration: config, scaleOverride: scale)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        offscreen.renderer.simulation.trigger(config, at: position, eye: request.camera.eye)
        var current = 0
        for target in ticks {
            while current < target {
                try offscreen.frame(request)
                current += 1
            }
            let name = String(format: "%@-%04dms.png", config.preset.rawValue, target * 1000 / 60)
            let url = output.appendingPathComponent(name)
            try offscreen.png(url)
            print(url.path)
        }
    }
}

func writeJSON<T: Encodable>(_ object: T, to url: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(object).write(to: url, options: .atomic)
}

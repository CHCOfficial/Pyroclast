import Darwin
import Foundation
import Metal
import QuartzCore
import simd

enum Scenario: String, CaseIterable {
    case small = "single-small", medium = "single-medium", large = "single-large"
    case triple, ten, smoke, fire, inside, rapid, sustained

    var configuration: LabConfiguration {
        var config = LabConfiguration()
        config.quality = .high
        switch self {
        case .small:
            config.burst.size = 0.55
        case .large:
            config.select(.fireball)
            config.quality = .cinematic
        case .triple:
            config.quality = .balanced
        case .ten:
            config.quality = .balanced
            config.burst.size = 0.58
        case .smoke:
            config.select(.impact)
            config.render.emission = 0
        case .fire:
            config.select(.fuel)
            config.render.absorption = 0.48
            config.render.emission = 1.45
        case .rapid:
            config.quality = .performance
        default:
            break
        }
        return config
    }

    var repetitions: Int {
        switch self {
        case .triple: return 3
        case .ten: return 10
        default: return 1
        }
    }

    func prepare(_ tick: Int, runner: Offscreen, request: inout RenderRequest) {
        let phase = tick % 420
        let sim = runner.renderer.simulation
        var camera = Camera()
        if self == .inside {
            let t = clamped(Float(phase) / 185, 0...1)
            let travel = t * t * (3 - 2 * t)
            camera.place(SIMD3(3.1 - travel * 3.5, 2.6 + travel * 0.45, 12 - travel * 14.2),
                         lookingAt: SIMD3(-0.8, 3.4, -7.0))
        } else if self == .ten {
            camera.place(SIMD3(3.3, 9.2, 25), lookingAt: SIMD3(0, 2.7, -1.9))
        } else if self == .triple {
            camera.place(SIMD3(5.9, 7.1, 19.8), lookingAt: SIMD3(0, 2.8, -1.35))
        }
        request.camera = camera
        if phase == 0 { sim.clear() }
        if phase == 0 || (self == .rapid && phase % 19 == 0) {
            for i in 0..<repetitions {
                var config = request.configuration
                let p: SIMD3<Float>
                switch self {
                case .triple:
                    p = [SIMD3(-4.2, 0, -0.1), SIMD3(0, 0, -3.5), SIMD3(3.7, 0, 0.8)][i]
                case .ten:
                    p = SIMD3(Float(i % 5 - 2) * 4.3, 0, Float(i / 5) * -5.5 + 1.7)
                case .rapid:
                    p = SIMD3(Float((phase / 19) % 5 - 2) * 1.9, 0, -Float((phase / 19) % 3) * 1.2)
                    config.burst.seed &+= UInt32(phase)
                default: p = .zero
                }
                config.burst.seed &+= UInt32(i) &* 0x9E3779B9
                sim.trigger(config, at: p, eye: camera.eye)
            }
        }
    }
}

private struct BenchmarkResult: Encodable {
    let schema = 2
    let scenario, gpu, machine, os, cpu, startThermalState, endThermalState: String
    let memoryBytes: UInt64
    let lowPowerMode: Bool
    let width, height, internalWidth, internalHeight, warmupFrames, frames: Int
    let sceneWidth, sceneHeight: Int
    let metalFXStatus: String
    let profileStride: Int
    let measuredSeconds: Double
    let configuration: LabConfiguration
    let scale: Float
    let peakBursts, peakVisibleBursts, maximumTrackedBytes: Int
    let wallMilliseconds, cpuMilliseconds: SampleDistribution
    let gpuMilliseconds: SampleDistribution?
    let stageMilliseconds: [String: SampleDistribution]
    let wallSamples, gpuSamples: [Double]?
}

enum Benchmark {
    static func run(_ options: ToolOptions) throws {
        let name = options["--scenario"] ?? "single-medium"
        guard let scenario = Scenario(rawValue: name) else { throw LabError("Unknown scenario \(name).") }
        let configuration = try options.configuration(scenario.configuration)
        let size = try options.size(default: scenario.repetitions > 1 ? "1920x1080" : "2560x1440")
        let scale = try options.finite("--scale", default: configuration.budget.scale, within: 0.3...1)
        let warmup = try options.integer("--warmup", default: 90, within: 0...10000)
        let requested = try options.integer("--frames", default: 420, within: 1...500000)
        let minimumSeconds = try options.finite("--seconds", default: scenario == .sustained ? 120 : 0, within: 0...3600)
        let runner = try Offscreen(configuration: configuration, width: size.width, height: size.height)
        var request = RenderRequest(configuration: configuration, scaleOverride: scale)
        let capture = MTLCaptureManager.shared()
        if let trace = options["--trace"] {
            guard capture.supportsDestination(.gpuTraceDocument) else {
                throw LabError("Metal trace export is unavailable. Try MTL_CAPTURE_ENABLED=1 on a Mac with Xcode.")
            }
            let descriptor = MTLCaptureDescriptor()
            descriptor.captureObject = runner.renderer.metal.queue
            descriptor.destination = .gpuTraceDocument
            descriptor.outputURL = URL(fileURLWithPath: trace)
            for tick in 0..<52 {
                scenario.prepare(tick, runner: runner, request: &request)
                try runner.frame(request)
            }
            try capture.startCapture(with: descriptor)
            defer { capture.stopCapture() }
            scenario.prepare(52, runner: runner, request: &request)
            try runner.frame(request)
            print("Saved Metal capture to \(trace)")
            return
        }

        for tick in 0..<warmup {
            scenario.prepare(tick, runner: runner, request: &request)
            try runner.frame(request)
        }

        let process = ProcessInfo.processInfo
        let profileEvery = 13
        let startThermal = thermal(process.thermalState)
        let wallBeginning = CACurrentMediaTime()
        var wall: [Double] = [], gpu: [Double] = [], cpu: [Double] = []
        var stages: [String: [Double]] = [:]
        var peakBursts = 0, peakVisibleBursts = 0, bytes = 0, frame = 0
        var sceneSize = PixelSize(width: size.width, height: size.height)
        var volumeSize = sceneSize.scaled(scale)
        var metalFXStatus = MetalFXStatus.off
        repeat {
            scenario.prepare(frame, runner: runner, request: &request)
            request.profile = frame % profileEvery == 6
            let start = CACurrentMediaTime()
            let metrics = try runner.frame(request)
            if !request.profile {
                wall.append((CACurrentMediaTime() - start) * 1000)
                cpu.append(metrics.cpuMilliseconds)
                if let duration = metrics.gpuMilliseconds { gpu.append(duration) }
            }
            for (stage, value) in metrics.stages {
                stages[stage, default: []].append(value)
            }
            peakBursts = max(peakBursts, metrics.activeBursts)
            peakVisibleBursts = max(peakVisibleBursts, metrics.visibleBursts)
            bytes = max(bytes, metrics.resourceBytes)
            sceneSize = metrics.sceneSize
            volumeSize = PixelSize(width: metrics.volumeWidth, height: metrics.volumeHeight)
            metalFXStatus = metrics.metalFX
            frame += 1
        } while frame < requested || CACurrentMediaTime() - wallBeginning < Double(minimumSeconds)

        let elapsed = CACurrentMediaTime() - wallBeginning
        let result = BenchmarkResult(
            scenario: name, gpu: runner.gpu.name, machine: sysctlText("hw.model"),
            os: process.operatingSystemVersionString, cpu: sysctlText("machdep.cpu.brand_string"),
            startThermalState: startThermal, endThermalState: thermal(process.thermalState),
            memoryBytes: process.physicalMemory, lowPowerMode: process.isLowPowerModeEnabled,
            width: size.width, height: size.height, internalWidth: volumeSize.width, internalHeight: volumeSize.height,
            warmupFrames: warmup, frames: frame, sceneWidth: sceneSize.width, sceneHeight: sceneSize.height,
            metalFXStatus: metalFXStatus.rawValue, profileStride: profileEvery, measuredSeconds: elapsed,
            configuration: configuration, scale: scale, peakBursts: peakBursts, peakVisibleBursts: peakVisibleBursts,
            maximumTrackedBytes: bytes, wallMilliseconds: SampleDistribution(wall),
            cpuMilliseconds: SampleDistribution(cpu), gpuMilliseconds: gpu.isEmpty ? nil : SampleDistribution(gpu),
            stageMilliseconds: stages.mapValues(SampleDistribution.init),
            wallSamples: wall.count < 6000 ? wall : nil, gpuSamples: gpu.count < 6000 ? gpu : nil)
        if let path = options["--output"] {
            try writeJSON(result, to: URL(fileURLWithPath: path))
        }
        print("\(name) · \(size.width)×\(size.height) · \(configuration.quality.title) · \(frame) frames · "
            + "\(peakBursts) peak bursts · MetalFX \(metalFXStatus.rawValue) · scene \(sceneSize.title)")
        print(String(format: "Serialized offscreen wall p50 %.3f ms, p95 %.3f ms",
                     result.wallMilliseconds.median, result.wallMilliseconds.p95))
        if let gpuStats = result.gpuMilliseconds {
            print(String(format: "GPU execution p50 %.3f ms, p95 %.3f ms", gpuStats.median, gpuStats.p95))
        }
    }

    private static func sysctlText(_ name: String) -> String {
        var count = 0
        guard sysctlbyname(name, nil, &count, nil, 0) == 0, count > 0 else { return "Unavailable" }
        var bytes = [CChar](repeating: 0, count: count)
        guard sysctlbyname(name, &bytes, &count, nil, 0) == 0 else { return "Unavailable" }
        return String(cString: bytes)
    }

    private static func thermal(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }
}

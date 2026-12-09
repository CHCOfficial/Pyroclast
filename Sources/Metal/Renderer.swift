import Foundation
import Metal
import simd
import QuartzCore

struct RenderRequest {
    var camera = Camera()
    var configuration = LabConfiguration()
    var ticks = 1
    var scaleOverride: Float?
    var marker: SIMD3<Float>?
    var profile = false
}

final class Renderer {
    let metal: MetalContext
    let range: TestRange
    let simulation: VolumeSimulation
    let supportsMetalFX: Bool
    private let stageCounters: [StageCounters]
    private var spatialUpscaler: SpatialUpscaler?
    private var spatialLayout: SpatialLayout?
    private(set) var targets: FrameTargets?
    private(set) var frameIndex: UInt32 = 0
    private var simulationTicks: UInt64 = 0
    private var historyIndex = 0
    private var previous: CameraPose?
    private var previousConfig: LabConfiguration?
    private var previousRevision: UInt64 = 0
    private var previousVisibleSlots: UInt32 = 0
    private var shadowDirection: SIMD3<Float>?
    private var previousHadVolumes = false
    private var previousResolvedVolume = false
    private var previousCulledTiles = false

    init(device: MTLDevice, configuration: LabConfiguration = LabConfiguration()) throws {
        guard device.hasUnifiedMemory && device.supportsFamily(.apple7) else {
            throw LabError("Pyroclast requires an Apple silicon Mac.")
        }
        metal = try MetalContext(device: device)
        range = try TestRange(device: device)
        simulation = try VolumeSimulation(metal: metal, budget: configuration.budget, colliders: range.colliders)
        supportsMetalFX = SpatialUpscaler.supported(on: device)
        stageCounters = (0..<3).map { _ in StageCounters(device: device) }
    }

    private func prepareMetalFX(_ config: LabConfiguration, output: PixelSize) -> MetalFXStatus {
        let settings = config.metalFX
        let nativeStatus: MetalFXStatus?
        if settings.mode == .off {
            nativeStatus = .off
        } else if config.quality == .reference || config.render.diagnostic != .composite {
            nativeStatus = .bypassed
        } else if !supportsMetalFX || min(output.width, output.height) < 64 {
            nativeStatus = .unavailable
        } else {
            nativeStatus = nil
        }
        if let nativeStatus {
            spatialUpscaler = nil
            spatialLayout = nil
            return nativeStatus
        }
        var validated = settings
        validated.validate()
        let layout = SpatialLayout(input: output.scaled(validated.scale), output: output)
        if spatialLayout != layout {
            // A failed setup is retried when the dimensions or mode change.
            spatialUpscaler = try? SpatialUpscaler(device: metal.device, layout: layout)
            spatialLayout = layout
        }
        return spatialUpscaler != nil ? .spatial : .unavailable
    }

    func makeOffscreen(width: Int, height: Int) throws -> MTLTexture {
        guard width > 0, height > 0, width <= 8192, height <= 8192 else {
            throw LabError("The requested output must be between 1 and 8192 pixels per side.")
        }
        return try MetalContext.texture(metal.device, format: MetalContext.outputFormat, width: width, height: height,
                                        usage: [.renderTarget, .shaderRead], label: "Offscreen image")
    }

    func encode(_ request: RenderRequest, output: MTLTexture, command: MTLCommandBuffer) throws -> EncodedFrame {
        let start = CACurrentMediaTime()
        let config = request.configuration
        let budget = config.budget
        let outputSize = PixelSize(width: output.width, height: output.height)
        let metalFXStatus = prepareMetalFX(config, output: outputSize)
        let sceneSize = spatialUpscaler?.layout.input ?? outputSize
        let scale = request.scaleOverride ?? budget.scale
        let low = sceneSize.scaled(scale)
        let sceneUsage = (spatialUpscaler?.inputUsage ?? []).union([.renderTarget, .shaderRead])
        let resized = targets?.sceneSize != sceneSize || targets?.volumeSize != low
            || targets?.scene.usage.contains(sceneUsage) != true
        if resized {
            targets = try FrameTargets(device: metal.device, sceneSize: sceneSize, volumeSize: low,
                                       sceneUsage: sceneUsage, reusing: targets)
        }
        guard let target = targets else { throw LabError("No render targets are available.") }
        let counters = request.profile ? stageCounters[Int(frameIndex % 3)] : nil
        counters?.begin(device: metal.device)
        command.label = "Pyroclast frame \(frameIndex)"
        let ticks = clamped(request.ticks, 0...4)
        try simulation.encodeTicks(ticks, settings: config.simulation, effects: config.effects,
                                   command: command, counters: counters)
        simulationTicks &+= UInt64(ticks)
        let pose = request.camera.pose(aspect: Float(output.width) / Float(output.height))
        simulation.collectVisible(pose: pose, settings: config.simulation)
        let visibleSlots = simulation.indices.reduce(UInt32(0)) { $0 | (1 << $1) }
        let priorPose = previous ?? pose
        let render = config.render
        let diagnostic = render.diagnostic
        let haveEffects = !simulation.indices.isEmpty
        let haveVolume = haveEffects && render.volumes && diagnostic != .particles
        let canResolve = haveVolume && render.temporal && config.quality != .reference && diagnostic == .composite
        let cullTiles = haveVolume && config.effects.tileCulling && diagnostic == .composite
        let cameraCut = simd_distance(priorPose.eye, pose.eye) > 2.25
            || simd_dot(priorPose.forward, pose.forward) < 0.94
            || abs(priorPose.tangents.y - pose.tangents.y) > 0.055
        let renderChanged = previousConfig?.render != render || previousConfig?.environment != config.environment
            || previousConfig?.budget != budget || previousConfig?.metalFX != config.metalFX
            || previousConfig?.effects != config.effects
        let cleanHistory = resized || renderChanged || !previousResolvedVolume || cameraCut
            || previousRevision != simulation.revision || previousVisibleSlots != visibleSlots
        var flags: UInt32 = 0
        if render.volumes { flags |= GPUFrame.volumes }
        if render.shadows { flags |= GPUFrame.shadows }
        if render.detail { flags |= GPUFrame.detail }
        if canResolve { flags |= GPUFrame.temporal }
        if canResolve && !cleanHistory { flags |= GPUFrame.validHistory }
        if render.sparks { flags |= GPUFrame.sparks }
        if render.debris { flags |= GPUFrame.debris }
        if render.shockwave { flags |= GPUFrame.shock }
        if render.heatDistortion { flags |= GPUFrame.heat }
        let bloom = render.bloom && diagnostic == .composite && haveEffects
        if bloom { flags |= GPUFrame.bloom }
        if request.marker != nil { flags |= GPUFrame.showMarker }
        if cullTiles { flags |= GPUFrame.tileCulling }
        if canResolve && config.effects.smokeMotion { flags |= GPUFrame.smokeMotion }
        let sun = config.environment.sun
        let frame = GPUFrame(
            viewProjection: pose.viewProjection,
            previousViewProjection: priorPose.viewProjection,
            lightViewProjection: TestRange.sunProjection(sun),
            eyeTime: SIMD4(pose.eye, Float(simulationTicks % 216_000) / 60),
            forwardTanX: SIMD4(pose.forward, pose.tangents.x),
            rightTanY: SIMD4(pose.right, pose.tangents.y),
            upExposure: SIMD4(pose.up, config.environment.exposure),
            previousEye: SIMD4(priorPose.eye, Float(ticks) / 60),
            sunLight: SIMD4(sun, config.environment.light),
            optical: SIMD4(render.scattering, render.absorption, render.emission, render.anisotropy),
            atmosphere: SIMD4(config.environment.fog, Float(budget.lightTaps), Float(sceneSize.width), Float(sceneSize.height)),
            marker: SIMD4(request.marker ?? .zero, 0),
            options: SIMD4(UInt32(simulation.indices.count), UInt32(budget.steps), flags, diagnostic.rawValue),
            viewport: SIMD4(UInt32(low.width), UInt32(low.height), frameIndex, config.environment.ground.rawValue))
        if haveVolume {
            let lightChanged = previousConfig?.environment.sun != sun || previousConfig?.render.shadows != render.shadows
                || previousConfig?.render.absorption != render.absorption || previousConfig?.budget.lightTaps != budget.lightTaps
            try simulation.encodeLight(frame, command: command, counters: counters,
                                      invalidate: lightChanged || !previousHadVolumes || (cullTiles && !previousCulledTiles))
        }
        if shadowDirection != sun {
            try encodeShadow(frame, command: command, counters: counters)
            shadowDirection = sun
        }
        try encodeScene(frame, target: target, command: command, counters: counters)
        let next = 1 - historyIndex
        var resolvedVolume = target.volume
        if haveVolume {
            if cullTiles { try encodeTileMask(frame, target: target, command: command, counters: counters) }
            try encodeMarch(frame, target: target, metadata: target.meta[next], command: command, counters: counters)
            if canResolve {
                try encodeResolve(frame, target: target, next: next, previous: historyIndex, command: command, counters: counters)
                resolvedVolume = target.history[next]
            }
        }
        let drawParticles = haveEffects && (render.sparks || render.debris) && (diagnostic == .composite || diagnostic == .particles)
        let useComposite = haveEffects || request.marker != nil || diagnostic != .composite
        if useComposite {
            try encodeComposite(frame, volume: resolvedVolume, metadata: target.meta[next],
                                target: target, command: command, counters: counters)
        }
        if drawParticles {
            try encodeParticles(frame, volume: resolvedVolume, metadata: target.meta[next],
                                target: target, sparks: render.sparks, debris: render.debris,
                                command: command, counters: counters)
        }
        var hdr = useComposite ? target.composite : target.scene
        if let spatialUpscaler {
            spatialUpscaler.encode(color: hdr, command: command)
            hdr = spatialUpscaler.output
        }
        if bloom { try encodeBloom(hdr, target: target, command: command, counters: counters) }
        try encodeTone(frame, hdr: hdr, bloom: target.bloom[0], output: output, command: command, counters: counters)
        if let counters {
            simulation.encodeParticleCount(command: command, counters: counters, sparks: render.sparks, debris: render.debris)
        }
        previous = pose
        previousConfig = config
        previousHadVolumes = haveVolume
        previousResolvedVolume = canResolve
        previousCulledTiles = cullTiles
        previousRevision = simulation.revision
        previousVisibleSlots = visibleSlots
        historyIndex = next
        frameIndex &+= 1

        let preparation = (CACurrentMediaTime() - start) * 1000
        let resources = target.bytes + simulation.bytes + metal.noise.allocatedSize
            + metal.shadowMap.allocatedSize + range.buffer.allocatedSize + (spatialUpscaler?.output.allocatedSize ?? 0)
        let metrics = FrameMetrics(cpuMilliseconds: preparation, gpuMilliseconds: nil, stages: [:],
            activeBursts: simulation.activeCount, visibleBursts: simulation.indices.count, activeParticles: nil,
            grid: simulation.grid, volumeWidth: low.width, volumeHeight: low.height,
            sceneSize: sceneSize, outputSize: outputSize, metalFX: metalFXStatus, resourceBytes: resources)
        return .init(metrics: metrics, counters: counters)
    }
}

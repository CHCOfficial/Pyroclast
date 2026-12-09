import Foundation
import Metal
import simd

private func require(_ condition: @autoclosure () -> Bool, _ reason: String) throws {
    if !condition() { throw LabError(reason) }
}

private final class Checks {
    private var failed: [String] = []
    private var passed = 0

    func check(_ title: String, _ body: () throws -> Void) {
        do {
            try body()
            print("PASS  \(title)")
            passed += 1
        } catch {
            failed.append(title)
            print("FAIL  \(title) — \(error.localizedDescription)")
        }
    }

    func finish() throws {
        print("\(passed) passed · \(failed.count) failed")
        if !failed.isEmpty { throw LabError("\(failed.count) test checks failed.") }
    }
}

enum EngineChecks {
    static func cpu() throws {
        let checks = Checks()
        checks.check("Parameter validation and version rejection") {
            var config = LabConfiguration()
            config.burst.size = .nan
            config.burst.duration = 200
            config.custom.grid = 101
            config.custom.slots = 0
            config.custom.prioritySlots = 100
            try config.validate()
            try require(config.burst.size == 1 && config.burst.duration == 14, "Invalid burst bounds")
            try require(config.custom.grid == 96 && config.custom.slots == 1 && config.custom.prioritySlots == 1,
                        "Invalid resource bounds")
            let encoder = JSONEncoder()
            let body = try encoder.encode(config)
            var json = try JSONSerialization.jsonObject(with: body) as? [String: Any] ?? [:]
            json["version"] = 9
            var unrecognized = try JSONDecoder().decode(LabConfiguration.self, from: JSONSerialization.data(withJSONObject: json))
            do {
                try unrecognized.validate()
                throw LabError("Unknown schema was accepted")
            } catch let issue as LabError {
                try require(issue.message.contains("Unsupported preset version"), "Unknown schema was accepted")
            }
        }
        checks.check("All presets round-trip and have different source profiles") {
            var signatures: Set<Float> = []
            for preset in Burst.allCases {
                var config = LabConfiguration()
                config.select(preset)
                let encoded = try JSONEncoder().encode(config)
                let decoded = try JSONDecoder().decode(LabConfiguration.self, from: encoded)
                try require(config == decoded, "Preset round-trip changed")
                signatures.insert(preset.source.feed)
            }
            try require(signatures.count == Burst.allCases.count, "Source schedules are identical")
        }
        checks.check("Saved v1 configurations and optional settings") {
            var config = LabConfiguration()
            config.select(.fuel)
            let data = try JSONEncoder().encode(config)
            var old = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            old.removeValue(forKey: "metalFX")
            old.removeValue(forKey: "effects")
            old.removeValue(forKey: "detonation")
            let decoded = try JSONDecoder().decode(LabConfiguration.self, from: JSONSerialization.data(withJSONObject: old))
            try require(decoded == config, "Existing configuration decoded differently")
            old["effects"] = ["tileCulling": false, "smokeMotion": true, "propCollisions": false]
            let previousEffects = try JSONDecoder().decode(LabConfiguration.self, from: JSONSerialization.data(withJSONObject: old)).effects
            try require(!previousEffects.tileCulling && previousEffects.smokeMotion && !previousEffects.propCollisions
                        && previousEffects.burstInteraction && previousEffects.interactionStrength == 1,
                        "Pre-interaction effect settings decoded differently")

            config.metalFX = .init(mode: .spatial, scale: 1.4)
            config.effects.tileCulling = false
            config.effects.burstInteraction = false
            config.effects.interactionStrength = 2.8
            config.detonation = .init(point: .placed, placedSurface: SIMD3(50, 1.2, -40), altitude: 9,
                                      cyclePresets: true, varySeed: true, loopPause: 10)
            try config.validate()
            try require(config.metalFX.scale == 0.95, "MetalFX scale was not limited")
            try require(config.effects.interactionStrength == 2, "Burst interaction strength was not limited")
            try require(config.detonation.placedSurface == SIMD3(35, 1.2, -35), "Placed point was not limited")
            try require(config.detonation.altitude == 8 && config.detonation.loopPause == 5,
                        "Detonation settings were not limited")
            let stored = try JSONDecoder().decode(LabConfiguration.self, from: JSONEncoder().encode(config))
            try require(stored == config, "Optional settings were lost")
        }
        checks.check("Alternate, fixed, and placed detonation points") {
            var config = LabConfiguration()
            var sequence = DetonationSequence()
            let containers = SIMD3<Float>(-6.7, 0, -0.8)
            try require(sequence.nextPoint(config.detonation) == .center, "First cue does not start at center")
            try require(sequence.next(config, looping: true).position == .zero, "First cue missed center")
            try require(sequence.nextPosition(config.detonation) == containers, "Next marker missed containers")
            try require(sequence.next(config, looping: true).position == containers, "Second cue missed containers")
            try require(sequence.next(config, looping: false).position == .zero, "Manual cue did not alternate")

            config.detonation.point = .containerSide
            config.detonation.altitude = 2
            for _ in 0..<2 {
                try require(sequence.next(config, looping: true).position == containers + SIMD3(0, 2, 0),
                            "Fixed site moved or lost its height")
            }
            config.detonation.point = .placed
            config.detonation.placedSurface = SIMD3(3, 1, -2)
            try require(sequence.next(config, looping: false).position == SIMD3(3, 3, -2),
                        "Placed point did not preserve the picked surface")
            config.detonation.point = .alternate
            sequence.resetPoint()
            try require(sequence.nextPosition(config.detonation) == SIMD3(0, 2, 0), "Alternation did not reset")
        }
        checks.check("Repeatable demo preset and seed variation") {
            var config = LabConfiguration()
            config.select(.fireball)
            config.burst.seed = .max
            config.detonation.cyclePresets = true
            config.detonation.varySeed = true
            var first = DetonationSequence()
            var second = DetonationSequence()
            var kinds: [Burst] = []
            var seeds: Set<UInt32> = []
            for _ in 0..<6 {
                let cue = first.next(config, looping: true)
                kinds.append(cue.kind)
                seeds.insert(cue.parameters.seed)
                try require(cue == second.next(config, looping: true), "Loop variations were not repeatable")
            }
            try require(kinds == [.fireball, .detonation, .fuel, .impact, .industrial, .fireball], "Wrong preset cycle")
            try require(seeds.count == 6, "Loop seeds did not vary")
            let manual = first.next(config, looping: false)
            try require(manual.kind == .fireball && manual.parameters == config.burst, "Manual preset was varied")
            first.resetLoop()
            let restarted = first.next(config, looping: true)
            try require(restarted.kind == .fireball && restarted.parameters == config.burst,
                        "A new preset did not start with the configured seed")
        }
        checks.check("Deterministic source shapes and age") {
            var a = BurstEvent(kind: .detonation, parameters: .init(), position: .zero)
            let b = BurstEvent(kind: .detonation, parameters: .init(), position: .zero)
            let c = BurstEvent(kind: .detonation, parameters: .init(seed: 0), position: .zero)
            try require(a.lobes.map(\.centerRadius) == b.lobes.map(\.centerRadius), "Seed replay differs")
            try require(a.lobes.map(\.centerRadius) != c.lobes.map(\.centerRadius), "Seed has no effect")
            a.ticks = 419
            try require(!a.expired, "Event retired too early")
            a.ticks = 420
            try require(a.expired, "Event did not retire")
        }
        checks.check("Fixed step, slow motion, pause, manual step and backpressure") {
            var stepper = FixedStepper()
            try require(stepper.consume(1 / 120, rate: 1, paused: false, requestedSteps: 0) == 0, "Early tick")
            try require(stepper.consume(1 / 120, rate: 1, paused: false, requestedSteps: 0) == 1, "Lost tick")
            try require(stepper.consume(1 / 60, rate: 0.5, paused: false, requestedSteps: 0) == 0, "Slow motion")
            try require(stepper.consume(4, rate: 1, paused: true, requestedSteps: 0) == 0, "Pause advanced")
            try require(stepper.consume(4, rate: 1, paused: true, requestedSteps: 1) == 1, "Manual step")
            try require(stepper.consume(500, rate: 2, paused: false, requestedSteps: 0) == 4, "Catch-up unbounded")
            try require(stepper.consume(.nan, rate: 1, paused: false, requestedSteps: 0) == 0, "NaN advanced")
        }
        checks.check("Priority slots, far slot and constrained replacement") {
            let budget = Quality.high.settings
            try require(budget.resolution(for: 3) < budget.grid, "Secondary grid is full size")
            try require(budget.particleCapacity(for: 3) < budget.particles, "Secondary budget is full size")
            let empty = Array<BurstEvent?>(repeating: nil, count: budget.slots)
            try require(preferredSlot(in: empty, protecting: 3, for: .zero, eye: .zero) == 0, "Close priority")
            try require(preferredSlot(in: empty, protecting: 3, for: SIMD3(50, 0, 0), eye: .zero) == 3, "Far allocation")
            var old = BurstEvent(kind: .detonation, parameters: .init(), position: .zero)
            let young = old
            old.ticks = 300
            try require(preferredSlot(in: [young, old, young], protecting: 1, for: .zero, eye: .zero) == 1, "Replacement")
        }
        checks.check("Camera ray, projection, mode and slab intersections") {
            var camera = Camera()
            let pose = camera.pose(aspect: 16 / 9)
            let center = pose.project(camera.target)
            try require(center != nil && simd_distance(center!, SIMD2(0.5, 0.5)) < 1e-5, "Center projection")
            let uv = SIMD2<Float>(0.78, 0.23)
            let p = pose.eye + pose.ray(uv) * 13
            try require(simd_distance(pose.project(p)!, uv) < 1e-5, "Projection/ray round trip")
            let eye = camera.eye
            camera.setMode(.flight)
            try require(simd_distance(eye, camera.eye) < 1e-5, "Camera teleported on mode change")
            let cube = Bounds(min: SIMD3(repeating: -1), max: SIMD3(repeating: 1))
            try require(cube.interval(origin: .zero, ray: SIMD3(1, 0, 0)) == 0...1, "Inside slab")
            try require(cube.interval(origin: SIMD3(2, 0, 5), ray: SIMD3(0, 0, -1)) == nil, "Parallel miss")
        }
        checks.check("Host and Metal buffer layout") { try verifyLayouts() }
        try checks.finish()
    }

    static func gpu(_ options: ToolOptions) throws {
        let checks = Checks()
        var config = LabConfiguration()
        config.quality = .performance
        config.render.temporal = false
        let offscreen = try Offscreen(configuration: config, width: 640, height: 384)
        var request = RenderRequest(configuration: config)
        checks.check("GPU slabs, isotropic phase and Beer–Lambert invariants") {
            let metal = offscreen.renderer.metal
            guard let result = metal.device.makeBuffer(length: 8 * 4, options: .storageModeShared),
                  let command = metal.queue.makeCommandBuffer(),
                  let encoder = command.makeComputeCommandEncoder() else {
                throw LabError("Verification resources unavailable")
            }
            encoder.setBuffer(result, offset: 0, index: 0)
            encoder.dispatch(metal.compute["verifyVolumeMath"]!, width: 1)
            encoder.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            if let error = command.error { throw error }
            let actual = result.contents().assumingMemoryBound(to: Float.self)
            let expected: [Float] = [3, 5, 0, 1, 1, 0, exp(-1), 1]
            for (index, value) in expected.enumerated() {
                try require(abs(actual[index] - value) <= 0.00001, "GPU math differs at output \(index)")
            }
        }
        let empty = try offscreen.frame(request)
        let background = try offscreen.fingerprint()
        let sim = offscreen.renderer.simulation
        checks.check("Empty scene skips media and reports no active effects") {
            try require(empty.activeBursts == 0 && empty.visibleBursts == 0, "No-event frame generated media")
        }
        sim.trigger(config, at: .zero, eye: request.camera.eye)
        try offscreen.frame(request)
        let slot = sim.slots[0]
        let initialIndex = slot.readIndex
        checks.check("GPU initialization and first ping-pong swap") {
            try require(slot.event?.ticks == 1 && slot.media.width == config.budget.grid,
                        "Volume dimensions or initial age")
            try verifyField(offscreen, slot: slot)
            try offscreen.frame(request)
            try require(slot.readIndex == 1 - initialIndex && slot.event?.ticks == 2,
                        "Read and write fields did not swap")
        }
        for _ in 0..<29 { try offscreen.frame(request) }
        let burst = try offscreen.fingerprint()
        checks.check("Visible fire differs perceptually from the empty range") {
            try require(burst.difference(background) > 0.013 && burst.warmCoverage > 0.001,
                        "Combustion frame is too similar to the baseline")
        }
        if let path = options["--reference"] {
            checks.check("Perceptual regression against the stored fixed-seed render") {
                let baseline = try JSONDecoder().decode(ImageFingerprint.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
                try require(burst.difference(baseline) < 0.026 && abs(burst.warmCoverage - baseline.warmCoverage) < 0.045,
                            "Rendered structure or warm coverage moved outside tolerance")
            }
        }
        if let path = options["--write-reference"] {
            try writeJSON(burst, to: URL(fileURLWithPath: path))
        }

        checks.check("Pause holds scalar and rendered state") {
            request.ticks = 0
            try offscreen.frame(request)
            let stopped = try offscreen.fingerprint()
            try require(stopped.difference(burst) < 0.004, "Paused frame shifted")
            try require(slot.event?.ticks == 31, "Pause advanced the event")
            request.ticks = 1
            try offscreen.frame(request)
            try require(slot.event?.ticks == 32, "Resume failed")
        }
        checks.check("Overlapping bursts, camera inside and resized reconstruction") {
            sim.trigger(config, at: SIMD3(1.7, 0.6, 0.1), eye: request.camera.eye)
            request.camera.place(SIMD3(0.9, 1.38, 1.15), lookingAt: SIMD3(0, 2.1, -3))
            request.configuration.render.temporal = true
            for _ in 0..<24 { try offscreen.frame(request) }
            try offscreen.resize(width: 841, height: 477)
            let data = try offscreen.frame(request)
            try require(data.visibleBursts == 2, "An overlapping or camera-inside domain was culled")
            try require(data.volumeWidth == 345 && data.volumeHeight == 196, "Resized targets differ from the configured scale")
            try verifyField(offscreen, slot: slot)
        }
        checks.check("Tile culling preserves every volume pixel with overlap and an inside camera") {
            var paused = request
            paused.ticks = 0
            paused.configuration.render.temporal = false
            try verifyTiledImage(offscreen, request: paused)
            paused.camera = Camera()
            try verifyTiledImage(offscreen, request: paused)
        }
        checks.check("Behind-camera culling and rapid preset/quality changes") {
            request.camera.place(SIMD3(0, 7, 27), lookingAt: SIMD3(0, 12, 40))
            let culled = try offscreen.frame(request)
            try require(culled.activeBursts == 2 && culled.visibleBursts == 0, "Offscreen culling")
            request.camera = Camera()
            for kind in Burst.allCases {
                request.configuration.select(kind)
                sim.trigger(request.configuration, at: .zero, eye: request.camera.eye)
                try offscreen.frame(request)
            }
            request.configuration.quality = .balanced
            let resized = try offscreen.frame(request)
            try require(resized.grid == Quality.balanced.settings.grid && resized.activeBursts == 1, "Pool reconfiguration")
        }
        checks.check("Invalid output size is rejected without losing the previous target") {
            do {
                _ = try offscreen.renderer.makeOffscreen(width: 0, height: 400)
                throw LabError("Invalid texture was accepted")
            } catch let issue as LabError {
                try require(issue.message.contains("between 1 and 8192"), "Wrong allocation error")
            }
            _ = try offscreen.frame(request)
        }
        checks.check("Long-running fields and natural retirement") {
            request.configuration.burst.duration = 2.5
            sim.clear()
            sim.trigger(request.configuration, at: .zero, eye: request.camera.eye)
            request.ticks = 4
            for _ in 0..<27 { try offscreen.frame(request) }
            try verifyField(offscreen, slot: sim.slots[0])
            for _ in 0..<13 { try offscreen.frame(request) }
            try require(sim.activeCount == 0, "Expired volume retained a slot")
        }
        checks.check("Smoke motion changes reprojection on a moving camera within a bounded tolerance") {
            try verifySmokeHistory(offscreen, config: request.configuration)
        }
        checks.check("Solid props keep smoke outside the voxelized container") {
            try verifyPropFields(offscreen, config: request.configuration)
        }
        checks.check("Debris sweeps and rebounds from a box face") {
            try verifyDebrisImpact(offscreen.renderer.metal)
        }
        checks.check("Fresh pressure fronts displace existing smoke and particles within reach") {
            try verifyBurstInteraction(offscreen, config: config)
        }
        checks.check("MetalFX HDR path, resize, native switch and diagnostics bypass") {
            try verifyMetalFX(offscreen, config: request.configuration)
        }
        try checks.finish()
    }

    private static func verifyTiledImage(_ runner: Offscreen, request: RenderRequest) throws {
        var paused = request
        paused.configuration.effects.tileCulling = false
        try runner.frame(paused)
        guard let volume = runner.renderer.targets?.volume else { throw LabError("Missing march output") }
        let baseline = try runner.read(volume, bytesPerPixel: 8)
        paused.configuration.effects.tileCulling = true
        try runner.frame(paused)
        let culled = try runner.read(volume, bytesPerPixel: 8)
        for y in 0..<volume.height {
            let reference = baseline.0.contents().advanced(by: y * baseline.1)
            let actual = culled.0.contents().advanced(by: y * culled.1)
            try require(memcmp(reference, actual, volume.width * 8) == 0, "Ray pixels changed on row \(y)")
        }
    }

    private static func verifySmokeHistory(_ runner: Offscreen, config: LabConfiguration) throws {
        let sim = runner.renderer.simulation
        var request = RenderRequest(configuration: config, ticks: 2)
        request.configuration.select(.fuel)
        request.configuration.simulation.wind = 1.4
        request.configuration.render.temporal = true
        try runner.resize(width: 720, height: 408)
        func capture(trackSmoke: Bool) throws -> ImageFingerprint {
            sim.clear()
            request.configuration.effects.smokeMotion = trackSmoke
            request.camera = Camera()
            sim.trigger(request.configuration, at: .zero, eye: request.camera.eye)
            // Both runs cover the same whole periods of the ray jitter sequence.
            for step in 0..<48 {
                request.camera.yaw = 0.24 + Float(step) * 0.004
                try runner.frame(request)
            }
            return try runner.fingerprint()
        }
        let cameraOnly = try capture(trackSmoke: false)
        let withMotion = try capture(trackSmoke: true)
        let difference = withMotion.difference(cameraOnly)
        try require(difference > 0.00001 && difference < 0.015,
                    "Motion resolve difference fell outside tolerance (\(difference))")
    }

    private static func verifyPropFields(_ runner: Offscreen, config: LabConfiguration) throws {
        let sim = runner.renderer.simulation
        guard let prop = runner.renderer.range.colliders.first else { throw LabError("No solid geometry in the range") }
        var request = RenderRequest(configuration: config, ticks: 2)
        request.configuration.select(.fuel)
        request.camera.target += prop.centerMaterial.xyz
        let point = prop.centerMaterial.xyz - SIMD3<Float>(0, 0.65, 0)
        func maximumDensityInside(_ collides: Bool) throws -> Float {
            sim.clear()
            request.configuration.effects.propCollisions = collides
            sim.trigger(request.configuration, at: point, eye: request.camera.eye)
            for _ in 0..<20 { try runner.frame(request) }
            let slot = sim.slots[0]
            let media = try runner.read(slot.media, bytesPerPixel: 8)
            let motion = try runner.read(slot.motion, bytesPerPixel: 8)
            var density: Float = 0
            var interiorCells = 0
            for z in 0..<slot.dimension {
                for y in 0..<slot.dimension {
                    let scalar = media.0.contents().advanced(by: z * media.2 + y * media.1).assumingMemoryBound(to: Float16.self)
                    let velocity = motion.0.contents().advanced(by: z * motion.2 + y * motion.1).assumingMemoryBound(to: Float16.self)
                    for x in 0..<slot.dimension where velocity[x * 4 + 3] < -0.07 {
                        interiorCells += 1
                        density = max(density, Float(scalar[x * 4]))
                    }
                }
            }
            try require(interiorCells > 20, "Signed-distance field has too few solid cells")
            return density
        }
        let blocked = try maximumDensityInside(true)
        let free = try maximumDensityInside(false)
        try require(blocked == 0 && free > 0.08, "Smoke crossed a solid box or the control did not reach it")
    }

    private static func verifyDebrisImpact(_ metal: MetalContext) throws {
        let record = [SIMD4<Float>(-0.44, 0.6, 0, 1), SIMD4<Float>(19, 0, 0, 1), SIMD4<Float>(0, 0, 0, 0.025)]
        guard let buffer = record.withUnsafeBytes({
            metal.device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        }), let command = metal.queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else {
            throw LabError("Could not allocate the debris fixture")
        }
        let event = BurstEvent(kind: .detonation, parameters: .init(), position: .zero)
        let volume = GPUVolume(event: event, settings: .init(), dimension: 40, particles: 1, slot: 0, propCollisions: true)
        let box = BoxInstance(centerMaterial: SIMD4(0, 0.6, 0, 1), extentVariant: SIMD4(0.25, 0.55, 0.5, 0))
        encoder.setBuffer(buffer, offset: 0, index: 0)
        encoder.bind(volume, at: 1)
        encoder.bind(box, at: 2)
        encoder.bind(UInt32(1), at: 3)
        encoder.bind(GPUBlastPulse.inactive, at: 4)
        encoder.bind(UInt32(0), at: 5)
        encoder.dispatch(metal.compute["advanceParticles"]!, width: 1)
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        let particle = buffer.contents().assumingMemoryBound(to: SIMD4<Float>.self)
        try require(particle[0].x < -0.275 && particle[1].x < -1, "Fragment entered the box or missed the bounce")
    }

    private static func verifyBurstInteraction(_ runner: Offscreen, config: LabConfiguration) throws {
        let sim = runner.renderer.simulation
        var old = config
        old.select(.fuel)
        old.simulation.wind = 0
        func capture(enabled: Bool, origin: SIMD3<Float>) throws -> (smokeX: Float, particles: [SIMD4<Float>]) {
            sim.clear()
            var request = RenderRequest(configuration: old, ticks: 2)
            request.configuration.effects.burstInteraction = enabled
            sim.trigger(old, at: .zero, eye: request.camera.eye)
            for _ in 0..<24 { try runner.frame(request) }
            sim.trigger(config, at: origin, eye: request.camera.eye)
            for _ in 0..<21 { try runner.frame(request) }

            let slot = sim.slots[0]
            guard let event = slot.event else { throw LabError("The older plume was replaced") }
            let (field, row, slice) = try runner.read(slot.media, bytesPerPixel: 8)
            let cellWidth = (event.bounds.max.x - event.bounds.min.x) / Float(slot.dimension)
            var mass: Float = 0
            var moment: Float = 0
            for z in 0..<slot.dimension {
                for y in 0..<slot.dimension {
                    let cells = field.contents().advanced(by: z * slice + y * row).assumingMemoryBound(to: Float16.self)
                    for x in 0..<slot.dimension {
                        let density = Float(cells[x * 4])
                        mass += density
                        moment += density * (event.bounds.min.x + (Float(x) + 0.5) * cellWidth)
                    }
                }
            }
            try require(mass > 1, "The older smoke had no density to compare")

            let metal = runner.renderer.metal
            let size = slot.capacity * 3 * MemoryLayout<SIMD4<Float>>.stride
            guard let copy = metal.device.makeBuffer(length: size, options: .storageModeShared),
                  let command = metal.queue.makeCommandBuffer(), let blit = command.makeBlitCommandEncoder() else {
                throw LabError("Could not read the older particles")
            }
            blit.copy(from: slot.particles, sourceOffset: 0, to: copy, destinationOffset: 0, size: size)
            blit.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            if let error = command.error { throw error }
            let records = copy.contents().assumingMemoryBound(to: SIMD4<Float>.self)
            let positions = (0..<slot.capacity).map { records[$0 * 3] }
            return (moment / mass, positions)
        }

        let near = DetonationSequence.containerSide
        let control = try capture(enabled: false, origin: near)
        let moved = try capture(enabled: true, origin: near)
        let distant = try capture(enabled: true, origin: SIMD3(-55, 0, 0))
        let smokeShift = moved.smokeX - control.smokeX
        try require(smokeShift > 0.025, "Older smoke did not move away from the fresh burst (\(smokeShift))")
        let paired = zip(control.particles, moved.particles).filter { $0.w > 0 && $1.w > 0 }
        let particleShift = paired.reduce(Float(0)) { $0 + ($1.1.x - $1.0.x) } / Float(max(1, paired.count))
        try require(paired.count > 30 && particleShift > 0.04,
                    "Existing particles did not move away from the fresh burst (\(particleShift))")
        try require(abs(distant.smokeX - control.smokeX) < 0.001 && distant.particles == control.particles,
                    "A distant blast moved material outside its reach")
    }

    private static func verifyMetalFX(_ runner: Offscreen, config: LabConfiguration) throws {
        let sim = runner.renderer.simulation
        sim.clear()
        try runner.resize(width: 841, height: 477)
        var request = RenderRequest(configuration: config, ticks: 2)
        request.configuration.select(.detonation)
        request.configuration.render.temporal = false
        sim.trigger(request.configuration, at: .zero, eye: request.camera.eye)
        for _ in 0..<14 { try runner.frame(request) }
        let native = try runner.fingerprint()
        request.ticks = 0
        request.configuration.metalFX = .init(mode: .spatial, scale: 0.75)
        let scaled = try runner.frame(request)
        if runner.renderer.supportsMetalFX {
            try require(scaled.metalFX == .spatial && scaled.sceneSize == scaled.outputSize.scaled(0.75),
                        "HDR MetalFX did not encode at the requested input size")
            let output = try runner.fingerprint()
            let luminanceError = output.difference(native)
            let warmError = abs(output.warmCoverage - native.warmCoverage)
            try require(luminanceError < 0.035 && output.warmCoverage > 0.001 && warmError < 0.012,
                        "MetalFX luminance or flame coverage drifted (\(luminanceError), \(warmError))")
            try runner.resize(width: 779, height: 449)
            request.configuration.metalFX.scale = 0.55
            let resized = try runner.frame(request)
            try require(resized.metalFX == .spatial && resized.sceneSize == resized.outputSize.scaled(0.55),
                        "MetalFX was not rebuilt on resize")
        } else {
            try require(scaled.metalFX == .unavailable && scaled.sceneSize == scaled.outputSize, "Unsupported GPU fallback failed")
        }
        request.configuration.render.diagnostic = .density
        let diagnostic = try runner.frame(request)
        try require(diagnostic.metalFX == .bypassed && diagnostic.sceneSize == diagnostic.outputSize,
                    "Diagnostic did not use native rendering")
        request.configuration.render.diagnostic = .composite
        request.configuration.metalFX.mode = .off
        let disabled = try runner.frame(request)
        try require(disabled.metalFX == .off && disabled.sceneSize == disabled.outputSize,
                    "Disabling MetalFX did not restore native rendering")
    }

    private static func verifyField(_ runner: Offscreen, slot: VolumeSlot) throws {
        let media = try runner.read(slot.media, bytesPerPixel: 8)
        let motion = try runner.read(slot.motion, bytesPerPixel: 8)
        let n = slot.dimension
        var maximumDensity: Float = 0
        var maximumTemperature: Float = 0
        for z in 0..<n {
            for y in 0..<n {
                let scalar = media.0.contents().advanced(by: z * media.2 + y * media.1)
                    .assumingMemoryBound(to: UInt16.self)
                let velocity = motion.0.contents().advanced(by: z * motion.2 + y * motion.1)
                    .assumingMemoryBound(to: UInt16.self)
                for x in 0..<n {
                    for channel in 0..<3 {
                        let index = x * 4 + channel
                        let s = Float(Float16(bitPattern: scalar[index]))
                        let v = Float(Float16(bitPattern: velocity[index]))
                        if !s.isFinite || s < 0 || s > 4.61 || !v.isFinite || abs(v) > 34 {
                            throw LabError("Non-finite or out-of-range voxel at \(x),\(y),\(z)")
                        }
                        if channel == 0 { maximumDensity = max(maximumDensity, s) }
                        if channel == 1 { maximumTemperature = max(maximumTemperature, s) }
                    }
                }
            }
        }
        try require(maximumDensity > 0.03 && maximumTemperature > 0.035, "Field is empty")
    }
}

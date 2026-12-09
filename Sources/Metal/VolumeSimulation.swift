import Foundation
import Metal
import simd

final class VolumeSimulation {
    static let maximumSlots = 10
    private let metal: MetalContext
    private let colliders: [BoxInstance]
    let occupiedBounds: MTLBuffer
    let projectedBounds: MTLBuffer
    private(set) var slots: [VolumeSlot] = []
    private var placement: [BurstEvent?] = []
    private var blastPulses = Array(repeating: GPUBlastPulse.inactive, count: VolumeSimulation.maximumSlots)
    private(set) var indices: [Int] = []
    private(set) var uniforms: [GPUVolume] = []
    private(set) var revision: UInt64 = 0

    var activeCount: Int { slots.reduce(0) { $0 + ($1.event == nil ? 0 : 1) } }
    var bytes: Int {
        slots.reduce(occupiedBounds.allocatedSize + projectedBounds.allocatedSize) { $0 + $1.bytes }
    }
    var grid: Int { slots.first?.dimension ?? 0 }

    init(metal: MetalContext, budget: QualitySettings, colliders: [BoxInstance]) throws {
        self.metal = metal
        self.colliders = colliders
        let count = Self.maximumSlots
        guard let occupied = metal.device.makeBuffer(length: count * 6 * MemoryLayout<UInt32>.stride,
                                                      options: .storageModePrivate),
              let projected = metal.device.makeBuffer(length: count * MemoryLayout<SIMD4<Float>>.stride,
                                                       options: .storageModePrivate) else {
            throw LabError("Could not allocate the volume bounds.")
        }
        occupied.label = "Occupied light cells by slot"
        projected.label = "Screen-space occupied bounds"
        occupiedBounds = occupied
        projectedBounds = projected
        placement.reserveCapacity(Self.maximumSlots)
        indices.reserveCapacity(Self.maximumSlots)
        uniforms.reserveCapacity(Self.maximumSlots)
        try configure(budget)
    }

    @discardableResult
    func configure(_ budget: QualitySettings) throws -> Bool {
        let existing = slots.count == budget.slots && slots.indices.allSatisfy { index in
            let slot = slots[index]
            return slot.dimension == budget.resolution(for: index)
                && slot.capacity == budget.particleCapacity(for: index)
        }
        if existing { return false }
        // Make the new pool before discarding the previous one.
        slots = try (0..<budget.slots).map { index in
            try VolumeSlot(device: metal.device, dimension: budget.resolution(for: index),
                           particles: budget.particleCapacity(for: index), index: index)
        }
        revision &+= 1
        return true
    }

    func trigger(_ config: LabConfiguration, at position: SIMD3<Float>, eye: SIMD3<Float>) {
        trigger(BurstCue(kind: config.preset, parameters: config.burst, position: position),
                protecting: config.budget.prioritySlots, eye: eye)
    }

    func trigger(_ cue: BurstCue, protecting priority: Int, eye: SIMD3<Float>) {
        let position = cue.position
        guard position.x.isFinite && position.y.isFinite && position.z.isFinite else { return }
        placement.removeAll(keepingCapacity: true)
        for slot in slots { placement.append(slot.event) }
        guard let index = preferredSlot(in: placement, protecting: priority,
                                        for: position, eye: eye) else { return }
        let event = BurstEvent(kind: cue.kind, parameters: cue.parameters, position: position)
        let bounds = event.bounds
        // Include props beyond the grid for sparks that travel ahead of the smoke.
        let padding = SIMD3<Float>(repeating: 3.5 * event.parameters.size)
        slots[index].colliders = colliders.filter { box in
            let a = box.bounds
            return all(a.min .<= bounds.max + padding) && all(a.max .>= bounds.min - padding)
        }
        slots[index].event = event
        slots[index].lightingDirty = true
        revision &+= 1
    }

    func clear() {
        for slot in slots { slot.event = nil }
        revision &+= 1
    }

    func encodeTicks(_ ticks: Int, settings: SimulationSettings, effects: EffectsSettings, command: MTLCommandBuffer,
                     counters: StageCounters?) throws {
        let count = activeCount
        guard count > 0 else { return }
        if ticks == 0 && !slots.contains(where: { $0.event?.ticks == 0 }) { return }
        guard let encoder = counters == nil ? command.makeComputeCommandEncoder() : counters?.compute(command, "Simulation")
        else { throw LabError("Could not encode the simulation pass.") }
        encoder.label = "Fixed-step media and particle simulation"
        let strength = effects.burstInteraction && count > 1 && ticks > 0 ? effects.interactionStrength : 0
        encoder.bind(GPUBlastPulse.inactive, at: 4)
        for step in 0..<max(1, ticks) {
            if step > 0 { encoder.memoryBarrier(scope: [.textures, .buffers]) }
            let pulseMask = bindBlastPulses(strength: strength, encoder: encoder)
            for (slotIndex, slot) in slots.enumerated() {
                guard var event = slot.event, ticks > 0 || event.ticks == 0 else { continue }
                let initialize = event.ticks == 0
                event.ticks += 1
                if event.expired {
                    slot.event = nil
                    revision &+= 1
                    continue
                }
                let uniforms = GPUVolume(event: event, settings: settings, dimension: slot.dimension,
                                         particles: slot.capacity, slot: slotIndex, initialize: initialize,
                                         propCollisions: effects.propCollisions && !slot.colliders.isEmpty)
                let write = 1 - slot.readIndex
                encoder.setTexture(slot.fields[slot.readIndex], index: 0)
                encoder.setTexture(slot.velocities[slot.readIndex], index: 1)
                encoder.setTexture(slot.fields[write], index: 2)
                encoder.setTexture(slot.velocities[write], index: 3)
                encoder.setTexture(metal.noise, index: 4)
                encoder.bind(uniforms, at: 0)
                event.lobes.withUnsafeBytes { bytes in
                    encoder.setBytes(bytes.baseAddress!, length: bytes.count, index: 1)
                }
                encoder.bind(UInt32(slot.colliders.count), at: 3)
                if slot.colliders.isEmpty {
                    encoder.bind(BoxInstance(centerMaterial: .zero, extentVariant: .zero), at: 2)
                } else {
                    slot.colliders.withUnsafeBytes { bytes in
                        encoder.setBytes(bytes.baseAddress!, length: bytes.count, index: 2)
                    }
                }
                let otherPulses = initialize ? 0 : pulseMask & ~(1 << slotIndex)
                encoder.bind(mediaPulseMask(otherPulses, bounds: event.bounds), at: 5)
                let n = slot.dimension
                encoder.dispatch(metal.compute["advanceMedia"]!, width: n, height: n, depth: n)
                if slot.capacity > 0 {
                    encoder.setBuffer(slot.particles, offset: 0, index: 0)
                    encoder.bind(uniforms, at: 1)
                    // Particles can travel beyond their original volume bounds.
                    encoder.bind(otherPulses, at: 5)
                    encoder.dispatch(metal.compute["advanceParticles"]!, width: slot.capacity)
                }
                slot.readIndex = write
                slot.event = event
                slot.lightingDirty = true
            }
        }
        encoder.endEncoding()
    }

    private func bindBlastPulses(strength: Float, encoder: MTLComputeCommandEncoder) -> UInt32 {
        guard strength > 0 else { return 0 }
        var mask: UInt32 = 0
        // Snapshot the incoming fronts before advancing any slot so order cannot change a pulse's age.
        for (index, slot) in slots.enumerated() {
            guard let event = slot.event, let pulse = GPUBlastPulse(event: event, strength: strength) else { continue }
            blastPulses[index] = pulse
            mask |= 1 << index
        }
        if mask != 0 {
            blastPulses.withUnsafeBytes { bytes in
                encoder.setBytes(bytes.baseAddress!, length: bytes.count, index: 4)
            }
        }
        return mask
    }

    private func mediaPulseMask(_ candidates: UInt32, bounds: Bounds) -> UInt32 {
        var remaining = candidates
        var mask: UInt32 = 0
        while remaining != 0 {
            let index = remaining.trailingZeroBitCount
            remaining &= remaining - 1
            if blastPulses[index].intersects(bounds) { mask |= 1 << index }
        }
        return mask
    }

    func collectVisible(pose: CameraPose, settings: SimulationSettings) {
        indices.removeAll(keepingCapacity: true)
        uniforms.removeAll(keepingCapacity: true)
        for index in slots.indices {
            let slot = slots[index]
            guard let event = slot.event, event.ticks > 0, visible(event.bounds, pose: pose) else { continue }
            indices.append(index)
            uniforms.append(GPUVolume(event: event, settings: settings, dimension: slot.dimension,
                                      particles: slot.capacity, slot: index))
        }
    }

    private func visible(_ bounds: Bounds, pose: CameraPose) -> Bool {
        var allOutside: UInt8 = 0b111111
        for corner in 0..<8 {
            let p = SIMD4<Float>(corner & 1 == 0 ? bounds.min.x : bounds.max.x,
                                 corner & 2 == 0 ? bounds.min.y : bounds.max.y,
                                 corner & 4 == 0 ? bounds.min.z : bounds.max.z, 1)
            let q = pose.viewProjection * p
            var outside: UInt8 = 0
            if q.x < -q.w { outside |= 1 }
            if q.x > q.w { outside |= 2 }
            if q.y < -q.w { outside |= 4 }
            if q.y > q.w { outside |= 8 }
            if q.z < 0 { outside |= 16 }
            if q.z > q.w { outside |= 32 }
            allOutside &= outside
        }
        return allOutside == 0
    }

    func encodeLight(_ frame: GPUFrame, command: MTLCommandBuffer, counters: StageCounters?,
                     invalidate: Bool) throws {
        if invalidate { for slot in slots { slot.lightingDirty = true } }
        let dirty = indices.reduce(UInt32(0)) { mask, index in
            slots[index].lightingDirty ? mask | (1 << index) : mask
        }
        guard dirty != 0 else { return }
        guard let encoder = counters == nil ? command.makeComputeCommandEncoder() : counters?.compute(command, "Lighting")
        else { throw LabError("Could not encode the volume lighting pass.") }
        encoder.label = "Cache transmission, local emission and occupancy"
        encoder.setBuffer(occupiedBounds, offset: 0, index: 2)
        if frame.options.z & GPUFrame.tileCulling != 0 {
            encoder.bind(dirty, at: 3)
            encoder.dispatch(metal.compute["clearOccupiedBounds"]!, width: slots.count)
            encoder.memoryBarrier(scope: .buffers)
        }
        encoder.bind(frame, at: 1)
        for (visibleIndex, slotIndex) in indices.enumerated() {
            let slot = slots[slotIndex]
            guard slot.lightingDirty else { continue }
            encoder.setTexture(slot.media, index: 0)
            encoder.setTexture(slot.lighting, index: 1)
            encoder.bind(uniforms[visibleIndex], at: 0)
            let n = slot.lightDimension
            encoder.dispatch(metal.compute["cacheLight"]!, width: n, height: n, depth: n)
            slot.lightingDirty = false
        }
        encoder.endEncoding()
    }

    func encodeParticleCount(command: MTLCommandBuffer, counters: StageCounters,
                             sparks: Bool, debris: Bool) {
        guard let total = counters.resetCount(),
              sparks || debris,
              let encoder = command.makeComputeCommandEncoder() else { return }
        encoder.label = "Sample particle count"
        encoder.setBuffer(total, offset: 0, index: 1)
        encoder.bind(UInt32((sparks ? 1 : 0) | (debris ? 2 : 0)), at: 3)
        for slot in slots where slot.event != nil && slot.capacity > 0 {
            encoder.setBuffer(slot.particles, offset: 0, index: 0)
            encoder.bind(UInt32(slot.capacity), at: 2)
            encoder.dispatch(metal.compute["countParticles"]!, width: slot.capacity)
        }
        encoder.endEncoding()
    }
}

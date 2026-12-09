import Metal

extension Renderer {
    private func setVolumes(_ encoder: MTLRenderCommandEncoder, at index: Int) {
        if simulation.uniforms.isEmpty {
            encoder.fragment(GPUVolume.inactive, at: index)
        } else {
            simulation.uniforms.withUnsafeBytes { bytes in
                encoder.setFragmentBytes(bytes.baseAddress!, length: bytes.count, index: index)
            }
        }
    }

    private func color(_ texture: MTLTexture, load: MTLLoadAction = .dontCare) -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = load
        pass.colorAttachments[0].storeAction = .store
        return pass
    }

    func encodeShadow(_ frame: GPUFrame, command: MTLCommandBuffer, counters: StageCounters?) throws {
        let pass = MTLRenderPassDescriptor()
        pass.depthAttachment.texture = metal.shadowMap
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .store
        counters?.attach(to: pass, "Scene")
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
            throw LabError("Could not encode the opaque shadow map.")
        }
        encoder.label = "Directional shadow map"
        encoder.setRenderPipelineState(metal.render["shadow"]!)
        encoder.setDepthStencilState(metal.depthWrite)
        encoder.setDepthBias(0.001, slopeScale: 1.2, clamp: 0.01)
        encoder.vertex(frame, at: 0)
        encoder.setVertexBuffer(range.buffer, offset: 0, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 36, instanceCount: range.objects.count - 1)
        encoder.endEncoding()
    }

    func encodeScene(_ frame: GPUFrame, target: FrameTargets, command: MTLCommandBuffer,
                     counters: StageCounters?) throws {
        let pass = color(target.scene)
        pass.colorAttachments[1].texture = target.distance
        pass.colorAttachments[1].loadAction = .dontCare
        pass.colorAttachments[1].storeAction = .store
        pass.depthAttachment.texture = target.depth
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .store
        counters?.attach(to: pass, "Scene")
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
            throw LabError("Could not encode the test range.")
        }
        encoder.label = "Opaque scene and linear ray depth"
        encoder.setDepthStencilState(metal.depthDisabled)
        encoder.setRenderPipelineState(metal.render["sky"]!)
        encoder.fragment(frame, at: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.setRenderPipelineState(metal.render["scene"]!)
        encoder.setDepthStencilState(metal.depthWrite)
        encoder.vertex(frame, at: 0)
        encoder.setVertexBuffer(range.buffer, offset: 0, index: 1)
        encoder.setFragmentTexture(metal.shadowMap, index: 0)
        setVolumes(encoder, at: 2)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 36, instanceCount: range.objects.count)
        encoder.endEncoding()
    }

    func encodeTileMask(_ frame: GPUFrame, target: FrameTargets, command: MTLCommandBuffer,
                        counters: StageCounters?) throws {
        guard let encoder = counters == nil ? command.makeComputeCommandEncoder() : counters?.compute(command, "Tile culling")
        else { throw LabError("Could not encode volume tile culling.") }
        encoder.label = "Project occupied cells into the volume tile mask"
        encoder.bind(frame, at: 0)
        simulation.uniforms.withUnsafeBytes { bytes in
            encoder.setBytes(bytes.baseAddress!, length: bytes.count, index: 1)
        }
        encoder.setBuffer(simulation.occupiedBounds, offset: 0, index: 2)
        encoder.setBuffer(simulation.projectedBounds, offset: 0, index: 3)
        encoder.setBuffer(target.tileMask, offset: 0, index: 4)
        encoder.dispatch(metal.compute["projectOccupiedBounds"]!, width: simulation.indices.count)
        encoder.memoryBarrier(scope: .buffers)
        encoder.dispatch(metal.compute["classifyVolumeTiles"]!, width: target.columns, height: target.rows)
        encoder.endEncoding()
    }

    func encodeMarch(_ frame: GPUFrame, target: FrameTargets, metadata: MTLTexture, command: MTLCommandBuffer,
                     counters: StageCounters?) throws {
        guard let encoder = counters == nil ? command.makeComputeCommandEncoder() : counters?.compute(command, "Volume march")
        else { throw LabError("Could not encode the volume integrator.") }
        encoder.label = "Integrate depth-clipped participating media"
        let count = simulation.indices.count
        let capacity = VolumeSimulation.maximumSlots
        for i in 0..<capacity {
            if i < count {
                let slot = simulation.slots[simulation.indices[i]]
                encoder.setTexture(slot.media, index: i)
                encoder.setTexture(slot.lighting, index: i + capacity)
                encoder.setTexture(slot.motion, index: i + capacity * 2)
            } else {
                encoder.setTexture(metal.noise, index: i)
                encoder.setTexture(metal.noise, index: i + capacity)
                encoder.setTexture(metal.noise, index: i + capacity * 2)
            }
        }
        encoder.setTexture(target.distance, index: 30)
        encoder.setTexture(metal.noise, index: 31)
        encoder.setTexture(target.volume, index: 32)
        encoder.setTexture(metadata, index: 33)
        encoder.setBuffer(target.tileMask, offset: 0, index: 2)
        encoder.bind(frame, at: 0)
        simulation.uniforms.withUnsafeBytes { bytes in
            encoder.setBytes(bytes.baseAddress!, length: bytes.count, index: 1)
        }
        encoder.dispatch(metal.compute[count == 1 ? "marchOne" : "marchMultiple"]!,
                         width: target.lowWidth, height: target.lowHeight)
        encoder.endEncoding()
    }

    func encodeResolve(_ frame: GPUFrame, target: FrameTargets, next: Int, previous: Int,
                       command: MTLCommandBuffer, counters: StageCounters?) throws {
        guard let encoder = counters == nil ? command.makeComputeCommandEncoder() : counters?.compute(command, "Reconstruction")
        else { throw LabError("Could not encode temporal reconstruction.") }
        encoder.label = "Reproject and validate volume history"
        encoder.setTexture(target.volume, index: 0)
        encoder.setTexture(target.meta[next], index: 1)
        encoder.setTexture(target.history[previous], index: 2)
        encoder.setTexture(target.meta[previous], index: 3)
        encoder.setTexture(target.history[next], index: 4)
        for i in 0..<VolumeSimulation.maximumSlots {
            let texture = i < simulation.indices.count
                ? simulation.slots[simulation.indices[i]].motion : metal.noise
            encoder.setTexture(texture, index: 5 + i)
        }
        encoder.bind(frame, at: 0)
        simulation.uniforms.withUnsafeBytes { bytes in
            encoder.setBytes(bytes.baseAddress!, length: bytes.count, index: 1)
        }
        encoder.dispatch(metal.compute["resolveVolume"]!, width: target.lowWidth, height: target.lowHeight)
        encoder.endEncoding()
    }

    func encodeComposite(_ frame: GPUFrame, volume: MTLTexture, metadata: MTLTexture,
                         target: FrameTargets, command: MTLCommandBuffer, counters: StageCounters?) throws {
        let pass = color(target.composite)
        counters?.attach(to: pass, "Composite")
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
            throw LabError("Could not encode the composite.")
        }
        encoder.label = "Bilateral depth upsample and localized distortion"
        encoder.setRenderPipelineState(metal.render["composite"]!)
        encoder.fragment(frame, at: 0)
        setVolumes(encoder, at: 1)
        encoder.setFragmentTexture(target.scene, index: 0)
        encoder.setFragmentTexture(target.distance, index: 1)
        encoder.setFragmentTexture(volume, index: 2)
        encoder.setFragmentTexture(metadata, index: 3)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    func encodeParticles(_ frame: GPUFrame, volume: MTLTexture, metadata: MTLTexture,
                         target: FrameTargets, sparks: Bool, debris: Bool,
                         command: MTLCommandBuffer, counters: StageCounters?) throws {
        let pass = color(target.composite, load: .load)
        pass.depthAttachment.texture = target.depth
        pass.depthAttachment.loadAction = .load
        pass.depthAttachment.storeAction = .dontCare
        counters?.attach(to: pass, "Particles")
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
            throw LabError("Could not encode the particle draw.")
        }
        encoder.label = "Depth-tested instanced sparks and fragments"
        encoder.vertex(frame, at: 0)
        encoder.fragment(frame, at: 0)
        encoder.setFragmentTexture(volume, index: 0)
        encoder.setFragmentTexture(metadata, index: 1)
        for mode in 0...1 {
            if (mode == 0 && !debris) || (mode == 1 && !sparks) { continue }
            let fragments = mode == 0
            encoder.setDepthStencilState(fragments ? metal.depthWrite : metal.depthTest)
            encoder.setRenderPipelineState(metal.render[fragments ? "debris" : "sparks"]!)
            encoder.vertex(UInt32(fragments ? 1 : 0), at: 2)
            for (visible, slotIndex) in simulation.indices.enumerated() {
                let slot = simulation.slots[slotIndex]
                if slot.capacity == 0 { continue }
                encoder.setVertexBuffer(slot.particles, offset: 0, index: 1)
                encoder.vertex(simulation.uniforms[visible], at: 3)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: fragments ? 12 : 6,
                    instanceCount: fragments ? (slot.capacity + 22) / 23 : slot.capacity)
            }
        }
        encoder.endEncoding()
    }

    func encodeBloom(_ hdr: MTLTexture, target: FrameTargets, command: MTLCommandBuffer,
                     counters: StageCounters?) throws {
        guard let encoder = counters == nil ? command.makeComputeCommandEncoder() : counters?.compute(command, "Post")
        else { throw LabError("Could not encode highlight bloom.") }
        encoder.label = "Quarter-resolution highlight bloom"
        let a = target.bloom[0]
        let b = target.bloom[1]
        encoder.setTexture(hdr, index: 0)
        encoder.setTexture(a, index: 1)
        encoder.dispatch(metal.compute["bloomExtract"]!, width: a.width, height: a.height)
        encoder.memoryBarrier(scope: .textures)
        encoder.setTexture(a, index: 0)
        encoder.setTexture(b, index: 1)
        encoder.bind(UInt32(0), at: 0)
        encoder.dispatch(metal.compute["bloomBlur"]!, width: b.width, height: b.height)
        encoder.memoryBarrier(scope: .textures)
        encoder.setTexture(b, index: 0)
        encoder.setTexture(a, index: 1)
        encoder.bind(UInt32(1), at: 0)
        encoder.dispatch(metal.compute["bloomBlur"]!, width: a.width, height: a.height)
        encoder.endEncoding()
    }

    func encodeTone(_ frame: GPUFrame, hdr: MTLTexture, bloom: MTLTexture, output: MTLTexture,
                    command: MTLCommandBuffer, counters: StageCounters?) throws {
        let pass = color(output)
        counters?.attach(to: pass, "Post")
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
            throw LabError("Could not encode the display transform.")
        }
        encoder.label = "Exposure, highlight roll-off and sRGB presentation"
        encoder.setRenderPipelineState(metal.render["tone"]!)
        encoder.fragment(frame, at: 0)
        encoder.setFragmentTexture(hdr, index: 0)
        encoder.setFragmentTexture(bloom, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }
}

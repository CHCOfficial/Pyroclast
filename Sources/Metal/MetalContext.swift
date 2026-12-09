import Foundation
import Metal

final class MetalContext {
    static let outputFormat: MTLPixelFormat = .bgra8Unorm_srgb
    let device: MTLDevice
    let queue: MTLCommandQueue
    let noise: MTLTexture
    let shadowMap: MTLTexture
    let depthWrite: MTLDepthStencilState
    let depthTest: MTLDepthStencilState
    let depthDisabled: MTLDepthStencilState
    let compute: [String: MTLComputePipelineState]
    let render: [String: MTLRenderPipelineState]

    init(device: MTLDevice) throws {
        try verifyLayouts()
        guard let queue = device.makeCommandQueue() else { throw LabError("Metal could not create a queue.") }
        queue.label = "Pyroclast · graphics and compute"
        self.device = device
        self.queue = queue
        let library = try Self.makeLibrary(device: device)

        let computeNames = ["bakeNoise", "advanceMedia", "cacheLight", "advanceParticles", "countParticles",
                            "resolveVolume", "bloomExtract", "bloomBlur", "verifyVolumeMath",
                            "clearOccupiedBounds", "projectOccupiedBounds", "classifyVolumeTiles"]
        var states: [String: MTLComputePipelineState] = [:]
        for name in computeNames {
            guard let function = library.makeFunction(name: name) else { throw LabError("Metal function \(name) is missing.") }
            states[name] = try device.makeComputePipelineState(function: function)
        }
        for multiple in [false, true] {
            var value = multiple
            let constant = MTLFunctionConstantValues()
            constant.setConstantValue(&value, type: .bool, index: 0)
            let function = try library.makeFunction(name: "marchVolume", constantValues: constant)
            states[multiple ? "marchMultiple" : "marchOne"] = try device.makeComputePipelineState(function: function)
        }
        compute = states

        func makeRender(_ label: String, vertex: String = "fullscreenTriangle", fragment: String?,
                        formats: [MTLPixelFormat], depth: Bool = false,
                        blend: MTLBlendFactor? = nil) throws -> MTLRenderPipelineState {
            guard let vertexFunction = library.makeFunction(name: vertex) else {
                throw LabError("Metal vertex function \(vertex) is missing.")
            }
            let p = MTLRenderPipelineDescriptor()
            p.label = label
            p.vertexFunction = vertexFunction
            if let fragment {
                guard let function = library.makeFunction(name: fragment) else {
                    throw LabError("Metal fragment function \(fragment) is missing.")
                }
                p.fragmentFunction = function
            }
            p.depthAttachmentPixelFormat = depth ? .depth32Float : .invalid
            for (index, format) in formats.enumerated() { p.colorAttachments[index].pixelFormat = format }
            if let blend {
                let c = p.colorAttachments[0]!
                c.isBlendingEnabled = true
                c.sourceRGBBlendFactor = .one
                c.destinationRGBBlendFactor = blend
                c.sourceAlphaBlendFactor = .zero
                c.destinationAlphaBlendFactor = .one
            }
            return try device.makeRenderPipelineState(descriptor: p)
        }

        func makeDepth(_ function: MTLCompareFunction, _ writes: Bool) throws -> MTLDepthStencilState {
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = function
            d.isDepthWriteEnabled = writes
            guard let result = device.makeDepthStencilState(descriptor: d) else {
                throw LabError("Metal could not allocate a depth state.")
            }
            return result
        }

        render = [
            "shadow": try makeRender("Directional shadows", vertex: "shadowVertex", fragment: nil, formats: [], depth: true),
            "sky": try makeRender("Atmosphere", fragment: "skyFragment", formats: [.rgba16Float, .r32Float], depth: true),
            "scene": try makeRender("Test range", vertex: "sceneVertex", fragment: "sceneFragment", formats: [.rgba16Float, .r32Float], depth: true),
            "composite": try makeRender("Depth-aware composite", fragment: "compositeFragment", formats: [.rgba16Float]),
            "sparks": try makeRender("Spark streaks", vertex: "particleVertex", fragment: "sparkFragment",
                                     formats: [.rgba16Float], depth: true, blend: .one),
            "debris": try makeRender("Rotating fragments", vertex: "particleVertex", fragment: "debrisFragment",
                                     formats: [.rgba16Float], depth: true, blend: .oneMinusSourceAlpha),
            "tone": try makeRender("Display transform", fragment: "toneFragment", formats: [Self.outputFormat])
        ]
        depthWrite = try makeDepth(.less, true)
        depthTest = try makeDepth(.lessEqual, false)
        depthDisabled = try makeDepth(.always, false)
        shadowMap = try Self.texture(device, format: .depth32Float, width: 1024, height: 1024,
                                     usage: [.renderTarget, .shaderRead], label: "Sun shadow map")
        noise = try Self.texture(device, format: .rgba8Unorm, width: 64, height: 64, depth: 64,
                                 usage: [.shaderRead, .shaderWrite], label: "Tiled billow and gradient noise")
        guard let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else {
            throw LabError("Metal could not initialize the procedural texture.")
        }
        encoder.setTexture(noise, index: 0)
        encoder.dispatch(states["bakeNoise"]!, width: 64, height: 64, depth: 64)
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
    }

    private static func makeLibrary(device: MTLDevice) throws -> MTLLibrary {
        if let precompiled = device.makeDefaultLibrary() { return precompiled }
        guard let resources = Bundle.main.resourceURL?.appendingPathComponent("Shaders", isDirectory: true) else {
            throw LabError("The app bundle has no shader resources.")
        }
        let names = ["Shared.h", "Noise.metal", "Simulation.metal", "Scene.metal",
                     "Volume.metal", "Post.metal", "Particles.metal"]
        let source = try names.map { name in
            let url = resources.appendingPathComponent(name)
            let body = try String(contentsOf: url, encoding: .utf8)
            return "#line 1 \"\(name)\"\n" + body.replacingOccurrences(of: "#include \"Shared.h\"", with: "")
        }.joined(separator: "\n")
        let options = MTLCompileOptions()
        options.languageVersion = .version3_1
        return try device.makeLibrary(source: source, options: options)
    }

    static func texture(_ device: MTLDevice, format: MTLPixelFormat, width: Int, height: Int,
                        depth: Int = 1, usage: MTLTextureUsage, label: String) throws -> MTLTexture {
        let d = MTLTextureDescriptor()
        d.textureType = depth > 1 ? .type3D : .type2D
        d.pixelFormat = format
        d.width = width
        d.height = height
        d.depth = depth
        d.usage = usage
        d.storageMode = .private
        guard let t = device.makeTexture(descriptor: d) else {
            throw LabError("Could not allocate \(label) (\(width) × \(height) × \(depth)).")
        }
        t.label = label
        return t
    }
}

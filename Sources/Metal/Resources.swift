import Foundation
import Metal

final class VolumeSlot {
    static let particleStride = 48
    let dimension: Int
    let lightDimension: Int
    let capacity: Int
    let fields: [MTLTexture]
    let velocities: [MTLTexture]
    let lighting: MTLTexture
    let particles: MTLBuffer
    var readIndex = 0
    var event: BurstEvent?
    var colliders: [BoxInstance] = []
    var lightingDirty = true

    var media: MTLTexture { fields[readIndex] }
    var motion: MTLTexture { velocities[readIndex] }
    var bytes: Int {
        fields.reduce(0) { $0 + $1.allocatedSize }
            + velocities.reduce(0) { $0 + $1.allocatedSize }
            + lighting.allocatedSize + particles.allocatedSize
    }

    init(device: MTLDevice, dimension: Int, particles count: Int, index: Int) throws {
        self.dimension = dimension
        lightDimension = dimension / 2
        capacity = count
        func makeGrid(_ label: String, size: Int = dimension) throws -> MTLTexture {
            try MetalContext.texture(device, format: .rgba16Float, width: size, height: size, depth: size,
                                     usage: [.shaderRead, .shaderWrite], label: "Volume \(index + 1) · \(label)")
        }
        fields = try [makeGrid("media A"), makeGrid("media B")]
        velocities = try [makeGrid("motion A"), makeGrid("motion B")]
        lighting = try makeGrid("lighting and occupancy", size: lightDimension)
        guard let buffer = device.makeBuffer(length: max(1, count) * Self.particleStride, options: .storageModePrivate) else {
            throw LabError("Could not allocate particles for slot \(index + 1).")
        }
        buffer.label = "Volume \(index + 1) · particles"
        particles = buffer
    }
}

final class FrameTargets {
    static let tileWidth = 16
    static let tileHeight = 8
    let sceneSize, volumeSize: PixelSize
    let scene, distance, depth, composite: MTLTexture
    let volume: MTLTexture
    let history: [MTLTexture]
    let meta: [MTLTexture]
    let bloom: [MTLTexture]
    let tileMask: MTLBuffer

    var lowWidth: Int { volumeSize.width }
    var lowHeight: Int { volumeSize.height }
    var columns: Int { (lowWidth + Self.tileWidth - 1) / Self.tileWidth }
    var rows: Int { (lowHeight + Self.tileHeight - 1) / Self.tileHeight }

    var bytes: Int {
        ([scene, distance, depth, composite, volume] + history + meta + bloom)
            .reduce(tileMask.allocatedSize) { $0 + $1.allocatedSize }
    }

    init(device: MTLDevice, sceneSize: PixelSize, volumeSize: PixelSize,
         sceneUsage: MTLTextureUsage, reusing previous: FrameTargets?) throws {
        self.sceneSize = sceneSize
        self.volumeSize = volumeSize
        func image(_ name: String, format: MTLPixelFormat = .rgba16Float,
                   usage: MTLTextureUsage = [.renderTarget, .shaderRead],
                   size: PixelSize) throws -> MTLTexture {
            try MetalContext.texture(device, format: format, width: size.width, height: size.height, usage: usage, label: name)
        }
        let compute: MTLTextureUsage = [.shaderRead, .shaderWrite]
        if let previous, previous.sceneSize == sceneSize, previous.scene.usage.contains(sceneUsage) {
            scene = previous.scene
            distance = previous.distance
            depth = previous.depth
            composite = previous.composite
            bloom = previous.bloom
        } else {
            let quarter = PixelSize(width: max(1, sceneSize.width / 4), height: max(1, sceneSize.height / 4))
            scene = try image("Scene HDR", usage: sceneUsage, size: sceneSize)
            distance = try image("Opaque ray distance", format: .r32Float, size: sceneSize)
            depth = try image("Raster depth", format: .depth32Float, usage: .renderTarget, size: sceneSize)
            composite = try image("Composite HDR", usage: sceneUsage, size: sceneSize)
            bloom = try [image("Bloom A", usage: compute, size: quarter),
                         image("Bloom B", usage: compute, size: quarter)]
        }
        if let previous, previous.volumeSize == volumeSize {
            volume = previous.volume
            history = previous.history
            meta = previous.meta
            tileMask = previous.tileMask
        } else {
            volume = try image("Current volume", usage: compute, size: volumeSize)
            history = try [image("Volume history A", usage: compute, size: volumeSize),
                           image("Volume history B", usage: compute, size: volumeSize)]
            meta = try [image("Volume metadata A", usage: compute, size: volumeSize),
                        image("Volume metadata B", usage: compute, size: volumeSize)]
            let columns = (volumeSize.width + Self.tileWidth - 1) / Self.tileWidth
            let rows = (volumeSize.height + Self.tileHeight - 1) / Self.tileHeight
            guard let mask = device.makeBuffer(length: columns * rows * MemoryLayout<UInt32>.stride,
                                               options: .storageModePrivate) else {
                throw LabError("Could not allocate the volume tile mask.")
            }
            mask.label = "Volume tile mask"
            tileMask = mask
        }
    }
}

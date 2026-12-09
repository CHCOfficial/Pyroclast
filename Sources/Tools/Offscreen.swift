import CoreGraphics
import Foundation
import ImageIO
import Metal
import QuartzCore
import UniformTypeIdentifiers

final class Offscreen {
    let renderer: Renderer
    var image: MTLTexture

    var gpu: MTLDevice { renderer.metal.device }

    init(configuration: LabConfiguration, width: Int, height: Int) throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw LabError("No GPU is available to this process. Run Pyroclast in a macOS login session with Metal access.")
        }
        renderer = try Renderer(device: device, configuration: configuration)
        image = try renderer.makeOffscreen(width: width, height: height)
    }

    func resize(width: Int, height: Int) throws {
        image = try renderer.makeOffscreen(width: width, height: height)
    }

    @discardableResult
    func frame(_ request: RenderRequest) throws -> FrameMetrics {
        guard let command = renderer.metal.queue.makeCommandBuffer() else {
            throw LabError("Could not allocate an offscreen command buffer.")
        }
        if try renderer.simulation.configure(request.configuration.budget) {
            renderer.simulation.trigger(request.configuration, at: request.marker ?? .zero, eye: request.camera.eye)
        }
        let packet = try renderer.encode(request, output: image, command: command)
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        return packet.completed(command)
    }

    func read(_ texture: MTLTexture, bytesPerPixel: Int) throws -> (MTLBuffer, Int, Int) {
        let row = ((texture.width * bytesPerPixel + 255) / 256) * 256
        let slice = row * texture.height
        guard let buffer = gpu.makeBuffer(length: slice * texture.depth, options: .storageModeShared),
              let command = renderer.metal.queue.makeCommandBuffer(),
              let copy = command.makeBlitCommandEncoder() else {
            throw LabError("Could not allocate an offscreen readback.")
        }
        copy.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                  sourceSize: MTLSize(width: texture.width, height: texture.height, depth: texture.depth),
                  to: buffer, destinationOffset: 0, destinationBytesPerRow: row, destinationBytesPerImage: slice)
        copy.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        return (buffer, row, slice)
    }

    func png(_ url: URL) throws {
        let (storage, row, _) = try read(image, bytesPerPixel: 4)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let format = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let bitmap = CGContext(data: storage.contents(), width: image.width, height: image.height,
                                     bitsPerComponent: 8, bytesPerRow: row, space: colorSpace, bitmapInfo: format),
              let frame = bitmap.makeImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw LabError("Could not create a PNG for \(url.lastPathComponent).") }
        CGImageDestinationAddImage(destination, frame, nil)
        guard CGImageDestinationFinalize(destination) else { throw LabError("Could not save \(url.path).") }
    }

    // Downsampled luminance captures structure without assuming bitwise agreement across GPUs.
    func fingerprint() throws -> ImageFingerprint {
        let (storage, row, _) = try read(image, bytesPerPixel: 4)
        let pixel = storage.contents().assumingMemoryBound(to: UInt8.self)
        var sums = Array(repeating: 0.0, count: 8 * 5)
        var samples = Array(repeating: 0, count: sums.count)
        var orange = 0
        var total = 0
        for y in stride(from: 0, to: image.height, by: 3) {
            for x in stride(from: 0, to: image.width, by: 3) {
                let i = y * row + x * 4
                let blue = Double(pixel[i])
                let green = Double(pixel[i + 1])
                let red = Double(pixel[i + 2])
                let band = (y * 5 / image.height) * 8 + x * 8 / image.width
                sums[band] += (0.2126 * red + 0.7152 * green + 0.0722 * blue) / 255
                samples[band] += 1
                if red > 152 && red > green * 1.20 && green > blue * 1.22 { orange += 1 }
                total += 1
            }
        }
        let luminance = zip(sums, samples).map { $0 / Double(max(1, $1)) }
        return ImageFingerprint(luminance: luminance, warmCoverage: Double(orange) / Double(max(1, total)))
    }
}

struct ImageFingerprint: Codable {
    let luminance: [Double]
    let warmCoverage: Double

    func difference(_ other: Self) -> Double {
        guard luminance.count == other.luminance.count && !luminance.isEmpty else { return .infinity }
        return zip(luminance, other.luminance).map { abs($0 - $1) }.reduce(0, +) / Double(luminance.count)
    }
}

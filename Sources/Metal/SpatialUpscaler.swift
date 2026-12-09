import Metal
import MetalFX

enum MetalFXStatus: String, Sendable {
    case off, spatial, bypassed, unavailable
}

struct PixelSize: Equatable, Sendable {
    let width: Int
    let height: Int

    func scaled(_ factor: Float) -> PixelSize {
        .init(width: max(1, Int((Float(width) * factor).rounded())),
              height: max(1, Int((Float(height) * factor).rounded())))
    }

    var title: String { "\(width)×\(height)" }
}

struct SpatialLayout: Equatable {
    let input: PixelSize
    let output: PixelSize
}

final class SpatialUpscaler {
    let layout: SpatialLayout
    let output: MTLTexture
    private let scaler: MTLFXSpatialScaler

    var inputUsage: MTLTextureUsage { scaler.colorTextureUsage }

    static func supported(on device: MTLDevice) -> Bool {
        MTLFXSpatialScalerDescriptor.supportsDevice(device)
    }

    init(device: MTLDevice, layout: SpatialLayout) throws {
        self.layout = layout
        let descriptor = MTLFXSpatialScalerDescriptor()
        descriptor.inputWidth = layout.input.width
        descriptor.inputHeight = layout.input.height
        descriptor.outputWidth = layout.output.width
        descriptor.outputHeight = layout.output.height
        descriptor.colorTextureFormat = .rgba16Float
        descriptor.outputTextureFormat = .rgba16Float
        descriptor.colorProcessingMode = .hdr
        guard let scaler = descriptor.makeSpatialScaler(device: device) else {
            throw LabError("MetalFX could not create an HDR spatial scaler for these dimensions.")
        }
        self.scaler = scaler
        output = try MetalContext.texture(device, format: .rgba16Float, width: layout.output.width,
                                          height: layout.output.height, usage: scaler.outputTextureUsage.union(.shaderRead),
                                          label: "MetalFX spatial HDR output")
        scaler.inputContentWidth = layout.input.width
        scaler.inputContentHeight = layout.input.height
        scaler.outputTexture = output
    }

    func encode(color: MTLTexture, command: MTLCommandBuffer) {
        scaler.colorTexture = color
        scaler.encode(commandBuffer: command)
    }
}

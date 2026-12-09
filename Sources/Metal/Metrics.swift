import Foundation
import Metal

struct FrameMetrics: Sendable {
    var cpuMilliseconds: Double
    var gpuMilliseconds: Double?
    var stages: [String: Double]
    var activeBursts: Int
    var visibleBursts: Int
    var activeParticles: Int?
    var grid: Int
    var volumeWidth: Int
    var volumeHeight: Int
    var sceneSize: PixelSize
    var outputSize: PixelSize
    var metalFX: MetalFXStatus
    var resourceBytes: Int
}

struct SampleDistribution: Codable {
    let median, p95, mean, minimum, maximum: Double

    init(_ samples: [Double]) {
        let sorted = samples.sorted()
        func at(_ percentile: Double) -> Double {
            guard !sorted.isEmpty else { return 0 }
            let rank = percentile * Double(sorted.count - 1)
            let index = Int(rank)
            let fraction = rank - Double(index)
            return sorted[index] + (sorted[min(sorted.count - 1, index + 1)] - sorted[index]) * fraction
        }
        median = at(0.5)
        p95 = at(0.95)
        mean = sorted.isEmpty ? 0 : sorted.reduce(0, +) / Double(sorted.count)
        minimum = sorted.first ?? 0
        maximum = sorted.last ?? 0
    }
}

private struct CounterRange {
    let name: String
    let lower: Int
    let count: Int
}

// The serial queue and the two-in-flight viewport gate lease each ring entry until its completion handler returns.
final class StageCounters: @unchecked Sendable {
    static let capacity = 64
    let sample: MTLCounterSampleBuffer?
    let particleTotal: MTLBuffer?
    private var ranges: [CounterRange] = []
    private var startCPU: MTLTimestamp = 0
    private var startGPU: MTLTimestamp = 0
    private var cursor = 0
    private var countsParticles = false

    init(device: MTLDevice) {
        if device.supportsCounterSampling(.atStageBoundary),
           let set = device.counterSets?.first(where: { $0.name == MTLCommonCounterSet.timestamp.rawValue }) {
            let d = MTLCounterSampleBufferDescriptor()
            d.counterSet = set
            d.storageMode = .shared
            d.sampleCount = Self.capacity
            d.label = "Pyroclast · stage timestamps"
            sample = try? device.makeCounterSampleBuffer(descriptor: d)
        } else {
            sample = nil
        }
        particleTotal = device.makeBuffer(length: MemoryLayout<UInt32>.stride, options: .storageModeShared)
        ranges.reserveCapacity(14)
    }

    func begin(device: MTLDevice) {
        ranges.removeAll(keepingCapacity: true)
        cursor = 0
        countsParticles = false
        if sample != nil { (startCPU, startGPU) = device.sampleTimestamps() }
    }

    private func reserve(_ name: String, count: Int) -> Int? {
        guard sample != nil, cursor + count <= Self.capacity else { return nil }
        defer { cursor += count }
        ranges.append(.init(name: name, lower: cursor, count: count))
        return cursor
    }

    func compute(_ command: MTLCommandBuffer, _ name: String) -> MTLComputeCommandEncoder? {
        guard let sample, let base = reserve(name, count: 2) else { return command.makeComputeCommandEncoder() }
        let d = MTLComputePassDescriptor()
        d.sampleBufferAttachments[0].sampleBuffer = sample
        d.sampleBufferAttachments[0].startOfEncoderSampleIndex = base
        d.sampleBufferAttachments[0].endOfEncoderSampleIndex = base + 1
        return command.makeComputeCommandEncoder(descriptor: d)
    }

    func attach(to d: MTLRenderPassDescriptor, _ name: String) {
        guard let sample, let base = reserve(name, count: 4) else { return }
        let a = d.sampleBufferAttachments[0]!
        a.sampleBuffer = sample
        a.startOfVertexSampleIndex = base
        a.endOfVertexSampleIndex = base + 1
        a.startOfFragmentSampleIndex = base + 2
        a.endOfFragmentSampleIndex = base + 3
    }

    func resetCount() -> MTLBuffer? {
        guard let particleTotal else { return nil }
        particleTotal.contents().storeBytes(of: UInt32(0), as: UInt32.self)
        countsParticles = true
        return particleTotal
    }

    func particleCount() -> Int? {
        guard countsParticles, let particleTotal else { return nil }
        return Int(particleTotal.contents().load(as: UInt32.self))
    }

    func result(device: MTLDevice) -> [String: Double] {
        guard let sample, cursor > 0,
              let bytes = try? sample.resolveCounterRange(0..<cursor) else { return [:] }
        let (endCPU, endGPU) = device.sampleTimestamps()
        guard endCPU > startCPU, endGPU > startGPU else { return [:] }
        // Metal exposes a nanosecond host clock. Swift's mach_absolute_time ticks differ on Apple silicon.
        let factor = Double(endCPU - startCPU) / Double(endGPU - startGPU) / 1e6
        var values: [String: Double] = [:]
        bytes.withUnsafeBytes { raw in
            for range in ranges {
                func time(_ offset: Int) -> UInt64 {
                    let at = (range.lower + offset) * MemoryLayout<MTLCounterResultTimestamp>.stride
                    return raw.loadUnaligned(fromByteOffset: at, as: MTLCounterResultTimestamp.self).timestamp
                }
                let first = time(0)
                let last = time(range.count - 1)
                if first != 0, last != UInt64.max, last >= first {
                    values[range.name, default: 0] += Double(last - first) * factor
                }
            }
        }
        return values
    }
}

struct EncodedFrame: Sendable {
    let metrics: FrameMetrics
    let counters: StageCounters?

    func completed(_ command: MTLCommandBuffer) -> FrameMetrics {
        var completed = metrics
        if command.gpuEndTime > command.gpuStartTime && command.gpuStartTime > 0 {
            completed.gpuMilliseconds = (command.gpuEndTime - command.gpuStartTime) * 1000
        }
        if let counters, command.status == .completed {
            completed.stages = counters.result(device: command.device)
            completed.activeParticles = counters.particleCount()
        }
        return completed
    }
}

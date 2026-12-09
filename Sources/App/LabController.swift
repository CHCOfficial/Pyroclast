import AppKit
import Combine
import Metal
import QuartzCore
import simd
import UniformTypeIdentifiers

struct LabStatistics {
    var frame: FrameMetrics?
    var cadence: [Double] = []
    var instantaneousFPS: Double = 0
    var averageFPS: Double = 0
    var interval = SampleDistribution([])
    var loopTime: Double = 0
}

@MainActor
final class LabController: ObservableObject {
    @Published var inspectorPane = InspectorPane.burst
    @Published var configuration = LabConfiguration()
    @Published var paused = false
    @Published var playback = 0.65
    @Published var repeatDemo = true {
        didSet { if oldValue != repeatDemo { loopIdleTicks = 0 } }
    }
    @Published var showHUD = true
    @Published var showHelp = false
    @Published private(set) var showMarker = false
    @Published private(set) var showcase = false
    @Published var cameraMode = CameraMode.orbit
    @Published var statistics = LabStatistics()
    @Published private(set) var currentBurst: BurstCue?
    @Published private var sequence = DetonationSequence()
    @Published var fieldOfView: Float = 43 {
        didSet { camera.fieldOfView = fieldOfView }
    }
    @Published var sensitivity: Float = 1.0
    @Published var moveSpeed: Float = 5.0
    @Published var error: String?
    @Published var startupError: String?
    @Published var canRender = false

    var camera = Camera()
    var stepRequests = 0
    var renderer: Renderer?
    private var clearAtNextFrame = false
    private var triggers: [BurstCue] = []
    private var loopTime: Double = 0
    private var loopIdleTicks = 0

    var nextPoint: DetonationPoint { sequence.nextPoint(configuration.detonation) }
    var aim: SIMD3<Float> { sequence.nextPosition(configuration.detonation) }
    var altitude: Float {
        get { configuration.detonation.altitude }
        set {
            configuration.detonation.altitude = newValue
            showMarker = true
        }
    }

    func requestDetonation() {
        repeatDemo = false
        guard triggers.count < VolumeSimulation.maximumSlots else { return }
        triggers.append(sequence.next(configuration, looping: false))
    }

    func restart() {
        restart(with: sequence.next(configuration, looping: false))
    }

    private func restart(with cue: BurstCue) {
        clearAtNextFrame = true
        triggers.removeAll(keepingCapacity: true)
        triggers.append(cue)
        loopTime = 0
    }

    func clear() {
        repeatDemo = false
        triggers.removeAll(keepingCapacity: true)
        clearAtNextFrame = true
        currentBurst = nil
        loopTime = 0
    }

    func step() {
        paused = true
        stepRequests = min(stepRequests + 1, 4)
    }

    func select(_ preset: Burst) {
        configuration.select(preset)
        sequence.resetLoop()
        restart(with: sequence.next(configuration, looping: repeatDemo))
    }

    func resetBurstSettings() {
        configuration.burst = configuration.preset.defaults
        configuration.detonation = .init()
        sequence = .init()
        showMarker = false
    }

    func applyQuality(_ quality: Quality) {
        configuration.quality = quality
        configuration.targetFrameRate = configuration.budget.target
    }

    func editBudget<T>(_ key: WritableKeyPath<QualitySettings, T>, value: T) {
        var custom = configuration.budget
        custom[keyPath: key] = value
        custom.validate()
        configuration.custom = custom
        configuration.quality = .custom
    }

    func setCamera(_ mode: CameraMode) {
        stopShowcase()
        camera.setMode(mode)
        cameraMode = mode
    }

    func resetCamera() {
        stopShowcase()
        camera = Camera()
        fieldOfView = camera.fieldOfView
        camera.setMode(cameraMode)
    }

    func toggleShowcase() {
        if showcase {
            stopShowcase()
            return
        }
        setCamera(.orbit)
        showcase = true
        if renderer?.simulation.activeCount == 0 { restart() }
    }

    func stopShowcase() {
        if showcase { showcase = false }
    }

    func updateShowcaseCamera() {
        guard showcase, let burst = currentBurst else { return }
        let age = min(Float(loopTime), burst.parameters.duration)
        let size = burst.parameters.size
        let sweep = 1 - exp(-age * 0.62)
        let rise = 1 - exp(-age * 0.97)
        let angle = 0.22 + 0.82 * sweep
        let radius = (10.4 + 5.2 * sweep) * size
        let eye = burst.position + SIMD3(sin(angle) * radius, (3.15 + 2.45 * rise) * size, cos(angle) * radius)
        let focus = burst.position + SIMD3(0, (1.95 + 2.42 * rise) * size, -0.36 * size)
        camera.place(eye, lookingAt: focus)
    }

    func placeMarker(_ uv: SIMD2<Float>, aspect: Float) -> Bool {
        guard let point = renderer?.range.pick(uv, pose: camera.pose(aspect: aspect), lift: 0) else { return false }
        var settings = configuration.detonation
        settings.placedSurface = point
        settings.point = .placed
        configuration.detonation = settings
        showMarker = true
        return true
    }

    func setDetonationPoint(_ point: DetonationPoint) {
        guard point != .placed || configuration.detonation.placedSurface != nil else { return }
        sequence.resetPoint()
        configuration.detonation.point = point
        showMarker = true
    }

    func advanceEvents(ticks: Int, replayAfterRebuild: Bool) {
        guard let simulation = renderer?.simulation else { return }
        if clearAtNextFrame {
            simulation.clear()
            clearAtNextFrame = false
        } else if replayAfterRebuild, triggers.isEmpty, let currentBurst {
            triggers.append(currentBurst)
        }
        if repeatDemo && !paused && simulation.activeCount == 0 && triggers.isEmpty {
            let pauseTicks = Int((Double(configuration.detonation.loopPause) / FixedStepper.step).rounded())
            loopIdleTicks += ticks
            if currentBurst == nil || loopIdleTicks >= pauseTicks {
                triggers.append(sequence.next(configuration, looping: true))
            }
        }
        let priority = configuration.budget.prioritySlots
        for cue in triggers {
            simulation.trigger(cue, protecting: priority, eye: camera.eye)
        }
        if let latest = triggers.last {
            currentBurst = latest
            loopTime = 0
            loopIdleTicks = 0
        }
        triggers.removeAll(keepingCapacity: true)
        loopTime += Double(ticks) * FixedStepper.step
    }

    func updateStatistics(frame: FrameMetrics, cadence: [Double]) {
        var frame = frame
        if frame.stages.isEmpty, let prior = statistics.frame { frame.stages = prior.stages }
        if frame.activeParticles == nil { frame.activeParticles = statistics.frame?.activeParticles }
        let interval = SampleDistribution(cadence)
        statistics = LabStatistics(frame: frame, cadence: cadence,
            instantaneousFPS: (cadence.last ?? 0) > 0 ? 1000 / cadence.last! : 0,
            averageFPS: interval.mean > 0 ? 1000 / interval.mean : 0,
            interval: interval, loopTime: loopTime)
    }

    func savePreset() {
        let dialog = NSSavePanel()
        dialog.allowedContentTypes = [.json]
        dialog.nameFieldStringValue = "Pyroclast-\(configuration.preset.rawValue).json"
        guard dialog.runModal() == .OK, let url = dialog.url else { return }
        do { try configuration.save(url) }
        catch { self.error = error.localizedDescription }
    }

    func loadPreset() {
        let dialog = NSOpenPanel()
        dialog.allowedContentTypes = [.json]
        dialog.allowsMultipleSelection = false
        guard dialog.runModal() == .OK, let url = dialog.url else { return }
        do {
            configuration = try LabConfiguration.load(url)
            sequence = .init()
            showMarker = configuration.detonation.point != .alternate || altitude > 0
            restart(with: sequence.next(configuration, looping: repeatDemo))
        } catch { self.error = error.localizedDescription }
    }
}

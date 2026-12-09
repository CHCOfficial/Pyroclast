import AppKit
import MetalKit
import QuartzCore
import SwiftUI
import simd

@MainActor
struct MetalViewport: NSViewRepresentable {
    let lab: LabController

    func makeCoordinator() -> Driver { Driver(lab: lab) }

    func makeNSView(context: Context) -> InteractiveMetalView {
        let view = InteractiveMetalView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.lab = lab
        view.colorPixelFormat = MetalContext.outputFormat
        view.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        view.preferredFramesPerSecond = lab.configuration.targetFrameRate
        view.clearColor = MTLClearColorMake(0.01, 0.014, 0.019, 1)
        view.autoResizeDrawable = true
        view.enableSetNeedsDisplay = false
        view.framebufferOnly = true
        view.delegate = context.coordinator
        context.coordinator.start(view: view)
        return view
    }

    func updateNSView(_ view: InteractiveMetalView, context: Context) {
        view.preferredFramesPerSecond = lab.configuration.targetFrameRate
    }

    @MainActor
    final class Driver: NSObject, MTKViewDelegate {
        private let lab: LabController
        private let available = DispatchSemaphore(value: 2)
        private var stepper = FixedStepper()
        private var lastDraw: Double?
        private var lastPresent: CFTimeInterval?
        private var recent: [Double] = []
        private var recentIndex = 0
        private var lastPublish: Double = 0
        private var lastCounterSample: Double = 0
        private var lastDynamicChange: Double = 0
        private var dynamicScale: Float?
        private var lastBudget: QualitySettings?
        private var averageCost: Double = 0

        init(lab: LabController) {
            self.lab = lab
            recent.reserveCapacity(120)
        }

        func start(view: MTKView) {
            guard let gpu = view.device else {
                DispatchQueue.main.async { self.lab.startupError = "Metal could not access an Apple silicon GPU." }
                return
            }
            do {
                lab.renderer = try Renderer(device: gpu, configuration: lab.configuration)
                DispatchQueue.main.async { self.lab.canRender = true }
            } catch {
                let message = error.localizedDescription
                DispatchQueue.main.async { self.lab.startupError = message }
            }
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            guard let renderer = lab.renderer, view.drawableSize.width > 0, view.drawableSize.height > 0,
                  available.wait(timeout: .now()) == .success else { return }
            guard let drawable = view.currentDrawable, let command = renderer.metal.queue.makeCommandBuffer() else {
                available.signal()
                return
            }
            let now = CACurrentMediaTime()
            let elapsed = clamped(now - (lastDraw ?? now - FixedStepper.step), 0...0.15)
            lastDraw = now
            if let interactive = view as? InteractiveMetalView, interactive.movement != .zero {
                lab.stopShowcase()
                lab.camera.move(interactive.movement, seconds: Float(elapsed), speed: lab.moveSpeed * interactive.boost)
            }
            let ticks = stepper.consume(elapsed, rate: lab.playback, paused: lab.paused,
                                        requestedSteps: lab.stepRequests)
            lab.stepRequests = 0
            let profile = lab.showHUD && now - lastCounterSample >= 0.33
            if profile { lastCounterSample = now }
            let budget = lab.configuration.budget
            if lastBudget != budget || !lab.configuration.dynamicResolution {
                lastBudget = budget
                dynamicScale = nil
            }
            do {
                let hadActiveBursts = renderer.simulation.activeCount > 0
                let rebuilt = try renderer.simulation.configure(budget)
                lab.advanceEvents(ticks: ticks, replayAfterRebuild: rebuilt && hadActiveBursts)
                lab.updateShowcaseCamera()
                let request = RenderRequest(camera: lab.camera, configuration: lab.configuration,
                    ticks: ticks, scaleOverride: dynamicScale, marker: lab.showMarker ? lab.aim : nil, profile: profile)
                let frame = try renderer.encode(request, output: drawable.texture, command: command)
                let gate = available
                drawable.addPresentedHandler { [weak self] object in
                    let time = object.presentedTime
                    if time > 0 {
                        DispatchQueue.main.async { self?.recordPresentation(time) }
                    }
                }
                command.addCompletedHandler { [weak self] completed in
                    defer { gate.signal() }
                    let metrics = frame.completed(completed)
                    let issue = completed.error?.localizedDescription
                    DispatchQueue.main.async { self?.complete(metrics, issue: issue, publish: profile) }
                }
                command.present(drawable)
                command.commit()
            } catch {
                available.signal()
                view.isPaused = true
                let message = error.localizedDescription
                DispatchQueue.main.async { [weak lab, weak view] in
                    guard let lab else { return }
                    lab.renderer?.simulation.clear()
                    if lab.configuration.quality == .performance {
                        lab.startupError = message
                        lab.canRender = false
                    } else {
                        lab.error = message
                        lab.applyQuality(.performance)
                        view?.isPaused = false
                    }
                }
            }
        }

        private func recordPresentation(_ time: CFTimeInterval) {
            defer { lastPresent = time }
            guard let before = lastPresent, time > before, time - before < 1 else { return }
            let interval = (time - before) * 1000
            if recent.count < 120 {
                recent.append(interval)
            } else {
                recent[recentIndex] = interval
                recentIndex = (recentIndex + 1) % 120
            }
        }

        private func complete(_ metrics: FrameMetrics, issue: String?, publish: Bool) {
            if let issue {
                if lab.error == nil { lab.error = issue }
                return
            }
            let now = CACurrentMediaTime()
            if let gpu = metrics.gpuMilliseconds, metrics.activeBursts > 0 {
                averageCost = averageCost == 0 ? gpu : 0.95 * averageCost + 0.05 * gpu
                let config = lab.configuration
                if config.dynamicResolution && config.quality != .reference && now - lastDynamicChange > 1.55 {
                    let target = 1000 / Double(config.targetFrameRate)
                    let preferred = config.budget.scale
                    let current = dynamicScale ?? preferred
                    if averageCost > target * 0.88 {
                        dynamicScale = max(0.30, current - 0.075)
                    } else if averageCost < target * 0.65 && current < preferred {
                        dynamicScale = min(preferred, current + 0.05)
                    }
                    lastDynamicChange = now
                }
            }
            if publish || now - lastPublish > 0.50 {
                let ordered = Array(recent.dropFirst(recentIndex)) + Array(recent.prefix(recentIndex))
                lab.updateStatistics(frame: metrics, cadence: ordered)
                lastPublish = now
            }
        }
    }
}

@MainActor
final class InteractiveMetalView: MTKView {
    weak var lab: LabController?
    private var keys = Set<UInt16>()
    private(set) var boost: Float = 1
    override var acceptsFirstResponder: Bool { true }

    var movement: SIMD3<Float> {
        func value(_ key: UInt16) -> Float { keys.contains(key) ? 1 : 0 }
        return SIMD3(value(2) - value(0), value(14) - value(12), value(13) - value(1))
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window {
            window.makeFirstResponder(self)
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
        }
    }

    override func resignFirstResponder() -> Bool {
        keys.removeAll()
        boost = 1
        return super.resignFirstResponder()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if event.modifierFlags.contains(.shift), place(event) { lab?.requestDetonation() }
    }
    override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        _ = place(event)
    }

    private func place(_ event: NSEvent) -> Bool {
        guard bounds.width > 0 && bounds.height > 0 else { return false }
        let p = convert(event.locationInWindow, from: nil)
        let y = isFlipped ? p.y : bounds.height - p.y
        let uv = SIMD2(Float(p.x / bounds.width), Float(y / bounds.height))
        return lab?.placeMarker(uv, aspect: Float(bounds.width / bounds.height)) ?? false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let lab else { return }
        lab.stopShowcase()
        lab.camera.rotate(dx: Float(event.deltaX), dy: Float(event.deltaY), sensitivity: lab.sensitivity)
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = Float(event.scrollingDeltaY) * (event.hasPreciseScrollingDeltas ? 0.16 : 1.0)
        lab?.stopShowcase()
        lab?.camera.zoom(delta)
    }

    override func flagsChanged(with event: NSEvent) {
        boost = event.modifierFlags.contains(.shift) ? 2.25 : 1
    }

    override func keyDown(with event: NSEvent) {
        if !event.modifierFlags.contains(.command) && [0, 1, 2, 12, 13, 14].contains(event.keyCode) {
            keys.insert(event.keyCode)
        } else {
            super.keyDown(with: event)
        }
    }

    override func keyUp(with event: NSEvent) {
        if keys.remove(event.keyCode) == nil { super.keyUp(with: event) }
    }
}

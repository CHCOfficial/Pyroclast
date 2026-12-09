import SwiftUI

enum InspectorPane: String, CaseIterable, Identifiable {
    case burst = "Burst"
    case simulation = "Sim"
    case render = "Render"
    case scene = "Scene"
    case performance = "Perf"

    var id: Self { self }
    var title: String {
        switch self {
        case .burst: return "Explosion"
        case .simulation: return "Simulation"
        case .render: return "Rendering"
        case .scene: return "Environment"
        case .performance: return "Performance"
        }
    }

    var icon: String {
        switch self {
        case .burst: return "sparkle"
        case .simulation: return "cube"
        case .render: return "viewfinder"
        case .scene: return "sun.max"
        case .performance: return "gauge.with.needle"
        }
    }
}

struct Inspector: View {
    @ObservedObject var lab: LabController
    private var pane: InspectorPane { lab.inspectorPane }

    var body: some View {
        VStack(spacing: 0) {
            tabs
            Rectangle().fill(LabPalette.line).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    HStack {
                        Text(pane.title)
                            .font(.system(size: 19, weight: .semibold))
                        Spacer()
                        Button(action: reset) { Image(systemName: "arrow.uturn.backward") }
                            .buttonStyle(LabButtonStyle())
                            .accessibilityLabel("Reset \(pane.title.lowercased()) settings")
                            .help("Reset this group to defaults")
                    }.padding(.bottom, 3)
                    switch pane {
                    case .burst: burst
                    case .simulation: simulation
                    case .render: render
                    case .scene: environment
                    case .performance: performance
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(pane)
        }
        .background(LabPalette.panel)
    }

    private var tabs: some View {
        HStack(spacing: 4) {
            ForEach(InspectorPane.allCases) { item in
                Button { lab.inspectorPane = item } label: {
                    VStack(spacing: 5) {
                        Image(systemName: item.icon).font(.system(size: 12, weight: .medium))
                        Text(item.rawValue).font(.system(size: 9, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 39)
                    .foregroundStyle(pane == item ? LabPalette.accent : LabPalette.muted)
                    .background(pane == item ? LabPalette.accent.opacity(0.12) : .clear,
                                in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.title + " inspector")
                .accessibilityAddTraits(pane == item ? .isSelected : [])
                .help(item.title)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
    }

    private var burst: some View {
        Group {
            card {
                Text("Preset").font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(LabPalette.accent)
                Picker("Explosion preset", selection: Binding(get: { lab.configuration.preset }, set: lab.select)) {
                    ForEach(Burst.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .controlSize(.large)
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(lab.configuration.preset.subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(LabPalette.muted)
            }
            detonationPoint
            InspectorSlider("Size", value: $lab.configuration.burst.size, range: 0.28...2.1, step: 0.01, suffix: "×")
            InspectorSlider("Intensity", value: $lab.configuration.burst.intensity, range: 0.15...2.5, step: 0.01, suffix: "×")
            InspectorSlider("Expansion speed", value: $lab.configuration.burst.expansion, range: 0.25...1.7, step: 0.01, suffix: "×")
            InspectorSlider("Duration", value: $lab.configuration.burst.duration, range: 2...14, step: 0.1, suffix: " s")
            HStack {
                Text("Random seed").font(.system(size: 12))
                Spacer()
                TextField("Random seed", value: $lab.configuration.burst.seed, format: .number.grouping(.never))
                    .font(.system(size: 11, design: .monospaced))
                    .multilineTextAlignment(.trailing)
                    .frame(width: 112)
            }
            Divider().overlay(LabPalette.line)
            loopVariations
        }
    }

    private var detonationPoint: some View {
        card {
            Picker("Detonation point", selection: Binding(get: { lab.configuration.detonation.point },
                                                          set: lab.setDetonationPoint)) {
                ForEach(DetonationPoint.allCases) { point in
                    if point != .placed || lab.configuration.detonation.placedSurface != nil {
                        Text(point.title).tag(point)
                    }
                }
            }
            .font(.system(size: 12, weight: .semibold))
            if lab.configuration.detonation.point == .alternate {
                Text("Next burst at \(lab.nextPoint.title)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(LabPalette.accent)
            }
            Text("Right-click a surface to place a point.")
                .font(.system(size: 10))
                .foregroundStyle(LabPalette.muted)
            InspectorSlider("Height above surface", value: $lab.altitude, range: DetonationSettings.altitudeRange,
                            step: 0.1, suffix: " m")
        }
    }

    private var loopVariations: some View {
        DisclosureGroup("Loop variations") {
            VStack(alignment: .leading, spacing: 10) {
                toggle("Cycle presets", $lab.configuration.detonation.cyclePresets)
                    .help("Play all five presets in order, starting with the selected preset")
                toggle("Vary plume seed", $lab.configuration.detonation.varySeed)
                    .help("Derive repeatable variations from the preset seeds")
                InspectorSlider("Pause between bursts", value: $lab.configuration.detonation.loopPause,
                                range: DetonationSettings.pauseRange, step: 0.1, suffix: " s", decimals: 1)
            }
            .padding(.top, 8)
        }
        .font(.system(size: 12, weight: .semibold))
        .help("These settings apply when Loop demo is on")
    }

    private var simulation: some View {
        Group {
            budgetInt("Grid width", key: \.grid, range: 24...104, stride: 8, suffix: "³")
            InspectorSlider("Buoyancy", value: $lab.configuration.simulation.buoyancy, range: 0...2.3, step: 0.01)
            InspectorSlider("Turbulence", value: $lab.configuration.simulation.turbulence, range: 0...2.5, step: 0.01)
            InspectorSlider("Vorticity", value: $lab.configuration.simulation.vorticity, range: 0...2.5, step: 0.01)
            InspectorSlider("Wind", value: $lab.configuration.simulation.wind, range: -2...2, step: 0.02, suffix: " m/s")
            InspectorSlider("Dissipation", value: $lab.configuration.simulation.dissipation, range: 0.2...2.6, step: 0.01)
            InspectorSlider("Cooling", value: $lab.configuration.simulation.cooling, range: 0.25...2.4, step: 0.01)
            toggle("Ground collisions", $lab.configuration.simulation.collisions)
            toggle("Smoke and debris hit props", $lab.configuration.effects.propCollisions)
            toggle("Bursts push smoke and particles", $lab.configuration.effects.burstInteraction)
                .help("Fresh bursts send a pressure front through material from other bursts")
            if lab.configuration.effects.burstInteraction {
                InspectorSlider("Interaction strength", value: $lab.configuration.effects.interactionStrength,
                                range: EffectsSettings.interactionRange, step: 0.05, suffix: "×")
            }
            Text("Grid changes replay the configured burst.")
                .font(.system(size: 10)).foregroundStyle(LabPalette.muted)
        }
    }

    private var render: some View {
        Group {
            toggle("Participating media", $lab.configuration.render.volumes)
            budgetInt("Ray steps", key: \.steps, range: 24...200, stride: 2)
            InspectorSlider("Scattering", value: $lab.configuration.render.scattering, range: 0...2, step: 0.01)
            InspectorSlider("Absorption", value: $lab.configuration.render.absorption, range: 0.15...2.8, step: 0.01)
            InspectorSlider("Emission", value: $lab.configuration.render.emission, range: 0...3, step: 0.01)
            InspectorSlider("Anisotropy", value: $lab.configuration.render.anisotropy, range: -0.55...0.65, step: 0.01)
            Divider().overlay(LabPalette.line)
            toggle("Volumetric shadows", $lab.configuration.render.shadows)
            toggle("Procedural smoke detail", $lab.configuration.render.detail)
            toggle("Temporal reconstruction", $lab.configuration.render.temporal)
            toggle("Track smoke motion", $lab.configuration.effects.smokeMotion)
                .disabled(!lab.configuration.render.temporal)
            toggle("Sparks and embers", $lab.configuration.render.sparks)
            toggle("Debris", $lab.configuration.render.debris)
            toggle("Shockwave", $lab.configuration.render.shockwave)
            toggle("Heat distortion", $lab.configuration.render.heatDistortion)
            toggle("Highlight bloom", $lab.configuration.render.bloom)
        }
    }

    private var environment: some View {
        Group {
            InspectorSlider("Light azimuth", value: $lab.configuration.environment.azimuth, range: -180...180, step: 1, suffix: "°", decimals: 0)
            InspectorSlider("Light elevation", value: $lab.configuration.environment.elevation, range: 5...85, step: 1, suffix: "°", decimals: 0)
            InspectorSlider("Light intensity", value: $lab.configuration.environment.light, range: 0...3, step: 0.01)
            InspectorSlider("Exposure", value: $lab.configuration.environment.exposure, range: -3...3, step: 0.05, suffix: " EV")
            InspectorSlider("Atmosphere", value: $lab.configuration.environment.fog, range: 0...2, step: 0.01)
            Picker("Ground", selection: $lab.configuration.environment.ground) {
                ForEach(Ground.allCases) { Text($0.title).tag($0) }
            }
            Divider().overlay(LabPalette.line)
            Picker("Camera", selection: Binding(get: { lab.cameraMode }, set: lab.setCamera)) {
                ForEach(CameraMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            InspectorSlider("Field of view", value: $lab.fieldOfView, range: 26...83, step: 1, suffix: "°", decimals: 0)
            InspectorSlider("Look sensitivity", value: $lab.sensitivity, range: 0.3...2.5, step: 0.05)
            InspectorSlider("Movement speed", value: $lab.moveSpeed, range: 1...18, step: 0.5, suffix: " m/s", decimals: 1)
        }
    }

    private var performance: some View {
        Group {
            Picker("Quality profile", selection: Binding(get: { lab.configuration.quality }, set: lab.applyQuality)) {
                ForEach(Quality.allCases) { Text($0.title).tag($0) }
            }
            Picker("Diagnostic view", selection: $lab.configuration.render.diagnostic) {
                ForEach(Diagnostic.allCases) { Text($0.title).tag($0) }
            }
            metalFX
            InspectorSlider("Target rate", value: Binding(get: { Float(lab.configuration.targetFrameRate) },
                set: { lab.configuration.targetFrameRate = Int($0) }),
                range: 24...120, step: 6, suffix: " FPS", decimals: 0)
            toggle("Dynamic volume resolution", $lab.configuration.dynamicResolution)
            toggle("Skip empty volume tiles", $lab.configuration.effects.tileCulling)
            InspectorSlider("Volume render scale", value: Binding(get: { lab.configuration.budget.scale },
                set: { lab.editBudget(\.scale, value: $0) }), range: 0.30...1, step: 0.01, suffix: "×")
            budgetInt("Shadow light taps", key: \.lightTaps, range: 3...20)
            budgetInt("Particles per priority burst", key: \.particles, range: 0...12000, stride: 100)
            budgetInt("Burst slots", key: \.slots, range: 1...10)
            budgetInt("Priority slots", key: \.prioritySlots, range: 1...Float(lab.configuration.budget.slots))
            Text("Secondary slots use a smaller grid and particle budget. Reference uses native-resolution rays and bypasses temporal filtering.")
                .font(.system(size: 10))
                .foregroundStyle(LabPalette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var metalFX: some View {
        card {
            Picker("MetalFX upscaling", selection: $lab.configuration.metalFX.mode) {
                ForEach(MetalFXMode.allCases) { Text($0.title).tag($0) }
            }
            if lab.configuration.metalFX.mode == .spatial {
                InspectorSlider("Scene input scale", value: $lab.configuration.metalFX.scale,
                                range: MetalFXSettings.scaleRange, step: 0.05, suffix: "×")
                if let frame = lab.statistics.frame {
                    switch frame.metalFX {
                    case .off:
                        metalFXNote("Preparing scaler…")
                    case .spatial:
                        metalFXNote("\(frame.sceneSize.title) → \(frame.outputSize.title)")
                    case .bypassed:
                        metalFXNote("Reference and diagnostic views use native output.")
                    case .unavailable:
                        metalFXNote("Using native output. Spatial scaling is unavailable for this device or size.")
                    }
                }
            }
        }
    }

    private func metalFXNote(_ note: String) -> some View {
        Text(note).font(.system(size: 10)).foregroundStyle(LabPalette.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func budgetInt(_ title: String, key: WritableKeyPath<QualitySettings, Int>,
                           range: ClosedRange<Float>, stride: Float = 1, suffix: String = "") -> some View {
        InspectorSlider(title, value: Binding(get: { Float(lab.configuration.budget[keyPath: key]) },
            set: { lab.editBudget(key, value: Int($0.rounded())) }),
            range: range, step: stride, suffix: suffix, decimals: 0)
    }

    private func toggle(_ title: String, _ state: Binding<Bool>) -> some View {
        Toggle(title, isOn: state).toggleStyle(.switch).controlSize(.small)
            .font(.system(size: 12, weight: .medium))
    }

    private func card<Contents: View>(@ViewBuilder contents: () -> Contents) -> some View {
        VStack(alignment: .leading, spacing: 9, content: contents)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(11)
            .background(LabPalette.raised, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(LabPalette.line))
    }

    private func reset() {
        switch pane {
        case .burst: lab.resetBurstSettings()
        case .simulation:
            lab.configuration.simulation = .init()
            lab.configuration.effects.propCollisions = true
            lab.configuration.effects.burstInteraction = true
            lab.configuration.effects.interactionStrength = 1
        case .render:
            lab.configuration.render = .init()
            lab.configuration.effects.smokeMotion = true
        case .scene:
            lab.configuration.environment = .init()
            lab.setCamera(.orbit)
            lab.resetCamera()
            lab.sensitivity = 1
            lab.moveSpeed = 5
        case .performance:
            lab.applyQuality(.balanced)
            lab.configuration.dynamicResolution = false
            lab.configuration.metalFX = .init()
            lab.configuration.effects.tileCulling = true
            lab.configuration.render.diagnostic = .composite
        }
    }
}

private struct InspectorSlider: View {
    let title: String
    @Binding var value: Float
    let range: ClosedRange<Float>
    let step: Float
    let suffix: String
    let decimals: Int

    init(_ title: String, value: Binding<Float>, range: ClosedRange<Float>,
         step: Float, suffix: String = "", decimals: Int = 2) {
        self.title = title
        _value = value
        self.range = range
        self.step = step
        self.suffix = suffix
        self.decimals = decimals
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Text(title).font(.system(size: 12, weight: .medium))
                Spacer()
                Text(String(format: "%.*f", decimals, value) + suffix)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(LabPalette.muted)
            }
            if range.lowerBound < range.upperBound {
                Slider(value: $value, in: range, step: step) { Text(title) }
                    .labelsHidden()
                    .controlSize(.small)
            }
        }
    }
}

import SwiftUI

enum LabPalette {
    static let background = Color(red: 0.052, green: 0.063, blue: 0.079)
    static let panel = Color(red: 0.080, green: 0.094, blue: 0.114)
    static let raised = Color(red: 0.112, green: 0.129, blue: 0.153)
    static let line = Color.white.opacity(0.095)
    static let text = Color(red: 0.92, green: 0.93, blue: 0.95)
    static let muted = Color(red: 0.59, green: 0.64, blue: 0.71)
    static let accent = Color(red: 1.0, green: 0.56, blue: 0.29)
    static let positive = Color(red: 0.42, green: 0.87, blue: 0.74)
}

struct LabView: View {
    @ObservedObject var lab: LabController
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    var body: some View {
        VStack(spacing: 0) {
            banner
            Divider().overlay(LabPalette.line)
            HStack(spacing: 0) {
                viewport
                Rectangle().fill(LabPalette.line).frame(width: 1)
                Inspector(lab: lab)
                    .frame(width: 306)
            }
            Divider().overlay(LabPalette.line)
            transport
        }
        .frame(minWidth: 980, minHeight: 620)
        .background(LabPalette.background)
        .foregroundStyle(LabPalette.text)
        .tint(LabPalette.accent)
        .preferredColorScheme(.dark)
        .onAppear {
            if reducedMotion { lab.repeatDemo = false }
        }
        .alert("Pyroclast", isPresented: Binding(
            get: { lab.error != nil },
            set: { if !$0 { lab.error = nil } }
        )) {
            Button("OK") { lab.error = nil }
        } message: {
            Text(lab.error ?? "")
        }
    }

    private var banner: some View {
        HStack(spacing: 13) {
            ZStack {
                RoundedRectangle(cornerRadius: 9)
                    .fill(LinearGradient(colors: [LabPalette.accent.opacity(0.25), LabPalette.accent.opacity(0.06)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .strokeBorder(LabPalette.accent.opacity(0.32))
                Image(systemName: "flame.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(LabPalette.accent)
            }
            .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text("PYROCLAST")
                    .font(.system(size: 15, weight: .bold, design: .monospaced)).tracking(2.8)
                Text("Volumetric effects lab")
                    .font(.system(size: 10, weight: .medium)).foregroundStyle(LabPalette.muted)
            }
            Spacer(minLength: 20)
            HStack(spacing: 7) {
                Circle().fill(lab.paused ? LabPalette.accent : LabPalette.positive)
                    .frame(width: 6, height: 6)
                Text(lab.paused ? "Paused" : "Live")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
            }
            .foregroundStyle(LabPalette.muted)
            .padding(.trailing, 9)
            Button(action: lab.toggleShowcase) {
                Label("Showcase", systemImage: "camera.aperture")
            }
            .buttonStyle(LabButtonStyle(selected: lab.showcase))
            .disabled(!lab.canRender)
            .help("Sweep the camera around the burst as it evolves")
            .accessibilityLabel("Showcase camera")
            .accessibilityAddTraits(lab.showcase ? .isSelected : [])
            Button { lab.showHUD.toggle() } label: {
                Image(systemName: "waveform.path")
            }
            .buttonStyle(LabButtonStyle(selected: lab.showHUD))
            .accessibilityLabel("Performance HUD")
            .help("Toggle performance HUD")
            Button { lab.showHelp.toggle() } label: {
                Image(systemName: "questionmark")
            }
            .buttonStyle(LabButtonStyle(selected: lab.showHelp))
            .accessibilityLabel("Controls help")
            .help("Show controls")
            Menu {
                Button("Load Configuration…", action: lab.loadPreset)
                Button("Save Configuration…", action: lab.savePreset)
                Divider()
                Button("Clear Active Bursts", action: lab.clear)
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 25, height: 22)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Configuration and scene actions")
            .help("Save or load settings")
        }
        .padding(.horizontal, 19)
        .frame(height: 62)
        .background(LabPalette.background)
    }

    private var viewport: some View {
        ZStack(alignment: .topLeading) {
            MetalViewport(lab: lab)
                .accessibilityLabel("Metal effects viewport")
            if let error = lab.startupError {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 25))
                    Text("Metal initialization failed").font(.headline)
                    Text(error).font(.callout).foregroundStyle(LabPalette.muted).textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(32)
                .background(LabPalette.background)
            } else if !lab.canRender {
                ProgressView("Preparing Metal pipelines…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(LabPalette.background)
            }
            if lab.canRender {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("TEST RANGE")
                            .font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(2)
                        Text(lab.configuration.render.diagnostic == .composite
                             ? (lab.showcase ? "Showcase" : lab.cameraMode.rawValue) : lab.configuration.render.diagnostic.title)
                            .font(.system(size: 11)).foregroundStyle(LabPalette.muted)
                        if let burst = lab.currentBurst, burst.kind != lab.configuration.preset {
                            Text(burst.kind.title)
                                .font(.system(size: 11, weight: .medium)).foregroundStyle(LabPalette.accent)
                        }
                    }
                    .padding(12)
                    .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 8))
                    .allowsHitTesting(false)
                    Spacer(minLength: 8)
                    if lab.showHUD { PerformanceHUD(stats: lab.statistics) }
                }
                .padding(15)
                .allowsHitTesting(false)
                if lab.showHelp {
                    VStack { Spacer(); ControlsOverlay { lab.showHelp = false } }
                        .padding(15)
                } else if lab.showMarker {
                    VStack {
                        Spacer()
                        HStack(spacing: 7) {
                            Image(systemName: "scope")
                            if lab.configuration.detonation.point == .alternate {
                                Text("Next").foregroundStyle(LabPalette.muted)
                            }
                            Text(String(format: "%.1f  %.1f  %.1f", lab.aim.x, lab.aim.y, lab.aim.z))
                            Text("m").foregroundStyle(LabPalette.muted)
                        }
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .padding(10)
                        .background(.black.opacity(0.64), in: RoundedRectangle(cornerRadius: 7))
                    }
                    .padding(15)
                    .allowsHitTesting(false)
                }
            }
        }
        .background(LabPalette.background)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    private var transport: some View {
        HStack(spacing: 9) {
            Button { lab.paused.toggle() } label: {
                Image(systemName: lab.paused ? "play.fill" : "pause.fill")
            }
            .buttonStyle(LabButtonStyle())
            .keyboardShortcut("p", modifiers: [])
            .accessibilityLabel(lab.paused ? "Resume" : "Pause")
            .help(lab.paused ? "Resume (P)" : "Pause (P)")
            Button(action: lab.step) {
                Image(systemName: "forward.frame.fill")
            }
            .buttonStyle(LabButtonStyle())
            .keyboardShortcut(".", modifiers: [])
            .accessibilityLabel("Step one simulation frame")
            .help("Step one simulation frame (.)")
            Button(action: lab.restart) {
                Image(systemName: "arrow.counterclockwise")
            }
            .buttonStyle(LabButtonStyle())
            .keyboardShortcut("r", modifiers: [])
            .accessibilityLabel("Replay burst")
            .help("Reset simulation and replay (R)")
            Button(action: lab.resetCamera) {
                Image(systemName: "viewfinder")
            }
            .buttonStyle(LabButtonStyle())
            .keyboardShortcut("c", modifiers: [])
            .accessibilityLabel("Reset camera")
            .help("Reset camera (C)")
            Text(String(format: "%05.2f s", lab.statistics.loopTime))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(LabPalette.muted)
                .monospacedDigit()
                .padding(.horizontal, 6)

            Spacer(minLength: 9)
            Picker("Playback speed", selection: $lab.playback) {
                Text("¼×").tag(0.25)
                Text("½×").tag(0.5)
                Text("⅔×").tag(0.65)
                Text("1×").tag(1.0)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 170)
            Toggle("Loop demo", isOn: $lab.repeatDemo)
                .font(.system(size: 11))
                .toggleStyle(.checkbox)
                .padding(.horizontal, 8)
            Button(action: lab.requestDetonation) {
                HStack(spacing: 9) {
                    Image(systemName: "flame.fill")
                    Text("Detonate").fontWeight(.semibold)
                    Text("SPACE")
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.13), in: RoundedRectangle(cornerRadius: 4))
                }
                .padding(.horizontal, 5)
            }
            .buttonStyle(LabButtonStyle(primary: true))
            .keyboardShortcut(.space, modifiers: [])
            .help("Detonate at the next point (Space)")
        }
        .disabled(!lab.canRender)
        .padding(.horizontal, 16)
        .frame(height: 57)
        .background(LabPalette.background)
    }
}

struct LabButtonStyle: ButtonStyle {
    var selected = false
    var primary = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(primary ? LabPalette.background : selected ? LabPalette.accent : LabPalette.text)
            .padding(.horizontal, 8)
            .frame(minWidth: 29, minHeight: primary ? 33 : 28)
            .background(primary ? LabPalette.accent : selected ? LabPalette.accent.opacity(0.13) : LabPalette.raised,
                        in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(selected ? LabPalette.accent.opacity(0.36) : LabPalette.line)
            }
            .opacity(configuration.isPressed ? 0.74 : 1)
    }
}

struct ControlsOverlay: View {
    let dismiss: () -> Void

    private let controls: [(String, String)] = [
        ("Drag", "Rotate camera"), ("Scroll", "Zoom or move forward"),
        ("W A S D · Q E", "Move and change altitude"),
        ("Right-click", "Place a burst on the scene"),
        ("Shift-click", "Place and detonate"), ("Space", "Detonate at the next point"),
        ("P · .", "Pause and step"), ("R · C", "Replay and reset camera")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Controls").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button(action: dismiss) { Image(systemName: "xmark") }
                    .buttonStyle(.plain).help("Close controls")
                    .accessibilityLabel("Close controls")
            }
            ForEach(controls, id: \.0) { shortcut, action in
                HStack {
                    Text(shortcut).font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(LabPalette.accent).frame(width: 100, alignment: .leading)
                    Text(action).font(.system(size: 11))
                }
            }
        }
        .padding(14)
        .frame(width: 291)
        .background(.black.opacity(0.84), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(LabPalette.line))
    }
}

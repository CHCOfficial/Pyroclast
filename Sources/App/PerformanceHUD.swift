import SwiftUI

struct PerformanceHUD: View {
    let stats: LabStatistics

    private func millis(_ value: Double?) -> String {
        value.map { String(format: "%.2f ms", $0) } ?? "—"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(stats.instantaneousFPS <= 0 ? "—" : String(format: "%.0f", stats.instantaneousFPS))
                    .font(.system(size: 25, weight: .semibold, design: .monospaced))
                    .foregroundStyle(LabPalette.positive)
                Text("FPS").font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(LabPalette.muted)
                Spacer()
                Text(stats.averageFPS > 0 ? String(format: "AVG %.1f", stats.averageFPS) : "AVG —")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(LabPalette.muted)
            }
            Sparkline(samples: stats.cadence).frame(height: 22)
            Group {
                metric("Display p50/p95", stats.cadence.isEmpty ? "—"
                    : String(format: "%.1f / %.1f ms", stats.interval.median, stats.interval.p95))
                metric("CPU preparation", millis(stats.frame?.cpuMilliseconds))
                metric("GPU command", millis(stats.frame?.gpuMilliseconds))
            }
            if let frame = stats.frame {
                if !frame.stages.isEmpty {
                    Divider().overlay(LabPalette.line)
                    let names = ["Simulation", "Lighting", "Tile culling", "Volume march", "Reconstruction", "Particles", "Post"]
                    ForEach(names, id: \.self) { name in
                        if let stage = frame.stages[name] { metric(name, millis(stage)) }
                    }
                }
                Divider().overlay(LabPalette.line)
                metric("Bursts / particles", "\(frame.activeBursts) / \(frame.activeParticles.map(String.init) ?? "—")")
                metric("Volume / grid", "\(frame.volumeWidth)×\(frame.volumeHeight) / \(frame.grid)³")
                if frame.metalFX == .spatial { metric("MetalFX Spatial", frame.sceneSize.title) }
                metric("Tracked resources", String(format: "%.0f MiB", Double(frame.resourceBytes) / 1_048_576))
            }
        }
        .padding(11)
        .frame(width: 205)
        .background(.black.opacity(0.77), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(LabPalette.line))
        .monospacedDigit()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Performance metrics")
    }

    private func metric(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(LabPalette.muted)
            Spacer(minLength: 2)
            Text(value)
        }
        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
    }
}

private struct Sparkline: View {
    let samples: [Double]
    var body: some View {
        Canvas { context, canvas in
            let maxTime = max(34, samples.max() ?? 34)
            let reference = canvas.height * (1 - 16.67 / maxTime)
            var guide = Path()
            guide.move(to: CGPoint(x: 0, y: reference))
            guide.addLine(to: CGPoint(x: canvas.width, y: reference))
            context.stroke(guide, with: .color(LabPalette.line), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))

            guard samples.count > 1 else { return }
            let points = samples.enumerated().map { index, duration in
                CGPoint(x: Double(index) * canvas.width / Double(samples.count - 1),
                        y: canvas.height * (1 - duration / maxTime))
            }
            let line = Path { path in
                path.move(to: points[0])
                for point in points.dropFirst() { path.addLine(to: point) }
            }
            context.stroke(line, with: .color(LabPalette.positive.opacity(0.85)), lineWidth: 1.15)
        }
        .accessibilityLabel("Recent presentation frame intervals")
    }
}

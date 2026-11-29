// SPDX-License-Identifier: GPL-3.0-or-later

#if DEBUG
import SwiftUI

/// Ses analizi debug penceresi (yalnız DEBUG derleme, M3-T6): 32 bant, RMS, vuruş, tempo, enerji oranı.
/// Metinler geliştirici içindir ve yerelleştirilmez.
struct AudioDebugView: View {
    let monitor: AnalysisMonitor

    static let windowID = "audioDebug"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Circle()
                    .fill(Color.orange.opacity(0.15 + 0.85 * monitor.beatGlow))
                    .frame(width: 22, height: 22)
                    .accessibilityIdentifier("audioDebug.beat")
                Text(verbatim: modeText)
                    .font(.headline)
                    .accessibilityIdentifier("audioDebug.mode")
                Spacer()
                Text(verbatim: monitor.tempoBPM.map { String(format: "%.1f BPM", $0) } ?? "— BPM")
                    .font(.system(.title3, design: .monospaced))
                    .accessibilityIdentifier("audioDebug.tempo")
            }
            bandBars
                .frame(height: 140)
                .accessibilityIdentifier("audioDebug.bands")
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                row("RMS", String(format: "%.3f (%.1f dBFS)", monitor.rms, 20 * log10(max(monitor.rms, 1e-6))))
                row("Flux", String(format: "%.4f", monitor.flux))
                row("Energy ratio", String(format: "%.2f", monitor.energyRatio))
                row("Beats/min (10 s)", String(format: "%.0f", monitor.beatsPerMinuteObserved))
                row("Beat confidence", String(format: "%.2f", monitor.beatConfidence))
                row("Frames/s", String(format: "%.0f", monitor.framesPerSecond))
            }
            .font(.system(size: 11, design: .monospaced))
        }
        .padding(14)
        .frame(minWidth: 420, idealWidth: 480, minHeight: 300)
        .onAppear { monitor.start() }
        .onDisappear { monitor.stop() }
    }

    private var modeText: String {
        switch monitor.mode {
        case .idle: "Idle"
        case .analyzing: "Analyzing"
        case .synthetic: "Synthetic pulse"
        }
    }

    private var bandBars: some View {
        GeometryReader { geo in
            let count = max(1, monitor.bands.count)
            let width = geo.size.width / CGFloat(count)
            HStack(alignment: .bottom, spacing: 1) {
                ForEach(monitor.bands.indices, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(monitor.mode == .synthetic ? Color.purple : Color.accentColor)
                        .frame(width: max(1, width - 1), height: max(1, geo.size.height * CGFloat(monitor.bands[i])))
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .background(Color.secondary.opacity(0.08))
    }

    private func row(_ name: String, _ value: String) -> some View {
        GridRow {
            Text(verbatim: name).foregroundStyle(.secondary)
            Text(verbatim: value)
        }
    }
}
#endif

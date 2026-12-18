import CineviaEngine
import SwiftUI

/// Playback metrics (task Engine 52) as a small panel at the top right: network, requests, network buffer, demuxer,
/// buffer before the renderers, hitches, dropped frames, CPU. Turned on via Settings > Diagnostics > “Playback metrics”
/// (`app.measuredValues`, launch argument `-measuredValues`) and always together with the diagnostics HUD (tvOS: long-press
/// Play/Pause). The engine writes the same numbers to the log every second (category `playback`).
struct PlaybackMetricsDisplay: View {
    @Environment(PlaybackEngine.self) private var engine

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let m = engine.measuredValues {
                ForEach(Array(m.display.enumerated()), id: \.offset) { _, z in
                    Text(verbatim: z)
                        .foregroundStyle(z.contains("BUFFERING") ? .orange : .white)
                }
            } else {
                Text(verbatim: "Metrics: waiting for playback")
                    .foregroundStyle(.white)
            }
        }
        .font(Self.typeface)
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .padding(10)
        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("playback_metrics")
    }

    private static var typeface: Font {
        #if os(tvOS)
        .system(size: 22, design: .monospaced)
        #else
        .system(size: 11, design: .monospaced)
        #endif
    }
}

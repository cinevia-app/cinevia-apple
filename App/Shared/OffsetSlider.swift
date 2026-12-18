import CineviaEngine
import CineviaControl
import SwiftUI

/// Audio and subtitle offset during playback (track list): steps -100, -10, +10, +100 ms, display of the value.
/// Audio is only set 0.4 s after the last press because every audio offset restarts the engine at the position.
struct OffsetSlider: View {
    @Environment(PlaybackEngine.self) private var engine
    @Environment(AppSession.self) private var session
    @State private var pendingAudioMs: Int?
    @State private var delayed: Task<Void, Never>?

    static let steps = [-100, -10, 10, 100]

    private var audio: Int { pendingAudioMs ?? OffsetStore.ms(engine.audioOffset) }
    private var subtitles: Int { OffsetStore.ms(engine.subtitleOffset) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Offset").font(.headline).padding(.top).accessibilityAddTraits(.isHeader)
            line(String(localized: "Audio"), value: audio, kind: "audio") { new in
                pendingAudioMs = new
                delayed?.cancel()
                delayed = Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    guard !Task.isCancelled else { return }
                    session.setOffset(audioMs: new, engine: engine)
                    pendingAudioMs = nil
                }
            }
            line(String(localized: "Subtitles"), value: subtitles, kind: "subtitles") { session.setOffset(subtitleMs: $0, engine: engine) }
            if audio != 0 || subtitles != 0 {
                Button("Reset offset") {
                    delayed?.cancel()
                    pendingAudioMs = nil
                    session.setOffset(audioMs: 0, subtitleMs: 0, engine: engine)
                }
                .identifier("offset:zero")
            }
        }
    }

    private func line(_ name: String, value: Int, kind: String, set: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 12) {
            Text(name)
            Spacer()
            ForEach(Self.steps.filter { $0 < 0 }, id: \.self) { s in buttonNode(s, value: value, kind: kind, set: set) }
            Text(Self.text(value)).monospacedDigit().frame(minWidth: 110)
                .identifier("offset:\(kind)")
            ForEach(Self.steps.filter { $0 > 0 }, id: \.self) { s in buttonNode(s, value: value, kind: kind, set: set) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
    }

    private func buttonNode(_ s: Int, value: Int, kind: String, set: @escaping (Int) -> Void) -> some View {
        Button(s > 0 ? "+\(s)" : "\(s)" as String) { set(min(5000, max(-5000, value + s))) }
            .accessibilityLabel(s > 0 ? String(localized: "\(s) milliseconds later") : String(localized: "\(-s) milliseconds earlier"))
            .disabled(abs(value + s) > 5000)
            .identifier("offset:\(kind)\(s > 0 ? "+" : "")\(s)")
    }

    /// "+120 ms", "−1.25 s" in the app's language
    static func text(_ ms: Int) -> String {
        if ms == 0 { return String(localized: "0 ms") }
        let z = ms > 0 ? "+" : "−"
        if abs(ms) < 1000 { return "\(z)\(abs(ms)) ms" }
        return "\(z)\((Double(abs(ms)) / 1000).formatted(.number.precision(.fractionLength(2)))) s"
    }

    /// Short form for the controls, only when an offset is set
    static func display(audio: Int, subtitles: Int) -> String? {
        let t = [audio != 0 ? String(localized: "Audio \(text(audio))") : nil, subtitles != 0 ? String(localized: "Subtitles \(text(subtitles))") : nil]
            .compactMap { $0 }
        return t.isEmpty ? nil : t.joined(separator: " · ")
    }
}

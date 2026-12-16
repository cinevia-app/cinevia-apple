import CineviaEngine
import SwiftUI

/// Messwerte der Wiedergabe (Auftrag Engine 52) als kleine Tafel oben rechts: Netz, Anfragen, Netzpuffer, Demuxer,
/// Puffer vor den Renderern, Stocker, verworfene Bilder, CPU. Ein über Einstellungen > Diagnose > „Wiedergabe-Messwerte“
/// (`app.messwerte`, Startargument `-messwerte`) und immer zusammen mit dem Diagnose-HUD (tvOS: Play/Pause lange
/// drücken). Dieselben Zahlen schreibt die Engine je Sekunde ins Log (Kategorie `wiedergabe`).
struct WiedergabeMesswerteAnzeige: View {
    @Environment(PlaybackEngine.self) private var engine

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let m = engine.messwerte {
                ForEach(Array(m.anzeige.enumerated()), id: \.offset) { _, z in
                    Text(verbatim: z)
                        .foregroundStyle(z.contains("PUFFERT") ? .orange : .white)
                }
            } else {
                Text(verbatim: "Messwerte: warte auf Wiedergabe")
                    .foregroundStyle(.white)
            }
        }
        .font(Self.schrift)
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .padding(10)
        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("wiedergabe_messwerte")
    }

    private static var schrift: Font {
        #if os(tvOS)
        .system(size: 22, design: .monospaced)
        #else
        .system(size: 11, design: .monospaced)
        #endif
    }
}

import CineviaEngine
import FilmhortSteuerung
import SwiftUI

/// Ton- und Untertitelversatz in der Wiedergabe (Spurenliste): Schritte -100, -10, +10, +100 ms, Anzeige des Werts.
/// Der Ton wird erst 0,4 s nach dem letzten Druck gesetzt, weil jeder Tonversatz die Engine an der Stelle neu aufsetzt.
struct VersatzRegler: View {
    @Environment(PlaybackEngine.self) private var engine
    @Environment(Sitzung.self) private var sitzung
    @State private var tonAusstehend: Int?
    @State private var verzoegert: Task<Void, Never>?

    static let schritte = [-100, -10, 10, 100]

    private var ton: Int { tonAusstehend ?? VersatzLager.ms(engine.audioOffset) }
    private var untertitel: Int { VersatzLager.ms(engine.subtitleOffset) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Versatz").font(.headline).padding(.top).accessibilityAddTraits(.isHeader)
            zeile(String(localized: "Ton"), wert: ton, art: "ton") { neu in
                tonAusstehend = neu
                verzoegert?.cancel()
                verzoegert = Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    guard !Task.isCancelled else { return }
                    sitzung.setzeVersatz(tonMs: neu, engine: engine)
                    tonAusstehend = nil
                }
            }
            zeile(String(localized: "Untertitel"), wert: untertitel, art: "untertitel") { sitzung.setzeVersatz(untertitelMs: $0, engine: engine) }
            if ton != 0 || untertitel != 0 {
                Button("Versatz zurücksetzen") {
                    verzoegert?.cancel()
                    tonAusstehend = nil
                    sitzung.setzeVersatz(tonMs: 0, untertitelMs: 0, engine: engine)
                }
                .kennung("versatz:null")
            }
        }
    }

    private func zeile(_ name: String, wert: Int, art: String, setze: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 12) {
            Text(name)
            Spacer()
            ForEach(Self.schritte.filter { $0 < 0 }, id: \.self) { s in knopf(s, wert: wert, art: art, setze: setze) }
            Text(Self.text(wert)).monospacedDigit().frame(minWidth: 110)
                .kennung("versatz:\(art)")
            ForEach(Self.schritte.filter { $0 > 0 }, id: \.self) { s in knopf(s, wert: wert, art: art, setze: setze) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
    }

    private func knopf(_ s: Int, wert: Int, art: String, setze: @escaping (Int) -> Void) -> some View {
        Button(s > 0 ? "+\(s)" : "\(s)" as String) { setze(min(5000, max(-5000, wert + s))) }
            .accessibilityLabel(s > 0 ? String(localized: "\(s) Millisekunden später") : String(localized: "\(-s) Millisekunden früher"))
            .disabled(abs(wert + s) > 5000)
            .kennung("versatz:\(art)\(s > 0 ? "+" : "")\(s)")
    }

    /// "+120 ms", "−1,25 s" in der Sprache der App
    static func text(_ ms: Int) -> String {
        if ms == 0 { return String(localized: "0 ms") }
        let z = ms > 0 ? "+" : "−"
        if abs(ms) < 1000 { return "\(z)\(abs(ms)) ms" }
        return "\(z)\((Double(abs(ms)) / 1000).formatted(.number.precision(.fractionLength(2)))) s"
    }

    /// Kurz fuer die Bedienung, nur wenn ein Versatz gesetzt ist
    static func anzeige(ton: Int, untertitel: Int) -> String? {
        let t = [ton != 0 ? String(localized: "Ton \(text(ton))") : nil, untertitel != 0 ? String(localized: "Untertitel \(text(untertitel))") : nil]
            .compactMap { $0 }
        return t.isEmpty ? nil : t.joined(separator: " · ")
    }
}

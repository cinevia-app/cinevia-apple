import SwiftUI

// Plakette "Fernsteuerung aktiv" (Auftrag Engine 47, Schritt 8): nur im Testbetrieb, sichtbar, solange jemand
// laufend Bilder des Bildschirms abholt (ein Cockpit). Wer vor dem Geraet sitzt, sieht so, dass mitgeschaut wird.
// Im Kundenbuild gibt es sie nicht. Abschalten fuer Aufnahmen: Startargument `-fernsteuerung-plakette aus`.
#if DEBUG || TESTBETRIEB
@MainActor
@Observable
final class FernsteuerungAnzeige {
    static let geteilt = FernsteuerungAnzeige()
    private(set) var aktiv = false
    @ObservationIgnored private var letztes: ContinuousClock.Instant?
    @ObservationIgnored private var aus: Task<Void, Never>?
    @ObservationIgnored private let erlaubt = Startargumente.wert("-fernsteuerung-plakette") != "aus"
    /// So lange nach dem letzten Bild bleibt die Plakette stehen.
    static let nachlauf: Duration = .seconds(10)

    /// Ein Bild wurde abgeholt. Ein einzelnes Bild (Pruefung, Fehlerbericht) zeigt nichts; ab dem zweiten binnen 10 s
    /// gilt es als Mitschauen.
    func bildGeholt() {
        guard erlaubt else { return }
        let jetzt = ContinuousClock.now
        defer { letztes = jetzt }
        guard let letztes, jetzt - letztes < Self.nachlauf else { return }
        if !aktiv { aktiv = true }
        aus?.cancel()
        aus = Task { [weak self] in
            try? await Task.sleep(for: Self.nachlauf)
            guard !Task.isCancelled else { return }
            self?.aktiv = false
        }
    }
}

struct FernsteuerungPlakette: View {
    @State private var anzeige = FernsteuerungAnzeige.geteilt

    var body: some View {
        if anzeige.aktiv {
            // Nur Testbetrieb, darum nicht im Sprachkatalog
            Label { Text(verbatim: "Fernsteuerung aktiv") } icon: { Image(systemName: "dot.radiowaves.left.and.right") }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .foregroundStyle(.black)
                .background(Color.orange, in: Capsule())
                .padding(12)
                .allowsHitTesting(false)
                .accessibilityIdentifier("fernsteuerung_plakette")
                .transition(.opacity)
        }
    }
}
#endif

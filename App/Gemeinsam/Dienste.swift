import Combine
import Foundation
import Observation
import SwiftUI

/// Optionale Dienste: Feedback & Support nur, wenn das Feedback-Paket eingebaut ist (die App-Store-Ziele bauen ohne).
/// Kein eigener Updater und keine Lizenz: Cinevia ist ein Kauf vorab im App Store (docs/auftrag-engine-55.md).
/// Der Stand ist ueber die Steuerung lesbar (`einstellungen_lesen`, Schluessel `dienste.*`).
@MainActor
@Observable
final class Dienste {
    /// macOS: Sheet "Feedback & Support" am Hauptfenster (aus dem Hilfe-Menue und den Einstellungen)
    var feedbackOffen = false
    /// Diagnose-Anhang, wie ihn die Vorschau zeigt (nil: Haekchen aus oder Formular zu); geht nach dem Senden mit
    var anhang: String?
    /// Ergebnis des letzten Anhangs (gesendet, fehlgeschlagen, kein_ticket), fuer Steuerung und Log
    private(set) var anhangErgebnis: String?
    @ObservationIgnored private var anhangBeimSenden: String?
    @ObservationIgnored private var abo: AnyCancellable?


    init() {
    }


    /// Feedback & Support gibt es in dieser Ausgabe (macOS, iOS; nicht tvOS)
    static var feedbackVerfuegbar: Bool {
        false
    }

    /// Beim Start: Antworten abholen, Update hoechstens einmal am Tag. Nicht bei Test-Starts (UI-Tests,
    /// Steuerungs-Testbetrieb), damit kein Fenster des Updaters ueber der geprueften Oberflaeche liegt.
    func start() {
        let test = ["-server-token", "-ohne-server", "-steuerung-port", "-steuerung-token"].contains(where: Startargumente.gesetzt)
        guard !test else { return }
    }

}

/// Zeile "Feedback & Support" fuer die Einstellungen (iOS) bzw. den Knopf, der das Sheet oeffnet (macOS)
struct FeedbackZeile: View {
    @Environment(Dienste.self) private var dienste
    @Environment(Oberflaeche.self) private var oberflaeche

    var body: some View {
    }
}

#if os(macOS)
/// Sheet "Feedback & Support" am Hauptfenster und die Menuepunkte (Hilfe-Menue)
struct DiensteSheets: ViewModifier {
    @Bindable var dienste: Dienste

    func body(content: Content) -> some View {
        content
    }
}

struct DiensteBefehle: Commands {
    let dienste: Dienste

    var body: some Commands {
        CommandGroup(replacing: .help) {
            if Dienste.feedbackVerfuegbar {
                // Kein Tastaturkuerzel: Cmd-? gehoert der Hilfe-Suche (Doku des Feedback-Pakets)
                Button("Feedback & Support …") { dienste.feedbackOffen = true }
            }
        }
    }
}
#endif

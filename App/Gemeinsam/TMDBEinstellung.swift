import FilmhortProtokoll
import Foundation
import SwiftUI

// TMDB als optionale Einstellung des Servers (Owner 16.11.2026, Auftrag Engine 43; Server-Sitzung 65 im Submodul): der
// Kunde traegt einen eigenen Schluessel von TMDB ein, der Server holt damit Poster und eine zweite Laufzeit. Die App
// fragt TMDB nie selbst; sie setzt nur die Einstellung (`PATCH /einstellungen` mit `tmdb_schluessel`, Recht
// `verwalten`) und zeigt den Nachweis, den TMDB verlangt. `GET /einstellungen` nennt nur `tmdb_schluessel_gesetzt`;
// aeltere Server nennen es nicht, dann erscheint der Abschnitt nicht.

enum TMDB {
    /// Nachweis nach den Bedingungen von TMDB, woertlich und unuebersetzt (der Server nennt ihn als `nennung`)
    static let hinweis = "This product uses the TMDB API but is not endorsed or certified by TMDB."
    /// Nutzungsbedingungen der API (als Link auf iOS und macOS, als Text auf tvOS)
    static let bedingungen = URL(string: "https://www.themoviedb.org/api-terms-of-use")!
}

/// Was `GET /einstellungen` ueber TMDB sagt. nil (in `aus`): der Server kennt die Einstellung nicht.
struct TMDBStand: Equatable, Sendable {
    var gesetzt: Bool
    /// `herkunft.tmdb_schluessel` (standard, konfiguration, api), wenn der Server sie nennt
    var herkunft: String?

    static func aus(_ e: Einstellungen) -> TMDBStand? {
        guard let g = e.tmdbSchluesselGesetzt else { return nil }
        return TMDBStand(gesetzt: g, herkunft: e.herkunft[EinstellungenAenderung.CodingKeys.tmdbSchluessel.rawValue])
    }
}

enum TMDBText {
    /// Eingabe pruefen wie der Server (`tmdbSchluesselSauber`: 16 bis 1024 sichtbare ASCII-Zeichen). Leerzeichen am Rand
    /// fallen weg.
    static func bereinigt(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return Einstellungen.tmdbSchluesselSauber(t) ? t : nil
    }

    static func standText(_ t: TMDBStand) -> String {
        t.gesetzt ? String(localized: "Schlüssel eingetragen") : String(localized: "Kein Schlüssel eingetragen")
    }
}

/// Abschnitt "Poster aus TMDB" auf der Server-Seite. Kennungen: tmdb (Ueberschrift), tmdb_stand, tmdb_eingabe,
/// tmdb_speichern, tmdb_entfernen, tmdb_meldung, tmdb_hinweis, tmdb_bedingungen.
struct TMDBEinstellungTeil: View {
    let stand: TMDBStand
    let darf: Bool
    let speichert: Bool
    let meldung: String?
    let fokus: FocusState<String?>.Binding
    let setzen: (String?) async -> Bool
    @State private var eingabe = ""
    #if os(tvOS)
    private static let entfernenRolle: ButtonRole? = nil
    #else
    private static let entfernenRolle: ButtonRole? = .destructive
    #endif

    var body: some View {
        Section {
            LabeledContent("TMDB", value: TMDBText.standText(stand)).kennung("tmdb_stand")
            if darf {
                // Eingabe ueber die Tastatur des Geraets (tvOS: Bildschirmtastatur oder iPhone als Tastatur)
                SecureField(stand.gesetzt ? "Neuer Schlüssel" : "Schlüssel von TMDB", text: $eingabe)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .kennung("tmdb_eingabe")
                Button(speichert ? "Wird gespeichert …" : "Schlüssel speichern") {
                    guard let s = TMDBText.bereinigt(eingabe) else { return }
                    Task { if await setzen(s) { eingabe = "" } }
                }
                .disabled(speichert || TMDBText.bereinigt(eingabe) == nil)
                .steuerbar("tmdb_speichern", fokus: fokus).id("tmdb_speichern")
                if stand.gesetzt {
                    // tvOS: ohne Rolle (blassrot auf dem weissen Fokus kaum lesbar, Bild tmdb-tvos.png in pruefung-47)
                    Button("Schlüssel entfernen", role: Self.entfernenRolle) { Task { _ = await setzen(nil) } }
                        .disabled(speichert)
                        .steuerbar("tmdb_entfernen", fokus: fokus).id("tmdb_entfernen")
                }
            } else {
                Text("Eintragen braucht einen Zugang mit dem Recht verwalten.").foregroundStyle(.nebentext)
            }
            if let meldung { Text(meldung).foregroundStyle(Color.fehler).kennung("tmdb_meldung") }
        } header: {
            Text("Poster aus TMDB").accessibilityAddTraits(.isHeader).kennung("tmdb")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("Freiwillig: Mit einem eigenen Schlüssel von TMDB holt der Server Poster und Laufzeiten zusätzlich von dort. Den Schlüssel gibt es mit einem Konto bei TMDB; es gelten die Nutzungsbedingungen von TMDB. Ohne Schlüssel bleibt alles wie bisher.")
                    .kennung("tmdb_hinweis")
                #if os(tvOS)
                Text(verbatim: "themoviedb.org/api-terms-of-use").kennung("tmdb_bedingungen")
                #else
                Link("Nutzungsbedingungen von TMDB", destination: TMDB.bedingungen).kennung("tmdb_bedingungen")
                #endif
                Text(verbatim: TMDB.hinweis)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

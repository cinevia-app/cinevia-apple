import FilmhortProtokoll
import Foundation
import SwiftUI

// Bildnachweis zum Poster (`Titel.bilder.poster_nachweis`, Server-Sitzung 60): Bilder aus Wikimedia Commons stehen
// meist unter einer freien Lizenz, die beim Zeigen Urheber und Lizenz verlangt. Der Server holt die Angaben beim
// Abgleich; die App zeigt sie nur an und fragt Commons oder Wikidata nie selbst. Die Seite des Bildes steht als Text da
// (kein Link: tvOS hat keinen Browser, und die App oeffnet keine Adressen, die ein Server nennt).

enum Bildnachweis {
    /// Eine Zeile: "Bild: Mara Beispiel · CC BY-SA 4.0 · Wikimedia Commons". Ohne Urheber und Lizenz (Commons war nicht
    /// erreichbar, Abgleich vor Stand 12) der Hinweis auf die Seite des Bildes, dort stehen alle Angaben.
    /// `hintergrund`: Nachweis des Querformat-Bildes (`hintergrund_nachweis`, Server-Sitzung 66), "Hintergrund: …".
    static func text(_ n: BildNachweis, hintergrund: Bool = false) -> String {
        switch n.quelle {
        case "umwandler":
            return hintergrund ? String(localized: "Hintergrund aus dem Film") : String(localized: "Bild aus dem Film")
        case "commons":
            let teile = [n.urheber, n.lizenz].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if teile.isEmpty {
                return hintergrund ? String(localized: "Hintergrund: Wikimedia Commons (Urheber und Lizenz auf der Seite des Bildes)")
                    : String(localized: "Bild: Wikimedia Commons (Urheber und Lizenz auf der Seite des Bildes)")
            }
            return hintergrund ? String(localized: "Hintergrund: \(teile.joined(separator: " · ")) · Wikimedia Commons")
                : String(localized: "Bild: \(teile.joined(separator: " · ")) · Wikimedia Commons")
        case "tmdb":
            // Nachweis, den TMDB verlangt, woertlich (Server ab Sitzung 65 nennt ihn als `nennung`)
            return (hintergrund ? String(localized: "Hintergrund: TMDB") : String(localized: "Bild: TMDB")) + " · "
                + (n.nennung?.nilWennLeer ?? TMDB.hinweis)
        default:
            return hintergrund ? String(localized: "Hintergrund: \(n.quelle)") : String(localized: "Bild: \(n.quelle)")
        }
    }

    /// Seite des Bildes als lesbarer Text ohne Schema: "commons.wikimedia.org/wiki/File:Dune (Logo).png". Nur https.
    static func seite(_ n: BildNachweis) -> String? {
        guard let s = n.seite, let u = URL(string: s), u.scheme == "https", let host = u.host(), !host.isEmpty else { return nil }
        return host + (u.path(percentEncoded: false))
    }

    /// Fuer ansicht_lesen: die Felder des Servers, wie sie kamen
    static func details(_ n: BildNachweis, herkunft: String?) -> String {
        let felder: [String?] = [
            herkunft.map { "herkunft \($0)" }, "quelle \(n.quelle)", n.urheber.map { "urheber \($0)" }, n.lizenz.map { "lizenz \($0)" },
            n.lizenzUrl.map { "lizenz_url \($0)" }, n.seite.map { "seite \($0)" }, n.nennung.map { "nennung \($0)" },
        ]
        return felder.compactMap { $0 }.joined(separator: " · ")
    }
}

/// Bildnachweis als kleine Zeilen unter dem Kopf der Detailseite (`bildnachweis`, der des Hintergrunds
/// `bildnachweis_hintergrund`) und in der Zuordnung beim Bild des Kandidaten (`bildnachweis_zuordnung`). Ein Element fuer
/// VoiceOver.
struct BildnachweisZeile: View {
    let nachweis: BildNachweis
    var kennung = "bildnachweis"
    /// Nachweis des Hintergrundbildes (`bildnachweis_hintergrund`)
    var hintergrund = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            // Urheberangaben von Commons koennen lang sein: hoechstens drei Zeilen, die Seite nennt alles
            // Eigene Kennungen: der Audit prueft die Zeilen einzeln (ueber dem Hintergrundbild meldet er sie wie `meta` als
            // abgeschnitten, obwohl sie ganz im Bild stehen; BarrierefreiheitTests.bekannt)
            Text(Bildnachweis.text(nachweis, hintergrund: hintergrund)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                .kennung(kennung + "_text")
            if let s = Bildnachweis.seite(nachweis) {
                Text(verbatim: s).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .kennung(kennung + "_seite")
            }
        }
        .font(.caption).foregroundStyle(.nebentext)
        .accessibilityElement(children: .combine)
        .kennung(kennung)
    }
}

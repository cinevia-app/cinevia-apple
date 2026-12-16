import FilmhortProtokoll
import FilmhortSteuerung
import Foundation

/// Texte des Servers in der Sprache der App (protokoll/meldungen.md): nach dem Meldungscode aus dem String Catalog
/// Meldungen.xcstrings (erzeugt von werkzeuge/meldungen.py), die Werte eingesetzt, Teilmeldungen (`name_code`,
/// `name_werte`) zuerst uebersetzt. Unbekannter Code oder keiner: der Text des Servers (deutsch).
/// Wie alle Texte der Oberflaeche auch in `ansicht_lesen` (details); Fehlermeldungen der Werkzeuge bleiben deutsch.
enum ServerMeldung {
    static let uebersetzer = MeldungsText { vorlage($0) }

    static func text(_ code: String?, _ werte: [String: JSONWert]?, sonst: String, vertrauen: Bool = false) -> String {
        uebersetzer.text(code, werte, sonst: sonst, vertrauen: vertrauen)
    }

    static func text(_ m: Meldung) -> String { uebersetzer.text(m) }

    /// Vorlage in der Sprache der App; nil, wenn der Katalog den Code nicht kennt
    static func vorlage(_ code: String) -> String? {
        let fehlt = "\u{0}"
        let t = Bundle.main.localizedString(forKey: code, value: fehlt, table: "Meldungen")
        return t == fehlt ? nil : t
    }
}

extension Grund {
    /// Grund des Aushandelns in der Sprache der App
    var anzeige: String { ServerMeldung.text(textCode, textWerte, sonst: text) }
}

extension PruefEintrag {
    var grundAnzeige: String { ServerMeldung.text(grundCode, grundWerte, sonst: grund, vertrauen: true) }
}

extension Beleg {
    /// Hinweis am Beleg (`hinweis_code`, seit Server-Sitzung 59) in der Sprache der App; nil ohne Hinweis.
    /// `laufzeit_andere_fassung` mit Wert `fassung` (Server-Sitzung 65: Fassungswort im Dateinamen, bis 25 % laenger):
    /// die Vorlage des Servers nennt das Wort nicht, die App haengt es an ("Längere Fassung: super duper cut").
    var hinweisAnzeige: String? {
        guard hinweis != nil || hinweisCode != nil else { return nil }
        var t = ServerMeldung.text(hinweisCode, hinweisWerte, sonst: hinweis ?? "", vertrauen: true)
        if case .text(let wort)? = hinweisWerte?["fassung"], !wort.isEmpty, !t.localizedCaseInsensitiveContains(wort) {
            t += (t.isEmpty ? "" : " ") + String(localized: "Längere Fassung: \(wort)")
        }
        return t.isEmpty ? nil : t
    }
}

extension GleicheFilme {
    var grundAnzeige: String { ServerMeldung.text(grundCode, grundWerte, sonst: grund, vertrauen: true) }
}

extension Fehler {
    /// Meldung des Servers; ohne feineren Code (detail_code == code) der Text des Servers
    var anzeige: String? { detail.map { ServerMeldung.text(detailCode, detailWerte, sonst: $0) } }
}

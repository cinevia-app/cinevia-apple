import FilmhortSteuerung
import Foundation

// Texte der Oberflaeche, die nicht direkt in einer Ansicht stehen: Fehlermeldungen nach Code, Rollen, Zustaende,
// Dauern und Sprachnamen. Alles ueber den String Catalog (Localizable.xcstrings, Basis Deutsch, dazu Englisch).
// Die Steuerung (REST/MCP, ansicht_lesen-Kennungen, Audit, Logs) bleibt sprachunabhaengig bzw. deutsch:
// Kennungen sind Bezeichner, Meldungen der Werkzeuge sind Teil der dokumentierten Schnittstelle.

/// Lesbare Meldung zu einem Fehler fuer die Oberflaeche.
enum Fehlertext {
    /// Bekannte Codes (App und Server, protokoll/openapi.yaml `Fehler.code`) in der Sprache der App, sonst die
    /// Meldung des Servers (der schreibt deutsch) bzw. die des Systems (`localizedDescription`, schon uebersetzt).
    static func anzeige(_ error: Error) -> String {
        guard let f = error as? SteuerFehler else { return error.localizedDescription }
        if let a = f.anzeige { return a }
        // Meldung des Servers mit Code (protokoll/meldungen.md): uebersetzt, mit allen Werten
        if let m = f.serverMeldung, ServerMeldung.vorlage(m.code) != nil {
            return ServerMeldung.text(m)
        }
        // Auf Deutsch ist die Meldung genauer (Gruende, Namen); sonst der uebersetzte Satz zum Code
        if deutsch { return f.meldung }
        return text(code: f.code) ?? f.meldung
    }

    /// Die App laeuft in der Basissprache (keine Uebersetzung gewaehlt)
    static var deutsch: Bool { (Bundle.main.preferredLocalizations.first ?? "de").hasPrefix("de") }

    static func text(code: String) -> String? {
        switch code {
        case "kein_server": String(localized: "Kein gekoppelter Server.")
        case "fingerabdruck": String(localized: "Der Server meldet einen anderen Schlüssel, als er benutzt.")
        case "nicht_angemeldet": String(localized: "Der Zugang ist beim Server nicht (mehr) gültig. Bitte neu koppeln.")
        case "recht_fehlt", "kein_zugriff": String(localized: "Dem Zugang fehlt das nötige Recht.")
        case "nicht_gefunden": String(localized: "Nicht gefunden.")
        case "titel_gesperrt": String(localized: "Der Titel ist gesperrt.")
        case "quelle_nicht_erreichbar": String(localized: "Die Quelle ist gerade nicht erreichbar.")
        case "datei_nicht_lesbar": String(localized: "Die Datei lässt sich nicht lesen.")
        case "format_nicht_verfuegbar": String(localized: "Auf diesem Gerät nicht abspielbar.")
        case "pairing_abgelaufen": String(localized: "Die Kopplungsanfrage ist abgelaufen. Bitte neu anfragen.")
        case "code_falsch": String(localized: "Der Code stimmt nicht.")
        case "pin_falsch": String(localized: "Die PIN stimmt nicht.")
        case "pin_gesperrt": String(localized: "Zu viele falsche PINs. Bitte etwas warten.")
        case "pin_noetig": String(localized: "Bitte zuerst eine PIN mit 4 bis 8 Ziffern festlegen.")
        case "altersfreigabe": String(localized: "Gesperrt durch die Altersfreigabe.")
        case "zu_viele_anfragen": String(localized: "Zu viele Anfragen. Bitte kurz warten.")
        case "scan_laeuft": String(localized: "Der Server durchsucht gerade die Quellen.")
        case "nicht_unterstuetzt": String(localized: "Das kann dieser Server nicht.")
        case "intern": String(localized: "Fehler im Server.")
        default: nil
        }
    }
}

extension GeraeteWeg.Status {
    /// Fuer die Einstellungen; `text` bleibt fuer Logs und die Steuerung.
    var anzeige: String {
        switch self {
        case .aus: String(localized: "aus")
        case .verbindet: String(localized: "verbindet")
        case .verbunden: String(localized: "verbunden")
        case .wartet(let s, let g): String(localized: "getrennt (\(g)), neuer Versuch in \(s) s")
        case .angehalten(let g): String(localized: "angehalten (\(g))")
        case .abgelehnt(let g): String(localized: "abgelehnt (\(g))")
        }
    }
}

extension Rolle {
    var anzeige: String {
        switch self {
        case .lesen: String(localized: "lesen", comment: "Rolle eines Zugangs zur Steuerung")
        case .steuern: String(localized: "steuern", comment: "Rolle eines Zugangs zur Steuerung")
        case .verwalten: String(localized: "verwalten", comment: "Rolle eines Zugangs zur Steuerung")
        }
    }
}

extension Zeit {
    /// Laufzeit oder Restzeit in Worten der Systemsprache: "1 Std., 58 Min." bzw. "1 hr, 58 min"
    static func dauer(_ s: Double) -> String {
        let t = max(0, Int(s.rounded()))
        let einheiten: Set<Duration.UnitsFormatStyle.Unit> = t >= 3600 ? [.hours, .minutes] : t >= 60 ? [.minutes] : [.seconds]
        return Duration.seconds(t).formatted(.units(allowed: einheiten, width: .abbreviated))
    }
}

enum Sprachname {
    /// "deu" -> "Deutsch (deu)" bzw. "German (deu)"; Namen kommen vom System (Locale), nicht aus einer Tabelle.
    static func text(_ code: String) -> String {
        let kurz = Sprache.kurz(code)
        guard let n = Locale.current.localizedString(forLanguageCode: kurz), !kurz.isEmpty else { return code }
        return "\(n.prefix(1).uppercased() + n.dropFirst()) (\(code))"
    }
}

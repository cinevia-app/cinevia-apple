import FilmhortMCP
import Foundation

/// Rate-Limit je Token und Werkzeugklasse (Eimer mit Marken): `suche` alle 150 ms, `zustand_lesen` einmal
/// je Sekunde, alles andere 20 je Sekunde. Ein kleiner Vorrat erlaubt kurze Stoesse (zwei Abfragen
/// hintereinander), danach gilt der Takt. Zu schnell: `HausCode.gedrosselt`, REST 429 mit Retry-After.
/// Der Server-Weg ist ausgenommen; ihn drosselt der Mediathek-Server selbst.
public final class Drossel: @unchecked Sendable {
    public struct Klasse: Sendable, Equatable {
        /// Abstand zwischen zwei Marken.
        public var abstand: TimeInterval
        /// Groesster Vorrat.
        public var vorrat: Double
    }

    public static let suche = Klasse(abstand: 0.150, vorrat: 2)
    public static let zustand = Klasse(abstand: 1, vorrat: 2)
    public static let sonst = Klasse(abstand: 0.050, vorrat: 20)
    public static let geteilt = Drossel()

    private let sperre = NSLock()
    private var eimer: [String: (marken: Double, stand: Date)] = [:]
    var jetzt: () -> Date = Date.init
    public var aktiv = true

    public init() {}

    public static func klasse(_ werkzeug: String) -> Klasse {
        switch werkzeug {
        case "suche": suche
        case "zustand_lesen": zustand
        default: sonst
        }
    }

    /// Nimmt eine Marke; ohne Marke die Wartezeit in Sekunden bis zur naechsten.
    public func nimm(zugang: String, werkzeug: String) -> TimeInterval? {
        guard aktiv else { return nil }
        let k = Self.klasse(werkzeug)
        let schluessel = zugang + "|" + (k == Self.sonst ? "*" : werkzeug)
        return sperre.withLock {
            let t = jetzt()
            var e = eimer[schluessel] ?? (k.vorrat, t)
            e.marken = min(k.vorrat, e.marken + t.timeIntervalSince(e.stand) / k.abstand)
            e.stand = t
            defer { eimer[schluessel] = e }
            if e.marken >= 1 {
                e.marken -= 1
                return nil
            }
            return (1 - e.marken) * k.abstand
        }
    }

    /// Wirft `HausCode.gedrosselt`, wenn der Aufrufer zu schnell ist.
    func pruefe(_ wer: Aufrufer, _ werkzeug: String) throws {
        guard wer.weg != "server", let warte = nimm(zugang: wer.zugang.id, werkzeug: werkzeug) else { return }
        let ms = Int((warte * 1000).rounded(.up))
        Audit.warnung("\(wer.weg) \(werkzeug) von \(wer.zugang.name) gedrosselt, \(ms) ms warten")
        throw RPCFehler(code: HausCode.gedrosselt, nachricht: "Zu viele Aufrufe von \(werkzeug), in \(ms) ms wieder",
                        daten: ["retry_after_ms": .ganz(ms)])
    }
}

/// Haeufige Bilder brauchen die Rolle `steuern` (Owner 24.11.2026): Einzelbilder bleiben bei `lesen`; holt ein Zugang
/// mit Rolle `lesen` ueber REST mehr als 1 Bild je Sekunde, gleitend ueber 10 s gezaehlt (also das elfte Bild in 10 s),
/// antwortet die App 429 `bild_zu_haeufig` mit Retry-After. Ein Live-Bild (Cockpit) ist damit nur mit `steuern` moeglich.
/// MCP ist unveraendert (dort gilt nur das allgemeine Rate-Limit).
public final class BildTakt: @unchecked Sendable {
    public static let geteilt = BildTakt()
    public static let fenster: TimeInterval = 10
    public static let hoechstens = 10

    private let sperre = NSLock()
    private var zeiten: [String: [Date]] = [:]
    var jetzt: () -> Date = Date.init

    public init() {}

    /// Zaehlt ein Bild fuer den Zugang; ohne Platz im Fenster die Wartezeit in Sekunden.
    public func nimm(zugang: String) -> TimeInterval? {
        sperre.withLock {
            let t = jetzt()
            var l = (zeiten[zugang] ?? []).filter { t.timeIntervalSince($0) < Self.fenster }
            defer { zeiten[zugang] = l }
            if l.count >= Self.hoechstens, let erste = l.first { return max(0.1, Self.fenster - t.timeIntervalSince(erste)) }
            l.append(t)
            return nil
        }
    }

    /// Vor `bildschirmfoto` und `ansicht_bild`: wirft 429 `bild_zu_haeufig` fuer Lese-Zugaenge ueber REST.
    public func pruefe() throws {
        guard let wer = Aufrufer.aktuell, wer.weg == "rest", wer.zugang.rolle < .steuern else { return }
        guard let warte = nimm(zugang: wer.zugang.id) else { return }
        let s = Int(warte.rounded(.up))
        Audit.warnung("rest Bild von \(wer.zugang.name) abgelehnt: mehr als \(Self.hoechstens) Bilder in \(Int(Self.fenster)) s mit Rolle lesen")
        throw SteuerFehler("bild_zu_haeufig", "Mehr als 1 Bild je Sekunde (\(Self.hoechstens) in \(Int(Self.fenster)) s) braucht die Rolle steuern; "
                           + "dieser Zugang hat lesen. In \(s) s wieder, oder seltener fragen.", status: 429, wartenS: s)
    }
}

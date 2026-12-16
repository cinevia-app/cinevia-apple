import Foundation

/// Der Server findet die Datei nicht mehr an ihrem Pfad, und das Einlesen nach einer Aenderung im Ordner steht noch aus:
/// `503 datei_in_bewegung` mit `Retry-After` (Sekunden) und `detail_werte.sekunden` (Auftrag Engine 26, Punkt 2; Server
/// ab 1f8de26, openapi `QuelleNichtErreichbar`). Vielleicht wurde sie nur verschoben oder umbenannt: nach der genannten
/// Zeit liefert dieselbe Kennung vom neuen Pfad weiter, oder es kommt `404` (endgueltig).
public struct DateiInBewegung: Error, Sendable, Equatable, CustomStringConvertible {
    public static let code = "datei_in_bewegung"

    /// Sekunden bis zum naechsten Versuch (`Retry-After`, sonst `detail_werte.sekunden`), begrenzt auf 1 … 120
    public var wiederholenNach: Double
    /// `detail_werte.datei_id`, wenn der Server sie nennt
    public var dateiID: String?

    public init(wiederholenNach: Double, dateiID: String? = nil) {
        self.wiederholenNach = wiederholenNach
        self.dateiID = dateiID
    }

    public var description: String { "HTTP 503 (\(Self.code)), neuer Versuch in \(Int(wiederholenNach.rounded())) s" }

    /// Ohne Angabe des Servers: 10 s (so lange nennt er waehrend eines Einlesens)
    public static let ohneAngabe = 10.0
    /// Grenzen einer Wartezeit: nie schneller als 1 s (keine Schleife), nie laenger als 2 min am Stueck (der Server nennt
    /// die Restruhe des Beobachters + 2 s, etwa 62 s)
    public static let grenzen: ClosedRange<Double> = 1...120

    /// Aus einer 503-Antwort (Problem+JSON mit `code` oder `detail_code`); nil, wenn es ein anderer Fehler ist
    public static func aus(status: Int, kopf: [AnyHashable: Any], daten: Data) -> DateiInBewegung? {
        guard status == 503, !daten.isEmpty, daten.count < 65536,
              let j = try? JSONSerialization.jsonObject(with: daten) as? [String: Any],
              j["detail_code"] as? String == code || j["code"] as? String == code else { return nil }
        let w = j["detail_werte"] as? [String: Any]
        let retry = kopf.first { ($0.key as? String)?.lowercased() == "retry-after" }
            .flatMap { Double("\($0.value)".trimmingCharacters(in: .whitespaces)) }
        let sek = retry ?? (w?["sekunden"] as? NSNumber)?.doubleValue ?? ohneAngabe
        return DateiInBewegung(wiederholenNach: min(grenzen.upperBound, max(grenzen.lowerBound, sek)),
                               dateiID: w?["datei_id"] as? String)
    }
}

/// Warten auf eine Datei in Bewegung: wer vom Server liest (Stream und Disc-Inhalt ueber `HTTPByteSource`, Untertitel,
/// in der App Kapitel und Untertitelliste), wartet bei `503 datei_in_bewegung` die genannte Zeit ab und fragt dasselbe
/// noch einmal, insgesamt hoechstens `frist` ab dem ersten 503. Der Feeder wartet solange, die Engine puffert und spielt
/// danach an derselben Stelle weiter (derselbe Range). Ein `404` nach dem Warten ist endgueltig (`Ausgang.weg`).
///
/// Der Stand ist geteilt (es spielt hoechstens eine Wiedergabe): fuer den Hinweis "Datei wird verschoben", Diagnose und
/// `verbindung_lesen` der App.
public final class DateiBewegung: @unchecked Sendable {
    public static let geteilt = DateiBewegung()

    public enum Ausgang: String, Sendable {
        /// Dieselbe Kennung liefert wieder
        case weiter
        /// `404` nach dem Warten: die Datei ist nicht mehr da
        case weg
        /// Nach `frist` noch immer 503, oder ein anderer Fehler
        case aufgegeben
    }

    public struct Stand: Sendable, Equatable {
        /// Gerade wartet mindestens ein Leser
        public var wartet = false
        /// Datei der laufenden bzw. letzten Bewegung (`dat-…`), soweit bekannt
        public var datei: String?
        /// Beginn der laufenden bzw. letzten Bewegung
        public var seit: Date?
        /// Wann der naechste Versuch faellt (der fruehste aller Wartenden)
        public var naechsterVersuch: Date?
        /// 503-Antworten in der laufenden bzw. letzten Bewegung
        public var antworten = 0
        /// Bewegungen seit dem Start je Ausgang
        public var weiter = 0
        public var weg = 0
        public var aufgegeben = 0
        public var letzterAusgang: Ausgang?
        public var letztesEnde: Date?
        /// Dauer der letzten beendeten Bewegung in Sekunden
        public var letzteDauer: Double?
        /// Wer gewartet hat (stream, inhalt, untertitel, kapitel …): Zahl der 503 je Weg seit dem Start
        public var wege: [String: Int] = [:]

        public init() {}
    }

    private let sperre = NSLock()
    private var stand = Stand()
    private var wartende = 0
    private var schlechtester: Ausgang?
    private var _frist: TimeInterval = 300
    private var beobachter: [UUID: @Sendable (Stand) -> Void] = [:]

    public init() {}

    /// Gesamtfrist ab dem ersten 503 eines Lesers (Sekunden). 5 Minuten: der Server nennt etwa 62 s (Ruhe des
    /// Beobachters) und danach 10 s je Versuch, solange das Einlesen laeuft; ein Einlesen eines grossen Ordners am Pi
    /// braucht Minuten. Tests stellen sie kuerzer.
    public var frist: TimeInterval {
        get { sperre.withLock { _frist } }
        set { sperre.withLock { _frist = newValue } }
    }

    /// Fuer Tests und `-bewegung-faktor`: Wartezeiten verkuerzen (1 = wie der Server sie nennt)
    public var faktor: Double {
        get { sperre.withLock { _faktor } }
        set { sperre.withLock { _faktor = newValue > 0 ? newValue : 1 } }
    }
    private var _faktor = 1.0

    public var aktuell: Stand { sperre.withLock { stand } }

    /// Meldet jede Aenderung des Stands (Beginn, jeder 503, Ende); der Aufruf kommt von beliebigen Threads
    @discardableResult
    public func beobachte(_ f: @escaping @Sendable (Stand) -> Void) -> UUID {
        let id = UUID()
        sperre.withLock { beobachter[id] = f }
        return id
    }

    public func vergiss(_ id: UUID) { sperre.withLock { beobachter[id] = nil } }

    /// Fuer Tests
    public func zuruecksetzen() {
        sperre.withLock { stand = Stand(); wartende = 0; schlechtester = nil }
    }

    /// Das Warten eines Lesers: beginnt mit seinem ersten 503, endet mit `ende`
    public final class Lauf: @unchecked Sendable {
        let bewegung: DateiBewegung
        let weg: String
        let beginn = Date()
        private var beendet = false
        private let sperre = NSLock()

        init(_ b: DateiBewegung, weg: String) { bewegung = b; self.weg = weg }

        /// Ein (weiterer) 503: Sekunden bis zum naechsten Versuch; nil, wenn die Frist um ist (dann aufgeben)
        public func naechster(_ b: DateiInBewegung, datei: String?) -> Double? {
            let rest = bewegung.frist - Date().timeIntervalSince(beginn)
            guard rest > 0 else { return nil }
            let warten = min(b.wiederholenNach * bewegung.faktor, rest)
            bewegung.antwort(weg: weg, datei: b.dateiID ?? datei, warten: warten)
            return warten
        }

        public func ende(_ a: Ausgang?) {
            let erstesMal: Bool = sperre.withLock { defer { beendet = true }; return !beendet }
            if erstesMal { bewegung.ende(a) }
        }
    }

    /// Ein Leser beginnt zu warten (sein erster 503)
    public func beginne(weg: String) -> Lauf {
        sperre.withLock {
            if wartende == 0 {
                stand.wartet = true
                stand.seit = Date()
                stand.antworten = 0
                stand.datei = nil
                schlechtester = nil
            }
            wartende += 1
        }
        return Lauf(self, weg: weg)
    }

    private func antwort(weg: String, datei: String?, warten: Double) {
        let (s, b): (Stand, [@Sendable (Stand) -> Void]) = sperre.withLock {
            stand.antworten += 1
            stand.wege[weg, default: 0] += 1
            if let datei { stand.datei = datei }
            let um = Date().addingTimeInterval(warten)
            if stand.naechsterVersuch.map({ $0 < Date() || um < $0 }) ?? true { stand.naechsterVersuch = um }
            return (stand, Array(beobachter.values))
        }
        print("[Engine] " + "BEWEGUNG \(weg) \(s.datei ?? "?"): Datei wird verschoben, Versuch in \(String(format: "%.0f", warten)) s")
        for f in b { f(s) }
    }

    /// Ende eines Laufs; nil: abgebrochen (Wiedergabe geschlossen, Spur abgewaehlt), zaehlt nicht
    private func ende(_ a: Ausgang?) {
        let fertig: (Stand, [@Sendable (Stand) -> Void])? = sperre.withLock {
            wartende = max(0, wartende - 1)
            if let a {
                // Der schlechteste Ausgang aller Leser gilt: weg vor aufgegeben vor weiter
                let rang: [Ausgang: Int] = [.weiter: 0, .aufgegeben: 1, .weg: 2]
                if schlechtester.map({ rang[a]! > rang[$0]! }) ?? true { schlechtester = a }
            }
            guard wartende == 0, stand.wartet else { return nil }
            stand.wartet = false
            stand.naechsterVersuch = nil
            stand.letztesEnde = Date()
            stand.letzteDauer = stand.seit.map { Date().timeIntervalSince($0) }
            stand.letzterAusgang = schlechtester
            switch schlechtester {
            case .weiter: stand.weiter += 1
            case .weg: stand.weg += 1
            case .aufgegeben: stand.aufgegeben += 1
            case nil: break
            }
            return (stand, Array(beobachter.values))
        }
        guard let (s, b) = fertig else { return }
        print("[Engine] " + "BEWEGUNG \(s.datei ?? "?") Ende nach \(String(format: "%.1f", s.letzteDauer ?? 0)) s: \(s.letzterAusgang?.rawValue ?? "abgebrochen")")
        for f in b { f(s) }
    }

    /// Fuehrt `arbeit` aus; wirft sie `DateiInBewegung`, wartet die genannte Zeit und versucht es erneut, bis zur Frist.
    /// Danach kommt der Fehler `aufgegeben` an. Jeder andere Fehler nach einem Warten beendet die Bewegung: `404`/`410`
    /// als `weg` (`nichtGefunden`), sonst als `aufgegeben`.
    public func warte<T>(weg: String, datei: String? = nil, nichtGefunden: (Error) -> Bool = DateiBewegung.nichtGefunden,
                         aufgegeben: (DateiInBewegung) -> Error = { $0 },
                         _ arbeit: () async throws -> T) async throws -> T {
        var lauf: Lauf?
        while true {
            do {
                let r = try await arbeit()
                lauf?.ende(.weiter)
                return r
            } catch let b as DateiInBewegung {
                if lauf == nil { lauf = beginne(weg: weg) }
                guard let warten = lauf!.naechster(b, datei: datei) else {
                    lauf!.ende(.aufgegeben)
                    throw aufgegeben(b)
                }
                do {
                    try await Task.sleep(for: .seconds(warten))
                } catch {
                    lauf!.ende(nil)
                    throw error
                }
            } catch {
                if let lauf {
                    let abbruch = error is CancellationError || (error as? URLError)?.code == .cancelled
                    lauf.ende(abbruch ? nil : nichtGefunden(error) ? .weg : .aufgegeben)
                }
                throw error
            }
        }
    }

    /// `404`/`410` aus `HTTPByteSource` und den Untertitel-Holern (`URLError` mit `status`)
    public static func nichtGefunden(_ fehler: Error) -> Bool {
        if case let ByteSourceError.http(status, _, _) = fehler { return status == 404 || status == 410 }
        if let u = fehler as? URLError, let s = u.userInfo["status"] as? Int { return s == 404 || s == 410 }
        return false
    }

    /// `dat-…` aus `/api/v1/dateien/<id>/…`
    public static func dateiID(_ url: URL) -> String? {
        let t = url.pathComponents
        guard let i = t.firstIndex(of: "dateien"), i + 1 < t.count else { return nil }
        return t[i + 1]
    }

    /// Weg aus der Adresse: stream, inhalt, untertitel, kapitel
    public static func weg(_ url: URL) -> String {
        let t = url.pathComponents
        guard let i = t.firstIndex(of: "dateien"), i + 2 < t.count else { return "datei" }
        return t[i + 2]
    }
}

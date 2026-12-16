import Foundation

/// Neu verbinden der Wiedergabe, wenn der Server weg ist (Auftrag Engine 12, Punkt 1): `HTTPByteSource` fragt einen
/// Bereich, dessen Verbindung scheiterte (abgelehnt, Zeitueberschreitung, abgerissen, 502/503/504), nach 1, 2, 4, 8,
/// 16 s erneut an, insgesamt hoechstens `frist` (60 s) ab dem ersten Fehler. Der Feeder wartet solange; die Engine
/// puffert und spielt danach an derselben Stelle weiter (derselbe Range). Erst nach der Frist kommt der Fehler bei der
/// Engine an (`failed`), die App bietet dann "Erneut versuchen".
///
/// Der Stand ist geteilt (es spielt hoechstens eine Wiedergabe), fuer Diagnose und `verbindung_lesen` der App.
public final class NetzWiederverbindung: @unchecked Sendable {
    public static let geteilt = NetzWiederverbindung()

    public struct Stand: Sendable, Equatable {
        /// Gerade wird neu verbunden
        public var verbindet: Bool
        /// Versuche in der laufenden bzw. letzten Unterbrechung
        public var versuche: Int
        /// Unterbrechungen, nach denen es weiterging, und solche, die nach der Frist aufgegeben wurden (seit dem Start)
        public var wiederverbunden: Int
        public var aufgegeben: Int
        public var letzterFehler: String?
        /// Beginn der laufenden bzw. letzten Unterbrechung
        public var seit: Date?
        /// Dauer der letzten beendeten Unterbrechung in Sekunden
        public var letzteDauer: Double?
    }

    private let sperre = NSLock()
    private var stand = Stand(verbindet: false, versuche: 0, wiederverbunden: 0, aufgegeben: 0)
    private var _frist: TimeInterval = 60
    private var _abstaende: [TimeInterval] = [1, 2, 4, 8, 16]

    public init() {}

    /// Gesamtfrist ab dem ersten Fehler (Sekunden); Tests stellen sie kuerzer
    public var frist: TimeInterval {
        get { sperre.withLock { _frist } }
        set { sperre.withLock { _frist = newValue } }
    }

    /// Abstaende zwischen den Versuchen; der letzte gilt fuer alle weiteren
    public var abstaende: [TimeInterval] {
        get { sperre.withLock { _abstaende } }
        set { sperre.withLock { _abstaende = newValue.isEmpty ? [1] : newValue } }
    }

    /// Zeitgrenze einer Anfrage beim Neuverbinden: ein schweigender Rechner soll die Frist nicht mit einem Versuch
    /// aufbrauchen
    public var anfrageFrist: TimeInterval { 10 }

    public var aktuell: Stand { sperre.withLock { stand } }

    func abstand(_ versuch: Int) -> TimeInterval {
        let a = abstaende
        return a[min(versuch, a.count - 1)]
    }

    func versuch(_ url: URL, _ fehler: Error, nummer: Int, warten: TimeInterval) {
        let text = Self.text(fehler)
        sperre.withLock {
            if !stand.verbindet { stand.verbindet = true; stand.seit = Date(); stand.versuche = 0 }
            stand.versuche += 1
            stand.letzterFehler = text
        }
        print("[Engine] " + "NETZ \(url.lastPathComponent): \(text), Versuch \(nummer) in \(String(format: "%.0f", warten)) s")
    }

    func wiederverbunden(_ url: URL) {
        let dauer: Double? = sperre.withLock {
            guard stand.verbindet else { return nil }
            stand.verbindet = false
            stand.wiederverbunden += 1
            let d = stand.seit.map { Date().timeIntervalSince($0) }
            stand.letzteDauer = d
            return d
        }
        if let dauer { print("[Engine] " + "NETZ wieder verbunden nach \(String(format: "%.1f", dauer)) s") }
    }

    func aufgegeben(_ url: URL, _ fehler: Error) {
        sperre.withLock {
            guard stand.verbindet else { return }
            stand.verbindet = false
            stand.aufgegeben += 1
            stand.letzteDauer = stand.seit.map { Date().timeIntervalSince($0) }
        }
        print("[Engine] " + "NETZ aufgegeben nach \(String(format: "%.0f", frist)) s: \(Self.text(fehler))")
    }

    /// Fuer Tests
    public func zuruecksetzen() {
        sperre.withLock { stand = Stand(verbindet: false, versuche: 0, wiederverbunden: 0, aufgegeben: 0) }
    }

    /// Lohnt ein neuer Versuch? Verbindungsfehler (ausser Abbruch) und 502/503/504; nicht 404 (`datei_fehlt`), 401, 403
    public static func voruebergehend(_ fehler: Error) -> Bool {
        if fehler is CancellationError { return false }
        if let u = fehler as? URLError {
            switch u.code {
            case .cancelled, .badURL, .unsupportedURL, .userAuthenticationRequired, .userCancelledAuthentication,
                 .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
                 .serverCertificateHasUnknownRoot, .clientCertificateRejected, .clientCertificateRequired:
                return false
            default:
                return true
            }
        }
        if case let ByteSourceError.http(status, _, _) = fehler { return [502, 503, 504].contains(status) }
        return false
    }

    public static func text(_ fehler: Error) -> String {
        if let u = fehler as? URLError { return "URLError \(u.code.rawValue)" }
        return "\(fehler)"
    }
}

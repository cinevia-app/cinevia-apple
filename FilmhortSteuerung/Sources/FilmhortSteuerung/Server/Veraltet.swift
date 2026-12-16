import Foundation

/// `Deprecation`-Kopf des Servers (RFC 9745, Protokoll 1.0.0-rc.1, konformitaet.md G2a): der Server meldet damit, dass
/// eine Anfrage einen alten Namen benutzt hat (etwa `umwandlungen_je_tag` statt `umwandlung_je_tag`). Die App zaehlt
/// ihn je Methode und Pfad; die Diagnose (verbindung_lesen, Diagnose-Anhang) nennt die Zahl. Im Normalfall bleibt sie 0,
/// weil die App die neuen Namen schickt.
public final class VeraltetZaehler: @unchecked Sendable {
    public static let geteilt = VeraltetZaehler()

    public struct Eintrag: Sendable, Equatable {
        public var anzahl: Int
        /// Wert des Kopfs (etwa `@1762732800` oder `true`)
        public var kopf: String
        /// `Link` mit `rel="deprecation"` bzw. `Sunset`, wenn der Server einen schickt
        public var hinweis: String?
        public var zuletzt: Date
    }

    private let sperre = NSLock()
    private var eintraege: [String: Eintrag] = [:]

    public func melde(_ methode: String, _ pfad: String, kopf: String, hinweis: String?) {
        // Pfad ohne IDs zusammenfassen, damit /titel/tit-1 und /titel/tit-2 eine Zeile sind
        let schluessel = methode + " " + pfad.split(separator: "/").map { $0.contains("-") && $0.contains(where: \.isNumber) ? "{id}" : String($0) }
            .joined(separator: "/")
        sperre.withLock {
            var e = eintraege[schluessel] ?? Eintrag(anzahl: 0, kopf: kopf, hinweis: hinweis, zuletzt: Date())
            e.anzahl += 1
            e.kopf = kopf
            e.hinweis = hinweis ?? e.hinweis
            e.zuletzt = Date()
            eintraege[schluessel] = e
        }
    }

    public var stand: [String: Eintrag] { sperre.withLock { eintraege } }
    public var summe: Int { sperre.withLock { eintraege.values.reduce(0) { $0 + $1.anzahl } } }

    public func zuruecksetzen() { sperre.withLock { eintraege = [:] } }
}

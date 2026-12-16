import Foundation
import os

/// Audit: Werkzeug-Aufrufe, Anmeldefehler (401), Kopplungen und Dienststart im Unified Log
/// (Subsystem = Bundle-ID, Kategorie `steuerung`) und in einem Ringpuffer fuer `protokoll_lesen`.
///
///     log stream --predicate 'category == "steuerung"' --level info
public enum Audit {
    public struct Zeile: Codable, Sendable, Equatable {
        public var zeit: String
        /// info, warnung, fehler
        public var stufe: String
        public var text: String
    }

    static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "steuerung", category: "steuerung")
    private static let puffer = Ringpuffer(groesse: 500)

    public static func info(_ text: String) {
        // notice statt info: info haelt das Unified Log nur im Speicher, das Audit soll auf die Platte.
        logger.notice("\(text, privacy: .public)")
        puffer.an(Zeile(zeit: Zeit.text(Date()), stufe: "info", text: text))
    }

    public static func warnung(_ text: String) {
        logger.warning("\(text, privacy: .public)")
        puffer.an(Zeile(zeit: Zeit.text(Date()), stufe: "warnung", text: text))
    }

    public static func fehler(_ text: String) {
        logger.error("\(text, privacy: .public)")
        puffer.an(Zeile(zeit: Zeit.text(Date()), stufe: "fehler", text: text))
    }

    /// Meldungen der App (nicht nur der Steuerung) in denselben Puffer, ohne Unified Log.
    public static func app(_ text: String, stufe: String = "info") {
        puffer.an(Zeile(zeit: Zeit.text(Date()), stufe: stufe, text: text))
    }

    /// Neueste zuletzt.
    public static func letzte(_ n: Int, filter: String? = nil) -> [Zeile] {
        let alle = puffer.alle()
        let gefiltert = filter.map { f in alle.filter { $0.text.localizedCaseInsensitiveContains(f) } } ?? alle
        return Array(gefiltert.suffix(max(0, n)))
    }
}

final class Ringpuffer: @unchecked Sendable {
    private let sperre = NSLock()
    private var zeilen: [Audit.Zeile] = []
    private let groesse: Int

    init(groesse: Int) { self.groesse = groesse }

    func an(_ z: Audit.Zeile) {
        sperre.withLock {
            zeilen.append(z)
            if zeilen.count > groesse { zeilen.removeFirst(zeilen.count - groesse) }
        }
    }

    func alle() -> [Audit.Zeile] { sperre.withLock { zeilen } }
}

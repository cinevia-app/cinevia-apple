import CineviaEngine
import FilmhortProtokoll
import FilmhortSteuerung
import Foundation

/// Last des Servers waehrend einer Wiedergabe vom Server (`GET /server` `last`, Server-Sitzung 17). Steht er unter Last
/// (Befund 09.11.2026: Load 15, iowait bis 95 %, Sicherung auf demselben RAID), liest die Engine weiter voraus und puffert
/// mehr vor (`PlaybackEngine.serverLast`, `Pufferung.netzUnterLast`). HUD und `diagnose_lesen` zeigen die Werte.
///
/// Abfrage alle 30 s, solange etwas vom Server spielt; `/server` zaehlt zur Anfragegrenze, 2 je Minute sind nichts.
@MainActor @Observable
final class ServerLastWaechter {
    static let geteilt = ServerLastWaechter()

    private(set) var last: Last?
    private(set) var abgefragt: Date?
    /// Unter Last (nach `bewerte`); faellt erst nach zwei ruhigen Abfragen zurueck, damit es nicht flattert
    private(set) var hoch = false
    private(set) var grund: String?
    private(set) var abfragen = 0
    private(set) var fehler: String?
    @ObservationIgnored private var ruhigInFolge = 0
    @ObservationIgnored private var aufgabe: Task<Void, Never>?
    nonisolated static let abstand: Duration = .seconds(30)

    /// Grenzen: iowait ab 40 %, Last je Kern ab 2, Katalogabfrage ab 3 s. Unbekannte Felder zaehlen nicht.
    nonisolated static func bewerte(_ l: Last) -> String? {
        if let io = l.iowaitProzent, io >= 40 { return String(format: "iowait %.0f %%", io) }
        if let la = l.loadavg?.first, let k = l.kerne, k > 0, la / Double(k) >= 2 {
            return String(format: "Load %.1f bei %d Kernen", la, k)
        }
        if let ms = l.katalogMs, ms >= 3000 { return "Katalog \(ms) ms" }
        return nil
    }

    func beobachten(server: ServerVerbindung?, engine: PlaybackEngine) {
        aufgabe?.cancel()
        guard let server, !Ruckelprotokoll.aus("serverlast") else { return }
        aufgabe = Task { [weak self] in
            while !Task.isCancelled {
                await self?.abfragen(server, engine)
                try? await Task.sleep(for: Self.abstand)
            }
        }
    }

    func beenden(engine: PlaybackEngine) {
        aufgabe?.cancel()
        aufgabe = nil
        hoch = false
        grund = nil
        ruhigInFolge = 0
        engine.serverLast = false
    }

    private func abfragen(_ server: ServerVerbindung, _ engine: PlaybackEngine) async {
        guard let client = server.client else { return }
        Ruckelprotokoll.geteilt.arbeit("server_last")
        do {
            let a = try await client.json(ServerAuskunft.self, "GET", "/server")
            abfragen += 1
            abgefragt = Date()
            fehler = nil
            last = a.last
            guard let l = a.last else { return } // aelterer Server ohne `last`
            if let g = Self.bewerte(l) {
                hoch = true
                grund = g
                ruhigInFolge = 0
            } else if hoch {
                ruhigInFolge += 1
                if ruhigInFolge >= 2 { hoch = false; grund = nil; ruhigInFolge = 0 }
            }
            engine.serverLast = hoch
        } catch {
            fehler = (error as? SteuerFehler)?.code ?? "\(error)"
        }
    }

    /// Fuer HUD und `diagnose_lesen`
    func json() -> JSONWert {
        var o: [String: JSONWert] = ["abfragen": .ganz(abfragen), "hoch": .bool(hoch)]
        if let l = last {
            if let la = l.loadavg { o["loadavg"] = .liste(la.map { .zahl($0) }) }
            if let k = l.kerne { o["kerne"] = .ganz(k) }
            if let io = l.iowaitProzent { o["iowait_prozent"] = .zahl(io) }
            if let ms = l.katalogMs { o["katalog_ms"] = .ganz(ms) }
            if let s = l.streamLaeuft { o["stream_laeuft"] = .bool(s) }
        }
        if let grund { o["grund"] = .text(grund) }
        if let fehler { o["fehler"] = .text(fehler) }
        if let abgefragt { o["vor_s"] = .ganz(Int(Date().timeIntervalSince(abgefragt))) }
        return .objekt(o)
    }

    /// "Load 1,2/4 · iowait 3 % · Katalog 40 ms" oder nil ohne Werte
    var hudZeile: String? {
        guard let l = last else { return fehler.map { "Server: \($0)" } }
        var t: [String] = []
        if let la = l.loadavg?.first { t.append("Load " + String(format: "%.1f", la).replacingOccurrences(of: ".", with: ",") + (l.kerne.map { "/\($0)" } ?? "")) }
        if let io = l.iowaitProzent { t.append(String(format: "iowait %.0f %%", io)) }
        if let ms = l.katalogMs { t.append("Katalog \(ms) ms") }
        if hoch { t.append("UNTER LAST") }
        return t.isEmpty ? nil : t.joined(separator: " · ")
    }
}

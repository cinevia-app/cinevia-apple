import CineviaEngine
import FilmhortProtokoll
import FilmhortSteuerung
import Foundation

/// Ton- und Untertitelversatz je Fassung, lokal in UserDefaults (`app.versatz`). Schluessel: `datei:<datei_id>` fuer
/// Fassungen vom Server, `url:<adresse>` fuer Dateien und Adressen. Spaeter am Server (Wunsch an die Server-Sitzung,
/// docs/offen.md); bis dahin gilt er nur auf diesem Geraet.
@MainActor
final class VersatzLager {
    struct Wert: Codable, Equatable, Sendable {
        /// Millisekunden, positiv = spaeter, 10-ms-Raster, ±5000
        var tonMs: Int = 0
        var untertitelMs: Int = 0
        var istNull: Bool { tonMs == 0 && untertitelMs == 0 }
    }

    static let schluessel = "app.versatz"
    /// Hoechstens so viele Fassungen; die zuletzt geaenderten bleiben
    static let grenze = 500
    private let defaults: UserDefaults
    private var werte: [String: Wert] = [:]
    private var reihenfolge: [String] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let d = defaults.data(forKey: Self.schluessel), let l = try? JSONDecoder().decode([Eintrag].self, from: d) {
            for e in l { werte[e.fassung] = e.wert; reihenfolge.append(e.fassung) }
        }
        Self.geteilt = self
    }

    private struct Eintrag: Codable { var fassung: String; var wert: Wert }

    /// Schluessel einer Fassung: vom Server `datei:<server_id>/<datei_id>` (Datei-IDs kollidieren zwischen Servern), sonst
    /// `url:<adresse>`; ohne bekannten Server (Testbetrieb ohne Kennung) `datei:<datei_id>` wie vor der Serverwahl
    static func fassung(datei: String?, url: URL?, server: String? = ServerSchluessel.aktiv) -> String? {
        if let datei, !datei.isEmpty { return server.map { "datei:\($0)/\(datei)" } ?? "datei:\(datei)" }
        return url.map { "url:\($0.absoluteString)" }
    }

    /// Altbestand (vor der Serverwahl, `datei:<id>` ohne Server) dem Server zuordnen, der damals eingetragen war
    static func altbestand(server: String, defaults: UserDefaults = .standard) {
        umschreiben(defaults) { f in f.hasPrefix("datei:") && !f.dropFirst(6).contains("/") ? "datei:\(server)/" + f.dropFirst(6) : f }
    }

    /// Server entfernt: seine Werte weg
    static func vergessen(server: String, defaults: UserDefaults = .standard) {
        umschreiben(defaults) { f in f.hasPrefix("datei:\(server)/") ? nil : f }
    }

    private static func umschreiben(_ defaults: UserDefaults, _ neu: (String) -> String?) {
        guard let d = defaults.data(forKey: schluessel), let l = try? JSONDecoder().decode([Eintrag].self, from: d) else { return }
        let n = l.compactMap { e in neu(e.fassung).map { Eintrag(fassung: $0, wert: e.wert) } }
        guard n.map(\.fassung) != l.map(\.fassung) else { return }
        defaults.set(try? JSONEncoder().encode(n), forKey: schluessel)
        geteilt?.neuLaden()
    }

    /// Das Lager der Sitzung (laedt nach einem Umschreiben neu)
    static weak var geteilt: VersatzLager?

    private func neuLaden() {
        werte = [:]
        reihenfolge = []
        if let d = defaults.data(forKey: Self.schluessel), let l = try? JSONDecoder().decode([Eintrag].self, from: d) {
            for e in l { werte[e.fassung] = e.wert; reihenfolge.append(e.fassung) }
        }
    }

    func wert(_ fassung: String?) -> Wert { fassung.flatMap { werte[$0] } ?? Wert() }
    func gespeichert(_ fassung: String?) -> Bool { fassung.map { werte[$0] != nil } ?? false }

    func setze(_ w: Wert, fuer fassung: String) {
        reihenfolge.removeAll { $0 == fassung }
        if w.istNull {
            werte[fassung] = nil
        } else {
            werte[fassung] = w
            reihenfolge.append(fassung)
            while reihenfolge.count > Self.grenze { werte[reihenfolge.removeFirst()] = nil }
        }
        let l = reihenfolge.compactMap { f in werte[f].map { Eintrag(fassung: f, wert: $0) } }
        defaults.set(try? JSONEncoder().encode(l), forKey: Self.schluessel)
    }

    /// Millisekunden aus Sekunden der Engine und zurueck (10-ms-Raster)
    static func ms(_ s: Double) -> Int { Int((PlaybackEngine.normalizedOffset(s) * 1000).rounded()) }
    static func sekunden(_ ms: Int) -> Double { PlaybackEngine.normalizedOffset(Double(ms) / 1000) }
}

extension Sitzung {
    /// Versatz der laufenden Fassung setzen: Engine sofort (Ton setzt an der Stelle neu auf), gemerkt je Fassung,
    /// bei Fassungen vom Server dort auch (eine halbe Sekunde nach der letzten Aenderung, damit Regler nicht fluten).
    func setzeVersatz(tonMs: Int? = nil, untertitelMs: Int? = nil, engine: PlaybackEngine) {
        if let t = tonMs { engine.setAudioOffset(VersatzLager.sekunden(t)) }
        if let u = untertitelMs { engine.setSubtitleOffset(VersatzLager.sekunden(u)) }
        guard let f = fassung else { return }
        let w = VersatzLager.Wert(tonMs: VersatzLager.ms(engine.audioOffset), untertitelMs: VersatzLager.ms(engine.subtitleOffset))
        versatz.setze(w, fuer: f)
        if let d = versatzDatei, let s = versatzServer {
            versatzSenden?.cancel()
            versatzSenden = Task {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                versatzAmServer = await s.versatzSchreiben(datei: d, w) ? true : (s.versatzAmServer == false ? false : versatzAmServer)
            }
        }
    }

    /// Beim Start einer Fassung vom Server: Wert des Servers vor dem lokalen. Hat der Server keinen, der lokale aber
    /// einen, geht der lokale hinauf (er stammt von diesem Geraet vor der Serverunterstuetzung).
    /// `vorab`: dieselbe Anfrage, schon beim Oeffnen gestartet (laeuft parallel zum Vorrat der Engine)
    func versatzAbgleichen(datei: String, engine: PlaybackEngine, vorab: Task<VersatzLager.Wert??, Never>? = nil) async {
        guard let s = versatzServer, let f = fassung else { return }
        // nil: alter Server (dann false: nur lokal) oder Fehler (unbekannt)
        let gelesen = if let vorab { await vorab.value } else { await s.versatzLesen(datei: datei) }
        guard let antwort = gelesen else { versatzAmServer = s.versatzAmServer == false ? false : nil; return }
        if let w = antwort {
            versatzAmServer = true
            let lokal = versatz.wert(f)
            if w != lokal { versatz.setze(w, fuer: f) }
            engine.setAudioOffset(VersatzLager.sekunden(w.tonMs))
            engine.setSubtitleOffset(VersatzLager.sekunden(w.untertitelMs))
            Startargumente.log("VERSATZ \(datei) vom Server ton \(w.tonMs) untertitel \(w.untertitelMs)")
        } else {
            let lokal = versatz.wert(f)
            versatzAmServer = lokal.istNull ? true : await s.versatzSchreiben(datei: datei, lokal)
        }
    }
}

extension VersatzStand {
    /// "+120 ms", "-1,25 s" … fuer Texte der Steuerung (deutsch, wie die Knopftexte in ansicht_lesen)
    static func ms(_ v: Int) -> String { v == 0 ? "0 ms" : "\(v > 0 ? "+" : "")\(v) ms" }
    static func anzeige(ton: Int, untertitel: Int) -> String {
        [ton != 0 ? "Ton \(ms(ton))" : nil, untertitel != 0 ? "Untertitel \(ms(untertitel))" : nil].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Versatz je Fassung am Server (`GET`/`PUT /dateien/{datei_id}/versatz`, gilt fuer alle Geraete wie der Fortschritt).
@MainActor
protocol VersatzAmServer: AnyObject {
    /// Gespeicherter Wert; `.some(nil)`: Server kennt den Versatz, nie gesetzt; nil: kein Server, alter Server (404) oder Fehler
    func versatzLesen(datei: String) async -> VersatzLager.Wert??
    func versatzSchreiben(datei: String, _ w: VersatzLager.Wert) async -> Bool
    /// nil: noch nicht gefragt; false: der Server kennt die Route nicht
    var versatzAmServer: Bool? { get }
}

extension ServerVerbindung: VersatzAmServer {
    func versatzLesen(datei: String) async -> VersatzLager.Wert?? {
        guard gekoppelt, let c = client, let a = eingetragen?.adresse else { return nil }
        if versatzGeprueft != a { versatzGeprueft = a; versatzAmServer = nil }
        guard versatzAmServer != false else { return nil }
        do {
            let v = try await c.json(Versatz.self, "GET", "/dateien/\(datei)/versatz")
            versatzAmServer = true
            return .some(v.geaendertAm == nil ? nil : VersatzLager.Wert(tonMs: v.tonMs, untertitelMs: v.untertitelMs))
        } catch let f as SteuerFehler where f.status == 404 {
            // Route unbekannt (Server vor 968fa43): lokal weiter, nicht mehr fragen. Datei unbekannt: nur diese
            if f.serverMeldung?.code == "pfad_unbekannt" || f.serverMeldung == nil && f.meldung.contains("Pfad") { versatzAmServer = false }
            Startargumente.log("VERSATZ \(datei) Server 404 (\(f.serverMeldung?.code ?? f.meldung))")
            return nil
        } catch {
            Startargumente.log("VERSATZ \(datei) Server Fehler \(error)")
            return nil
        }
    }

    func versatzSchreiben(datei: String, _ w: VersatzLager.Wert) async -> Bool {
        guard gekoppelt, let c = client, versatzAmServer != false else { return false }
        do {
            let v = try await c.json(Versatz.self, "PUT", "/dateien/\(datei)/versatz",
                                     koerper: VersatzMeldung(tonMs: w.tonMs, untertitelMs: w.untertitelMs))
            versatzAmServer = true
            Startargumente.log("VERSATZ \(datei) am Server ton \(v.tonMs) untertitel \(v.untertitelMs)")
            return true
        } catch let f as SteuerFehler where f.status == 404 {
            if f.serverMeldung?.code == "pfad_unbekannt" || f.serverMeldung == nil && f.meldung.contains("Pfad") { versatzAmServer = false }
            return false
        } catch {
            Startargumente.log("VERSATZ \(datei) schreiben Fehler \(error)")
            return false
        }
    }
}

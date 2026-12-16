import CineviaEngine
import FilmhortProtokoll
import FilmhortSteuerung
import Foundation
import SwiftUI

// Server weg und wieder da (Auftrag Engine 12, Punkt 1). Startet der gekoppelte Server neu (der Owner spielt etwa einmal
// je Stunde ein) oder ist er nicht erreichbar, bleibt die Mediathek aus dem letzten Stand bedienbar: Kacheln aus dem
// Katalog auf der Platte, Detailseiten, Weiterschauen und Merkliste aus `AntwortPlatte`. Eine stille Leiste sagt
// "Server nicht erreichbar, versuche es wieder". Der Waechter probt den Server mit `GET /gesundheit` (ohne Token; aeltere
// Server ohne den Endpunkt mit `GET /server`) im Abstand 2, 4, 8, 16, 32, 60 s (dann alle 60 s); alle anderen Anfragen weist `ServerErreichbarkeit` solange ohne Netz ab. Kommt die Probe
// durch, laedt die App Katalog, Weiterschauen, Merkliste und die offene Detailseite neu und meldet den Fortschritt nach,
// der waehrend des Ausfalls liegen blieb. Die Wiedergabe verbindet sich selbst neu (HTTPByteSource, bis 60 s).

/// Zustand der Verbindung zum gekoppelten Server
@Observable @MainActor
final class VerbindungsWaechter {
    enum Zustand: String {
        /// Antworten kommen (oder noch nichts erlebt)
        case verbunden
        /// Verbindung gescheitert, Proben laufen
        case getrennt
        /// Eine Probe laeuft gerade
        case pruefe
    }

    private(set) var zustand: Zustand = .verbunden
    private(set) var letzterFehler: String?
    /// Seit wann getrennt
    private(set) var seit: Date?
    /// Wann die naechste Probe faellt
    private(set) var naechsterVersuch: Date?
    /// Proben seit der Trennung
    private(set) var versuche = 0
    /// Wie oft der Server seit dem Start weg war und wiederkam
    private(set) var unterbrechungen = 0
    private(set) var rueckkehr: Date?
    /// Dauer der letzten Unterbrechung in Sekunden
    private(set) var letzteDauer: Double?

    /// Abstaende der Proben in Sekunden: 2, 4, 8, 16, 32, 60, dann 60
    nonisolated static let abstaende: [Double] = [2, 4, 8, 16, 32, 60]

    /// Womit geprobt wird (Auftrag Engine 13, Punkt 2): `GET /gesundheit` ohne Token (leicht fuer den Pi: kein Katalog, keine
    /// Last-Messung), wenn der Server es kann; sonst `GET /server`
    enum Probenweg: String, Sendable {
        /// noch unbekannt: zuerst /gesundheit, bei 404 einmalig zurueck auf /server
        case unbekannt
        case gesundheit
        case server

        var pfad: String { self == .server ? "/server" : "/gesundheit" }
    }

    /// Probenweg je Server (Schluessel): aus `GET /server` (filmhort-server ab 0.2.0) oder aus der ersten Probe (404 -> /server)
    private(set) static var probenwege: [String: Probenweg] = [:]
    /// Der Waechter der App (HUD)
    static weak var geteilt: VerbindungsWaechter?

    /// Faehigkeit aus der Selbstauskunft: der Server dieses Projekts hat /gesundheit ab 0.2.0
    static func merkeFaehigkeit(_ a: ServerAuskunft, schluessel: String) {
        guard probenwege[schluessel] != .server || a.software?.name == "filmhort-server" else { return }
        if a.erweiterungen.contains(where: { $0.rawValue == "gesundheit" }) {
            // Server ab 7b67be9 (und jeder, der den Namen fuehrt): GET /gesundheit genannt
            probenwege[schluessel] = .gesundheit
        } else if a.software?.name == "filmhort-server", let v = a.software?.version, v.compare("0.2.0", options: .numeric) != .orderedAscending {
            probenwege[schluessel] = .gesundheit
        } else if ([a.protokollVersion] + a.protokollVersionen).contains(where: kenntGesundheit) {
            // Protokoll ab 1.0.0-rc.1 (auch der Beispielserver ab Submodul fe2d144)
            probenwege[schluessel] = .gesundheit
        }
    }

    /// Protokollversion mit `GET /gesundheit`: 1.0.0-rc.* und jede Version ab 1.0.0 ohne Vorabkennung
    static func kenntGesundheit(_ v: String) -> Bool {
        let teile = v.split(separator: "-", maxSplits: 1).map(String.init)
        guard let kern = teile.first, kern.compare("1.0.0", options: .numeric) != .orderedAscending else { return false }
        if kern.compare("1.0.0", options: .numeric) == .orderedDescending { return true }
        return teile.count == 1 || teile[1].hasPrefix("rc")
    }

    /// Probenweg des eingetragenen Servers (HUD, verbindung_lesen)
    var probenweg: Probenweg { server?.schluessel.flatMap { Self.probenwege[$0] } ?? .unbekannt }
    /// Proben seit dem Start je Weg (verbindung_lesen)
    private(set) var probenJeWeg: [String: Int] = [:]

    /// Eine Probe ohne Token mit dem Weg des Servers; 404 auf /gesundheit zaehlt als Antwort, danach probt er /server.
    /// Liefert den benutzten Pfad; wirft bei Verbindungsfehlern (die meldet ServerErreichbarkeit).
    @discardableResult
    func probe(_ e: ServerVerbindung.Eingetragen, frist: Double = 5) async throws -> String {
        let c = MediathekClient(adresse: e.adresse, fingerabdruck: e.fingerabdruck, pruefung: true)
        let weg = Self.probenwege[e.schluessel] ?? .unbekannt
        if weg != .server {
            do {
                _ = try await c.sende("GET", "/gesundheit", frist: frist)
                Self.probenwege[e.schluessel] = .gesundheit
                probenJeWeg["/gesundheit", default: 0] += 1
                return "/gesundheit"
            } catch let f as SteuerFehler where f.status == 404 {
                // Der Server hat geantwortet (also erreichbar); kennt den Endpunkt nur nicht: ab jetzt /server. Keine
                // zweite Anfrage hinterher, die Antwort zaehlt schon als Rueckkehr (ServerErreichbarkeit)
                Self.probenwege[e.schluessel] = .server
                probenJeWeg["/gesundheit", default: 0] += 1
                Startargumente.log("VERBINDUNG \(e.name) kennt /gesundheit nicht, probe ab jetzt mit /server")
                return "/gesundheit"
            }
        }
        _ = try await c.sende("GET", "/server", frist: frist)
        probenJeWeg["/server", default: 0] += 1
        return "/server"
    }

    /// Was nach der Rueckkehr geschieht (Oberflaeche: neu laden, Fortschritt nachmelden)
    @ObservationIgnored var beiRueckkehr: [@MainActor () async -> Void] = []
    @ObservationIgnored private var server: ServerVerbindung?
    @ObservationIgnored private var probe: Task<Void, Never>?
    @ObservationIgnored private var beobachter: UUID?
    /// Fuer Tests (Startargument `-verbindung-abstand <s>`): Abstaende verkuerzen
    @ObservationIgnored var abstandFaktor: Double = 1

    var getrennt: Bool { zustand != .verbunden }

    func starte(_ server: ServerVerbindung) {
        self.server = server
        Self.geteilt = self
        guard beobachter == nil else { return }
        beobachter = ServerErreichbarkeit.geteilt.beobachte { adresse, stand in
            Task { @MainActor [weak self] in self?.wechsel(adresse, stand) }
        }
    }

    private func wechsel(_ adresse: String, _ stand: ServerErreichbarkeit.Stand) {
        guard let eigen = server?.eingetragen?.adresse, adresse == eigen else { return }
        if stand.getrennt {
            guard zustand == .verbunden else { letzterFehler = stand.fehler; return }
            zustand = .getrennt
            letzterFehler = stand.fehler
            seit = stand.seit
            versuche = 0
            Startargumente.log("VERBINDUNG getrennt: \(stand.fehler ?? "-")")
            plane()
        } else if zustand != .verbunden {
            zurueck()
        }
    }

    /// Anderer Server eingetragen (Serverwahl): Stand des neuen uebernehmen, ohne die Rueckkehr-Aufgaben (die Mediathek
    /// laedt `Oberflaeche.serverGewechselt` selbst)
    func serverGewechselt() {
        probe?.cancel()
        probe = nil
        versuche = 0
        naechsterVersuch = nil
        guard let a = server?.eingetragen?.adresse, let s = ServerErreichbarkeit.geteilt.stand(a), s.getrennt else {
            zustand = .verbunden
            seit = nil
            letzterFehler = nil
            return
        }
        zustand = .getrennt
        seit = s.seit
        letzterFehler = s.fehler
        plane()
    }

    /// Naechste Probe nach dem Abstand fuer `versuche`
    private func plane() {
        probe?.cancel()
        let i = min(versuche, Self.abstaende.count - 1)
        let s = Self.abstaende[i] * abstandFaktor
        naechsterVersuch = Date().addingTimeInterval(s)
        probe = Task { [weak self] in
            try? await Task.sleep(for: .seconds(s))
            guard !Task.isCancelled else { return }
            await self?.pruefen()
        }
    }

    /// Sofort proben (Steuerung, "Erneut versuchen" der Wiedergabe); sonst nach Plan. Verbunden: eine Probe, die bei
    /// einem Verbindungsfehler die Trennung meldet (ServerErreichbarkeit), wie jede andere Anfrage.
    func jetztVersuchen() async {
        if zustand == .verbunden {
            guard let e = server?.eingetragen else { return }
            _ = try? await probe(e)
            return
        }
        guard zustand == .getrennt else { return }
        probe?.cancel()
        await pruefen()
    }

    private func pruefen() async {
        guard let e = server?.eingetragen, zustand != .verbunden else { return }
        zustand = .pruefe
        versuche += 1
        naechsterVersuch = nil
        do {
            try await probe(e)
            // Die Antwort meldet `ServerErreichbarkeit` als verbunden; der Beobachter ruft `zurueck` (hier gleich, falls
            // der Beobachter noch nicht dran war)
            if zustand != .verbunden { zurueck() }
        } catch {
            guard zustand == .pruefe else { return }
            zustand = .getrennt
            letzterFehler = ServerErreichbarkeit.geteilt.stand(e.adresse)?.fehler ?? (error as? SteuerFehler)?.meldung
            Startargumente.log("VERBINDUNG Probe \(versuche) gescheitert: \(letzterFehler ?? "-")")
            plane()
        }
    }

    private func zurueck() {
        probe?.cancel()
        probe = nil
        let dauer = seit.map { Date().timeIntervalSince($0) }
        zustand = .verbunden
        naechsterVersuch = nil
        unterbrechungen += 1
        rueckkehr = Date()
        letzteDauer = dauer
        Startargumente.log("VERBINDUNG wieder da nach \(versuche) Proben, \(Int(dauer ?? 0)) s")
        seit = nil
        let aufgaben = beiRueckkehr
        Task { @MainActor in for a in aufgaben { await a() } }
    }

    /// Fuer die Steuerung (`verbindung_lesen`)
    func json(wiedergabe: NetzWiederverbindung.Stand?) -> JSONWert {
        var o: [String: JSONWert] = [
            "zustand": .text(zustand.rawValue),
            "versuche": .ganz(versuche),
            "unterbrechungen": .ganz(unterbrechungen),
            "abstaende": .liste(Self.abstaende.map { .zahl($0 * abstandFaktor) }),
            "server": server?.eingetragen.map { .text($0.adresse) } ?? .null,
            "probe": .text(probenweg == .server ? "/server" : "/gesundheit"),
            "probenweg": .text(probenweg.rawValue),
            "proben_je_weg": .objekt(probenJeWeg.mapValues { .ganz($0) }),
        ]
        o["letzter_fehler"] = letzterFehler.map(JSONWert.text) ?? .null
        o["seit"] = seit.map { .text(VerbindungsWaechter.iso($0)) } ?? .null
        o["naechster_versuch"] = naechsterVersuch.map { .text(VerbindungsWaechter.iso($0)) } ?? .null
        o["naechster_versuch_in"] = naechsterVersuch.map { .zahl(max(0, ($0.timeIntervalSinceNow * 10).rounded() / 10)) } ?? .null
        o["rueckkehr"] = rueckkehr.map { .text(VerbindungsWaechter.iso($0)) } ?? .null
        o["letzte_dauer"] = letzteDauer.map { .zahl(($0 * 10).rounded() / 10) } ?? .null
        if let a = server?.eingetragen?.adresse, let s = ServerErreichbarkeit.geteilt.stand(a) {
            o["abgewiesen"] = .ganz(s.abgewiesen)
        }
        // Deprecation-Kopf des Servers je Methode und Pfad (alte Namen; die App schickt die neuen)
        let veraltet = VeraltetZaehler.geteilt.stand
        o["deprecation"] = .objekt(veraltet.mapValues { e in
            var x: [String: JSONWert] = ["anzahl": .ganz(e.anzahl), "kopf": .text(e.kopf), "zuletzt": .text(VerbindungsWaechter.iso(e.zuletzt))]
            if let h = e.hinweis { x["hinweis"] = .text(h) }
            return .objekt(x)
        })
        if let w = wiedergabe {
            o["wiedergabe"] = ["verbindet": .bool(w.verbindet), "versuche": .ganz(w.versuche),
                               "wiederverbunden": .ganz(w.wiederverbunden), "aufgegeben": .ganz(w.aufgegeben),
                               "letzter_fehler": w.letzterFehler.map(JSONWert.text) ?? .null,
                               "seit": w.seit.map { .text(VerbindungsWaechter.iso($0)) } ?? .null]
        }
        // Datei in Bewegung (503 datei_in_bewegung, Bewegung.swift)
        o["bewegung"] = BewegungsAnzeige.json(DateiBewegung.geteilt.aktuell)
        return .objekt(o)
    }

    nonisolated static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: d)
    }

    /// Text der stillen Leiste. Fehlt die Freigabe fuer das lokale Netz (Befund iPad 7: frisch installiert stand "keine
    /// Verbindung zum Internet"), sagt sie, wo man sie gibt.
    var leistenText: String {
        if letzterFehler?.hasPrefix(ServerErreichbarkeit.lokalesNetzText) == true {
            #if os(iOS)
            return String(localized: "Kein Zugang zum Heimnetz: WLAN an? Sonst unter Einstellungen › Datenschutz & Sicherheit › Lokales Netzwerk \(Produkt.name) erlauben.")
            #elseif os(macOS)
            return String(localized: "Kein Zugang zum Heimnetz: Netzwerk an? Sonst unter Systemeinstellungen › Datenschutz & Sicherheit › Lokales Netzwerk \(Produkt.name) erlauben.")
            #endif
        }
        return String(localized: "Server nicht erreichbar, versuche es wieder")
    }
}

/// Einzelne Antworten des Servers auf der Platte (Caches/Katalog/antworten/<server>/<name>.json): Detailseiten, Stand je
/// Titel, Weiterschauen und Merkliste. Gelesen wird nur, wenn der Server nicht antwortet; geschrieben nach jeder Antwort.
struct AntwortPlatte {
    let ordner: URL

    init(server: String) {
        let basis = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let s = server.map { $0.isLetter || $0.isNumber ? $0 : "_" }
        ordner = basis.appending(path: "Katalog").appending(path: "antworten").appending(path: String(s))
    }

    /// Fuer den gekoppelten Server (mit Profil, wie der Katalog)
    @MainActor
    static func fuer(_ server: ServerVerbindung, profil: String? = nil) -> AntwortPlatte? {
        guard let a = server.schluessel else { return nil }
        return AntwortPlatte(server: a + (profil.map { "#" + $0 } ?? ""))
    }

    private func datei(_ name: String) -> URL {
        ordner.appending(path: String(name.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }) + ".json")
    }

    func lesen<T: Decodable>(_ typ: T.Type, _ name: String) -> T? {
        guard let d = try? Data(contentsOf: datei(name)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }

    func schreiben<T: Encodable>(_ wert: T, _ name: String) {
        let ziel = datei(name), ordner = ordner
        guard let d = try? JSONEncoder().encode(wert) else { return }
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
            try? d.write(to: ziel, options: .atomic)
        }
    }

    func loeschen() {
        try? FileManager.default.removeItem(at: ordner)
    }
}

extension SteuerFehler {
    /// Verbindung zum Server gescheitert (nicht: Server hat geantwortet, etwa 404 oder 409)
    var istVerbindungsfehler: Bool { code == "server_nicht_erreichbar" }
}

/// "Erneut versuchen" nach einer abgebrochenen Wiedergabe vom Server: erst den Server proben (die Leiste der Mediathek
/// und gesperrte Anfragen), dann denselben Titel an der letzten Stelle oeffnen.
@MainActor
enum WiedergabeErneut {
    /// Netz bzw. Server weg (die Engine hat aufgegeben): ein Satz statt der technischen Meldung
    static func text(_ fehler: String) -> String? {
        // Nach 5 min noch immer 503 datei_in_bewegung: kein Netzfehler, der Server sucht die Datei noch
        if fehler.contains(DateiInBewegung.code) { return String(localized: "Die Datei wird am Server noch verschoben.") }
        let netz = fehler.contains("URLError") || fehler.contains("NSURLErrorDomain") || fehler.contains("HTTP 502")
            || fehler.contains("HTTP 503") || fehler.contains("HTTP 504")
        return netz ? String(localized: "Die Verbindung zum Server ist abgebrochen.") : nil
    }

    static func versuchen(server: ServerVerbindung, sitzung: Sitzung, engine: PlaybackEngine, einstellungen: AppEinstellungen,
                          verbindung: VerbindungsWaechter) {
        guard let t = sitzung.titelID else { return }
        let d = sitzung.dateiID, ab = engine.currentTime
        Task { @MainActor in
            await verbindung.jetztVersuchen()
            Startargumente.log("WIEDERGABE erneut: \(t) ab \(Zeit.text(ab))")
            do {
                try await MediathekAbspielen.spiele(titel: t, datei: d, ab: ab > 1 ? ab : nil, server: server, sitzung: sitzung,
                                                    engine: engine, einstellungen: einstellungen)
            } catch {
                Startargumente.log("WIEDERGABE erneut gescheitert: \(error)")
            }
        }
    }
}

/// Stille Leiste ueber der Mediathek, solange der Server nicht erreichbar ist: nicht fokussierbar, nichts zu tun
struct VerbindungsLeiste: View {
    let waechter: VerbindungsWaechter

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "wifi.exclamationmark").accessibilityHidden(true)
            Text(waechter.leistenText)
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .padding(.top, 8)
        .accessibilityElement(children: .combine)
        .kennung("verbindung-leiste")
        .allowsHitTesting(false)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

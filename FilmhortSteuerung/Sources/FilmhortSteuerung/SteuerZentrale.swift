import FilmhortProtokoll
import Foundation
import Observation
#if os(macOS)
import SystemConfiguration
#endif

/// Bindeglied zwischen Dienst und Oberflaeche ("API & MCP"): an/aus, LAN, Port, Zugaenge, offene PIN,
/// Zertifikat. Haelt die Einstellungen der Steuerung (UserDefaults) und baut den Dienst bei Aenderungen neu.
@MainActor @Observable
public final class SteuerZentrale {
    public struct Grundlage: Sendable {
        public var dienstName: String
        public var produktName: String
        public var version: String
        public var bonjourTyp: String
        /// Praefix der Schluesselbund-Eintraege, z. B. die Bundle-ID.
        public var schluesselbund: String
        public var geraetName: String
        /// macos, ios, tvos
        public var plattform: String

        public init(dienstName: String, produktName: String, version: String, bonjourTyp: String, schluesselbund: String,
                    geraetName: String, plattform: String) {
            self.dienstName = dienstName
            self.produktName = produktName
            self.version = version
            self.bonjourTyp = bonjourTyp
            self.schluesselbund = schluesselbund
            self.geraetName = geraetName
            self.plattform = plattform
        }
    }

    public private(set) var zustand = DienstZustand()
    public private(set) var offeneKopplung: Kopplung.Offen?
    public private(set) var zugaenge: [Zugang] = []
    public private(set) var fingerabdruck: String?
    /// Nur Debug-Startargumente: nichts im Schluesselbund, Einstellungen nicht gespeichert.
    public private(set) var testbetrieb = false

    public var aktiv: Bool {
        didSet { if aktiv != oldValue, !stumm { merke(); Task { await neuStarten() } } }
    }
    /// LAN mit TLS und Bonjour. Auf macOS Vorgabe aus, auf iOS/tvOS an (dort gibt es von aussen kein Loopback).
    public var lan: Bool {
        didSet { if lan != oldValue, !stumm { merke(); Task { await neuStarten() } } }
    }
    public var port: UInt16 {
        didSet { if port != oldValue, !stumm { merke(); Task { await neuStarten() } } }
    }

    public let grundlage: Grundlage
    public let geraetID: String
    /// Seiten fuer `/cockpit/` (siehe `SteuerKonfiguration.seiten`); vor dem Start setzen. Vorgabe: keine.
    @ObservationIgnored public var seiten: [String: SteuerSeite] = [:]
    @ObservationIgnored public private(set) var zugangsliste: Zugangsliste
    @ObservationIgnored public private(set) var kopplung: Kopplung
    @ObservationIgnored private var tls: TLSIdentitaet
    @ObservationIgnored private var dienst: SteuerDienst?
    @ObservationIgnored private let app: any AppSteuerung
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var stumm = false

    public init(grundlage: Grundlage, app: any AppSteuerung, defaults: UserDefaults = .standard) {
        self.grundlage = grundlage
        self.app = app
        self.defaults = defaults
        if let id = defaults.string(forKey: "steuerung.geraet_id") {
            geraetID = id
        } else {
            geraetID = "app-" + Zufall.hex(4)
            defaults.set(geraetID, forKey: "steuerung.geraet_id")
        }
        aktiv = defaults.bool(forKey: "steuerung.aktiv")
        lan = defaults.object(forKey: "steuerung.lan") as? Bool ?? (grundlage.plattform != "macos")
        port = UInt16(exactly: defaults.integer(forKey: "steuerung.port")).flatMap { $0 == 0 ? nil : $0 } ?? SteuerKonfiguration.standardLoopbackPort
        let z = Zugangsliste(ablage: SchluesselbundAblage(dienst: grundlage.schluesselbund + ".steuerung", konto: "zugaenge"))
        zugangsliste = z
        kopplung = Kopplung(zugaenge: z)
        tls = TLSIdentitaet(ablage: SchluesselbundAblage(dienst: grundlage.schluesselbund + ".steuerung", konto: "tls"),
                            organisation: grundlage.produktName)
        verdrahte()
    }

    /// Debug-Startargumente: Dienst an auf `port` (HTTP 127.0.0.1, HTTPS auf port+1 mit `lan`), Token mit
    /// Rolle verwalten nur im Speicher. Zugaenge und Zertifikat liegen dann nur im Speicher.
    public func testbetrieb(port: UInt16, token: String?, lan: Bool) async {
        testbetrieb = true
        let z = Zugangsliste(ablage: SpeicherAblage())
        zugangsliste = z
        kopplung = Kopplung(zugaenge: z)
        tls = TLSIdentitaet(ablage: SpeicherAblage(), organisation: grundlage.produktName)
        verdrahte()
        if let token { _ = try? z.neu(name: "Startargument", rolle: .verwalten, gueltigFuer: nil, herkunft: "start", token: token) }
        zugaenge = z.alle
        stumm = true
        self.port = port
        self.lan = lan
        self.aktiv = true
        stumm = false
        await neuStarten()
    }

    private func verdrahte() {
        zugangsliste.geaendert = { [weak self] in Task { @MainActor in self?.zugaenge = self?.zugangsliste.alle ?? [] } }
        kopplung.geaendert = { [weak self] o in Task { @MainActor in self?.offeneKopplung = o } }
        zugaenge = zugangsliste.alle
    }

    private func merke() {
        guard !testbetrieb else { return }
        defaults.set(aktiv, forKey: "steuerung.aktiv")
        defaults.set(lan, forKey: "steuerung.lan")
        defaults.set(Int(port), forKey: "steuerung.port")
    }

    /// Startet den Dienst nach den Einstellungen (oder stoppt ihn). Nach dem Aufwachen der App erneut rufen.
    public func neuStarten() async {
        let vorher = kette
        let t = Task { @MainActor in
            await vorher?.value
            await starteIntern()
        }
        kette = t
        await t.value
    }

    @ObservationIgnored private var kette: Task<Void, Never>?

    /// Nach dem Aufwachen (scenePhase active): neu starten, wenn der Dienst laufen soll, aber nicht laeuft.
    /// Wartet erst einen laufenden Start ab, damit nicht doppelt gestartet wird. Der neue Listener
    /// kuendigt sich bei Bonjour neu an.
    public func aufwachen() async {
        await kette?.value
        angehalten = nil
        // Wartet der Start gerade auf einen belegten Port, nicht neu beginnen (sonst zweite Warnung, Frist von vorn)
        if aktiv, !zustand.laeuft, portWarten == nil { await neuStarten() }
    }

    /// Hintergrund (iOS/tvOS): Listener sauber schliessen, Bonjour-Eintrag zurueckziehen, offene Kopplung
    /// verwerfen. Die Einstellung `aktiv` bleibt; `aufwachen()` startet wieder.
    public func anhalten(_ grund: String) async {
        await kette?.value
        portWarten?.cancel()
        portWarten = nil
        guard dienst != nil else { return }
        dienst?.zustandGeaendert = nil
        dienst?.stoppe()
        dienst = nil
        kopplung.abbrechen()
        zustand = DienstZustand()
        angehalten = grund
        Audit.info("Steuerung angehalten: \(grund)")
    }

    /// Warum der Dienst gerade nicht laeuft, obwohl er an ist (etwa "Hintergrund").
    public private(set) var angehalten: String?

    /// Der Katalog ueber der App; derselbe fuer den Dienst und den Server-Weg.
    public func katalog() -> SteuerKatalog {
        SteuerKatalog.app(app, zugaenge: zugangsliste, kopplung: kopplung, auskunft: { [weak self] in
            await self?.auskunft ?? DienstAuskunft(version: "", mcp: [], api: [], fingerabdruck: nil, lan: false, bonjour: nil)
        }, steuerEinstellungen: { [weak self] in
            await self?.steuerEinstellungen() ?? []
        })
    }

    private func starteIntern() async {
        portWarten?.cancel()
        portWarten = nil
        // Der alte Dienst meldet sein Stoppen nicht mehr: die Meldung kaeme nach dem Start des neuen an.
        dienst?.zustandGeaendert = nil
        dienst?.stoppe()
        dienst = nil
        guard aktiv else {
            zustand = DienstZustand()
            return
        }
        var geladen: TLSIdentitaet.Geladen?
        if lan {
            do {
                let n = Self.zertifikatNamen(grundlage.geraetName)
                geladen = try tls.ladeOderErzeuge(dnsNamen: n.dns, ipAdressen: n.ip)
                fingerabdruck = geladen?.info.fingerabdruck
            } catch {
                var z = DienstZustand()
                z.fehler = "\(error)"
                zustand = z
                Audit.fehler("LAN nicht moeglich: \(error)")
            }
        }
        var k = SteuerKonfiguration(dienstName: grundlage.dienstName, produktName: grundlage.produktName, version: grundlage.version,
                                    bonjourTyp: grundlage.bonjourTyp, geraetName: grundlage.geraetName, loopbackPort: port,
                                    lanPort: geladen == nil ? nil : (port == 0 ? 0 : port &+ 1))
        k.seiten = seiten
        let liste = zugangsliste
        let kopplung = self.kopplung
        let katalog = katalog()
        let d = SteuerDienst(konfiguration: k, katalog: katalog, zugaenge: liste, kopplung: kopplung, tls: geladen, geraetID: geraetID)
        d.zustandGeaendert = { [weak self, weak d] z in
            Task { @MainActor in
                guard let self, let d, self.dienst === d else { return }
                self.zustand = z
            }
        }
        dienst = d
        do {
            try await d.starte()
            zustand = d.zustand
        } catch {
            var z = DienstZustand()
            z.fehler = "\(error)"
            zustand = z
            if (error as? SteuerFehler)?.code == "port_belegt", port != 0 {
                // Haelt eine andere Instanz den Port (alte Instanz noch im Abbau, Mac-App mit demselben Port, zweiter
                // Simulator), nicht aufgeben: im Hintergrund jede Sekunde neu versuchen, bis 10 s (docs/offen.md 1v (6))
                let p = port
                let wer = await Self.inhaber(port: p, eigeneID: geraetID)
                Audit.warnung("Steuerung: Port \(p) belegt von \(wer); neuer Versuch jede Sekunde, bis 10 s")
                z.fehler = "Port \(p) belegt von \(wer); neuer Versuch jede Sekunde, bis 10 s"
                zustand = z
                portWarten = Task { [weak self] in await self?.warteAufPort(d, port: p) }
            }
        }
    }

    /// Wiederholt den Start des Dienstes `d`, solange der Port belegt ist (jede Sekunde, bis 10 s). Laeuft nur, solange
    /// `d` der Dienst der Zentrale ist; ein Neustart (Einstellung, Hintergrund) bricht ab.
    @ObservationIgnored private var portWarten: Task<Void, Never>?

    private func warteAufPort(_ d: SteuerDienst, port p: UInt16) async {
        let beginn = Date()
        var letzter: Error?
        for _ in 0..<10 {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, dienst === d else { return }
            do {
                try await d.starte()
                guard dienst === d else { d.stoppe(); return }
                zustand = d.zustand
                Audit.info("Steuerung: Port \(p) nach \(String(format: "%.1f", Date().timeIntervalSince(beginn))) s frei geworden, Steuerung laeuft")
                portWarten = nil
                return
            } catch {
                letzter = error
                guard (error as? SteuerFehler)?.code == "port_belegt" else { break }
            }
        }
        guard !Task.isCancelled, dienst === d else { return }
        let wer = await Self.inhaber(port: p, eigeneID: geraetID)
        let text = (letzter as? SteuerFehler)?.code == "port_belegt"
            ? "Port \(p) nach 10 s noch belegt von \(wer); Steuerung laeuft nicht (Port in den Einstellungen aendern oder die andere Instanz beenden)"
            : "Steuerung startet nicht: \(letzter.map { "\($0)" } ?? "?")"
        Audit.fehler("Steuerung: " + text)
        var z = DienstZustand()
        z.fehler = text
        zustand = z
        portWarten = nil
    }

    /// Wer haelt den Loopback-Port? Fragt dort `GET /api/v1/gesundheit` (ohne Anmeldung): eine Steuerung dieser Art nennt
    /// Version und Geraete-ID; dieselbe ID heisst eine fruehere Instanz dieser App (noch im Abbau), eine andere etwa die
    /// Mac-App oder ein anderer Simulator auf demselben Mac.
    nonisolated static func inhaber(port: UInt16, eigeneID: String) async -> String {
        guard let url = URL(string: "http://127.0.0.1:\(port)/api/v1/gesundheit") else { return "?" }
        var r = URLRequest(url: url, timeoutInterval: 1)
        r.cachePolicy = .reloadIgnoringLocalCacheData
        let sitzung = URLSession(configuration: .ephemeral)
        defer { sitzung.finishTasksAndInvalidate() }
        guard let (daten, antwort) = try? await sitzung.data(for: r) else { return "unbekannt (keine Antwort auf /api/v1/gesundheit)" }
        let status = (antwort as? HTTPURLResponse)?.statusCode ?? 0
        guard let j = try? JSONSerialization.jsonObject(with: daten) as? [String: Any], let id = j["geraet_id"] as? String else {
            return "einem anderen Dienst (HTTP \(status) auf /api/v1/gesundheit)"
        }
        let version = j["version"] as? String ?? "?"
        return id == eigeneID
            ? "einer frueheren Instanz dieser App (geraet_id \(id), Version \(version))"
            : "einer anderen Steuerung (geraet_id \(id), Version \(version); etwa die Mac-App oder ein anderer Simulator)"
    }

    public func stoppe() {
        portWarten?.cancel()
        portWarten = nil
        dienst?.zustandGeaendert = nil
        dienst?.stoppe()
        dienst = nil
        zustand = DienstZustand()
    }

    // MARK: Zugaenge

    /// Neuer Zugang aus der App; das Token gibt es nur hier, einmal.
    public func erzeugeToken(name: String, rolle: Rolle, tage: Int?) throws -> String {
        let (_, token) = try zugangsliste.neu(name: name, rolle: rolle, gueltigFuer: tage.map { TimeInterval($0) * 86_400 },
                                              herkunft: testbetrieb ? "start" : "app")
        zugaenge = zugangsliste.alle
        return token
    }

    public func widerrufe(_ id: String) {
        _ = try? zugangsliste.widerrufe(id)
        zugaenge = zugangsliste.alle
    }

    public func setzeRolle(_ id: String, _ rolle: Rolle) {
        try? zugangsliste.setzeRolle(id, rolle)
        zugaenge = zugangsliste.alle
    }

    public func nutzung(_ id: String) -> Nutzung? { zugangsliste.nutzung(id) }

    public func kopplungAbbrechen() { kopplung.abbrechen() }

    public func zertifikatErneuern() async {
        let n = Self.zertifikatNamen(grundlage.geraetName)
        _ = try? tls.erneuere(dnsNamen: n.dns, ipAdressen: n.ip)
        await neuStarten()
    }

    // MARK: Anzeige

    public var mcpAdressen: [String] {
        var l: [String] = []
        if let p = zustand.loopbackPort { l.append("http://127.0.0.1:\(p)/mcp") }
        if let p = zustand.lanPort { l += zustand.lanAdressen.map { "https://\($0):\(p)/mcp" } }
        return l
    }

    var auskunft: DienstAuskunft {
        DienstAuskunft(version: grundlage.version, mcp: mcpAdressen, api: mcpAdressen.map { $0.replacingOccurrences(of: "/mcp", with: "/api/v1") },
                       fingerabdruck: zustand.lanPort == nil ? nil : fingerabdruck.map(SelbstSigniertesZertifikat.mitDoppelpunkten), lan: zustand.lanPort != nil,
                       bonjour: zustand.lanPort == nil ? nil : grundlage.bonjourTyp)
    }

    /// Befehl zum Kopieren. Fuer das LAN braucht Claude Code dem Zertifikat zu vertrauen
    /// (NODE_EXTRA_CA_CERTS mit dem PEM aus `zertifikatPEM`).
    public func claudeBefehl(token: String, lanAdresse: String? = nil) -> String {
        let url = lanAdresse ?? mcpAdressen.first ?? "http://127.0.0.1:\(port)/mcp"
        return "claude mcp add --transport http \(grundlage.dienstName) \(url) --header \"Authorization: Bearer \(token)\""
    }

    /// Befehle fuer Claude Code, je Adresse einer: Loopback (nur auf diesem Geraet, auf dem Mac zuerst)
    /// und HTTPS je LAN-Adresse, dort mit der Zeile fuer das selbst signierte Zertifikat.
    public func claudeBefehle(token: String) -> [String] {
        var adressen = mcpAdressen.isEmpty ? ["http://127.0.0.1:\(port)/mcp"] : mcpAdressen
        #if !os(macOS)
        adressen.sort { $0.hasPrefix("https") && !$1.hasPrefix("https") }
        #endif
        return adressen.map { url in
            let b = "claude mcp add --transport http \(grundlage.dienstName) \(url) --header \"Authorization: Bearer \(token)\""
            return url.hasPrefix("https") ? b + "\nNODE_EXTRA_CA_CERTS=$HOME/\(grundlage.dienstName).pem claude" : b
        }
    }

    /// Hinweis zum Zertifikat fuer die HTTPS-Befehle.
    public var claudeHinweis: String? {
        guard zustand.lanPort != nil, let f = fingerabdruckAnzeige else { return nil }
        return "HTTPS: Das Zertifikat ist selbst signiert. Es unter Zertifikat als \(grundlage.dienstName).pem sichern und "
            + "den Fingerabdruck vergleichen (SHA-256 \(f), auch unter /api/v1/gesundheit). Ohne die Datei meldet "
            + "Claude Code DEPTH_ZERO_SELF_SIGNED_CERT."
    }

    public var zertifikatPEM: String? { tls.info?.pem }
    public var fingerabdruckAnzeige: String? { tls.info?.fingerabdruckAnzeige }

    /// Inhalt fuer den QR-Code auf tvOS: URL mit Fingerabdruck.
    public var kopplungsURL: String? {
        guard let p = zustand.lanPort, let ip = zustand.lanAdressen.first else { return nil }
        return "https://\(ip):\(p)/api/v1/pairing#fp=\(fingerabdruck ?? "")"
    }

    public func steuerEinstellungen() -> [Einstellung] {
        [Einstellung(name: "steuerung.aktiv", wert: .bool(aktiv), typ: "boolean", beschreibung: "Dienst an", aenderbar: false),
         Einstellung(name: "steuerung.lan", wert: .bool(lan), typ: "boolean", beschreibung: "HTTPS im LAN mit Bonjour", aenderbar: false),
         Einstellung(name: "steuerung.port", wert: .ganz(Int(port)), typ: "integer",
                     beschreibung: "HTTP auf 127.0.0.1; HTTPS im LAN auf port+1", aenderbar: false)]
    }

    static func zertifikatNamen(_ geraetName: String) -> (dns: [String], ip: [String]) {
        var dns: [String] = []
        // Nicht ProcessInfo.hostName: das loest per DNS auf und blockiert (bis zu Minuten).
        #if os(macOS)
        if let n = SCDynamicStoreCopyLocalHostName(nil) as String? { dns.append(n.lowercased() + ".local") }
        #endif
        let bonjour = geraetName.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
        dns.append(String(bonjour) + ".local")
        dns.append("localhost")
        return (dns, Netz.lanAdressen() + ["127.0.0.1", "::1"])
    }
}

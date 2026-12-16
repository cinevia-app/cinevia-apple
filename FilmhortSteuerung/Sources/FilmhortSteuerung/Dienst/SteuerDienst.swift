import FilmhortMCP
import FilmhortProtokoll
import Foundation
import Network

/// Feste Angaben fuer einen Dienst.
public struct SteuerKonfiguration: Sendable {
    /// Fuer MCP `serverInfo.name` und den Eintrag in Claude Code, z. B. "cinevia-app".
    public var dienstName: String
    /// Anzeigename des Produkts (MCP `serverInfo.title`, Zertifikat).
    public var produktName: String
    public var version: String
    /// Bonjour-Dienst, z. B. `_cinevia-app._tcp`.
    public var bonjourTyp: String
    /// Name im Netz (Bonjour-Instanz), z. B. "Wohnzimmer".
    public var geraetName: String
    /// Port fuer HTTP auf 127.0.0.1 (0 = beliebig, nil = aus).
    public var loopbackPort: UInt16?
    /// Port fuer HTTPS im LAN (0 = beliebig, nil = aus).
    public var lanPort: UInt16?
    /// Erlaubte `Origin`-Werte (Browser). Leer: jede Anfrage mit Origin wird abgelehnt (403).
    public var erlaubteOrigins: [String]
    public var grenzen: Grenzen
    /// Seiten, die der Dienst selbst unter `/cockpit/` ausliefert (Name der Datei -> Inhalt); leer: es gibt `/cockpit/`
    /// nicht. Die App fuellt das nur im Testbetrieb (Build 12, Cockpit im Browser). Sind Seiten da, gilt der eigene
    /// Origin der angesprochenen Adresse als erlaubt, sonst koennte die Seite ihre eigene Schnittstelle nicht rufen.
    public var seiten: [String: SteuerSeite] = [:]

    public static let standardLoopbackPort: UInt16 = 47811
    public static let standardLanPort: UInt16 = 47812

    public init(dienstName: String, produktName: String, version: String, bonjourTyp: String, geraetName: String,
                loopbackPort: UInt16? = standardLoopbackPort, lanPort: UInt16? = nil, erlaubteOrigins: [String] = [],
                grenzen: Grenzen = Grenzen()) {
        self.dienstName = dienstName
        self.produktName = produktName
        self.version = version
        self.bonjourTyp = bonjourTyp
        self.geraetName = geraetName
        self.loopbackPort = loopbackPort
        self.lanPort = lanPort
        self.erlaubteOrigins = erlaubteOrigins
        self.grenzen = grenzen
    }
}

/// Eine feste Datei fuer `/cockpit/` (HTML, Skript, Stil). Enthaelt nie ein Geheimnis: sie geht ohne Token raus.
public struct SteuerSeite: Sendable, Equatable {
    public var mime: String
    public var daten: Data

    public init(mime: String, daten: Data) {
        self.mime = mime
        self.daten = daten
    }

    public init(mime: String, text: String) { self.init(mime: mime, daten: Data(text.utf8)) }

    /// Kopfzeilen jeder Seite: nichts von aussen laden, nicht einbetten lassen, nichts weitergeben, nicht merken.
    public static let kopf: [(String, String)] = [
        ("Content-Security-Policy", "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' blob:; connect-src 'self'; "
            + "base-uri 'none'; form-action 'none'; frame-ancestors 'none'"),
        ("X-Frame-Options", "DENY"), ("X-Content-Type-Options", "nosniff"), ("Referrer-Policy", "no-referrer"),
        ("Cache-Control", "no-store"),
    ]
}

/// Laufzustand fuer die Oberflaeche.
public struct DienstZustand: Sendable, Equatable {
    public var laeuft = false
    public var loopbackPort: UInt16?
    public var lanPort: UInt16?
    public var lanAdressen: [String] = []
    public var fehler: String?
    public var fingerabdruck: String?

    public init() {}
}

/// Der Dienst: HTTP auf 127.0.0.1, HTTPS im LAN (mit Bonjour), REST unter `/api/v1` und MCP unter `/mcp`.
/// `bearbeite` ist ohne Netz testbar.
public final class SteuerDienst: @unchecked Sendable {
    public let konfiguration: SteuerKonfiguration
    public let katalog: SteuerKatalog
    public let zugaenge: Zugangsliste
    public let kopplung: Kopplung
    public let mcp: MCPServer
    let transport: StreamableHTTPTransport
    let tls: TLSIdentitaet.Geladen?
    let geraetID: String
    private let warteschlange = DispatchQueue(label: "steuerung.dienst")
    private let sperre = NSLock()
    private var listener: [NWListener] = []
    private var verbindungen: [ObjectIdentifier: HTTPVerbindung] = [:]
    private var _zustand = DienstZustand()
    private var fehlanmeldungen: [String: [Date]] = [:]
    public var zustandGeaendert: (@Sendable (DienstZustand) -> Void)?

    public init(konfiguration: SteuerKonfiguration, katalog: SteuerKatalog, zugaenge: Zugangsliste, kopplung: Kopplung,
                tls: TLSIdentitaet.Geladen?, geraetID: String) {
        self.konfiguration = konfiguration
        self.katalog = katalog
        self.zugaenge = zugaenge
        self.kopplung = kopplung
        self.tls = tls
        self.geraetID = geraetID
        let fp = tls.map { SelbstSigniertesZertifikat.mitDoppelpunkten($0.info.fingerabdruck) }
        kopplung.fingerabdruck = { fp }
        mcp = MCPServer(
            info: ServerInfo(name: konfiguration.dienstName, titel: konfiguration.produktName, version: konfiguration.version),
            anweisungen: Self.anweisungen(konfiguration),
            werkzeuge: katalog.mcpWerkzeuge,
            ressourcen: SteuerRessourcen(katalog: katalog),
            protokoll: { Audit.info("mcp: \($0)") })
        transport = StreamableHTTPTransport(server: mcp, pfad: "/mcp", token: nil, erlaubteOrigins: konfiguration.erlaubteOrigins)
    }

    static func anweisungen(_ k: SteuerKonfiguration) -> String {
        """
        Steuert die App \(k.produktName) auf "\(k.geraetName)" (Videoplayer mit eigener Engine). \
        Zuerst zustand_lesen oder ansicht_lesen. Abspielen mit wiedergabe_starten (adresse, titel_id oder playlist), \
        steuern mit wiedergabe_steuern (Befehle wie am Mediathek-Server). Zahlen statt Bilder: ansicht_lesen und \
        diagnose_lesen vor bildschirmfoto. Werkzeuge mit Rolle verwalten brauchen einen entsprechenden Zugang. \
        Titel suchen und starten: suche mit dem Text, bei mehreren Treffern nachfragen, dann wiedergabe_starten mit \
        titel_id oder adresse. Tonspur nach Sprache: spuren_auflisten, dann tonspur_waehlen mit sprache (z. B. de). \
        Ressourcen: steuerung://zustand, steuerung://ansicht, steuerung://katalog/suche?text=... \
        Fehler -32015 heisst zu schnell: data.retry_after_ms warten. Vor dem Ablauf des Tokens token_erneuern.
        """
    }

    public var zustand: DienstZustand { sperre.withLock { _zustand } }

    // MARK: Anfrage

    public func bearbeite(_ a: HTTPAnfrage, _ h: Herkunft) async -> HTTPAntwort {
        let pfad = a.pfad.split(separator: "?", maxSplits: 1).first.map(String.init) ?? a.pfad
        // Host (DNS-Rebinding): eine fremde Domain, die auf dieses Geraet zeigt, kommt nicht durch.
        guard let host = a.kopf["host"] else { return Antwort.problem(400, "host_fehlt", "Host fehlt") }
        guard Waechter.hostErlaubt(host, herkunft: h, tls: tls?.info) else {
            Audit.warnung("403 Host \(host) von \(h.adresse ?? "?")")
            return Antwort.problem(403, "host_abgelehnt", "Host \(host) ist nicht erlaubt.")
        }
        // Eigener Origin: nur mit Seiten aus der App, und nur genau die Adresse, unter der diese Anfrage ankam
        let eigener = konfiguration.seiten.isEmpty ? nil : (h.tls ? "https://" : "http://") + host
        if let origin = a.kopf["origin"], origin != eigener, !konfiguration.erlaubteOrigins.contains(origin) {
            Audit.warnung("403 Origin \(origin) von \(h.adresse ?? "?")")
            return Antwort.problem(403, "origin_abgelehnt", "Origin \(origin) ist nicht erlaubt.")
        }
        if ["POST", "PUT", "PATCH"].contains(a.methode), !a.koerper.isEmpty {
            guard a.kopf["content-type"]?.lowercased().hasPrefix("application/json") == true else {
                return Antwort.problem(415, "content_type", "Content-Type muss application/json sein.")
            }
        }

        if pfad == "/mcp" {
            switch anmelden(a, h) {
            case .abgelehnt(let antwort): return antwort
            case .ok(let z): return await mcpAnfrage(a, Aufrufer(zugang: z, adresse: h.adresse, weg: "mcp"))
            }
        }
        if pfad == "/api/v1" || pfad.hasPrefix("/api/v1/") {
            let unter = String(pfad.dropFirst("/api/v1".count))
            if let offen = await offeneRoute(a, unter, h) { return offen }
            switch anmelden(a, h) {
            case .abgelehnt(let antwort): return antwort
            case .ok(let z): return await rest(a, unter, Aufrufer(zugang: z, adresse: h.adresse, weg: "rest"))
            }
        }
        if !konfiguration.seiten.isEmpty, pfad == "/cockpit" || pfad.hasPrefix("/cockpit/") {
            guard a.methode == "GET" || a.methode == "HEAD" else {
                return Antwort.problem(405, "methode", "/cockpit/ nur mit GET.", kopf: [("Allow", "GET, HEAD")])
            }
            if pfad == "/cockpit" { return HTTPAntwort(status: 308, kopf: [("Location", "/cockpit/")] + SteuerSeite.kopf, inhalt: .daten(Data())) }
            let name = String(pfad.dropFirst("/cockpit/".count))
            guard let s = konfiguration.seiten[name.isEmpty ? "index.html" : name] else {
                return Antwort.problem(404, "nicht_gefunden", "Diese Datei gibt es unter /cockpit/ nicht.", kopf: SteuerSeite.kopf)
            }
            return HTTPAntwort(status: 200, kopf: [("Content-Type", s.mime)] + SteuerSeite.kopf, inhalt: .daten(a.methode == "HEAD" ? Data() : s.daten))
        }
        return Antwort.problem(404, "nicht_gefunden", "Hier gibt es /mcp und /api/v1.")
    }

    private func mcpAnfrage(_ a: HTTPAnfrage, _ wer: Aufrufer) async -> HTTPAntwort {
        var antwort = await Aufrufer.$aktuell.withValue(wer) { await transport.bearbeite(a) }
        if case .strom(let erzeuger) = antwort.inhalt {
            // Der Strom laeuft erst beim Senden; der Aufrufer muss dort auch gelten (Fortschritt, SSE).
            antwort.inhalt = .strom { schreiber in await Aufrufer.$aktuell.withValue(wer) { await erzeuger(schreiber) } }
        }
        return antwort
    }

    // MARK: Anmeldung

    private func anmelden(_ a: HTTPAnfrage, _ h: Herkunft) -> Anmeldung {
        let wer = h.adresse ?? "?"
        if gesperrt(wer) {
            return .abgelehnt(Antwort.problem(429, "zu_viele_fehlversuche", "Zu viele falsche Tokens, bitte eine Minute warten.",
                                            kopf: [("Retry-After", "60")]))
        }
        let kopf = a.kopf["authorization"] ?? ""
        guard kopf.count > 7, kopf.prefix(7).lowercased() == "bearer " else {
            Audit.warnung("401 ohne Bearer von \(wer) auf \(a.methode) \(a.pfad)")
            return .abgelehnt(Antwort.problem(401, "nicht_angemeldet", "Bearer-Token fehlt.", kopf: [("WWW-Authenticate", "Bearer")]))
        }
        let token = kopf.dropFirst(7).trimmingCharacters(in: .whitespaces)
        switch zugaenge.pruefe(token, adresse: h.adresse) {
        case .gueltig(let z):
            return .ok(z)
        case .abgelaufen(let z):
            Audit.warnung("401 Token abgelaufen (\(z.name)) von \(wer)")
            return .abgelehnt(Antwort.problem(401, "token_abgelaufen", "Token abgelaufen, bitte neu koppeln.",
                                            kopf: [("WWW-Authenticate", "Bearer error=\"invalid_token\"")]))
        case .unbekannt:
            merkeFehlversuch(wer)
            Audit.warnung("401 falsches Token von \(wer) auf \(a.methode) \(a.pfad)")
            return .abgelehnt(Antwort.problem(401, "nicht_angemeldet", "Token unbekannt.",
                                            kopf: [("WWW-Authenticate", "Bearer error=\"invalid_token\"")]))
        }
    }

    private func gesperrt(_ wer: String) -> Bool {
        sperre.withLock {
            let jetzt = Date()
            let l = (fehlanmeldungen[wer] ?? []).filter { jetzt.timeIntervalSince($0) < 60 }
            fehlanmeldungen[wer] = l
            return l.count >= 10
        }
    }

    private func merkeFehlversuch(_ wer: String) {
        sperre.withLock { fehlanmeldungen[wer, default: []].append(Date()) }
    }

    // MARK: Ohne Anmeldung

    private func offeneRoute(_ a: HTTPAnfrage, _ unter: String, _ h: Herkunft) async -> HTTPAntwort? {
        switch (a.methode, unter) {
        case ("GET", "/gesundheit"):
            var o: [String: JSONWert] = ["status": "ok", "version": .text(konfiguration.version), "mcp": "/mcp", "api": "/api/v1",
                                         "pairing": "/api/v1/pairing", "geraet_id": .text(geraetID)]
            if let fp = tls?.info.fingerabdruck { o["fingerabdruck"] = .text(SelbstSigniertesZertifikat.mitDoppelpunkten(fp)) }
            return Antwort.json(200, .objekt(o))
        case ("GET", "/openapi.json"):
            return Antwort.json(200, OpenAPI.erzeuge(katalog, konfiguration: konfiguration))
        case ("GET", "/docs"):
            return HTTPAntwort(status: 200, kopf: [("Content-Type", "text/html; charset=utf-8")],
                               inhalt: .daten(Data(OpenAPI.redocHTML(titel: konfiguration.produktName).utf8)))
        case ("POST", "/pairing"):
            do {
                let anfrage = try JSONDecoder().decode(PairingAnfrage.self, from: a.koerper)
                let v = try kopplung.anfragen(anfrage, adresse: h.adresse)
                return Antwort.json(201, try JSONWert.aus(v))
            } catch let f as SteuerFehler {
                return Antwort.problem(f.status, f.code, f.meldung)
            } catch {
                return Antwort.problem(400, "ungueltige_anfrage", "PairingAnfrage unlesbar: geraet_name, geraet_art, plattform noetig.")
            }
        default:
            break
        }
        let teile = unter.split(separator: "/").map(String.init)
        guard teile.first == "pairing", teile.count >= 2 else { return nil }
        let id = teile[1]
        if teile.count == 2, a.methode == "GET" {
            guard let v = kopplung.status(id) else { return Antwort.problem(404, "nicht_gefunden", "Kopplung \(id) gibt es nicht.") }
            return Antwort.json(200, (try? JSONWert.aus(v)) ?? .null)
        }
        if teile.count == 3, teile[2] == "bestaetigen", a.methode == "POST" {
            do {
                let b = try JSONDecoder().decode(PairingBestaetigung.self, from: a.koerper)
                let e = try kopplung.bestaetige(id, code: b.code)
                return Antwort.json(200, try JSONWert.aus(e))
            } catch let f as SteuerFehler {
                return Antwort.problem(f.status, f.code, f.meldung)
            } catch {
                return Antwort.problem(400, "ungueltige_anfrage", "Erwartet {\"code\": \"123456\"}.")
            }
        }
        return Antwort.problem(405, "methode_nicht_erlaubt", "Methode \(a.methode) gibt es hier nicht.")
    }

    // MARK: REST

    private func rest(_ a: HTTPAnfrage, _ unter: String, _ wer: Aufrufer) async -> HTTPAntwort {
        guard let (w, pfadParameter) = katalog.route(a.methode, unter) else {
            let m = katalog.methoden(fuer: unter)
            if !m.isEmpty {
                return Antwort.problem(405, "methode_nicht_erlaubt", "Erlaubt: \(m.joined(separator: ", "))",
                                       kopf: [("Allow", m.joined(separator: ", "))])
            }
            return Antwort.problem(404, "nicht_gefunden", "\(a.methode) /api/v1\(unter) gibt es nicht; Liste unter /api/v1/docs.")
        }
        var argumente: [String: JSONWert] = [:]
        for (k, v) in Self.abfrage(a.pfad) { argumente[k] = Self.wandle(v, schema: w.eingabe["properties"]?[k]) }
        if !a.koerper.isEmpty {
            guard case .objekt(let o)? = try? JSONWert.lies(a.koerper) else {
                return Antwort.problem(400, "json_ungueltig", "Koerper muss ein JSON-Objekt sein.")
            }
            argumente.merge(o) { _, neu in neu }
        }
        for (k, v) in pfadParameter { argumente[k] = .text(v) }
        let eingabe = JSONWert.objekt(argumente)
        let verstoesse = SchemaPruefer.pruefe(eingabe, gegen: w.eingabe)
        if !verstoesse.isEmpty {
            return Antwort.problem(400, "eingabe_ungueltig", verstoesse.joined(separator: "; "))
        }
        do {
            let e = try await Aufrufer.$aktuell.withValue(wer) { try await w.fuehreAus(eingabe) }
            if e.istFehler { return Antwort.problem(422, "werkzeug_fehler", e.text) }
            let struktur = e.struktur ?? ["text": .text(e.text)]
            if case .binaer(let feld, let typ, let felder) = w.route.antwort, let b64 = struktur[feld]?.text, let d = Data(base64Encoded: b64) {
                // Der Typ der Daten steht in `mime` (image/png oder image/jpeg), sonst gilt der Typ der Route
                var kopf = [("Content-Type", struktur["mime"]?.text.flatMap { $0.hasPrefix("image/") ? $0 : nil } ?? typ)]
                for (f, k) in felder.sorted(by: { $0.key < $1.key }) {
                    guard let wert = struktur[f] else { continue }
                    let t: String
                    switch wert {
                    case .text(let x): t = x
                    case .ganz(let x): t = String(x)
                    case .zahl(let x): t = String(x)
                    case .bool(let x): t = x ? "true" : "false"
                    default: continue
                    }
                    // Kopfzeilen nur ASCII ohne Steuerzeichen; Umlaute u. a. prozentkodiert
                    let sicher = t.addingPercentEncoding(withAllowedCharacters: .init(charactersIn: " !#$&'()*+,-./0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[]^_`abcdefghijklmnopqrstuvwxyz{|}~")) ?? ""
                    kopf.append((k, sicher))
                }
                return HTTPAntwort(status: 200, kopf: kopf, inhalt: .daten(d))
            }
            return Antwort.json(200, struktur)
        } catch let f as WerkzeugFehler {
            let status = f.daten?["status"]?.ganz ?? 422
            // 503 (z. B. server_nicht_verbunden kurz nach dem Start): spaeter wieder versuchen
            return Antwort.problem(status, f.daten?["code"]?.text ?? "werkzeug_fehler", f.meldung,
                                   kopf: status == 503 ? [("Retry-After", "5")]
                                       : status == 429 ? [("Retry-After", "\(f.daten?["retry_after_s"]?.ganz ?? 1)")] : [],
                                   zusatz: ["detail_code": f.daten?["detail_code"], "detail_werte": f.daten?["detail_werte"]])
        } catch let f as RPCFehler {
            switch f.code {
            case HausCode.rolleFehlt: return Antwort.problem(403, "recht_fehlt", f.nachricht)
            case HausCode.appHaengt:
                // app_antwortet_nicht: Hauptthread steht (Hauptthread.frist); app_haengt: Frist des Werkzeugs
                return Antwort.problem(503, f.daten?["grund"]?.text ?? "app_haengt", f.nachricht, kopf: [("Retry-After", "5")])
            case HausCode.nichtVerfuegbar: return Antwort.problem(501, "nicht_unterstuetzt", f.nachricht)
            case HausCode.gedrosselt:
                let s = max(1, ((f.daten?["retry_after_ms"]?.ganz ?? 1000) + 999) / 1000)
                return Antwort.problem(429, "zu_viele_aufrufe", f.nachricht, kopf: [("Retry-After", "\(s)")])
            default: return Antwort.problem(500, "intern", f.nachricht)
            }
        } catch {
            return Antwort.problem(500, "intern", "\(error)")
        }
    }

    static func abfrage(_ ziel: String) -> [(String, String)] {
        guard let q = ziel.split(separator: "?", maxSplits: 1).dropFirst().first else { return [] }
        return q.split(separator: "&").compactMap { teil in
            let kv = teil.split(separator: "=", maxSplits: 1).map { String($0).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String($0) }
            guard let k = kv.first, !k.isEmpty else { return nil }
            return (k, kv.count > 1 ? kv[1] : "")
        }
    }

    /// Abfrageparameter nach dem Typ im Schema (Zahl, Wahrheitswert, Liste mit Kommas).
    static func wandle(_ s: String, schema: JSONWert?) -> JSONWert {
        let typ = schema?["type"]?.text
        switch typ {
        case "integer": return Int(s).map(JSONWert.ganz) ?? .text(s)
        case "number": return Double(s).map(JSONWert.zahl) ?? .text(s)
        case "boolean":
            switch s.lowercased() {
            case "true", "1", "ja": return true
            case "false", "0", "nein": return false
            default: return .text(s)
            }
        case "array": return .liste(s.split(separator: ",").map { wandle(String($0), schema: schema?["items"]) })
        default: return .text(s)
        }
    }

    // MARK: Netz

    /// Startet die Listener; kehrt zurueck, wenn sie bereit sind (oder scheitern).
    public func starte() async throws {
        stoppe()
        var neu: [(NWListener, Bool)] = []
        if let port = konfiguration.loopbackPort {
            let p = NWParameters.tcp
            p.allowLocalEndpointReuse = true
            p.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port) ?? .any)
            neu.append((try NWListener(using: p), false))
        }
        if let port = konfiguration.lanPort {
            guard let tls else { throw SteuerFehler("tls", "LAN braucht ein TLS-Zertifikat.", status: 500) }
            let optionen = NWProtocolTLS.Options()
            if let id = sec_identity_create(tls.identitaet) {
                sec_protocol_options_set_local_identity(optionen.securityProtocolOptions, id)
            }
            sec_protocol_options_set_min_tls_protocol_version(optionen.securityProtocolOptions, .TLSv12)
            let p = NWParameters(tls: optionen, tcp: NWProtocolTCP.Options())
            p.allowLocalEndpointReuse = true
            let l = try NWListener(using: p, on: NWEndpoint.Port(rawValue: port) ?? .any)
            l.service = NWListener.Service(name: konfiguration.geraetName, type: konfiguration.bonjourTyp, domain: nil,
                                           txtRecord: NWTXTRecord(bonjourTXT()))
            neu.append((l, true))
        }
        var ports: [Bool: UInt16] = [:]
        do {
            for (l, istTLS) in neu {
                ports[istTLS] = try await bereit(l, tls: istTLS)
            }
        } catch {
            neu.forEach { $0.0.cancel() }
            setzeZustand { $0.laeuft = false; $0.fehler = "\(error)" }
            throw error
        }
        sperre.withLock { listener = neu.map(\.0) }
        setzeZustand {
            $0.laeuft = true
            $0.loopbackPort = ports[false]
            $0.lanPort = ports[true]
            $0.lanAdressen = ports[true] == nil ? [] : Netz.lanAdressen()
            $0.fehler = nil
            $0.fingerabdruck = tls?.info.fingerabdruck
        }
        Audit.info("Steuerung laeuft: \(ports[false].map { "http://127.0.0.1:\($0)" } ?? "kein Loopback"), \(ports[true].map { "https://*:\($0) (Bonjour \(konfiguration.bonjourTyp))" } ?? "kein LAN")")
    }

    public func stoppe() {
        let (l, v) = sperre.withLock {
            let r = (listener, Array(verbindungen.values))
            listener = []
            verbindungen = [:]
            return r
        }
        l.forEach { $0.cancel() }
        v.forEach { $0.schliesse() }
        mcp.beendeZuhoerer()
        if !l.isEmpty {
            setzeZustand { $0.laeuft = false; $0.loopbackPort = nil; $0.lanPort = nil }
            Audit.info("Steuerung gestoppt")
        }
    }

    public func bonjourTXT() -> [String: String] {
        var t = ["path": "/mcp", "api": "/api/v1", "version": konfiguration.version, "id": geraetID]
        if let fp = tls?.info.fingerabdruck {
            t["tls"] = "1"
            t["fingerprint"] = fp
        }
        return t
    }

    private func bereit(_ l: NWListener, tls istTLS: Bool) async throws -> UInt16 {
        let grenzen = konfiguration.grenzen
        l.newConnectionHandler = { [weak self] c in
            guard let self else { return c.cancel() }
            let zuViele = self.sperre.withLock { self.verbindungen.count >= grenzen.verbindungen }
            if zuViele {
                Audit.warnung("Verbindung abgewiesen: mehr als \(grenzen.verbindungen) offen")
                return c.cancel()
            }
            let v = HTTPVerbindung(c, tls: istTLS, grenzen: grenzen, warteschlange: self.warteschlange,
                                   bearbeiter: { [weak self] a, h in
                                       guard let self else { return HTTPAntwort(status: 503) }
                                       return await self.bearbeite(a, h)
                                   },
                                   beiEnde: { [weak self] in self?.vergiss(ObjectIdentifier(c)) })
            self.sperre.withLock { self.verbindungen[ObjectIdentifier(c)] = v }
            v.start()
        }
        let einmal = Frist.Einmal<UInt16>()
        return try await withCheckedThrowingContinuation { k in
            einmal.setze(k)
            l.stateUpdateHandler = { [weak self] z in
                switch z {
                case .ready: einmal.fertig(.success(l.port?.rawValue ?? 0))
                case .failed(let f):
                    // Port belegt (andere Instanz, etwa die Mac-App mit demselben Port): eigener Code, die Zentrale
                    // versucht es dann noch einmal (SteuerZentrale.warteAufPort)
                    let code = { if case .posix(.EADDRINUSE) = f { return "port_belegt" }; return "listener" }()
                    if !einmal.fertig(.failure(SteuerFehler(code, "Listener scheitert: \(f)", status: 500))) {
                        Audit.fehler("Listener ausgefallen: \(f)")
                        self?.setzeZustand { $0.fehler = "Listener ausgefallen: \(f)" }
                    }
                case .cancelled: einmal.fertig(.failure(SteuerFehler("listener", "Listener abgebrochen", status: 500)))
                default: break
                }
            }
            l.start(queue: warteschlange)
        }
    }

    private func vergiss(_ id: ObjectIdentifier) {
        _ = sperre.withLock { verbindungen.removeValue(forKey: id) }
    }

    private func setzeZustand(_ f: (inout DienstZustand) -> Void) {
        let z = sperre.withLock {
            f(&_zustand)
            return _zustand
        }
        zustandGeaendert?(z)
    }
}

enum Antwort {
    static func json(_ status: Int, _ w: JSONWert, kopf: [(String, String)] = []) -> HTTPAntwort {
        HTTPAntwort(status: status, kopf: [("Content-Type", "application/json")] + kopf, inhalt: .daten(w.daten()))
    }

    /// RFC 9457 wie am Server: `type: about:blank`, `title` = Statustext, Meldung in `detail`, stabiles `code`.
    /// `zusatz`: weitere Felder, wenn gesetzt (etwa `detail_code`/`detail_werte` aus einer Meldung des Servers)
    static func problem(_ status: Int, _ code: String, _ detail: String, kopf: [(String, String)] = [],
                        zusatz: [String: JSONWert?] = [:]) -> HTTPAntwort {
        var o: [String: JSONWert] = ["type": "about:blank", "title": .text(HTTPVerbindung.statustext(status)), "status": .ganz(status),
                                     "code": .text(code), "detail": .text(detail)]
        for (k, v) in zusatz { if let v { o[k] = v } }
        let w = JSONWert.objekt(o)
        return HTTPAntwort(status: status, kopf: [("Content-Type", "application/problem+json")] + kopf, inhalt: .daten(w.daten()))
    }
}

enum Anmeldung {
    case ok(Zugang)
    case abgelehnt(HTTPAntwort)
}

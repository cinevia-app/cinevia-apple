import FilmhortMCP
import FilmhortProtokoll
import Foundation
import Network
@testable import FilmhortSteuerung

/// Kleiner Mediathek-Server fuer die Tests des Server-Wegs, nach protokoll/openapi.yaml:
/// Kopplung (Code 123456), PATCH /geraete/{id}, PUT /geraete/{id}/zustand, GET /ereignisse (SSE),
/// POST /geraete/{id}/befehle und /wiedergabe (409, wenn das Geraet nicht verbunden ist).
/// HTTPS auf 127.0.0.1 mit selbst signiertem Zertifikat, damit das Festnageln mitgeprueft wird.
final class MockMediathek: @unchecked Sendable {
    static let code = "123456"
    static let geraetID = "ger-test"
    static let geraeteToken = "srv-geraet"
    /// Token eines anderen Clients (Fernbedienung), der Befehle an das Geraet schickt.
    static let steuerToken = "srv-steuer"

    private let sperre = NSLock()
    private var listener: NWListener?
    private var verbindungen: [ObjectIdentifier: HTTPVerbindung] = [:]
    private let warteschlange = DispatchQueue(label: "mock-mediathek")
    let tls: TLSIdentitaet.Geladen
    private(set) var port: UInt16 = 0

    // Beobachtbar fuer die Tests
    private var _faehigkeiten: Faehigkeiten?
    private var _zustaende: [Wiedergabezustand] = []
    private var _verbunden = 0
    private var _sseAnfragen = 0
    private var _letzteEventIDKopf: String?
    private var _kopplungAnfrage: PairingAnfrage?
    private var _ausstehend: [JSONWert] = []
    private var _naechsteID = 100
    private var _trennen = false
    /// Ereignisse `server.…` fuer jeden Strom (Neustart mit Ansage, Server-Sitzung 42)
    private var _serverEreignisse: [(String, JSONWert)] = []
    private var _sseAdresse: String?
    /// Pfad mit Abfrage der letzten Anfrage an /ereignisse (Filter `typen`)
    var sseAdresse: String? { sperre.withLock { _sseAdresse } }
    func serverEreignis(_ typ: String, _ daten: JSONWert) { sperre.withLock { _serverEreignisse.append((typ, daten)) } }
    /// Token des Geraets gesperrt: alles mit ihm gibt 401.
    var gesperrt: Bool {
        get { sperre.withLock { _gesperrt } }
        set { sperre.withLock { _gesperrt = newValue } }
    }
    private var _gesperrt = false
    /// Wie der Pi-Server (Stand 08.11.2026): keine `/geraete`-Routen, 404 "Unbekannter Pfad".
    var ohneGeraeteRouten: Bool {
        get { sperre.withLock { _ohneGeraeteRouten } }
        set { sperre.withLock { _ohneGeraeteRouten = newValue } }
    }
    private var _ohneGeraeteRouten = false

    /// Anfragegrenze wie der Server ab Sitzung 17: die naechsten n Anfragen bekommen 429 mit diesem `Retry-After`
    func grenze(_ n: Int, retryAfter: String?) { sperre.withLock { _grenze = n; _retryAfter = retryAfter } }
    private var _grenze = 0
    private var _retryAfter: String?
    /// Anfragen insgesamt und ihre Zeitpunkte (fuer die Pruefung der Wartezeit)
    var anfragen: [Date] { sperre.withLock { _anfragen } }
    private var _anfragen: [Date] = []

    var faehigkeiten: Faehigkeiten? { sperre.withLock { _faehigkeiten } }
    var zustaende: [Wiedergabezustand] { sperre.withLock { _zustaende } }
    var verbunden: Bool { sperre.withLock { _verbunden > 0 } }
    var sseAnfragen: Int { sperre.withLock { _sseAnfragen } }
    var letzteEventIDKopf: String? { sperre.withLock { _letzteEventIDKopf } }
    var kopplungAnfrage: PairingAnfrage? { sperre.withLock { _kopplungAnfrage } }
    var adresse: String { "https://127.0.0.1:\(port)" }
    var fingerabdruck: String { tls.info.fingerabdruck }

    init() throws {
        tls = try TLSIdentitaet(ablage: SpeicherAblage(), organisation: "Mock-Mediathek")
            .ladeOderErzeuge(dnsNamen: ["localhost"], ipAdressen: ["127.0.0.1"])
    }

    func starte() async throws {
        let optionen = NWProtocolTLS.Options()
        if let id = sec_identity_create(tls.identitaet) {
            sec_protocol_options_set_local_identity(optionen.securityProtocolOptions, id)
        }
        let p = NWParameters(tls: optionen, tcp: NWProtocolTCP.Options())
        p.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let l = try NWListener(using: p)
        l.newConnectionHandler = { [weak self] c in
            guard let self else { return c.cancel() }
            let v = HTTPVerbindung(c, tls: true, grenzen: Grenzen(), warteschlange: self.warteschlange,
                                   bearbeiter: { [weak self] a, _ in await self?.bearbeite(a) ?? HTTPAntwort(status: 503) },
                                   beiEnde: { [weak self] in _ = self?.sperre.withLock { self?.verbindungen.removeValue(forKey: ObjectIdentifier(c)) } })
            self.sperre.withLock { self.verbindungen[ObjectIdentifier(c)] = v }
            v.start()
        }
        listener = l
        port = try await withCheckedThrowingContinuation { (k: CheckedContinuation<UInt16, Error>) in
            let einmal = Frist.Einmal<UInt16>()
            einmal.setze(k)
            l.stateUpdateHandler = { z in
                switch z {
                case .ready: einmal.fertig(.success(l.port?.rawValue ?? 0))
                case .failed(let f): einmal.fertig(.failure(f))
                default: break
                }
            }
            l.start(queue: warteschlange)
        }
    }

    func stoppe() {
        trenneStrom()
        listener?.cancel()
        let v = sperre.withLock { Array(verbindungen.values) }
        v.forEach { $0.schliesse() }
    }

    /// Beendet offene SSE-Stroeme von Serverseite (Neustart des Servers, Netz weg).
    func trenneStrom() { sperre.withLock { _trennen = true } }

    // MARK: Routen

    func bearbeite(_ a: HTTPAnfrage) async -> HTTPAntwort {
        let pfad = String(a.pfad.split(separator: "?", maxSplits: 1).first ?? "")
        let teile = pfad.split(separator: "/").map(String.init)
        guard teile.count >= 2, teile[0] == "api", teile[1] == "v1" else { return problem(404, "nicht_gefunden", "Pfad unbekannt") }
        let rest = Array(teile.dropFirst(2))
        let token = a.kopf["authorization"].flatMap { $0.hasPrefix("Bearer ") ? String($0.dropFirst(7)) : nil }
        let abweisen: String?? = sperre.withLock {
            _anfragen.append(Date())
            guard _grenze > 0 else { return nil }
            _grenze -= 1
            return .some(_retryAfter)
        }
        if case .some(let ra) = abweisen {
            let w: JSONWert = ["type": "about:blank", "title": "zu_viele_anfragen", "status": 429, "code": "zu_viele_anfragen",
                               "detail": "Zu viele Anfragen", "detail_code": "anfragegrenze"]
            return HTTPAntwort(status: 429, kopf: [("Content-Type", "application/problem+json")] + (ra.map { [("Retry-After", $0)] } ?? []),
                               inhalt: .daten(w.daten()))
        }
        if a.methode == "GET", rest == ["server"] {
            return json(200, ServerAuskunft(name: "Mock", serverId: "srv-mock", last: Last(loadavg: [15.2, 9, 4], kerne: 4,
                                                                                          iowaitProzent: 95, katalogMs: 4200)))
        }

        switch (a.methode, rest.first, rest.count) {
        case ("POST", "pairing", 1):
            guard let anfrage = try? JSONDecoder().decode(PairingAnfrage.self, from: a.koerper) else {
                return problem(400, "ungueltige_anfrage", "PairingAnfrage unlesbar")
            }
            sperre.withLock { _kopplungAnfrage = anfrage }
            return json(201, PairingVorgang(id: "pair-1", status: .wartet, codeLaenge: 6, gueltigBis: "2026-11-08T23:00:00Z",
                                            fingerabdruck: SelbstSigniertesZertifikat.mitDoppelpunkten(fingerabdruck), geraetName: anfrage.geraetName))
        case ("POST", "pairing", 3) where rest[2] == "bestaetigen":
            guard (try? JSONDecoder().decode(PairingBestaetigung.self, from: a.koerper))?.code == Self.code else {
                return problem(400, "code_falsch", "Code stimmt nicht")
            }
            return json(200, PairingErgebnis(geraetId: Self.geraetID, token: Self.geraeteToken, tokenId: "tok-1", rechte: [.lesen, .steuern]))
        default: break
        }

        guard let token, token == Self.geraeteToken || token == Self.steuerToken else { return problem(401, "nicht_angemeldet", "Token fehlt") }
        if token == Self.geraeteToken, gesperrt { return problem(401, "nicht_angemeldet", "Token widerrufen") }

        if rest.first == "geraete", ohneGeraeteRouten { return problem(404, "nicht_gefunden", "Unbekannter Pfad \(pfad)") }

        switch (a.methode, rest.first, rest.count) {
        case ("GET", "ereignisse", 1):
            return ereignisse(a)
        case ("PATCH", "geraete", 2):
            guard rest[1] == Self.geraetID else { return problem(404, "nicht_gefunden", "Geraet unbekannt") }
            guard let g = try? JSONDecoder().decode(GeraetAenderung.self, from: a.koerper) else { return problem(400, "ungueltige_anfrage", "unlesbar") }
            sperre.withLock { _faehigkeiten = g.faehigkeiten }
            return HTTPAntwort(status: 200, kopf: [("Content-Type", "application/json")], inhalt: .daten(Data("{}".utf8)))
        case ("PUT", "geraete", 3) where rest[2] == "zustand":
            guard rest[1] == Self.geraetID else { return problem(404, "nicht_gefunden", "Geraet unbekannt") }
            guard token == Self.geraeteToken else { return problem(403, "recht_fehlt", "nur das Geraet selbst") }
            guard let z = try? JSONDecoder().decode(Wiedergabezustand.self, from: a.koerper) else { return problem(400, "ungueltige_anfrage", "Zustand unlesbar") }
            sperre.withLock { _zustaende.append(z) }
            return HTTPAntwort(status: 204)
        case ("POST", "geraete", 3) where rest[2] == "befehle" || rest[2] == "wiedergabe":
            guard rest[1] == Self.geraetID else { return problem(404, "nicht_gefunden", "Geraet unbekannt") }
            guard var befehl = try? JSONWert.lies(a.koerper), befehl.objekt != nil else { return problem(400, "ungueltige_anfrage", "unlesbar") }
            if rest[2] == "wiedergabe", case .objekt(var o) = befehl {
                o["befehl"] = "starten"
                befehl = .objekt(o)
            }
            let id: String? = sperre.withLock {
                guard _verbunden > 0 else { return nil }
                _naechsteID += 1
                _ausstehend.append(["befehl_id": .text("bef-\(_naechsteID)"), "geraet_id": .text(Self.geraetID), "befehl": befehl])
                return "bef-\(_naechsteID)"
            }
            guard let id else { return problem(409, "geraet_nicht_erreichbar", "Geraet ist nicht verbunden") }
            return json(202, BefehlQuittung(befehlId: id, geraetId: Self.geraetID, zugestelltAm: Zeit.text(Date())))
        default:
            return problem(404, "nicht_gefunden", "\(a.methode) \(pfad) unbekannt")
        }
    }

    private func ereignisse(_ a: HTTPAnfrage) -> HTTPAntwort {
        sperre.withLock {
            _sseAnfragen += 1
            _letzteEventIDKopf = a.kopf["last-event-id"]
            _sseAdresse = a.pfad
            _trennen = false
        }
        return HTTPAntwort(status: 200, kopf: [("Content-Type", "text/event-stream"), ("Cache-Control", "no-store")], inhalt: .strom { [weak self] s in
            guard let self else { return }
            self.sperre.withLock { self._verbunden += 1 }
            defer { self.sperre.withLock { self._verbunden -= 1 } }
            guard s.schreibe(Data(": lebt\n\n".utf8)) else { return }
            while true {
                let (raus, ende, nr, vomServer): ([JSONWert], Bool, Int, [(String, JSONWert)]) = self.sperre.withLock {
                    let r = self._ausstehend
                    self._ausstehend = []
                    let s = self._serverEreignisse
                    self._serverEreignisse = []
                    return (r, self._trennen, self._naechsteID, s)
                }
                if ende { return }
                for (i, (typ, d)) in vomServer.enumerated() {
                    let id = "s\(nr * 10 + i)"
                    let e: JSONWert = ["id": .text(id), "typ": .text(typ), "zeit": .text(Zeit.text(Date())), "daten": d]
                    guard s.schreibe(Data("id: \(id)\nevent: \(typ)\ndata: \(e.jsonText())\n\n".utf8)) else { return }
                }
                for (i, d) in raus.enumerated() {
                    let id = "\(nr * 10 + i)"
                    let e: JSONWert = ["id": .text(id), "typ": "geraet.befehl", "zeit": .text(Zeit.text(Date())), "daten": d]
                    guard s.schreibe(Data("id: \(id)\nevent: geraet.befehl\ndata: \(e.jsonText())\n\n".utf8)) else { return }
                }
                try? await Task.sleep(for: .milliseconds(50))
                // Lebenszeichen; scheitert es, ist der Client weg.
                guard s.schreibe(Data(": lebt\n\n".utf8)) else { return }
            }
        })
    }

    private func json(_ status: Int, _ w: some Encodable) -> HTTPAntwort {
        HTTPAntwort(status: status, kopf: [("Content-Type", "application/json")], inhalt: .daten((try? JSONEncoder().encode(w)) ?? Data()))
    }

    private func problem(_ status: Int, _ code: String, _ detail: String) -> HTTPAntwort {
        let w: JSONWert = ["type": "about:blank", "title": .text(code), "status": .ganz(status), "code": .text(code), "detail": .text(detail)]
        return HTTPAntwort(status: status, kopf: [("Content-Type", "application/problem+json")], inhalt: .daten(w.daten()))
    }
}

/// Ein anderer Client, der ueber den Server steuert.
struct Fernbedienung {
    let server: MockMediathek
    var client: MediathekClient { MediathekClient(adresse: server.adresse, fingerabdruck: server.fingerabdruck, token: MockMediathek.steuerToken) }

    /// Status-Code der Antwort (202 zugestellt, 409 Geraet nicht erreichbar).
    func sende(_ befehl: JSONWert, pfad: String = "befehle") async -> Int {
        do {
            return try await client.sende("POST", "/geraete/\(MockMediathek.geraetID)/\(pfad)", koerper: befehl.daten()).status
        } catch let f as SteuerFehler {
            return f.status
        } catch {
            return -1
        }
    }
}

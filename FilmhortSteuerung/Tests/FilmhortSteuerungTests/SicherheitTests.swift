import FilmhortMCP
import FilmhortProtokoll
import Foundation
import Testing
@testable import FilmhortSteuerung

final class Uhr: @unchecked Sendable {
    private let sperre = NSLock()
    private var t = Date(timeIntervalSince1970: 1_800_000_000)
    var jetzt: Date { sperre.withLock { t } }
    func weiter(_ s: TimeInterval) { sperre.withLock { t += s } }
}

@Suite("Zugaenge und Tokens")
struct ZugangTests {
    @Test("Token gilt, falsches nicht, Ablage enthaelt keinen Klartext")
    func token() throws {
        let ablage = SpeicherAblage()
        let l = Zugangsliste(ablage: ablage)
        let (z, token) = try l.neu(name: "A", rolle: .steuern, gueltigFuer: nil, herkunft: "app")
        #expect(token.hasPrefix(Zugangsliste.tokenPrefix))
        #expect(l.pruefe(token) == .gueltig(z))
        #expect(l.pruefe(token + "x") == .unbekannt)
        #expect(l.pruefe("") == .unbekannt)
        guard case .gefunden(let d) = ablage.lies() else { Issue.record("nicht gespeichert"); return }
        #expect(String(decoding: d, as: UTF8.self).contains(token) == false)
        // Neu geladen aus derselben Ablage gilt das Token weiter.
        #expect(Zugangsliste(ablage: ablage).pruefe(token) == .gueltig(z))
    }

    @Test("Start-Zugang (nur im Speicher): Rolle setzen wie Widerrufen, ohne Ablage")
    func startZugangRolle() throws {
        let ablage = SpeicherAblage()
        let l = Zugangsliste(ablage: ablage)
        let (z, token) = try l.neu(name: "Start", rolle: .verwalten, gueltigFuer: nil, herkunft: "start", token: "start-token")
        try l.setzeRolle(z.id, .lesen)
        #expect(l.alle.first { $0.id == z.id }?.rolle == .lesen)
        guard case .gueltig(let g) = l.pruefe(token) else { Issue.record("Token gilt nicht mehr"); return }
        #expect(g.rolle == .lesen)
        if case .gefunden(let d) = ablage.lies() { #expect(String(decoding: d, as: UTF8.self).contains("Start") == false) }
        #expect(throws: SteuerFehler.self) { try l.setzeRolle("zug-gibtsnicht", .lesen) }
    }

    @Test("Ablauf und Widerruf")
    func ablauf() throws {
        let uhr = Uhr()
        let l = Zugangsliste(ablage: SpeicherAblage(), jetzt: { uhr.jetzt })
        let (z, token) = try l.neu(name: "A", rolle: .lesen, gueltigFuer: 60, herkunft: "kopplung")
        #expect(l.pruefe(token) == .gueltig(z))
        uhr.weiter(61)
        #expect(l.pruefe(token) == .abgelaufen(z))
        let (z2, t2) = try l.neu(name: "B", rolle: .lesen, gueltigFuer: nil, herkunft: "app")
        _ = try l.widerrufe(z2.id)
        #expect(l.pruefe(t2) == .unbekannt)
        #expect(throws: SteuerFehler.self) { try l.widerrufe("zug-gibtsnicht") }
    }

    @Test("Zugaenge aus Startargumenten landen nicht in der Ablage")
    func fluechtig() throws {
        let ablage = SpeicherAblage()
        let l = Zugangsliste(ablage: ablage)
        try l.neu(name: "S", rolle: .verwalten, gueltigFuer: nil, herkunft: "start", token: "abc")
        #expect(ablage.lies() == .fehlt)
        #expect(l.pruefe("abc") != .unbekannt)
    }

    @Test("Unlesbarer Schluesselbund: kein stilles Ueberschreiben")
    func unlesbar() {
        struct Gesperrt: GeheimAblage {
            func lies() -> AblageErgebnis { .unlesbar(-25308) }
            func schreibe(_ daten: Data) -> Bool { Issue.record("darf nicht schreiben"); return false }
            func loesche() {}
        }
        let l = Zugangsliste(ablage: Gesperrt())
        #expect(l.ladeproblem != nil)
        #expect(throws: SteuerFehler.self) { try l.neu(name: "A", rolle: .lesen, gueltigFuer: nil, herkunft: "app") }
    }

    @Test func konstanterVergleich() {
        #expect(konstantGleich([1, 2, 3], [1, 2, 3]))
        #expect(!konstantGleich([1, 2, 3], [1, 2, 4]))
        #expect(!konstantGleich([1, 2], [1, 2, 3]))
    }

    @Test func rollen() {
        #expect(Rolle.lesen < .steuern && Rolle.steuern < .verwalten)
        #expect(Rolle.steuern.rechte.map(\.rawValue) == ["lesen", "steuern"])
    }
}

@MainActor
@Suite("Anmeldung, Rollen, Host und Origin")
struct DienstSchutzTests {
    @Test("Ohne, mit falschem und mit gueltigem Token")
    func anmeldung() async throws {
        let d = try Probe.dienst()
        #expect(await d.bearbeite(anfrage("GET", "/api/v1/zustand", token: nil), loopback).status == 401)
        let falsch = await d.bearbeite(anfrage("GET", "/api/v1/zustand", token: "falsch"), loopback)
        #expect(falsch.status == 401)
        #expect(falsch.kopfzeile("WWW-Authenticate")?.hasPrefix("Bearer") == true)
        #expect(await d.bearbeite(anfrage("POST", "/mcp", token: nil, json: ["jsonrpc": "2.0", "id": 1, "method": "ping"]), loopback).status == 401)
        #expect(await d.bearbeite(anfrage("GET", "/api/v1/zustand"), loopback).status == 200)
        // Ohne Anmeldung offen: Gesundheit, OpenAPI, Doku.
        #expect(await d.bearbeite(anfrage("GET", "/api/v1/gesundheit", token: nil), loopback).status == 200)
        #expect(await d.bearbeite(anfrage("GET", "/api/v1/openapi.json", token: nil), loopback).status == 200)
    }

    @Test("Nach 10 falschen Tokens je Adresse 429")
    func sperre() async throws {
        let d = try Probe.dienst()
        for _ in 0..<10 { _ = await d.bearbeite(anfrage("GET", "/api/v1/zustand", token: "falsch"), loopback) }
        #expect(await d.bearbeite(anfrage("GET", "/api/v1/zustand"), loopback).status == 429)
        let andere = Herkunft(adresse: "127.0.0.2", loopback: true, tls: false)
        #expect(await d.bearbeite(anfrage("GET", "/api/v1/zustand"), andere).status == 200)
    }

    @Test("Rolle lesen darf lesen, aber nicht steuern (REST 403, MCP -32013)")
    func rolle() async throws {
        let d = try Probe.dienst(rolle: .lesen)
        #expect(await d.bearbeite(anfrage("GET", "/api/v1/zustand"), loopback).status == 200)
        let r = await d.bearbeite(anfrage("POST", "/api/v1/befehle", json: ["befehl": "pause"]), loopback)
        #expect(r.status == 403)
        #expect(r.json["code"]?.text == "recht_fehlt")
        let m = MCPClient(d)
        let e = await m.werkzeug("wiedergabe_steuern", ["befehl": "pause"])
        #expect(e["error"]?["code"]?.ganz == HausCode.rolleFehlt)
        #expect(await d.bearbeite(anfrage("GET", "/api/v1/zugaenge"), loopback).status == 403)
    }

    @Test("Rolle steuern darf steuern, aber nicht verwalten")
    func steuern() async throws {
        let d = try Probe.dienst(rolle: .steuern)
        #expect(await d.bearbeite(anfrage("POST", "/api/v1/wiedergabe", json: ["adresse": "/a.mkv"]), loopback).status == 200)
        #expect(await d.bearbeite(anfrage("DELETE", "/api/v1/zuletzt"), loopback).status == 403)
        #expect(await d.bearbeite(anfrage("PATCH", "/api/v1/einstellungen", json: ["name": "app.autoplay", "wert": false]), loopback).status == 403)
    }

    @Test("Host: Loopback nur mit Loopback-Namen; LAN mit IP und .local, fremde Domain nie (DNS-Rebinding)")
    func host() async throws {
        let d = try Probe.dienst()
        for h in ["127.0.0.1", "localhost:47811", "[::1]:47811", "LOCALHOST"] {
            #expect(await d.bearbeite(anfrage("GET", "/api/v1/geraet", host: h), loopback).status == 200, "\(h)")
        }
        for h in ["evil.example", "evil.example:47811", "192.168.1.20:47811", "appletv.local"] {
            #expect(await d.bearbeite(anfrage("GET", "/api/v1/geraet", host: h), loopback).status == 403, "\(h)")
        }
        for h in ["192.168.1.20:47812", "wohnzimmer.local:47812", "[fe80::1]:47812"] {
            #expect(await d.bearbeite(anfrage("GET", "/api/v1/geraet", host: h), lanTLS).status == 200, "\(h)")
        }
        #expect(await d.bearbeite(anfrage("GET", "/api/v1/geraet", host: "evil.example"), lanTLS).status == 403)
        var ohne = anfrage("GET", "/api/v1/zustand")
        ohne.kopf["host"] = nil
        #expect(await d.bearbeite(ohne, loopback).status == 400)
    }

    @Test("Origin: jede Anfrage mit Origin ist 403, ausser er ist erlaubt")
    func origin() async throws {
        let d = try Probe.dienst()
        for o in ["http://evil.example", "http://localhost:3000", "null"] {
            let a = anfrage("POST", "/mcp", json: ["jsonrpc": "2.0", "id": 1, "method": "ping"], kopf: ["origin": o])
            #expect(await d.bearbeite(a, loopback).status == 403, "\(o)")
        }
        var k = Probe.konfiguration()
        k.erlaubteOrigins = ["http://localhost:6274"]
        let d2 = try Probe.dienst(konfiguration: k)
        let a = anfrage("GET", "/api/v1/zustand", kopf: ["origin": "http://localhost:6274"])
        #expect(await d2.bearbeite(a, loopback).status == 200)
    }

    @Test("Content-Type-Pflicht bei Koerper")
    func contentType() async throws {
        let d = try Probe.dienst()
        let a = anfrage("POST", "/api/v1/befehle", json: ["befehl": "pause"], kopf: ["content-type": "text/plain"])
        #expect(await d.bearbeite(a, loopback).status == 415)
    }
}

@Suite("Kopplung per PIN")
struct KopplungTests {
    let anfrageA = PairingAnfrage(geraetName: "Laptop", geraetArt: .rechner, plattform: "macos")

    @Test("Anfragen, PIN, Token mit Rolle steuern und Ablauf")
    func ablauf() throws {
        let uhr = Uhr()
        let l = Zugangsliste(ablage: SpeicherAblage(), jetzt: { uhr.jetzt })
        let k = Kopplung(zugaenge: l, jetzt: { uhr.jetzt })
        let v = try k.anfragen(anfrageA, adresse: "10.0.0.2")
        #expect(v.status == .wartet && v.codeLaenge == 6)
        let pin = try #require(k.offeneAnfrage?.pin)
        #expect(pin.count == 6 && pin.allSatisfy(\.isNumber))
        let e = try k.bestaetige(v.id, code: pin)
        #expect(e.rechte.map(\.rawValue) == ["lesen", "steuern"])
        guard case .gueltig(let z) = l.pruefe(e.token) else { Issue.record("Token gilt nicht"); return }
        #expect(z.ablauf != nil && z.herkunft == "kopplung")
        #expect(k.offeneAnfrage == nil)
        #expect(k.status(v.id)?.status == .gekoppelt)
        // Ein zweites Mal geht nicht.
        #expect(throws: SteuerFehler.self) { try k.bestaetige(v.id, code: pin) }
        uhr.weiter(Kopplung.tokenGueltigkeit + 1)
        #expect(l.pruefe(e.token) == .abgelaufen(z))
    }

    @Test("Fuenf falsche PINs verwerfen die Anfrage (410)")
    func fehlversuche() throws {
        let k = Kopplung(zugaenge: Zugangsliste(ablage: SpeicherAblage()))
        let v = try k.anfragen(anfrageA, adresse: "10.0.0.2")
        let pin = k.offeneAnfrage!.pin
        let falsch = pin == "000000" ? "111111" : "000000"
        for i in 1...Kopplung.maxFehlversuche {
            do {
                _ = try k.bestaetige(v.id, code: falsch)
                Issue.record("falsche PIN angenommen")
            } catch let f as SteuerFehler {
                #expect(f.status == (i < Kopplung.maxFehlversuche ? 400 : 410))
            }
        }
        #expect(k.offeneAnfrage == nil)
        #expect(throws: SteuerFehler.self) { try k.bestaetige(v.id, code: pin) }
    }

    @Test("Eine offene Anfrage zur Zeit, Grenze je Adresse, Ablauf nach 5 Minuten")
    func grenzen() throws {
        let uhr = Uhr()
        let k = Kopplung(zugaenge: Zugangsliste(ablage: SpeicherAblage()), jetzt: { uhr.jetzt })
        _ = try k.anfragen(anfrageA, adresse: "10.0.0.2")
        #expect(throws: SteuerFehler.self) { try k.anfragen(anfrageA, adresse: "10.0.0.3") }
        uhr.weiter(Kopplung.gueltigkeit + 1)
        #expect(k.offeneAnfrage == nil)
        for _ in 0..<4 {
            _ = try k.anfragen(anfrageA, adresse: "10.0.0.2")
            k.abbrechen()
        }
        do {
            _ = try k.anfragen(anfrageA, adresse: "10.0.0.2")
            Issue.record("Grenze je Adresse greift nicht")
        } catch let f as SteuerFehler { #expect(f.status == 429) }
        _ = try k.anfragen(anfrageA, adresse: "10.0.0.9")
    }

    @Test("Ueber den Dienst: POST /pairing, falscher Code, richtiger Code, Token steuert")
    @MainActor func ueberREST() async throws {
        let d = try Probe.dienst()
        let a = await d.bearbeite(anfrage("POST", "/api/v1/pairing", token: nil,
                                          json: ["geraet_name": "Skript", "geraet_art": "skript", "plattform": "macos"]), loopback)
        #expect(a.status == 201)
        let id = try #require(a.json["id"]?.text)
        let falsch = await d.bearbeite(anfrage("POST", "/api/v1/pairing/\(id)/bestaetigen", token: nil, json: ["code": "x"]), loopback)
        #expect(falsch.status == 400)
        let pin = try #require(d.kopplung.offeneAnfrage?.pin)
        let ok = await d.bearbeite(anfrage("POST", "/api/v1/pairing/\(id)/bestaetigen", token: nil, json: ["code": .text(pin)]), loopback)
        #expect(ok.status == 200)
        let token = try #require(ok.json["token"]?.text)
        #expect(await d.bearbeite(anfrage("POST", "/api/v1/befehle", token: token, json: ["befehl": "stopp"]), loopback).status == 200)
        #expect(await d.bearbeite(anfrage("GET", "/api/v1/zugaenge", token: token), loopback).status == 403)
    }
}

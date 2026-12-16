import FilmhortMCP
import FilmhortProtokoll
import Foundation
import Testing
@testable import FilmhortSteuerung

@MainActor
@Suite("REST und MCP aus demselben Katalog")
struct RESTUndMCPTests {
    @Test("Ein Befehl, zwei Wege: REST und MCP liefern dasselbe")
    func gleich() async throws {
        let app = AppAttrappe()
        let d = try Probe.dienst(app: app)
        _ = await d.bearbeite(anfrage("POST", "/api/v1/wiedergabe", json: ["adresse": "/a.mkv"]), loopback)
        let rest = await d.bearbeite(anfrage("POST", "/api/v1/befehle", json: ["befehl": "relativ", "sekunden": 30]), loopback)
        #expect(rest.status == 200)
        #expect(rest.json["zustand"]?["position"]?.zahl == 30)
        let m = MCPClient(d)
        let e = await m.werkzeug("wiedergabe_steuern", ["befehl": "relativ", "sekunden": 30])
        #expect(e["result"]?["structuredContent"]?["zustand"]?["position"]?.zahl == 60)
        #expect(app.position == 60)
    }

    @Test("Abfrageparameter nach Schema-Typ, Pfadparameter, 405 mit Allow, 404")
    func rest() async throws {
        let app = AppAttrappe()
        app.zuletzt = ["/filme/a.mkv", "/filme/b.mkv", "/musik/c.mka"]
        let d = try Probe.dienst(app: app)
        let s = await d.bearbeite(anfrage("GET", "/api/v1/suche?text=filme&grenze=1"), loopback)
        #expect(s.status == 200)
        #expect(s.json["treffer"]?.liste?.count == 1)
        let falsch = await d.bearbeite(anfrage("GET", "/api/v1/suche?grenze=viele"), loopback)
        #expect(falsch.status == 400)
        let m = await d.bearbeite(anfrage("PUT", "/api/v1/zustand"), loopback)
        #expect(m.status == 405)
        #expect(m.kopfzeile("Allow") == "GET")
        #expect(await d.bearbeite(anfrage("GET", "/api/v1/gibtsnicht"), loopback).status == 404)
        let z = d.zugaenge.alle[0]
        let (_, _) = try d.zugaenge.neu(name: "Weg", rolle: .lesen, gueltigFuer: nil, herkunft: "start", token: "weg")
        let weg = d.zugaenge.alle.first { $0.name == "Weg" }!
        let w = await d.bearbeite(anfrage("DELETE", "/api/v1/zugaenge/\(weg.id)"), loopback)
        #expect(w.status == 200)
        #expect(w.json["id"]?.text == weg.id)
        #expect(d.zugaenge.alle.map(\.id) == [z.id])
    }

    @Test("Fachliche Fehler: REST-Status aus SteuerFehler, MCP isError mit Meldung")
    func fehler() async throws {
        let d = try Probe.dienst()
        let r = await d.bearbeite(anfrage("POST", "/api/v1/befehle", json: ["befehl": "pause"]), loopback)
        #expect(r.status == 409)
        #expect(r.json["code"]?.text == "nichts_offen")
        let m = MCPClient(d)
        let e = await m.werkzeug("wiedergabe_steuern", ["befehl": "pause"])
        #expect(e["result"]?["isError"]?.bool == true)
        let quellen = await d.bearbeite(anfrage("POST", "/api/v1/wiedergabe", json: ["adresse": "/a", "titel_id": "t"]), loopback)
        #expect(quellen.status == 422)
        let steuerung = await d.bearbeite(anfrage("PATCH", "/api/v1/einstellungen", json: ["name": "steuerung.lan", "wert": true]), loopback)
        #expect(steuerung.status == 403)
        #expect(steuerung.json["code"]?.text == "nur_in_der_app")
    }

    @Test("Bildschirmfoto: REST liefert image/png, MCP base64")
    func bild() async throws {
        let d = try Probe.dienst()
        let r = await d.bearbeite(anfrage("GET", "/api/v1/bildschirmfoto"), loopback)
        #expect(r.status == 200)
        #expect(r.kopfzeile("Content-Type") == "image/png")
        #expect(r.koerper?.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]))
        let e = await MCPClient(d).werkzeug("bildschirmfoto")
        #expect(e["result"]?["structuredContent"]?["mime"]?.text == "image/png")
    }

    @Test("ansicht_bild: REST image/png mit Link und Bildschirm im Kopf, MCP mit link")
    func ansichtBild() async throws {
        let d = try Probe.dienst()
        let r = await d.bearbeite(anfrage("GET", "/api/v1/ansicht/bild?max_breite=64&pixel=true"), loopback)
        #expect(r.status == 200)
        #expect(r.kopfzeile("Content-Type") == "image/png")
        #expect(r.kopfzeile("X-Ansicht-Link") == "attrappe://auswahl")
        #expect(r.kopfzeile("X-Bildschirm") == "auswahl")
        let e = await MCPClient(d).werkzeug("ansicht_bild", ["max_hoehe": 100])
        #expect(e["result"]?["structuredContent"]?["link"]?.text == "attrappe://auswahl")
        // MCP: das PNG als eigener Bild-Inhalt (Kern, mcp.md 6.3), Base64 bleibt in structuredContent
        let inhalt = e["result"]?["content"]?.liste ?? []
        let bild = inhalt.first { $0["type"]?.text == "image" }
        #expect(bild?["mimeType"]?.text == "image/png")
        let png = bild?["data"]?.text.flatMap { Data(base64Encoded: $0) }
        #expect(png?.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]))
        #expect(bild?["data"]?.text == e["result"]?["structuredContent"]?["png_base64"]?.text)
        let foto = await MCPClient(d).werkzeug("bildschirmfoto", [:])
        #expect(foto["result"]?["content"]?.liste?.contains { $0["type"]?.text == "image" } == true)
    }

    @Test("Versatz: PATCH setzt, GET liest, ausserhalb ±5000 ist 400, leer ist 400")
    func versatz() async throws {
        let d = try Probe.dienst()
        let r = await d.bearbeite(anfrage("PATCH", "/api/v1/wiedergabe/versatz", json: ["ton_ms": 120]), loopback)
        #expect(r.status == 200)
        #expect(r.json["ton_ms"]?.ganz == 120 && r.json["untertitel_ms"]?.ganz == 0 && r.json["gespeichert"]?.bool == true)
        let g = await d.bearbeite(anfrage("GET", "/api/v1/wiedergabe/versatz"), loopback)
        #expect(g.json["ton_ms"]?.ganz == 120 && g.json["schritt_ms"]?.ganz == 10)
        let gross = await d.bearbeite(anfrage("PATCH", "/api/v1/wiedergabe/versatz", json: ["untertitel_ms": 6000]), loopback)
        #expect(gross.status == 400)
        let leer = await d.bearbeite(anfrage("PATCH", "/api/v1/wiedergabe/versatz", json: [:]), loopback)
        #expect(leer.status == 400)
        let m = await MCPClient(d).werkzeug("wiedergabe_versatz_setzen", ["untertitel_ms": -300])
        #expect(m["result"]?["structuredContent"]?["untertitel_ms"]?.ganz == -300)
    }

    @Test("Untertitel-Darstellung: Ebenen Wiedergabe > Einstellung > System, Farbnamen, Pruefung")
    func untertitelDarstellung() async throws {
        let d = try Probe.dienst()
        let g = await d.bearbeite(anfrage("GET", "/api/v1/untertitel/darstellung"), loopback)
        #expect(g.json["wirksam"]?["farbe"]?.text == "#FFFFFF" && g.json["quelle"]?["farbe"]?.text == "system")
        let e = await d.bearbeite(anfrage("PATCH", "/api/v1/untertitel/darstellung", json: ["groesse": 1.4, "dauerhaft": true]), loopback)
        #expect(e.json["wirksam"]?["groesse"]?.zahl == 1.4 && e.json["quelle"]?["groesse"]?.text == "einstellung")
        let w = await d.bearbeite(anfrage("PATCH", "/api/v1/untertitel/darstellung", json: ["farbe": "gelb", "position": "oben", "groesse": 0.8]), loopback)
        #expect(w.json["wirksam"]?["farbe"]?.text == "#FFE600" && w.json["quelle"]?["groesse"]?.text == "wiedergabe")
        #expect(w.json["einstellung"]?["groesse"]?.zahl == 1.4)
        let z = await d.bearbeite(anfrage("PATCH", "/api/v1/untertitel/darstellung", json: ["groesse": "system"]), loopback)
        #expect(z.json["wirksam"]?["groesse"]?.zahl == 1.4)
        for falsch: JSONWert in [["groesse": 3], ["farbe": "lila"], ["hintergrund": "bunt"], ["unbekannt": 1], [:]] {
            let f = await d.bearbeite(anfrage("PATCH", "/api/v1/untertitel/darstellung", json: falsch), loopback)
            #expect(f.status == 400, "\(falsch)")
        }
    }

    @Test("Schlummer: genau eins von minuten, bis, aus")
    func schlummer() async throws {
        let d = try Probe.dienst()
        let r = await d.bearbeite(anfrage("POST", "/api/v1/schlummer", json: ["minuten": 30]), loopback)
        #expect(r.status == 200 && r.json["aktiv"]?.bool == true && r.json["art"]?.text == "minuten")
        let zwei = await d.bearbeite(anfrage("POST", "/api/v1/schlummer", json: ["minuten": 30, "aus": true]), loopback)
        #expect(zwei.status == 400)
        let falsch = await d.bearbeite(anfrage("POST", "/api/v1/schlummer", json: ["bis": "morgen"]), loopback)
        #expect(falsch.status == 400)
        let aus = await d.bearbeite(anfrage("POST", "/api/v1/schlummer", json: ["aus": true]), loopback)
        #expect(aus.json["aktiv"]?.bool == false)
        let g = await d.bearbeite(anfrage("GET", "/api/v1/schlummer"), loopback)
        #expect(g.status == 200)
    }

    @Test("bild_im_bild: ohne Wiedergabe 409, sonst an und aus, leerer Koerper 400")
    func bildImBild() async throws {
        let d = try Probe.dienst()
        let g = await d.bearbeite(anfrage("GET", "/api/v1/bildimbild"), loopback)
        #expect(g.status == 200 && g.json["unterstuetzt"]?.bool == true && g.json["moeglich"]?.bool == false)
        let frueh = await d.bearbeite(anfrage("PATCH", "/api/v1/bildimbild", json: ["an": true]), loopback)
        #expect(frueh.status == 409)
        let leer = await d.bearbeite(anfrage("PATCH", "/api/v1/bildimbild", json: [:]), loopback)
        #expect(leer.status == 400)
        _ = await d.bearbeite(anfrage("POST", "/api/v1/wiedergabe", json: ["adresse": "https://example.org/a.mkv"]), loopback)
        let an = await d.bearbeite(anfrage("PATCH", "/api/v1/bildimbild", json: ["an": true, "automatisch": false]), loopback)
        #expect(an.status == 200 && an.json["aktiv"]?.bool == true && an.json["automatisch"]?.bool == false)
    }

    @Test("link_oeffnen fuehrt zur Ansicht, falsches Schema 400")
    func linkOeffnen() async throws {
        let d = try Probe.dienst()
        let r = await d.bearbeite(anfrage("POST", "/api/v1/link", json: ["url": "attrappe://einstellungen"]), loopback)
        #expect(r.status == 200)
        #expect(r.json["bildschirm"]?.text == "einstellungen")
        let f = await d.bearbeite(anfrage("POST", "/api/v1/link", json: ["url": "https://example.org"]), loopback)
        #expect(f.status == 400)
    }

    @Test("Haengt die App, kommt -32011 nach der Frist")
    func haengt() async throws {
        let w = Steuerwerkzeug(name: "haengt", titel: "h", beschreibung: "h", stufe: .lesen, ausgabe: [:], route: Route("GET", "/h"),
                               frist: .milliseconds(200)) { _ in
            try await Task.sleep(for: .seconds(5))
            return WerkzeugErgebnis(text: "nie")
        }
        let z = Zugang(id: "z", name: "t", rolle: .lesen, erstellt: Date(), ablauf: nil, herkunft: "start", salz: Data(), pruefsumme: Data())
        let start = ContinuousClock.now
        do {
            _ = try await Aufrufer.$aktuell.withValue(Aufrufer(zugang: z, adresse: nil, weg: "test")) { try await w.fuehreAus([:]) }
            Issue.record("keine Frist")
        } catch let f as RPCFehler {
            #expect(f.code == HausCode.appHaengt)
        }
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    @Test("Moderne Aera (2026-07-28) ohne Sitzung")
    func modern() async throws {
        let d = try Probe.dienst()
        let a = anfrage("POST", "/mcp", json: [
            "jsonrpc": "2.0", "id": 7, "method": "tools/call",
            "params": ["name": "zustand_lesen", "arguments": [:],
                       "_meta": ["io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientCapabilities": [:]]],
        ], kopf: ["mcp-protocol-version": "2026-07-28", "mcp-method": "tools/call", "mcp-name": "zustand_lesen"])
        let r = await d.bearbeite(a, loopback)
        #expect(r.status == 200)
        #expect(r.json["result"]?["structuredContent"]?["status"]?.text == "leer")
    }
}

@MainActor
@Suite("Golden tools/list")
struct GoldenTests {
    static let datei = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden/tools-list.json")

    /// Neu schreiben nach einer gewollten Aenderung am Katalog:
    ///     STEUERUNG_GOLDEN_NEU=1 swift test --filter Golden
    @Test("tools/list ist byte-gleich mit Golden/tools-list.json")
    func golden() async throws {
        let ist = await Probe.werkzeugliste(try Probe.dienst())
        if ProcessInfo.processInfo.environment["STEUERUNG_GOLDEN_NEU"] == "1" {
            try ist.write(to: Self.datei, atomically: true, encoding: .utf8)
            return
        }
        let soll = try String(contentsOf: Self.datei, encoding: .utf8)
        if ist != soll {
            let a = try JSONWert.lies(Data(ist.utf8)), b = try JSONWert.lies(Data(soll.utf8))
            Issue.record("tools/list weicht ab: \(a.abweichung(zu: b) ?? "Formatierung"). Gewollt? STEUERUNG_GOLDEN_NEU=1 swift test --filter Golden")
        }
    }
}

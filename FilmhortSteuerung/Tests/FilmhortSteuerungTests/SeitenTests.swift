import FilmhortProtokoll
import Foundation
import Testing
@testable import FilmhortSteuerung

/// Build 12 (Auftrag Engine 47): die Cockpit-Seite aus der App, nur wenn die App Seiten mitgibt (Testbetrieb).
@MainActor
@Suite("Seiten unter /cockpit/")
struct SeitenTests {
    static func mitSeiten() throws -> SteuerDienst {
        var k = Probe.konfiguration()
        k.seiten = ["index.html": SteuerSeite(mime: "text/html; charset=utf-8", text: "<!doctype html><title>x</title>"),
                    "cockpit.js": SteuerSeite(mime: "text/javascript; charset=utf-8", text: "1")]
        return try Probe.dienst(konfiguration: k)
    }

    @Test("Ohne Seiten (Kundenbuild): /cockpit/ gibt es nicht, der eigene Origin bleibt abgelehnt")
    func ohne() async throws {
        let d = try Probe.dienst()
        #expect(await d.bearbeite(anfrage("GET", "/cockpit/", token: nil), loopback).status == 404)
        let a = await d.bearbeite(anfrage("GET", "/api/v1/zustand", kopf: ["origin": "http://127.0.0.1:47811"]), loopback)
        #expect(a.status == 403)
        #expect(a.json["code"]?.text == "origin_abgelehnt")
    }

    @Test("Mit Seiten: Seite ohne Token, mit CSP und ohne Einbetten; unbekannte Datei 404, POST 405, /cockpit leitet um")
    func seite() async throws {
        let d = try Self.mitSeiten()
        let a = await d.bearbeite(anfrage("GET", "/cockpit/", token: nil), loopback)
        #expect(a.status == 200)
        #expect(a.kopfzeile("Content-Type") == "text/html; charset=utf-8")
        #expect(a.kopfzeile("Content-Security-Policy")?.contains("default-src 'none'") == true)
        #expect(a.kopfzeile("Content-Security-Policy")?.contains("frame-ancestors 'none'") == true)
        #expect(a.kopfzeile("X-Frame-Options") == "DENY")
        #expect(a.kopfzeile("Referrer-Policy") == "no-referrer")
        #expect(a.kopfzeile("Cache-Control") == "no-store")
        #expect(a.koerper.map { String(decoding: $0, as: UTF8.self) }?.hasPrefix("<!doctype html>") == true)
        #expect(await d.bearbeite(anfrage("GET", "/cockpit/cockpit.js?x=1", token: nil), loopback).kopfzeile("Content-Type") == "text/javascript; charset=utf-8")
        #expect(await d.bearbeite(anfrage("GET", "/cockpit/../api/v1/zustand", token: nil), loopback).status == 404)
        #expect(await d.bearbeite(anfrage("GET", "/cockpit/fehlt.js", token: nil), loopback).status == 404)
        #expect(await d.bearbeite(anfrage("POST", "/cockpit/", token: nil), loopback).status == 405)
        let um = await d.bearbeite(anfrage("GET", "/cockpit", token: nil), loopback)
        #expect(um.status == 308)
        #expect(um.kopfzeile("Location") == "/cockpit/")
    }

    @Test("Mit Seiten: nur der Origin der angesprochenen Adresse ist erlaubt, das Token bleibt Pflicht")
    func origin() async throws {
        let d = try Self.mitSeiten()
        let eigen = await d.bearbeite(anfrage("GET", "/api/v1/zustand", kopf: ["origin": "http://127.0.0.1:47811"]), loopback)
        #expect(eigen.status == 200)
        // Anderer Port, anderes Schema, fremde Seite: abgelehnt
        for o in ["http://127.0.0.1:9999", "https://127.0.0.1:47811", "http://evil.example", "null"] {
            #expect(await d.bearbeite(anfrage("GET", "/api/v1/zustand", kopf: ["origin": o]), loopback).status == 403)
        }
        #expect(await d.bearbeite(anfrage("GET", "/api/v1/zustand", token: nil, kopf: ["origin": "http://127.0.0.1:47811"]), loopback).status == 401)
        #expect(await d.bearbeite(anfrage("POST", "/mcp", kopf: ["origin": "http://evil.example"]), loopback).status == 403)
    }
}

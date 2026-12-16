import FilmhortMCP
import FilmhortProtokoll
import Foundation
import Testing
@testable import FilmhortSteuerung

@Suite("Haertung: Rate-Limit, Token-Erneuerung, Ressourcen")
@MainActor
struct HaertungTests {
    @Test("Drossel: suche 150 ms, zustand 1/s, sonst 20/s, je Zugang getrennt")
    func drossel() {
        let d = Drossel()
        var t = Date(timeIntervalSince1970: 1000)
        d.jetzt = { t }
        #expect(d.nimm(zugang: "a", werkzeug: "suche") == nil)
        #expect(d.nimm(zugang: "a", werkzeug: "suche") == nil)
        let w = d.nimm(zugang: "a", werkzeug: "suche")
        #expect(w != nil && abs(w! - 0.150) < 0.001)
        #expect(d.nimm(zugang: "b", werkzeug: "suche") == nil)
        t += 0.151
        #expect(d.nimm(zugang: "a", werkzeug: "suche") == nil)
        _ = d.nimm(zugang: "a", werkzeug: "zustand_lesen")
        _ = d.nimm(zugang: "a", werkzeug: "zustand_lesen")
        #expect(d.nimm(zugang: "a", werkzeug: "zustand_lesen").map { abs($0 - 1) < 0.001 } == true)
        for _ in 0..<20 { #expect(d.nimm(zugang: "a", werkzeug: "spuren_auflisten") == nil) }
        #expect(d.nimm(zugang: "a", werkzeug: "kapitel_auflisten") != nil)
        t += 0.051
        #expect(d.nimm(zugang: "a", werkzeug: "kapitel_auflisten") == nil)
    }

    @Test("REST 429 mit Retry-After, MCP Fehler -32015 mit retry_after_ms")
    func gedrosselt() async throws {
        let d = try Probe.dienst()
        for _ in 0..<2 { #expect(await d.bearbeite(anfrage("GET", "/api/v1/zustand"), loopback).status == 200) }
        let a = await d.bearbeite(anfrage("GET", "/api/v1/zustand"), loopback)
        #expect(a.status == 429)
        #expect(a.kopfzeile("Retry-After") == "1")
        #expect(a.json["code"]?.text == "zu_viele_aufrufe")
        let m = MCPClient(d)
        let r = await m.werkzeug("zustand_lesen")
        #expect(r["error"]?["code"]?.ganz == HausCode.gedrosselt)
        #expect((r["error"]?["data"]?["retry_after_ms"]?.ganz ?? 0) > 0)
    }

    @Test("POST /tokens/erneuern: neues Token, gleiche Rolle, altes gilt nicht mehr")
    func erneuern() async throws {
        let d = try Probe.dienst(rolle: .lesen)
        let a = await d.bearbeite(anfrage("POST", "/api/v1/tokens/erneuern"), loopback)
        #expect(a.status == 200)
        let neu = try #require(a.json["token"]?.text)
        #expect(neu != "test-token")
        #expect(a.json["zugang"]?["rolle"]?.text == "lesen")
        #expect(await d.bearbeite(anfrage("GET", "/api/v1/geraet"), loopback).status == 401)
        #expect(await d.bearbeite(anfrage("GET", "/api/v1/geraet", token: neu), loopback).status == 200)
    }

    @Test("Ressourcen: Liste, Vorlage, zustand/ansicht/suche lesen, unbekannte URI")
    func ressourcen() async throws {
        let d = try Probe.dienst()
        let m = MCPClient(d)
        let l = await m.rufe("resources/list")
        #expect(l["result"]?["resources"]?.liste?.compactMap { $0["uri"]?.text } == ["steuerung://zustand", "steuerung://ansicht"])
        let v = await m.rufe("resources/templates/list")
        #expect(v["result"]?["resourceTemplates"]?.liste?.first?["uriTemplate"]?.text == "steuerung://katalog/suche{?text,grenze}")
        for uri in ["steuerung://zustand", "steuerung://ansicht", "steuerung://katalog/suche?text=a&grenze=3"] {
            let r = await m.rufe("resources/read", ["uri": .text(uri)])
            let text = r["result"]?["contents"]?.liste?.first?["text"]?.text
            #expect(text.flatMap { try? JSONWert.lies(Data($0.utf8)) }?.objekt != nil, "\(uri): \(r.jsonText())")
        }
        let f = await m.rufe("resources/read", ["uri": "steuerung://gibtsnicht"])
        #expect(f["error"] != nil)
    }
}

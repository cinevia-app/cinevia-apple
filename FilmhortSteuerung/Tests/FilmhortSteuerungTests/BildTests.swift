import FilmhortMCP
import FilmhortProtokoll
import Foundation
import Testing
@testable import FilmhortSteuerung

/// Build 12 (Auftrag Engine 47): JPEG fuer bildschirmfoto/ansicht_bild, Kopfzeilen neben dem Bild, haeufige Bilder nur
/// mit Rolle steuern.
@MainActor
@Suite("Bild: JPEG, Kopfzeilen, Takt je Rolle")
struct BildTests {
    @Test("format=jpeg: REST image/jpeg mit Dauer und Hinweis im Kopf, PNG bleibt Vorgabe, unbekanntes Format 400")
    func jpeg() async throws {
        let d = try Probe.dienst()
        let j = await d.bearbeite(anfrage("GET", "/api/v1/ansicht/bild?max_breite=64&format=jpeg&qualitaet=0.5"), loopback)
        #expect(j.status == 200)
        #expect(j.kopfzeile("Content-Type") == "image/jpeg")
        #expect(j.koerper?.prefix(3) == Data([0xFF, 0xD8, 0xFF]))
        #expect(j.kopfzeile("X-Ansicht-Link") == "attrappe://auswahl")
        #expect(j.kopfzeile("X-Bild-Ms") == "0.1")
        #expect(j.kopfzeile("X-Bild-Hauptthread-Ms") == "0.1")
        #expect(j.kopfzeile("X-Bild-Teile") == "zeichnen 0.1, videopuffer 0, rest 0; wandeln 0, skalieren 0, kodieren 0")
        #expect(j.kopfzeile("X-Bild-Hinweis")?.hasPrefix("Attrappe (JPEG") == true)
        let p = await d.bearbeite(anfrage("GET", "/api/v1/ansicht/bild?format=png"), loopback)
        #expect(p.kopfzeile("Content-Type") == "image/png")
        #expect(await d.bearbeite(anfrage("GET", "/api/v1/ansicht/bild?format=gif"), loopback).status == 400)
        #expect(await d.bearbeite(anfrage("GET", "/api/v1/ansicht/bild?format=jpeg&qualitaet=2"), loopback).status == 400)
        let foto = await d.bearbeite(anfrage("GET", "/api/v1/bildschirmfoto?format=jpeg"), loopback)
        #expect(foto.kopfzeile("Content-Type") == "image/jpeg")
        #expect(foto.kopfzeile("X-Ansicht-Link") == nil)
    }

    @Test("MCP: ohne format unveraendert PNG; mit format jpeg Bild-Inhalt image/jpeg, mime sagt es")
    func mcp() async throws {
        let d = try Probe.dienst()
        let m = MCPClient(d)
        let alt = await m.werkzeug("ansicht_bild", [:])
        #expect(alt["result"]?["structuredContent"]?["mime"]?.text == "image/png")
        let e = await m.werkzeug("ansicht_bild", ["format": "jpeg"])
        #expect(e["result"]?["structuredContent"]?["mime"]?.text == "image/jpeg")
        let bild = (e["result"]?["content"]?.liste ?? []).first { $0["type"]?.text == "image" }
        #expect(bild?["mimeType"]?.text == "image/jpeg")
        #expect(bild?["data"]?.text == e["result"]?["structuredContent"]?["png_base64"]?.text)
    }

    @Test("BildTakt: zehn Bilder in 10 s, das elfte wartet, bis das erste aus dem Fenster faellt; je Zugang getrennt")
    func takt() {
        let t = BildTakt()
        var jetzt = Date(timeIntervalSince1970: 1000)
        t.jetzt = { jetzt }
        for _ in 0 ..< 10 {
            #expect(t.nimm(zugang: "a") == nil)
            jetzt += 0.5
        }
        // 5 s nach dem ersten: noch 5 s warten
        let warte = t.nimm(zugang: "a")
        #expect(warte != nil && abs(warte! - 5) < 0.01)
        #expect(t.nimm(zugang: "b") == nil)
        jetzt += 5.01
        #expect(t.nimm(zugang: "a") == nil)
        #expect(t.nimm(zugang: "a") != nil)
    }

    @Test("Rolle lesen ueber REST: das elfte Bild in 10 s ist 429 bild_zu_haeufig mit Retry-After; steuern und MCP nicht")
    func rolle() async throws {
        let d = try Probe.dienst(rolle: .lesen)
        try d.zugaenge.neu(name: "Steuern", rolle: .steuern, gueltigFuer: nil, herkunft: "start", token: "steuern")
        for i in 0 ..< 10 {
            let r = await d.bearbeite(anfrage("GET", i % 2 == 0 ? "/api/v1/ansicht/bild" : "/api/v1/bildschirmfoto"), loopback)
            #expect(r.status == 200, "Bild \(i + 1)")
        }
        let zuviel = await d.bearbeite(anfrage("GET", "/api/v1/ansicht/bild?format=jpeg"), loopback)
        #expect(zuviel.status == 429)
        #expect(zuviel.json["code"]?.text == "bild_zu_haeufig")
        #expect((zuviel.kopfzeile("Retry-After").flatMap(Int.init) ?? 0) >= 1)
        // Dieselbe App, Zugang mit steuern: kein Takt (nur das allgemeine Rate-Limit, 20 Marken Vorrat)
        for _ in 0 ..< 12 {
            #expect(await d.bearbeite(anfrage("GET", "/api/v1/ansicht/bild", token: "steuern"), loopback).status == 200)
        }
        // MCP unveraendert: auch mit Rolle lesen weiter ein Bild
        let e = await MCPClient(d).werkzeug("ansicht_bild", [:])
        #expect(e["result"]?["structuredContent"]?["mime"]?.text == "image/png")
    }
}

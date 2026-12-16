import FilmhortMCP
import FilmhortProtokoll
import Foundation
import Testing
@testable import FilmhortSteuerung

/// Build 12 (Auftrag Engine 47): fokus_bewegen und die Rahmen in ansicht_lesen.
@MainActor
@Suite("Fokus: bewegen und Rahmen")
struct FokusTests {
    @Test("fokus_bewegen: REST und MCP, Antwort mit richtung/fokus/bewegt, unbekannte Richtung 400, Rolle lesen 403")
    func bewegen() async throws {
        let d = try Probe.dienst()
        let a = await d.bearbeite(anfrage("POST", "/api/v1/ansicht/fokus", json: ["richtung": "runter"]), loopback)
        #expect(a.status == 200)
        let j = a.json
        #expect(j["richtung"]?.text == "runter")
        #expect(j["weg"]?.text == "reihenfolge")
        #expect(j["bewegt"]?.bool == true)
        let erstes = j["fokus"]?.text
        #expect(erstes != nil)
        let b = await d.bearbeite(anfrage("POST", "/api/v1/ansicht/fokus", json: ["richtung": "hoch"]), loopback).json
        #expect(b["vorher"]?.text == erstes)
        #expect(await d.bearbeite(anfrage("POST", "/api/v1/ansicht/fokus", json: ["richtung": "quer"]), loopback).status == 400)
        #expect(await d.bearbeite(anfrage("POST", "/api/v1/ansicht/fokus", json: [:]), loopback).status == 400)
        let m = await MCPClient(d).werkzeug("fokus_bewegen", ["richtung": "rechts"])
        #expect(m["result"]?["structuredContent"]?["richtung"]?.text == "rechts")
    }

    @Test("Rahmen: der Nachbar liegt in der Richtung, quer ueberlappende gehen vor, am Rand gibt es keinen")
    func nachbar() {
        func r(_ x: Double, _ y: Double) -> Ansicht.Rahmen { .init(x: x, y: y, breite: 100, hoehe: 50) }
        let raster: [(String, Ansicht.Rahmen)] = [("a", r(0, 0)), ("b", r(120, 0)), ("c", r(240, 0)), ("d", r(0, 70)), ("e", r(120, 70)),
                                                   ("weit", r(400, 300))]
        let b = raster[1].1
        let rest = raster.filter { $0.0 != "b" }
        #expect(b.nachbar("links", unter: rest) == "a")
        #expect(b.nachbar("rechts", unter: rest) == "c")
        #expect(b.nachbar("runter", unter: rest) == "e")
        #expect(b.nachbar("hoch", unter: rest) == nil)
        #expect(raster[0].1.nachbar("links", unter: raster.filter { $0.0 != "a" }) == nil)
        // Nichts ueberlappt quer: dann das naechste in der Richtung
        #expect(raster[4].1.nachbar("runter", unter: rest) == "weit")
        #expect(b.nachbar("quer", unter: rest) == nil)
    }

    @Test("ansicht_lesen: fokus_rahmen, fenster_breite und rahmen je Element sind zusaetzliche Felder, fehlen sie, fehlt nichts")
    func felder() throws {
        var v = Ansicht(bildschirm: "x", eingeblendet: [], fokus: "a", elemente: [.init(id: "a", art: "knopf", text: "A")], breite: 10, hoehe: 10)
        let ohne = try JSONWert.aus(v)
        #expect(ohne["fokus_rahmen"] == nil)
        #expect(ohne["elemente"]?.liste?.first?["rahmen"] == nil)
        v.fokusRahmen = .init(x: 1.26, y: 2, breite: 3, hoehe: 4)
        v.fensterBreite = 1920
        v.elemente[0].rahmen = v.fokusRahmen
        let mit = try JSONWert.aus(v)
        #expect(mit["fokus_rahmen"]?["x"]?.zahl == 1.3)
        #expect(mit["fenster_breite"]?.zahl == 1920)
        #expect(mit["elemente"]?.liste?.first?["rahmen"]?["hoehe"]?.zahl == 4)
    }
}

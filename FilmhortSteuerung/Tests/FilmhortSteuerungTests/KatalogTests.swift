import FilmhortMCP
import FilmhortProtokoll
import Foundation
import Testing
@testable import FilmhortSteuerung

@MainActor
@Suite("Katalog")
struct KatalogTests {
    let katalog = try! Probe.dienst().katalog

    @Test("Grenzen: hoechstens 100 Werkzeuge, Namen <= 63 Zeichen, eindeutig, snake_case")
    func grenzen() {
        #expect(katalog.werkzeuge.count <= SteuerKatalog.maxWerkzeuge)
        #expect(katalog.werkzeuge.count >= 25)
        let namen = katalog.werkzeuge.map(\.name)
        #expect(Set(namen).count == namen.count)
        for n in namen {
            #expect(n.count <= SteuerKatalog.maxNamenslaenge, "\(n)")
            #expect(n.allSatisfy { $0.isLowercase || $0.isNumber || $0 == "_" }, "\(n)")
        }
    }

    @Test("Die Werkzeuge aus dem Auftrag sind alle da")
    func auftrag() {
        let soll = ["zustand_lesen", "wiedergabe_starten", "wiedergabe_steuern", "spuren_auflisten", "kapitel_auflisten",
                    "diagnose_lesen", "ansicht_lesen", "ansicht_navigieren", "suche", "server_verbinden", "server_koppeln",
                    "server_liste", "einstellungen_lesen", "einstellungen_setzen", "geraet_info", "bildschirmfoto", "protokoll_lesen",
                    "tonspur_waehlen", "untertitel_waehlen", "glaettung_lesen", "glaettung_setzen"]
        for n in soll { #expect(katalog.werkzeug(n) != nil, "\(n) fehlt") }
    }

    @Test("Stufe bestimmt annotations, Lese-Werkzeuge haben outputSchema, Destruktives braucht verwalten")
    func stufen() {
        for w in katalog.werkzeuge {
            let h = w.hinweise
            #expect(h.nurLesend == (w.stufe == .lesen), "\(w.name)")
            #expect(h.zerstoerend == (w.stufe == .destruktiv), "\(w.name)")
            // token_erneuern: jeder Zugang darf sein eigenes Token erneuern, auch mit Rolle lesen.
            if w.name != "token_erneuern" { #expect(w.rolle >= w.stufe.mindestrolle, "\(w.name)") }
            if w.stufe == .lesen { #expect(w.ausgabe != nil, "\(w.name) ohne outputSchema") }
            if w.stufe == .destruktiv { #expect(w.rolle == .verwalten, "\(w.name)") }
            if w.stufe == .lesen { #expect(["GET"].contains(w.route.methode), "\(w.name): lesend, aber \(w.route.methode)") }
            #expect(w.eingabe["type"]?.text == "object", "\(w.name)")
        }
    }

    @Test("REST-Routen sind eindeutig, Pfadparameter stehen im Eingabeschema")
    func routen() {
        var gesehen = Set<String>()
        for w in katalog.werkzeuge {
            let s = "\(w.route.methode) \(w.route.pfad)"
            #expect(!gesehen.contains(s), "\(s) doppelt")
            gesehen.insert(s)
            for p in w.route.parameter {
                #expect(w.eingabe["properties"]?[p] != nil, "\(w.name): Pfadparameter \(p) fehlt im Schema")
                #expect(w.eingabe["required"]?.liste?.contains(.text(p)) == true, "\(w.name): \(p) nicht Pflicht")
            }
        }
    }

    @Test("OpenAPI hat je Werkzeug eine Operation mit operationId = Name")
    func openapi() {
        let o = OpenAPI.erzeuge(katalog, konfiguration: Probe.konfiguration())
        #expect(o["openapi"]?.text == "3.1.0")
        var ids: [String] = []
        for (_, pfad) in o["paths"]?.objekt ?? [:] {
            for (_, op) in pfad.objekt ?? [:] { if let id = op["operationId"]?.text { ids.append(id) } }
        }
        for w in katalog.werkzeuge { #expect(ids.contains(w.name), "\(w.name)") }
        #expect(ids.contains("pairingAnfragen"))
    }
}

/// Die Schemas, die es im Protokoll gibt, muessen dieselben Felder haben wie die Typen aus
/// FilmhortProtokoll (die selbst gegen openapi.yaml getestet sind).
@Suite("Schemas gegen FilmhortProtokoll")
struct SchemaTests {
    func felder(_ w: JSONWert) -> Set<String> { Set(w.objekt?.keys.map { $0 } ?? []) }
    func eigenschaften(_ s: JSONWert) -> Set<String> { Set(s["properties"]?.objekt?.keys.map { $0 } ?? []) }

    @Test func wiedergabezustand() throws {
        let z = Wiedergabezustand(status: .spielt, titelId: "t", dateiId: "d", position: 1, dauer: 2, audioSpur: 1, untertitelSpur: 2,
                                  meldung: "m", lautstaerke: 0.5, zeit: "2026-11-08T00:00:00Z")
        #expect(felder(try JSONWert.aus(z)) == eigenschaften(Schemas.wiedergabezustand))
    }

    @Test func steuerbefehl() throws {
        let b = Steuerbefehl(befehl: .springen, position: 1, sekunden: 2, kapitel: 3, spur: 4, wert: 0.5)
        #expect(felder(try JSONWert.aus(b)) == eigenschaften(Schemas.steuerbefehl))
        #expect(Schemas.steuerbefehl["properties"]?["befehl"]?["enum"]?.liste?.count == Befehl.bekannt.count)
    }

    @Test func quittungUndGeraet() throws {
        let q = BefehlQuittung(befehlId: "b", geraetId: "g", zugestelltAm: "2026-11-08T00:00:00Z")
        #expect(felder(try JSONWert.aus(q)) == eigenschaften(Schemas.befehlQuittung))
        let f = Faehigkeiten(container: ["mkv"], video: ["hevc"], hdr: ["hdr10"], audio: ["ac3"], audioDurchreichen: [], untertitel: [],
                             maxBitrate: 1, maxAufloesung: .init(breite: 1, hoehe: 1), bildraten: [24])
        #expect(felder(try JSONWert.aus(f)) == eigenschaften(Schemas.faehigkeiten))
        let g = Geraet(id: "g", name: "n", art: .tv, plattform: "tvos", verbunden: true, zuletztVerbunden: "2026-11-08T00:00:00Z",
                       steuerbar: true, faehigkeiten: f, zustand: Wiedergabezustand(status: .leer, zeit: "2026-11-08T00:00:00Z"))
        #expect(felder(try JSONWert.aus(g)) == eigenschaften(Schemas.geraet))
    }

    @Test("Ausgaben der Attrappe passen zu ihren outputSchemas")
    @MainActor func ausgaben() async throws {
        let app = AppAttrappe()
        let d = try Probe.dienst(app: app)
        _ = try await app.starte(Wiedergabeauftrag(quelle: .adresse("/a.mkv")))
        let wer = Aufrufer(zugang: d.zugaenge.alle[0], adresse: nil, weg: "test")
        for w in d.katalog.werkzeuge where w.stufe == .lesen {
            // im Takt der Drossel (20 Marken Vorrat, dann eine je 50 ms); es sind mehr als 20 Lese-Werkzeuge
            try await Task.sleep(for: .milliseconds(55))
            // Lese-Werkzeuge mit Pflichteingabe bekommen ein Beispiel aus der Attrappe
            let eingabe: JSONWert = ["quelle_befunde_lesen": ["quelle": "qu-1"]][w.name] ?? [:]
            let e = try await Aufrufer.$aktuell.withValue(wer) { try await w.fuehreAus(eingabe) }
            guard let s = e.struktur, let schema = w.ausgabe else { continue }
            #expect(SchemaPruefer.pruefe(s, gegen: schema).isEmpty, "\(w.name): \(SchemaPruefer.pruefe(s, gegen: schema))")
        }
    }
}

import Foundation
import Testing
@testable import CineviaEngine

@Suite("Diagnose-Protokoll (Engine 53)")
struct MesslaufProtokollTests {
    func ordner() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("diag-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    func werte(position: Double = 10, zustand: String = "spielt", stocker: Int = 0, stockerMs: Double = 0,
               verworfen: Int? = 0, vorsprung: Double? = 3, demux: Double? = 20, demuxMBs: Double = 10,
               netz: Double = 80, cpu: Double? = 50, puffert: Bool = false) -> WiedergabeMesswerte {
        let a = WiedergabeZaehler.Stand()
        var w = WiedergabeMesser.werte(WiedergabeMesser.Engine(position: position, zustand: zustand), alt: a, neu: a, dt: 1,
                                       cpu: cpu, verworfenVorher: nil)
        w.stocker = stocker; w.stockerMs = stockerMs; w.verworfen = verworfen; w.vorsprungBild = vorsprung
        w.vorsprungTon = vorsprung.map { $0 + 1 }; w.demuxMsJeMB = demux; w.demuxMBs = demuxMBs; w.erhaltenMbit = netz
        w.puffert = puffert
        return w
    }

    func zeilen(_ u: URL) throws -> [[String: Any]] {
        try String(contentsOf: u, encoding: .utf8).split(separator: "\n").map {
            try #require(try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
    }

    @Test func jsonLinesMitKopfMesswertenEreignissen() throws {
        let o = try ordner()
        let beginn = Date(timeIntervalSince1970: 1_800_000_000)
        let p = try MesslaufProtokoll(ordner: o, name: MesslaufProtokoll.name(zeit: beginn, titel: "The Odyssey (UHD)"),
                                      beginn: beginn)
        #expect(p.datei.lastPathComponent.hasSuffix("-The-Odyssey-UHD.jsonl"))
        let kopf = DiagnoseKopf(geraet: "Buero", modell: "AppleTV6,2", system: "tvOS 26.2", appVersion: "0.3.0", appBuild: "13",
                                appCommit: "abc1234", konfiguration: "Release-Test", serverName: "Pi", serverVersion: "0.9",
                                titelId: "tit-1", titel: "The Odyssey",
                                fassung: .init(datei: "dat-1", container: "img", aufloesung: "3840x2160", codec: "hevc",
                                               hdr: ["hdr10"], ton: ["truehd 8ch de"]),
                                hlsAbbild: false, argumente: ["-diag.abspielen", "tit-1"])
        p.kopf(kopf, jetzt: beginn)
        p.ereignis(DiagnoseEreignis("start", text: "tit-1"), jetzt: beginn.addingTimeInterval(0.5))
        p.messwerte(werte(), jetzt: beginn.addingTimeInterval(1.04))
        p.ereignis(DiagnoseEreignis("stocker", position: 12, dauerMs: 850), jetzt: beginn.addingTimeInterval(2))
        p.schliessen()
        #expect(!p.offen)
        p.ereignis(DiagnoseEreignis("nach dem schliessen"))
        let z = try zeilen(p.datei)
        #expect(z.count == 4 && p.zeilen == 4)
        #expect(z[0]["art"] as? String == "kopf" && z[0]["modell"] as? String == "AppleTV6,2" && z[0]["app_commit"] as? String == "abc1234")
        #expect((z[0]["fassung"] as? [String: Any])?["aufloesung"] as? String == "3840x2160")
        #expect(z[1]["ereignis"] as? String == "start" && z[1]["t"] as? Double == 0.5)
        // Messwerte mit den Schluesseln der Log-Zeile aus Engine 52
        #expect(z[2]["art"] as? String == "messwerte" && z[2]["t"] as? Double == 1.0)
        for k in ["pos", "netz_er_mbit", "demux_ms_je_mb", "demux_mb_s", "voll_ms", "hunger", "vorsprung_bild_s", "stocker",
                  "stocker_ms", "verworfen_s", "cpu_prozent", "thermik", "netz_warte_ms", "netzpuffer_mb"] {
            #expect(z[2][k] != nil, "Schluessel \(k) fehlt")
        }
        #expect(z[2]["demux_ms_je_mb"] as? Double == 20 && z[2]["netz_er_mbit"] as? Double == 80)
        #expect(z[3]["dauer_ms"] as? Double == 850 && z[3]["position"] as? Double == 12)
        #expect(z.allSatisfy { ($0["uhr"] as? String)?.contains("T") == true })
    }

    @Test func aufraeumenBehaeltDieNeuesten() throws {
        let o = try ordner()
        for i in 0..<25 { FileManager.default.createFile(atPath: o.appendingPathComponent(String(format: "20261212-1200%02d-x.jsonl", i)).path, contents: nil) }
        FileManager.default.createFile(atPath: o.appendingPathComponent("letzter-lauf.json").path, contents: nil)
        // Neues Protokoll: 19 alte bleiben, dazu das neue = 20
        let p = try MesslaufProtokoll(ordner: o, name: "20261212-130000-neu")
        p.schliessen()
        let namen = try FileManager.default.contentsOfDirectory(atPath: o.path)
        let jsonl = namen.filter { $0.hasSuffix(".jsonl") }.sorted()
        #expect(jsonl.count == 20)
        #expect(jsonl.first == "20261212-120006-x.jsonl" && jsonl.last == "20261212-130000-neu.jsonl")
        #expect(namen.contains("letzter-lauf.json"))
        // Bilder: hoechstens 50
        let b = o.appendingPathComponent("bilder")
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)
        for i in 0..<53 { FileManager.default.createFile(atPath: b.appendingPathComponent(String(format: "b-%03d.png", i)).path, contents: nil) }
        #expect(MesslaufProtokoll.aufraeumen(ordner: b, endung: "png", behalten: 50) == ["b-000.png", "b-001.png", "b-002.png"])
    }

    @Test func zusammenfassungUeberMehrereDateien() throws {
        var a = DiagnoseAuswertung(art: "abspielen", titelId: "tit-1", dateiId: "dat-1")
        // Laden zaehlt nicht in Vorsprung/Netz
        a.messwerte(werte(position: 0, zustand: "laedt", vorsprung: 0, netz: 300))
        a.messwerte(werte(position: 1, stocker: 0, verworfen: 2, vorsprung: 4, demux: 10, netz: 60, cpu: 40))
        a.messwerte(werte(position: 2, stocker: 1, stockerMs: 400, verworfen: 5, vorsprung: 0.2, demux: 30, netz: 100, cpu: 60, puffert: true))
        a.messwerte(werte(position: 3, stocker: 1, stockerMs: 900, verworfen: 6, vorsprung: 2, demux: 20, netz: 80, cpu: 50))
        // Rueckfall: neue Datei, Zaehler der Engine beginnen wieder bei 0
        a.messwerte(werte(position: 3, zustand: "laedt", stocker: 0, stockerMs: 0, verworfen: 0, demux: nil, demuxMBs: 0))
        a.messwerte(werte(position: 4, stocker: 1, stockerMs: 300, verworfen: 1, vorsprung: 3, demux: 0.4, demuxMBs: 0.2, netz: 90, cpu: 70))
        a.stockerEnde(ms: 950)
        a.weg = "eigene"
        a.rueckfall = "HLS: -12927"
        a.fehler = ["beispiel"]
        let beginn = Date(timeIntervalSince1970: 1_800_000_000)
        let z = a.ergebnis("ok", beginn: beginn, ende: beginn.addingTimeInterval(65.04))
        #expect(z.sekunden == 6 && z.dauerS == 65)
        #expect(z.stockerAnzahl == 2 && z.stockerSummeMs == 1200 && z.stockerLaengsterMs == 950)
        #expect(z.verworfen == 7)
        // Vorsprung aus den drei spielenden Sekunden ohne Puffern: 4, 2, 3
        #expect(z.vorsprungBildS == DiagnoseKennzahl(mittel: 3, min: 2, max: 4, n: 3))
        #expect(z.netzMbit?.mittel == 76.667 && z.netzMbit?.min == 60)
        // Demux nur aus Sekunden mit mindestens 0,5 MB (laden mit 10 MB/s zaehlt, 0,2 MB/s nicht)
        #expect(z.demuxMsJeMB?.n == 4 && z.demuxMsJeMB?.min == 10 && z.demuxMsJeMB?.max == 30)
        #expect(z.cpuProzent?.min == 40 && z.cpuProzent?.max == 70)
        #expect(z.positionStart == 0 && z.positionEnde == 4)
        let text = z.zeilen.joined(separator: "\n")
        #expect(text.contains("Stocker 2") && text.contains("Rueckfall: HLS: -12927") && text.contains("Fehler: beispiel"))

        let o = try ordner().appendingPathComponent("Diagnose/letzter-lauf.json")
        try DiagnoseAuswertung.schreibe(z, nach: o)
        let roh = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: o)) as? [String: Any])
        for k in ["ergebnis", "dauer_s", "stocker_anzahl", "stocker_summe_ms", "vorsprung_bild_s", "demux_ms_je_mb", "demux_mb_s",
                  "netz_mbit", "verworfen", "cpu_prozent", "weg", "fehler"] {
            #expect(roh[k] != nil, "Schluessel \(k) fehlt")
        }
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        #expect(try d.decode(DiagnoseZusammenfassung.self, from: Data(contentsOf: o)) == z)
    }

    @Test func stockerImAnlaufGetrenntUndZwischenstand() {
        var a = DiagnoseAuswertung(art: "abspielen", titelId: "tit-1887")
        // Wie am A10X (Blu-ray ab 900 s): ein langer und acht kurze im Anlauf
        a.stockerEnde(ms: 800, imAnlauf: true)
        for _ in 0..<8 { a.stockerEnde(ms: 12.5, imAnlauf: true) }
        a.stockerEnde(ms: 300)
        a.phase = "laeuft"
        a.appZustand = "aktiv"
        let z = a.ergebnis("laeuft", beginn: Date(timeIntervalSince1970: 1_800_000_000), ende: nil,
                           jetzt: Date(timeIntervalSince1970: 1_800_000_042))
        #expect(z.stockerAnlaufAnzahl == 9 && z.stockerAnlaufMs == 900 && z.stockerLaengsterMs == 800)
        #expect(z.dauerS == 42 && z.phase == "laeuft" && z.aktualisiert == "2027-01-15T08:00:42Z")
        let text = z.zeilen.joined(separator: "\n")
        #expect(text.contains("davon im Anlauf 9 (0.9 s)") && text.contains("Phase laeuft"))
    }

    @Test func ohneMesswerteKeineKennzahlen() {
        var a = DiagnoseAuswertung(art: "abspielen", titelId: "tit-1")
        a.systemSchlief = true
        a.appZustandBeimStart = "hintergrund"
        a.fehler = ["Start gescheitert"]
        let z = a.ergebnis("kein_start", beginn: Date(), ende: nil)
        #expect(z.vorsprungBildS == nil && z.verworfen == nil && z.stockerAnzahl == 0 && z.sekunden == 0)
        #expect(z.zeilen.contains { $0.contains("System schlief") })
    }
}

@Suite("Diagnose-Startargumente (Engine 53)")
struct DiagnoseAuftragTests {
    @Test func ohneDiagArgumenteNichts() {
        #expect(DiagnoseAuftrag.aus(["Cinevia", "-app.hls_abbild", "NO", "-titel", "x"]) == nil)
    }

    @Test func abspielenMitAllem() throws {
        let a = try #require(DiagnoseAuftrag.aus(["F", "-diag.abspielen", "tit-7", "-diag.fassung", "dat-9", "-diag.ab", "600",
                                                  "-diag.dauer", "120", "-diag.protokoll", "1", "-diag.bilder", "15", "-app.hls_abbild", "NO"]))
        #expect(a.titel == "tit-7" && a.fassung == "dat-9" && a.ab == 600 && a.dauer == 120 && a.protokoll && a.bilderAlle == 15)
        #expect(a.art == "abspielen" && a.maengel.isEmpty && !a.fortschritt && a.warten == 20)
    }

    @Test func seiteUndMaengel() throws {
        let a = try #require(DiagnoseAuftrag.aus(["F", "-diag.seite", "bibliothek", "-diag.bilder", "0.1", "-diag.dauer", "0"]))
        #expect(a.art == "seite" && a.bilderAlle == nil && a.dauer == nil && !a.protokoll && a.maengel.isEmpty)
        #expect(DiagnoseAuftrag.aus(["F", "-diag.seite", "titel:tit-1"])?.maengel.isEmpty == true)
        #expect(DiagnoseAuftrag.aus(["F", "-diag.seite", "keller"])?.maengel.first?.contains("unbekannte Seite") == true)
        #expect(DiagnoseAuftrag.aus(["F", "-diag.fassung", "dat-1"])?.maengel == ["-diag.fassung ohne -diag.abspielen"])
        #expect(DiagnoseAuftrag.aus(["F", "-diag.protokoll", "1"])?.art == "protokoll")
    }
}

@Suite("Messlauf Begleitton (Engine 54)")
struct MesslaufBegleittonTests {
    @Test func schritteUndWach() throws {
        let a = try #require(DiagnoseAuftrag.aus(["App", "-diag.abspielen", "tit-1888", "-diag.spulen", "4000", "-diag.kapitel", "12",
                                                  "-diag.schritt", "25", "-diag.wach", "30"]))
        #expect(a.spulen == 4000 && a.kapitel == 12 && a.schritt == 25 && a.wach == 30 && a.versatzMessen)
        let b = try #require(DiagnoseAuftrag.aus(["App", "-diag.abspielen", "tit-1", "-diag.kapitel", "0", "-diag.versatz", "0"]))
        #expect(b.kapitel == nil && b.wach == 15 && b.schritt == 20 && !b.versatzMessen)
        #expect(try #require(DiagnoseAuftrag.aus(["App", "-diag.seite", "start", "-diag.spulen", "10"])).maengel.count == 1)
        #expect(try #require(DiagnoseAuftrag.aus(["App", "-diag.seite", "start", "-diag.wach", "0"])).wach == 0)
    }

    /// Versatz je Ereignis: im Ziel kein Fehler, ueber 20 ms oder unsicher ein Fehler; Ton aus derselben Datei zaehlt nicht
    @Test func versatzInDerZusammenfassung() throws {
        var a = DiagnoseAuswertung(art: "abspielen", titelId: "tit-1888")
        a.tonweg = "begleitton_eigene"
        a.wachMin = 15
        a.versatz(DiagnoseVersatz(ereignis: "start", messung: .init(position: 900.04, versatzMs: 0.67, guete: 0.99,
                                                                    methode: "begleitton_gegen_original"),
                                  tonweg: "begleitton_eigene", tonStartMs: 3.2))
        a.versatz(DiagnoseVersatz(ereignis: "spulen", messung: .init(position: 4000, versatzMs: -34.5, guete: 0.97,
                                                                     methode: "begleitton_gegen_original"), tonweg: "begleitton_eigene"))
        a.versatz(DiagnoseVersatz(ereignis: "kapitel", messung: .init(position: 5000, versatzMs: 2, guete: 0.1,
                                                                      methode: "begleitton_gegen_original"), tonweg: "begleitton_eigene"))
        a.versatz(DiagnoseVersatz(ereignis: "clip_wechsel", messung: .init(position: 6000, methode: "selber_strom"),
                                  tonweg: "dts_kern_geschaetzt"))
        let z = a.ergebnis("ok", beginn: Date(timeIntervalSince1970: 0), ende: Date(timeIntervalSince1970: 120))
        #expect(z.versatz?.map(\.imZiel) == [true, false, false, nil])
        #expect(z.versatzMaxMs == 34.5 && z.tonweg == "begleitton_eigene" && z.wachMin == 15)
        #expect(z.fehler.count == 2 && z.fehler[0].contains("spulen") && z.fehler[0].contains("-34.5 ms"))
        let json = String(decoding: try MesslaufProtokoll.encoder.encode(z), as: UTF8.self)
        #expect(json.contains("\"tonweg\":\"begleitton_eigene\"") && json.contains("\"versatz_max_ms\":34.5")
                && json.contains("\"ton_start_ms\":3.2") && json.contains("\"im_ziel\":true"))
        #expect(z.zeilen.contains { $0.hasPrefix("Tonweg begleitton_eigene · Versatz max 34.5 ms") })
    }
}

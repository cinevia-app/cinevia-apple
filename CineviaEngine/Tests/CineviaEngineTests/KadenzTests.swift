import CoreMedia
import Foundation
import Testing
@testable import CineviaEngine

/// Takt-Attrappe (docs/offen.md 0s (1)): Anzeige mit 60, 120 und 50 Hz gegen Inhalt mit 23,976, 24, 25, 29,97 und 50i.
/// Befund am Mac (120 Hz, Running Man als DVD): Inhalt 25, verbraucht 25, gezeigt 20,9, verworfen 5 je Sekunde.
struct KadenzTests {
    static let anzeigen: [Double] = [60, 120, 50]
    /// 50i: 50 Halbbilder je Sekunde, nach dem Deinterlacing 50 Bilder
    static let inhalte: [Double] = [24000.0 / 1001, 24, 25, 30000.0 / 1001, 50]

    /// Bilder im genauen Raster werden an keiner Anzeige verworfen, die mindestens so schnell taktet wie der Inhalt,
    /// gleich wie die Anzeige rundet und wo ihr Takt liegt (Phase). Das Raster der Engine ist also nicht die Ursache.
    @Test func rasterOhneVerwerfen() {
        for hz in Self.anzeigen {
            for inhalt in Self.inhalte where inhalt <= hz + 0.01 {
                for rundung in Kadenz.Rundung.allCases {
                    for phase in stride(from: 0.0, to: 1 / hz, by: 1 / hz / 7) {
                        let e = Kadenz.simuliere(Kadenz.raster(rate: inhalt, anzahl: Int(inhalt * 10)), hz: hz, phase: phase,
                                                 rundung: rundung)
                        #expect(e.verworfen == 0, "\(hz) Hz, \(inhalt)/s, \(rundung), Phase \(phase)")
                    }
                }
            }
        }
    }

    /// Muster in Takten: 25 an 120 Hz ist 4,8 Takte je Bild, also viermal 5 und einmal 4 (Streuung 3,3 ms, sichtbar
    /// als leichtes Zucken); an 100 Hz je 4 Takte, an 50 Hz je 2 Takte, ohne Streuung.
    @Test func musterUndStreuung() {
        let f = Kadenz.simuliere(Kadenz.raster(rate: 25, anzahl: 250), hz: 120, phase: 0.001)
        print("KADENZ 25 an 120 Hz: \(f.statistik.muster), Folge \(f.statistik.folge), Streuung \(f.statistik.streuungMs) ms")
        #expect(f.statistik.muster == "5:199 4:50" || f.statistik.muster.hasPrefix("5:"), "\(f.statistik.muster)")
        #expect(abs(f.statistik.streuungMs - 3.33) < 0.2)
        #expect(!f.statistik.gleichmaessig(hz: 120))
        for (hz, takte) in [(100.0, "4"), (50.0, "2")] {
            let g = Kadenz.simuliere(Kadenz.raster(rate: 25, anzahl: 250), hz: hz, phase: 0.001)
            #expect(g.verworfen == 0)
            #expect(g.statistik.muster == "\(takte):249", "\(hz) Hz: \(g.statistik.muster)")
            #expect(g.statistik.streuungMs < 0.01)
            #expect(g.statistik.gleichmaessig(hz: hz))
        }
        // 24p an 120 Hz: je 5 Takte; 23,976 an 119,88 Hz ebenso
        #expect(Kadenz.simuliere(Kadenz.raster(rate: 24, anzahl: 240), hz: 120, phase: 0.0003).statistik.muster == "5:239")
        let film = Kadenz.simuliere(Kadenz.raster(rate: 24000.0 / 1001, anzahl: 240), hz: 120000.0 / 1001, phase: 0.0003)
        #expect(film.statistik.muster == "5:239")
        // 23,976 an 60 Hz: 3:2-Kadenz (2,5 Takte je Bild), Streuung 8,3 ms
        let nf = Kadenz.simuliere(Kadenz.raster(rate: 24000.0 / 1001, anzahl: 240), hz: 60, phase: 0.0003)
        #expect(nf.verworfen == 0)
        #expect(nf.statistik.streuungMs > 7)
    }

    /// Welche Fehler 5 von 25 Bildern je Sekunde verwerfen (Befund des Owners), und welche nicht.
    @Test func befundNachstellen() {
        let bilder = Kadenz.raster(rate: 25, anzahl: 250)
        // (1) Zeitstempel mit Zittern bis 8 ms (Rundung auf 90 kHz, Halbbild-Anker): an 120 Hz kein Verwerfen, nur Streuung
        var zittern = bilder
        for i in zittern.indices { zittern[i].pts += Double((i * 7919) % 17 - 8) / 1000 }
        let z = Kadenz.simuliere(zittern, hz: 120, phase: 0.002)
        #expect(z.verworfen == 0)
        // (2) Halbbild- statt Bildzeitstempel: jedes Bild zweimal (je 20 ms): an 120 Hz kein Verwerfen der Halbbilder
        let felder = Kadenz.raster(rate: 50, anzahl: 500)
        #expect(Kadenz.simuliere(felder, hz: 120, phase: 0.002).verworfen == 0)
        // (3) Dekodieren knapp vor der Zeit (bereit 2 ms vorher, Komposition braucht 4 ms): Bild kommt einen Takt spaeter,
        //     verworfen wird nichts, aber die Folge zuckt
        let knapp = bilder.map { Kadenz.Bild(pts: $0.pts, bereit: $0.pts - 0.002) }
        let k = Kadenz.simuliere(knapp, hz: 120, phase: 0.001, vorlauf: 0.004)
        #expect(k.verworfen == 0)
        // (4) Die Anzeige uebernimmt nur jeden sechsten Takt ein neues Bild (Komposition mit 20 Hz): genau der Befund,
        //     20 gezeigt und 5 verworfen je Sekunde
        let sechs = Kadenz.simuliere(bilder, hz: 120, phase: 0.001, nurJederNte: 6)
        let s = Double(bilder.count) / 25
        print("KADENZ jeder 6. Takt: gezeigt \(Double(sechs.gezeigt) / s)/s, verworfen \(Double(sechs.verworfen) / s)/s")
        #expect(abs(Double(sechs.verworfen) / s - 5) < 0.2)
        #expect(abs(Double(sechs.gezeigt) / s - 20) < 0.2)
        // ... und bei 100 Hz (Vielfaches von 25) mit jeder vierten Uebernahme nichts verworfen
        #expect(Kadenz.simuliere(bilder, hz: 100, phase: 0.001, nurJederNte: 4).verworfen == 0)
        // (5) Bild erst nach seiner Zeit bereit (Dekodieren dauert laenger als ein Bildabstand): verworfen
        let spaet = bilder.enumerated().map { i, b in Kadenz.Bild(pts: b.pts, bereit: i % 5 == 4 ? b.pts + 0.045 : b.pts - 0.01) }
        // (das letzte hat keinen Nachfolger und kommt spaet)
        #expect(Kadenz.simuliere(spaet, hz: 120, phase: 0.001).verworfen == 49)
    }

    @Test func anzeigerate() {
        func r(_ inhalt: Double, _ maxHz: Double, feste: [Double]? = nil) -> Double? {
            Kadenz.anzeigerate(inhalt: inhalt, maxHz: maxHz, feste: feste).map { ($0 * 1000).rounded() / 1000 }
        }
        #expect(r(25, 120) == 100)
        #expect(r(25, 60) == 50)
        #expect(r(50, 120) == 100)
        #expect(r(24, 120) == 120)
        #expect(r(24000.0 / 1001, 120) == 119.88)
        #expect(r(30000.0 / 1001, 120) == 119.88)
        #expect(r(60000.0 / 1001, 120) == 119.88)
        #expect(r(24000.0 / 1001, 60) == 47.952)
        #expect(r(30, 24) == nil)
        // Feste Raten (Anzeige ohne ProMotion): nur was dabei ist
        #expect(r(25, 60, feste: [60]) == nil)
        #expect(r(25, 60, feste: [60, 50]) == 50)
        #expect(r(24000.0 / 1001, 60, feste: [60, 59.94, 50, 48, 47.952]) == 47.952)
        #expect(Kadenz.passt(hz: 100, inhalt: 25))
        #expect(!Kadenz.passt(hz: 120, inhalt: 25))
        #expect(Kadenz.passt(hz: 120000.0 / 1001, inhalt: 24000.0 / 1001))
    }

    /// Befund iPad 9: ProMotion faehrt nur feste Stufen, 100 und 50 Hz gibt es nicht
    @Test func panelrate() {
        let ipad = Kadenz.panelIPad, iphone = Kadenz.panelIPhone
        // Ausgabe der Glaettung: 59,94 und 60 stehen an 120 Hz je 2 Takte
        #expect(Kadenz.panelrate(inhalt: 60000.0 / 1001, panel: ipad) == 120)
        #expect(Kadenz.panelrate(inhalt: 60, panel: ipad) == 120)
        // 50 Bilder/s und 25 Bilder/s passen auf keine Stufe (darum rechnet die Glaettung dort 25 -> 60)
        #expect(Kadenz.panelrate(inhalt: 50, panel: ipad) == nil)
        #expect(Kadenz.panelrate(inhalt: 25, panel: ipad) == nil)
        #expect(Kadenz.panelrate(inhalt: 50, panel: iphone) == nil)
        // Film ohne Glaettung: 5 Takte je Bild an 120 Hz, auch mit 23,976
        #expect(Kadenz.panelrate(inhalt: 24, panel: ipad) == 120)
        #expect(Kadenz.panelrate(inhalt: 24000.0 / 1001, panel: ipad) == 120)
        #expect(Kadenz.panelrate(inhalt: 30000.0 / 1001, panel: ipad) == 120)
        // Anzeige ohne ProMotion (60 Hz fest)
        #expect(Kadenz.panelrate(inhalt: 60000.0 / 1001, panel: [60]) == 60)
        #expect(Kadenz.panelrate(inhalt: 24, panel: [60]) == nil)
        #expect(Kadenz.panelrate(inhalt: 30, panel: [60]) == 60)
        // Mit genauer Toleranz (Mac, feste Modi) passt 59,94 nicht auf 120
        #expect(Kadenz.panelrate(inhalt: 60000.0 / 1001, panel: ipad, toleranz: 0.0002) == nil)
    }

    /// 25 Bilder/s: 50/s, wo die Anzeige 50 Hz kann; 60/s auf iPhone und iPad. 12 Ausgabebilder je 5 Quellbilder,
    /// gleichmaessig im Raster, je Intervall hoechstens 3 Rasterzeiten
    @Test func rasterFuenfundzwanzigAufSechzig() throws {
        #expect(try BildratenWandler.ausgabeDauer(fuerQuellrate: 25, raster: .frei) == CMTime(value: 1, timescale: 50))
        let d = try BildratenWandler.ausgabeDauer(fuerQuellrate: 25, raster: .sechzig)
        #expect(d == CMTime(value: 1, timescale: 60))
        // Film bleibt bei 59,94, schnelle Quellen bleiben
        #expect(try BildratenWandler.ausgabeDauer(fuerQuellrate: 24000.0 / 1001, raster: .sechzig) == CMTime(value: 1001, timescale: 60000))
        #expect(throws: (any Error).self) { try BildratenWandler.ausgabeDauer(fuerQuellrate: 50, raster: .sechzig) }
        #expect(BildratenWandler.zwischenbilderJeIntervall(quellrate: 25, ausgabeDauer: 1.0 / 60) == 2)
        #expect(BildratenWandler.zwischenbilderJeIntervall(quellrate: 25, ausgabeDauer: 1.0 / 50) == 1)
        #expect(BildratenWandler.zwischenbilderJeIntervall(quellrate: 24000.0 / 1001, ausgabeDauer: 1001.0 / 60000) == 2)
        var zeiten: [Double] = [], durchgereicht = 0, zwischen = 0, meiste = 0
        for i in 0..<25 {
            let a = CMTime(value: Int64(i) * 40, timescale: 1000), b = CMTime(value: Int64(i + 1) * 40, timescale: 1000)
            let z = BildratenWandler.rasterzeiten(a: a, b: b, ausgabeDauer: d)
            meiste = max(meiste, z.count)
            for (t, p) in z {
                zeiten.append(t.seconds)
                if p < 0.05 || p > 0.95 { durchgereicht += 1 } else { zwischen += 1 }
            }
        }
        // eine Sekunde: 60 Bilder, jedes 1/60 s nach dem vorigen, 5 davon Quellbilder
        #expect(zeiten.count == 60)
        #expect(zip(zeiten, zeiten.dropFirst()).allSatisfy { abs($1 - $0 - 1.0 / 60) < 1e-9 })
        #expect(durchgereicht == 5 && zwischen == 55)
        #expect(meiste == 3)
        #expect(Kadenz.passt(hz: 120, inhalt: 60))
    }

    /// Statistik aus gemessenen Zeiten: Abstaende, Streuung, Muster
    @Test func statistikAusZeiten() {
        let zeiten = [0, 5, 10, 15, 20, 24, 29, 34, 39, 44, 48].map { Double($0) / 120 }
        let s = Kadenz.Statistik(zeiten, hz: 120)
        #expect(s.anzahl == 10)
        #expect(s.muster == "5:8 4:2")
        #expect(s.folge == "5 5 5 5 4 5 5 5 5 4")
        #expect(abs(s.bilderJeSekunde - 25) < 0.01)
        #expect(Kadenz.Statistik([], hz: 120).anzahl == 0)
    }

    /// PAL-DVD im Zeilensprung (werkzeuge/testdateien-pal.sh): der Demuxer liefert Bildzeitstempel im 40-ms-Raster,
    /// keine Halbbildzeiten; an 120 Hz verwirft die Attrappe damit nichts.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: Testdaten.url("pal_film.vob").path)))
    func palDemuxerRaster() async throws {
        for name in ["pal_film.vob", "pal_halbbilder.vob"] {
            let d = try await ProgramStreamDemuxer.open(try FileByteSource(url: Testdaten.url(name)))
            let t = try #require(await d.tracks.first { $0.kind == .video })
            var pts: [Double] = []
            while let p = try await d.nextPacket() {
                if p.track == t.number { pts.append(p.timestamp.seconds) }
            }
            pts.sort()
            let a = zip(pts.dropFirst(), pts).map { $0 - $1 }
            #expect(a.allSatisfy { abs($0 - 0.04) < 0.0001 }, "\(name): \(a.filter { abs($0 - 0.04) >= 0.0001 }.prefix(5))")
            let e = Kadenz.simuliere(pts.map { Kadenz.Bild(pts: $0) }, hz: 120, phase: 0.0007)
            #expect(e.verworfen == 0, "\(name)")
        }
    }

    /// Lauf AL im Vollbild (Engine-Sitzung 19): 25p an 50 Hz ist bei jeder Phase und mit Zittern der Timebase unter dem
    /// Abstand zur Taktgrenze glatt "2 2 2"; die Takte "3 1" des Owners kamen aus der Abtastung, nicht aus der Zeitplanung.
    @Test func vollbild50HzJedePhase() {
        var zufall: UInt64 = 12345
        func zittern(_ max: Double) -> Double {
            zufall = zufall &* 6364136223846793005 &+ 1442695040888963407
            return (Double(zufall >> 11) / Double(1 << 53) * 2 - 1) * max
        }
        for phaseMs in stride(from: 0.5, to: 20, by: 1.5) {
            // Zittern der Timebase hoechstens 0,4 ms; die Phase haelt mindestens 0,5 ms Abstand zur Grenze
            let bilder = (0..<500).map { i in Kadenz.Bild(pts: Double(i) / 25 + zittern(0.0004)) }
            let e = Kadenz.simuliere(bilder, hz: 50, phase: phaseMs / 1000)
            #expect(e.verworfen == 0, "Phase \(phaseMs) ms")
            #expect(e.statistik.muster == "2:\(e.statistik.anzahl)", "Phase \(phaseMs) ms: \(e.statistik.muster)")
        }
    }

    /// Nachbau der Abtastung: der Renderer tauscht den gezeigten Puffer rund 1 ms nach dem Takt (0,5 bis 1,5 ms). Liest
    /// die Messung ebenfalls etwa 1 ms nach dem Takt, sieht sie das neue Bild mal an diesem, mal am naechsten Takt
    /// ("3 1"); einen halben Takt spaeter gelesen ist die Folge glatt.
    @Test func abtastungMittenImTausch() {
        var zufall: UInt64 = 99
        func gleich(_ a: Double, _ b: Double) -> Double {
            zufall = zufall &* 6364136223846793005 &+ 1442695040888963407
            return a + Double(zufall >> 11) / Double(1 << 53) * (b - a)
        }
        let periode = 1.0 / 50
        func messe(verzug: () -> Double) -> Kadenz.Statistik {
            // Bild n erscheint an Takt 2n; getauscht wird der Puffer kurz nach dem Takt
            var wechsel: [Double] = [], gezeigt = -1
            var tausch: [Double] = (0..<250).map { n in Double(2 * n) * periode + gleich(0.0005, 0.0015) }
            tausch.append(.infinity)
            for takt in 0..<500 {
                let t = Double(takt) * periode
                let lesen = t + verzug()
                let bild = (tausch.firstIndex { $0 > lesen } ?? 0) - 1
                if bild != gezeigt { wechsel.append(t); gezeigt = bild }
            }
            return Kadenz.Statistik(wechsel, hz: 50)
        }
        let alt = messe { gleich(0.0007, 0.0013) }
        let neu = messe { periode / 2 + gleich(-0.001, 0.001) }
        #expect(alt.streuungMs > 2, "alt: \(alt.muster)")
        #expect(alt.muster.contains("3:") && alt.muster.contains("1:"))
        #expect(neu.streuungMs < 0.001 && neu.muster == "2:\(neu.anzahl)", "neu: \(neu.muster)")
    }
}

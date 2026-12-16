import CoreMedia
import CoreVideo
import Foundation
import IOSurface
import Testing
@testable import CineviaEngine

/// Auftrag Engine 24, Punkt 3: freie Puffer der eigenen Pools fluechtig, beim Herausholen wieder fest.
@Suite("Pools fluechtig", .serialized)
struct PoolFluechtigTests {
    /// Pool wie der kompakte Weg (1080p 420v, IOSurface, Metal)
    static func pool(_ format: OSType = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) throws -> CVPixelBufferPool {
        var pool: CVPixelBufferPool?
        let attrs: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: format,
                                    kCVPixelBufferWidthKey as String: 1920, kCVPixelBufferHeightKey as String: 1080,
                                    kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary,
                                    kCVPixelBufferMetalCompatibilityKey as String: true]
        CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool)
        return try #require(pool)
    }

    static func beschreiben(_ b: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(b, [])
        for e in 0..<max(1, CVPixelBufferGetPlaneCount(b)) {
            let n = CVPixelBufferGetBytesPerRowOfPlane(b, e) * CVPixelBufferGetHeightOfPlane(b, e)
            memset(CVPixelBufferGetBaseAddressOfPlane(b, e), 0x5a, n)
        }
        CVPixelBufferUnlockBaseAddress(b, [])
    }

    /// Freie Puffer werden fluechtig (zaehlen nicht mehr), herausgeholte fest; belegte bleiben fest
    @Test func freieFluechtigBelegteFest() throws {
        let p = try Self.pool()
        let f = FluechtigePools(an: true)
        var belegt: [CVPixelBuffer] = []
        for _ in 0..<16 {
            let b = try #require(f.holen("kompakt", p))
            Self.beschreiben(b)
            belegt.append(b)
        }
        let voll = SpeicherBereiche.messen()
        // Zehn zurueck in den Pool (keine Referenz mehr ausser im Pool)
        let ids = Set(belegt.suffix(10).compactMap { CVPixelBufferGetIOSurface($0).map { IOSurfaceGetID($0.takeUnretainedValue()) } })
        belegt.removeLast(10)
        f.fegenAlle()
        let st = f.stand()
        let fluechtig = SpeicherBereiche.messen()
        print(String(format: "FLUECHTIG: 16 x 420v 1080p, 10 zurueck: %d fluechtig (%.1f MB), footprint %.1f -> %.1f MB (%+.1f)",
                     st.anzahl["kompakt"] ?? 0, st.mb["kompakt"] ?? 0, voll.footprintMB, fluechtig.footprintMB,
                     fluechtig.footprintMB - voll.footprintMB))
        #expect(st.anzahl["kompakt"] == 10, "die zehn freien, nicht die sechs belegten")
        #expect(st.gesetzt == 10)
        Messung.pruefen(fluechtig.footprintMB - voll.footprintMB < -20,
                        String(format: "zehn freie 420v-Puffer (rund 30 MB) zaehlen nicht mehr: %+.1f MB (< -20)",
                               fluechtig.footprintMB - voll.footprintMB))
        for b in belegt { #expect(FluechtigePools.zustand(b) == FluechtigePools.fest) }
        // Wieder herausholen: dieselben Flaechen kommen fest zurueck
        var wieder: [CVPixelBuffer] = []
        for _ in 0..<10 { wieder.append(try #require(f.holen("kompakt", p))) }
        let wiederIDs = Set(wieder.compactMap { CVPixelBufferGetIOSurface($0).map { IOSurfaceGetID($0.takeUnretainedValue()) } })
        let st2 = f.stand()
        #expect(wiederIDs == ids, "der Pool gibt die freien Flaechen zurueck")
        for b in wieder { #expect(FluechtigePools.zustand(b) == FluechtigePools.fest) }
        #expect(st2.fest == 10)
        #expect(st2.anzahl["kompakt"] == 0)
        Messung.pruefen(st2.geleert == 0, "ohne Speicherdruck leert der Kernel nichts: \(st2.geleert) geleert")
    }

    @Test func ausGeschaltetBleibtAllesFest() throws {
        let p = try Self.pool()
        let f = FluechtigePools(an: false)
        var b: [CVPixelBuffer] = []
        for _ in 0..<6 { b.append(try #require(f.holen("ziel", p))) }
        b.removeAll()
        f.fegenAlle()
        let c = try #require(f.holen("ziel", p))
        #expect(FluechtigePools.zustand(c) == FluechtigePools.fest)
        #expect(f.stand().gesetzt == 0)
    }

    /// Kosten je Herausholen im Fluss (wie der kompakte Weg: Ring von 24 belegten, je Bild einer zurueck und einer
    /// heraus), an gegen aus; der Takt bei 59,94 hat 16,7 ms je Bild
    @Test func kostenImFluss() throws {
        func lauf(_ an: Bool) throws -> (mittelUs: Double, maxUs: Double, gesetzt: Int) {
            let p = try Self.pool()
            let f = FluechtigePools(an: an)
            var ring: [CVPixelBuffer] = []
            var summe = 0.0, hoechst = 0.0
            let n = 1500
            for i in 0..<n {
                // Rechenzeit des Threads (das Herausholen ist synchron und einfaedig; die Uhr zaehlte auf dem
                // ausgelasteten Runner das Warten auf einen Kern mit)
                let t = Zeitmessung.threadZeit()
                let b = try #require(f.holen("kompakt", p))
                let us = (Zeitmessung.threadZeit() - t) * 1e6
                if i >= 100 { summe += us; hoechst = max(hoechst, us) }
                ring.append(b)
                if ring.count > 24 { ring.removeFirst() }
                // Schub wie im Feeder: alle 50 Bilder 12 auf einmal zurueck
                if i % 50 == 49 { ring.removeFirst(12) }
                // Zeit vergeht wie im Fluss (gekuerzt), damit das Fegen (hoechstens alle 100 ms) greift
                Thread.sleep(forTimeInterval: 0.001)
            }
            return (summe / Double(n - 100), hoechst, f.stand().gesetzt)
        }
        let aus = try lauf(false), an = try lauf(true)
        print(String(format: "KOSTEN je Herausholen (Rechenzeit): aus %.1f us (max %.0f), an %.1f us (max %.0f), %d fluechtig gesetzt, ",
                     aus.mittelUs, aus.maxUs, an.mittelUs, an.maxUs, an.gesetzt) + Zeitmessung.lastText)
        #expect(an.gesetzt > 0)
        #expect(an.mittelUs < 500, "weit unter einem Takt (16,7 ms)")
    }

    /// Der echte Weg mit Prozessor-Attrappe: Ausgabe wie ohne, Zaehler laufen, nach dem Fluss liegen die freien
    /// Puffer fluechtig
    @Test func wandlerMitAttrappe() async throws {
        let bilder = try HaengerTests.h264(anzahl: 96)
        let attrappe = HaengerTests.Attrappe(haengeBeim: nil)
        let w = try HaengerTests.wandler(bilder, attrappe)
        #expect(w.fluechtig.an == FluechtigePools.vorgabe)
        var ausgabe: [CMSampleBuffer] = []
        try await HaengerTests.fahre(w, bilder, ausgabe: &ausgabe)
        try await HaengerTests.abschliessen(w, ausgabe: &ausgabe)
        let mitte = w.statistik.speicher
        ausgabe.removeAll()
        let sp = w.statistik.speicher
        print("WANDLER FLUECHTIG: an \(sp.poolsFluechtigAn), \(sp.poolsFluechtigMB) MB, gesetzt \(sp.fluechtigGesetzt), "
              + "fest \(sp.fluechtigFest), geleert \(sp.fluechtigGeleert); Pools "
              + sp.pools.map { "\($0.name) \($0.anzahl)/\($0.mb) frei \($0.frei) fluechtig \($0.fluechtig)/\($0.fluechtigMB)" }
                .joined(separator: ", ") + "; im Fluss gesetzt \(mitte.fluechtigGesetzt)")
        #expect(attrappe.anzahl >= 40)
        if sp.poolsFluechtigAn {
            #expect(sp.fluechtigGesetzt > 0)
            #expect(sp.fluechtigFest > 0, "im Fluss kamen fluechtige Puffer zurueck in Gebrauch")
            #expect(sp.poolsFluechtigMB > 0, "nach dem Fluss liegen freie Puffer fluechtig")
            #expect(sp.pools.first { $0.name == "decoder" }?.fluechtig ?? 0 == 0, "Decoder-Pool bleibt unangetastet")
        }
    }
}

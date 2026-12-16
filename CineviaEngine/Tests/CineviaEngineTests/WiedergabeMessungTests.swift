import Foundation
import Testing
@testable import CineviaEngine

@Suite("Messwerte der Wiedergabe")
struct WiedergabeMessungTests {
    @Test func sekundenwerteAusZweiStaenden() {
        var a = WiedergabeZaehler.Stand()
        a.angefordert = 10_000_000; a.erhalten = 9_000_000; a.anfragenFertig = 3; a.anfrageNs = 300_000_000
        a.demuxNs = 1_000_000_000; a.demuxWarteNs = 400_000_000; a.demuxBytes = 20 << 20; a.vollNs = 0; a.bildHunger = 2
        var n = a
        // Eine Sekunde: 12 MB angefordert, 8 MB erhalten (2 Anfragen zu je 50 ms), 10 MiB Nutzdaten in 300 ms, davon 100 ms
        // Warten aufs Netz, 500 ms Schlaf wegen voller Warteschlangen
        n.angefordert += 12_000_000; n.erhalten += 8_000_000; n.anfragenFertig += 2; n.anfrageNs += 100_000_000
        n.anfrageNsMax = 60_000_000; n.offen = 2; n.offenBytes = 8 << 20
        n.demuxNs += 300_000_000; n.demuxWarteNs += 100_000_000; n.demuxBytes += 10 << 20
        n.vollNs += 500_000_000; n.bildHunger += 5; n.netzVorrat = 12 << 20; n.netzVorratUnterwegs = 4 << 20
        var e = WiedergabeMesser.Engine(position: 61.23, zustand: "spielt")
        e.stocker = 2; e.stockerMs = 1500; e.verworfen = 7; e.vorausBloecke = 3; e.blockMB = 4
        let w = WiedergabeMesser.werte(e, alt: a, neu: n, dt: 1, cpu: 42.4, verworfenVorher: 4)
        #expect(w.angefordertMbit == 96)
        #expect(w.erhaltenMbit == 64)
        #expect(w.anfragen == 2 && w.anfrageMs == 50 && w.anfrageMsMax == 60)
        #expect(w.offen == 2 && w.offenMB == 8)
        #expect(w.demuxMsJeMB == 20)       // 200 ms reine Rechenzeit fuer 10 MiB
        #expect(w.demuxMBs == 10)
        #expect(w.netzWarteMs == 100 && w.vollMs == 500 && w.bildHunger == 5)
        #expect(w.netzpufferMB == 12 && w.netzUnterwegsMB == 4)
        #expect(w.verworfen == 7 && w.verworfenSekunde == 3)
        #expect(w.cpu == 42)
        #expect(w.zeile.contains("netz_er_mbit=64.0") && w.zeile.contains("demux_ms_je_mb=20.00") && w.zeile.contains("stocker=2"))
        #expect(w.anzeige.count == 7)
    }

    @Test func ohneDatenKeineDemuxRate() {
        let a = WiedergabeZaehler.Stand()
        let w = WiedergabeMesser.werte(WiedergabeMesser.Engine(position: 0, zustand: "laedt"), alt: a, neu: a, dt: 1, cpu: nil,
                                       verworfenVorher: nil)
        #expect(w.demuxMsJeMB == nil && w.anfrageMs == nil && w.verworfenSekunde == nil)
        #expect(w.zeile.contains("demux_ms_je_mb=-"))
    }

    @Test func ersterAufrufOhneWerte() {
        var m = WiedergabeMesser()
        let e = WiedergabeMesser.Engine(position: 1, zustand: "spielt")
        #expect(m.messen(e, stand: .init(), jetzt: 10, cpuZeit: 1, anfrageNsMax: 0) == nil)
        let w = m.messen(e, stand: .init(), jetzt: 11, cpuZeit: 1.5, anfrageNsMax: 0)
        #expect(w?.cpu == 50)
    }
}

/// `AnnexB.split` mit memchr (Engine 52) liefert dasselbe wie die bisherige Suche Byte fuer Byte
@Suite("Annex B schnell wie langsam")
struct AnnexBSchnellTests {
    static func langsam(_ b: [UInt8]) -> [Range<Int>] {
        var starts: [(code: Int, payload: Int)] = []
        var i = 0
        let n = b.count
        while i + 2 < n {
            if b[i] == 0, b[i + 1] == 0 {
                if b[i + 2] == 1 { starts.append((i, i + 3)); i += 3; continue }
                if b[i + 2] == 0, i + 3 < n, b[i + 3] == 1 { starts.append((i, i + 4)); i += 4; continue }
            }
            i += 1
        }
        var out: [Range<Int>] = []
        for (k, s) in starts.enumerated() {
            var end = k + 1 < starts.count ? starts[k + 1].code : n
            while end > s.payload, b[end - 1] == 0 { end -= 1 }
            if end > s.payload { out.append(s.payload..<end) }
        }
        return out
    }

    @Test func gleicheBereiche() {
        var g = SystemRandomNumberGenerator()
        let faelle: [[UInt8]] = [
            [], [0], [0, 0, 1], [0, 0, 1, 5], [0, 0, 0, 1, 9, 0, 0, 1, 7], [0, 0, 0, 0, 1, 3, 0, 0], [1, 0, 0, 1, 0, 0, 1, 1],
            [0, 0, 1, 0, 0, 1], [0, 0, 1, 0, 1], [5, 0, 0, 0, 1],
        ]
        for f in faelle { #expect(AnnexB.split(f) == Self.langsam(f), "\(f)") }
        // Zufall mit vielen Nullen und Einsen (haeufige Startcodes, Grenzfaelle an den Raendern)
        for _ in 0..<500 {
            let n = Int.random(in: 0..<200, using: &g)
            let b = (0..<n).map { _ in [0, 0, 0, 1, UInt8.random(in: 0...255, using: &g)].randomElement(using: &g)! }
            #expect(AnnexB.split(b) == Self.langsam(b))
        }
    }
}

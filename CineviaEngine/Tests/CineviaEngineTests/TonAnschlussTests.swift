import CoreMedia
import Foundation
import Testing
@testable import CineviaEngine

/// Ton-Zeitstempel aus der Rahmenzaehlung (Auftrag Engine 9, Punkt 0: Knacken bei allen Filmen am Apple TV).
@Suite("Ton-Anschluss")
struct TonAnschlussTests {
    /// DTS-Kern: 512 Abtastwerte bei 48 kHz = 10,667 ms, Container auf 1 ms gerundet (wie Matroska)
    @Test func gerundeteZeitstempelSchliessenLueckenlos() throws {
        var a = TonAnschluss()
        let dauer = CMTime(value: 512, timescale: 48000)
        var ende: CMTime?
        for k in 0..<2000 {
            let wahr = Double(k) * 512 / 48000 + 3.0
            let container = CMTime(value: Int64((wahr * 1000).rounded()), timescale: 1000)
            let pts = a.pts(fuer: container)
            if let e = ende { #expect(CMTimeCompare(pts, e) == 0, "Paket \(k)") }
            ende = CMTimeAdd(pts, dauer)
            // wie gebaut(sb): naechster Anfang = Ende
            a = TonAnschluss.nach(a, ende: ende!)
        }
        #expect(a.spruenge == 0 && a.angeglichen > 1300 && a.groessteKorrekturMs <= 1)
    }

    /// Echter Sprung (Fuge, Schnitt) bleibt einer: dort gilt die PTS des Containers
    @Test func echterSprungBleibt() {
        var a = TonAnschluss.nach(TonAnschluss(), ende: CMTime(value: 1000, timescale: 1000))
        let p = a.pts(fuer: CMTime(value: 1032, timescale: 1000))
        #expect(CMTimeCompare(p, CMTime(value: 1032, timescale: 1000)) == 0 && a.spruenge == 1)
    }

    /// Die AAC-Testdatei (Matroska, 21,333 ms je Rahmen, 1 ms gerundet) wie im Feeder: jeder Puffer schliesst an
    @Test func aacTestdateiLueckenlos() async throws {
        guard Testdaten.vorhanden else { return }
        let d = try await Demuxers.open(ByteSources.make(for: Testdaten.url("h264_aac.mkv")))
        guard let t = await d.tracks.first(where: { $0.kind == .audio }) else { Issue.record("keine Tonspur"); return }
        var a = TonAnschluss(), format: AudioFormat?, ende: CMTime?, luecken = 0, n = 0
        while let p = try await d.nextPacket() {
            guard p.track == t.number else { continue }
            if format == nil { format = try AudioFormatFactory.make(for: t, firstFrame: p.frames.first) }
            let sb = try SampleBufferFactory.audio(p, format: format!, pts: a.pts(fuer: SampleBufferFactory.time(p.timestamp)))
            if let e = ende, CMTimeCompare(sb.presentationTimeStamp, e) != 0 { luecken += 1 }
            a.gebaut(sb)
            ende = a.naechste
            n += 1
        }
        #expect(n > 1000 && luecken == 0 && a.angeglichen > 500, "\(n) Pakete, \(luecken) Luecken, \(a.angeglichen) angeglichen")
    }
}

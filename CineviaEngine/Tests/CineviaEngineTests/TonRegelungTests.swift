import CoreMedia
import Foundation
import Testing
@testable import CineviaEngine

/// Spike AC-3 (Auftrag Engine 10, Schritt 1): Zaehler der Eingriffe und der Vergleichsweg "selbst dekodieren".
@Suite("Ton-Regelung und AC-3 selbst dekodiert", .serialized)
struct TonRegelungTests {
    @Test func zaehltJeArtUndMinute() {
        var z = TonRegelungZaehler()
        z.algorithmus = "Spectral"
        z.zaehle(.rate, bei: 1, "0→1 spielen")
        z.zaehle(.rate, bei: 5, "1→0 puffern", puffern: true)
        z.zaehle(.takt, bei: 5, "0 aufsetzen")
        let s = z.stand
        #expect(s.gesamt["rate"] == 2 && s.minute["rate"] == 2 && s.minute["takt"] == 1 && s.minute["lautstaerke"] == 0)
        #expect(s.pufferMinute == 1 && s.letzte.count == 3)
        #expect(s.zeile.hasPrefix("Rate 2 · Takt 1 · Lautst. 0 · Versatz 0 je min (Puffern 1)"))
    }

    /// AC-3 der Testdatei ueber AudioToolbox: LPCM mit 1536 Samples je Rahmen (nach dem ersten, der den Vorlauf traegt),
    /// Kanalbelegung vom Konverter, kein Fehler
    @Test func ac3SelbstDekodiert() async throws {
        guard Testdaten.vorhanden else { return }
        let d = try await Demuxers.open(ByteSources.make(for: Testdaten.url("hevc10_hdr10_ac3_aac_eac3.mkv")))
        let tracks = await d.tracks.filter { $0.kind == .audio }
        for codec in ["A_AC3", "A_EAC3"] {
            guard let t = tracks.first(where: { $0.playbackCodecID == codec }) else { Issue.record("keine Spur \(codec)"); continue }
            let d = try await Demuxers.open(ByteSources.make(for: Testdaten.url("hevc10_hdr10_ac3_aac_eac3.mkv")))
            var format: AudioFormat?, decoder: (any AudioPacketDecoder)?, groessen: [Int: Int] = [:], n = 0
            while n < 60, let p = try await d.nextPacket() {
                guard p.track == t.number else { continue }
                if format == nil { format = try AudioFormatFactory.make(for: t, firstFrame: p.frames.first, ac3SelbstDekodieren: true) }
                guard let f = format, let make = f.makeDecoder else { Issue.record("\(codec): kein Decoder"); return }
                #expect(f.formatID == kAudioFormatLinearPCM && f.codecName.contains("selbst dekodiert"))
                if decoder == nil { decoder = make() }
                let pcm = decoder!.decode(p.frames)
                groessen[pcm.count / f.bytesPerFrame, default: 0] += 1
                n += 1
            }
            #expect((groessen[1536] ?? 0) >= 55, "\(codec): \(groessen)")
            #expect(decoder?.status.contains("Fehler") == false, "\(codec): \(decoder?.status ?? "-")")
        }
    }
}

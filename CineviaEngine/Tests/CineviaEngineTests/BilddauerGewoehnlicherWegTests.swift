import CoreMedia
import Foundation
import Testing
@testable import CineviaEngine

/// Gewoehnlicher Weg ohne Wandler (Auftrag Engine 19 Punkt 2, offen.md 0v (7)): traegt ein komprimiertes Bild eine Dauer,
/// die nicht zum Abstand der PTS passt (wie der Ruhe-Weg vor 092ca32: 16,7 ms bei 41,7 ms Abstand), zeigt der Renderer
/// vorzeitig und verwirft. Hier wird jedes Videobild so gebaut wie im Feeder (`SampleBufferFactory.video` mit
/// `defaultDuration` der Spur) und die Dauer gegen den Abstand zum naechsten Bild in PTS-Reihenfolge geprueft, mit
/// und ohne `DefaultDuration` (dann Blockdauer oder ungueltig; ungueltig nimmt der Renderer den Abstand selbst).
@Suite("Bilddauer auf dem gewoehnlichen Weg", .enabled(if: Testdaten.vorhanden, "Testdaten/ fehlt: werkzeuge/testdateien.sh ausfuehren"))
struct BilddauerGewoehnlicherWegTests {
    struct Ergebnis { var bilder = 0, mitDauer = 0, abweichend = 0, luecken = 0, groessteAbweichungMs = 0.0, mittlererAbstandMs = 0.0 }

    static func pruefe(_ d: any MediaDemuxer, ohneDefaultDuration: Bool, hoechstens: Int = 400) async throws -> Ergebnis {
        let spuren = await d.tracks
        var spur = try #require(spuren.first { $0.video != nil })
        if ohneDefaultDuration { spur.defaultDuration = nil }
        let format = try VideoFormatFactory.make(for: spur)
        var bilder: [(pts: Double, dauer: Double?)] = []
        while bilder.count < hoechstens, let p = try await d.nextPacket() {
            guard p.track == spur.number else { continue }
            let pkt = ohneDefaultDuration && p.duration != nil && !p.fromBlockGroup ? MediaPacket(
                track: p.track, timestamp: p.timestamp, duration: nil, isKeyframe: p.isKeyframe, isInvisible: p.isInvisible,
                isDiscardable: p.isDiscardable, frames: p.frames, additions: p.additions, offset: p.offset,
                fromBlockGroup: p.fromBlockGroup) : p
            let sb = try SampleBufferFactory.video(pkt, format: format.formatDescription, frameDuration: spur.defaultDuration)
            let dur = CMSampleBufferGetDuration(sb)
            bilder.append((sb.presentationTimeStamp.seconds, dur.isValid && dur.seconds > 0 ? dur.seconds : nil))
        }
        bilder.sort { $0.pts < $1.pts }
        var e = Ergebnis(bilder: bilder.count)
        var abstaende = 0.0
        for (a, b) in zip(bilder, bilder.dropFirst()) {
            let abstand = b.pts - a.pts
            abstaende += abstand
            guard let dauer = a.dauer else { continue }
            e.mitDauer += 1
            // Luecke im Strom (ein Bild fehlt; kadenz_30p hat eine bei 400 Bildern): keine Dauer passt, der Renderer haelt
            // das Bild bis zum naechsten. Der Fehler des alten Ruhe-Wegs saehe anders aus: jedes Bild betroffen.
            if abstand >= dauer * 1.5 { e.luecken += 1; continue }
            let ms = abs(dauer - abstand) * 1000
            e.groessteAbweichungMs = max(e.groessteAbweichungMs, ms)
            if ms > 1.5 { e.abweichend += 1 }
        }
        e.mittlererAbstandMs = abstaende / Double(max(1, bilder.count - 1)) * 1000
        return e
    }

    /// MKV mit DefaultDuration (ffmpeg schreibt sie) und ohne: 23,976 (HEVC), 25 (H.264), 30 (Kadenz-Datei)
    @Test(arguments: ["hevc10_hdr10_ac3_aac_eac3.mkv", "h264_aac.mkv", "kadenz_25p.mkv", "kadenz_30p.mkv"])
    func matroska(_ name: String) async throws {
        for ohne in [false, true] {
            let d = try await MatroskaDemuxer.open(try FileByteSource(url: Testdaten.url(name)))
            let e = try await Self.pruefe(d, ohneDefaultDuration: ohne)
            print("\(name) \(ohne ? "ohne" : "mit") DefaultDuration: \(e.bilder) Bilder, \(e.mitDauer) mit Dauer, \(e.luecken) Luecken, Abstand \(String(format: "%.3f", e.mittlererAbstandMs)) ms, groesste Abweichung \(String(format: "%.2f", e.groessteAbweichungMs)) ms")
            #expect(e.bilder > 100)
            #expect(e.abweichend == 0 && e.luecken <= 2, "\(name) ohne=\(ohne): \(e.abweichend) Bilder mit Dauer ungleich Abstand (bis \(e.groessteAbweichungMs) ms)")
            if !ohne { #expect(e.mitDauer > 0, "\(name): DefaultDuration erwartet") }
        }
    }

    /// MPEG-TS (Blu-ray-Fall): die Dauer kommt aus dem eingerasteten PTS-Abstand
    @Test func transportStream() async throws {
        let d = try await TransportStreamDemuxer.open(try FileByteSource(url: Testdaten.url("h264_ac3.m2ts")))
        let e = try await Self.pruefe(d, ohneDefaultDuration: false)
        print("h264_ac3.m2ts: \(e.bilder) Bilder, \(e.mitDauer) mit Dauer, Abstand \(String(format: "%.3f", e.mittlererAbstandMs)) ms, groesste Abweichung \(String(format: "%.2f", e.groessteAbweichungMs)) ms")
        #expect(e.bilder > 100 && e.abweichend == 0, "\(e)")
    }
}

import CoreMedia
import CoreVideo
import Foundation
import Halbbildrechnung
import Testing
@testable import CineviaEngine

/// Deinterlacing fuer PAL-MPEG-2 (docs/offen.md 0s (1)): Film bleibt 25p, echtes 50i wird 50p ohne Kamm.
struct ZeilensprungTests {
    /// Rechenkern: ruhige Stellen gewebt, bewegte gemittelt, ohne Vorbild reine Feldverdopplung
    @Test func rechenkern() {
        // 4 Zeilen x 4 Werte: gerade Zeilen 100 (oberes Halbbild), ungerade 200 (unteres)
        let w = 4, h = 4
        var bild = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w { bild[y * w + x] = y & 1 == 0 ? 100 : 200 } }
        var vorher = bild
        vorher[1 * w + 0] = 50   // an (0, 1) bewegt sich das untere Halbbild
        var ziel = [UInt8](repeating: 0, count: w * h)
        let bewegt = bild.withUnsafeBufferPointer { a in vorher.withUnsafeBufferPointer { v in ziel.withUnsafeMutableBufferPointer { z in
            Halbbildrechnung.halbbild(ziel: z.baseAddress!, zielAbstand: w, aktuell: a.baseAddress!, aktuellAbstand: w,
                                      vorher: v.baseAddress!, vorherAbstand: w, bytesJeZeile: w, hoehe: h, paritaet: 0, schwelle: 10)
        } } }
        #expect(bewegt == 1)
        #expect(ziel[0] == 100 && ziel[2 * w] == 100, "eigene Zeilen")
        #expect(ziel[1 * w + 0] == 100, "bewegt: Mittel der Nachbarn im eigenen Halbbild")
        #expect(ziel[1 * w + 1] == 200, "ruhig: gewebt")
        #expect(ziel[3 * w + 0] == 200, "letzte Zeile ruhig: gewebt")
        let alle = bild.withUnsafeBufferPointer { a in ziel.withUnsafeMutableBufferPointer { z in
            Halbbildrechnung.halbbild(ziel: z.baseAddress!, zielAbstand: w, aktuell: a.baseAddress!, aktuellAbstand: w,
                                      vorher: nil, vorherAbstand: 0, bytesJeZeile: w, hoehe: h, paritaet: 1, schwelle: 10)
        } }
        #expect(alle == 2 * w)
        #expect(ziel.allSatisfy { $0 == 200 }, "unteres Halbbild verdoppelt")
    }

    @Test func halbbildangabe() {
        // Bildkopf, dann Bildkodierungs-Erweiterung: Byte 7 Bit 7 top_field_first, Byte 8 Bit 7 progressive_frame
        let kopf: [UInt8] = [0, 0, 1, 0x00, 0x00, 0x0F, 0xFF, 0xF8]
        let ext: [UInt8] = [0, 0, 1, 0xB5, 0x8F, 0xFF, 0xF3, 0x80, 0x80]
        #expect(Zeilensprung.halbbildangabe(kopf + ext) == .init(obenZuerst: true, progressiv: true))
        let ext2: [UInt8] = [0, 0, 1, 0xB5, 0x8F, 0xFF, 0xF3, 0x00, 0x00]
        #expect(Zeilensprung.halbbildangabe(kopf + ext2) == .init(obenZuerst: false, progressiv: false))
        // Slice vor der Erweiterung: keine Angabe
        #expect(Zeilensprung.halbbildangabe(kopf + [0, 0, 1, 0x01, 0, 0] + ext) == nil)
    }

    struct Lauf {
        var statistik: Zeilensprung.Statistik
        var zeiten: [Double]
        var eingabe: Int
        /// Ausgabebilder mit deutlichem Kamm (ueber 1/60 der Stichproben)
        var gekaemmt: Int
        var formate: Set<String>
    }

    static func lauf(_ name: String, verfahren: Zeilensprung.Verfahren = .bewegungsadaptiv) async throws -> Lauf {
        let d = try await ProgramStreamDemuxer.open(try FileByteSource(url: Testdaten.url(name)))
        let t = try #require(await d.tracks.first { $0.kind == .video })
        let vf = try VideoFormatFactory.make(for: t)
        let weg = try Zeilensprung(format: vf, verfahren: verfahren)
        var zeiten: [Double] = [], eingabe = 0, gekaemmt = 0, formate = Set<String>()
        func abholen() {
            while let sb = weg.dequeue() {
                zeiten.append(sb.presentationTimeStamp.seconds)
                guard let pb = sb.imageBuffer else { continue }
                formate.insert(DecoderProbe.fourCC(CVPixelBufferGetPixelFormatType(pb)))
                CVPixelBufferLockBaseAddress(pb, .readOnly)
                let p = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!.assumingMemoryBound(to: UInt8.self)
                let e = Telecine.Ebene(basis: UnsafePointer(p), zeilenabstand: CVPixelBufferGetBytesPerRowOfPlane(pb, 0),
                                       breite: CVPixelBufferGetWidthOfPlane(pb, 0), hoehe: CVPixelBufferGetHeightOfPlane(pb, 0))
                if Telecine.kamm(oben: e, unten: e) * 60 > (e.breite / 4) * e.hoehe { gekaemmt += 1 }
                CVPixelBufferUnlockBaseAddress(pb, .readOnly)
            }
        }
        while let p = try await d.nextPacket() {
            guard p.track == t.number else { continue }
            eingabe += p.frames.count
            weg.submit(try SampleBufferFactory.video(p, format: vf.formatDescription, frameDuration: t.defaultDuration))
            while !weg.isReadyForMoreMediaData { abholen(); try await Task.sleep(for: .milliseconds(2)) }
            abholen()
        }
        weg.finish()
        abholen()
        return Lauf(statistik: weg.statistik, zeiten: zeiten, eingabe: eingabe, gekaemmt: gekaemmt, formate: formate)
    }

    /// 25p-Film im Zeilensprung (wie Running Man): bleibt 25p, jedes Bild einmal, 40-ms-Raster, 4:2:0
    @Test(.enabled(if: FileManager.default.fileExists(atPath: Testdaten.url("pal_film.vob").path)))
    func filmBleibt25p() async throws {
        let l = try await Self.lauf("pal_film.vob")
        print("ZEILENSPRUNG Film: \(l.eingabe) hinein, \(l.zeiten.count) heraus, \(l.statistik)")
        #expect(l.statistik.modus == "film")
        #expect(l.statistik.wechsel == 0)
        #expect(l.statistik.decoderFehler == 0)
        #expect(l.zeiten.count == l.eingabe)
        let a = zip(l.zeiten.dropFirst(), l.zeiten).map { $0 - $1 }
        #expect(a.allSatisfy { abs($0 - 0.04) < 0.0005 })
        #expect(l.formate == ["420v"])
        #expect(l.gekaemmt == 0)
    }

    /// Echtes 50i: nach zwei gekaemmten Bildern 50p, Abstaende 20 ms, Ausgabe ohne Kamm
    @Test(.enabled(if: FileManager.default.fileExists(atPath: Testdaten.url("pal_halbbilder.vob").path)))
    func videoWird50p() async throws {
        for verfahren in Zeilensprung.Verfahren.allCases {
            let l = try await Self.lauf("pal_halbbilder.vob", verfahren: verfahren)
            print("ZEILENSPRUNG Video \(verfahren): \(l.eingabe) hinein, \(l.zeiten.count) heraus, gekaemmt \(l.gekaemmt), \(l.statistik)")
            #expect(l.statistik.modus == "video")
            #expect(l.statistik.obenZuerst == true)
            #expect(l.statistik.wechsel == 1)
            #expect(abs(l.zeiten.count - 2 * l.eingabe) <= 4, "zwei Bilder je Eingang (bis auf die ersten)")
            let a = zip(l.zeiten.dropFirst(), l.zeiten).map { $0 - $1 }
            #expect(a.dropFirst(4).allSatisfy { abs($0 - 0.02) < 0.0005 }, "50p")
            #expect(l.gekaemmt <= 3, "Kamm nur vor dem Umschalten")
            #expect(l.statistik.ausgaberate == 50)
            if verfahren == .bewegungsadaptiv { #expect(l.statistik.bewegtAnteil > 0 && l.statistik.bewegtAnteil < 1) }
        }
    }
}

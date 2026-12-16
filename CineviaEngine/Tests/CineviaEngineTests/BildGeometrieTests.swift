import CoreMedia
import CoreVideo
import Foundation
import Testing
import VideoToolbox
@testable import CineviaEngine

/// Befund Apple TV 13 (Owner, 11.11.2026): falsches Bildformat, schwarzer Balken nur links, mit Glaettung; gelaufen
/// waren ein anamorphes 720x576 (SAR 64:45) und 1080p in Arbeitsgroesse 720p. Der Renderer skaliert nach der
/// Formatbeschreibung jedes Bildes (PAR, saubere Apertur): Zwischenbilder muessen dieselbe Anzeigegroesse tragen wie die
/// Originale, gleich, was der Prozessor mit den Anhaengungen seiner Ziele macht.
@Suite("Geometrie der Ausgabebilder (Befund Apple TV 13)", .serialized)
struct BildGeometrieTests {
    static func puffer(_ w: Int, _ h: Int) throws -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
        return try #require(pb)
    }

    static func setzePAR(_ pb: CVPixelBuffer, _ h: Int, _ v: Int) {
        CVBufferSetAttachment(pb, kCVImageBufferPixelAspectRatioKey, [
            kCVImageBufferPixelAspectRatioHorizontalSpacingKey: h,
            kCVImageBufferPixelAspectRatioVerticalSpacingKey: v] as CFDictionary, .shouldPropagate)
    }

    static func setzeApertur(_ pb: CVPixelBuffer, _ w: Double, _ h: Double, x: Double, y: Double) {
        CVBufferSetAttachment(pb, kCVImageBufferCleanApertureKey, [
            kCVImageBufferCleanApertureWidthKey: w, kCVImageBufferCleanApertureHeightKey: h,
            kCVImageBufferCleanApertureHorizontalOffsetKey: x, kCVImageBufferCleanApertureVerticalOffsetKey: y] as CFDictionary,
                              .shouldPropagate)
    }

    @Test func uebertragenGleicheUndAndereGroesse() throws {
        let original = try Self.puffer(720, 576)
        Self.setzePAR(original, 64, 45)
        Self.setzeApertur(original, 704, 576, x: 0, y: 0)
        // Ziel gleicher Groesse ohne Anhaengungen: bekommt beides
        let ziel = try Self.puffer(720, 576)
        BildGeometrie.uebertragen(von: original, auf: ziel)
        let g = BildGeometrie.aus(gezeigt: ziel)
        #expect(g.par == "64:45" && g.apertur == "704x576 @ 0,0", "\(g.kurz)")
        #expect(g.anzeigeBreite == 1001.2 && g.anzeigeHoehe == 576, "\(g.kurz)")
        // Ziel mit falscher Apertur (Versatz) und ohne PAR, andere Groesse: PAR wie das Original, Apertur weg
        let klein = try Self.puffer(640, 360)
        Self.setzeApertur(klein, 1920, 1080, x: -40, y: 0)
        BildGeometrie.uebertragen(von: original, auf: klein)
        let k = BildGeometrie.aus(gezeigt: klein)
        #expect(k.par == "64:45" && k.apertur == nil, "\(k.kurz)")
        // Original ohne PAR: eine PAR am Ziel geht weg
        let quadrat = try Self.puffer(1920, 1080)
        let z2 = try Self.puffer(1920, 1080)
        Self.setzePAR(z2, 4, 3)
        BildGeometrie.uebertragen(von: quadrat, auf: z2)
        #expect(BildGeometrie.aus(gezeigt: z2).par == nil)
    }

    /// Wandler mit Attrappe, die die Anhaengungen ihrer Ziele verdirbt (PAR weg, Apertur mit Versatz wie fuer ein
    /// groesseres Bild): alle Ausgabebilder tragen trotzdem die Anzeigegroesse des Originals, keine Art wechselt die Form
    func fahre(w: Int, h: Int, par: (h: Int, v: Int)?, arbeitsgroesse: Bildklasse?) async throws
        -> (geometrie: [String: BildGeometrie], stat: BildratenWandler.Statistik) {
        let attrappe: BildratenWandler.ProzessorAttrappe = { _, _, ziele, fertig in
            for z in ziele {
                CVBufferRemoveAttachment(z, kCVImageBufferPixelAspectRatioKey)
                Self.setzeApertur(z, Double(CVPixelBufferGetWidth(z)) + 200, Double(CVPixelBufferGetHeight(z)), x: -100, y: 0)
            }
            fertig(nil)
        }
        let bilder = try HaengerTests.h264(anzahl: 48, w: w, h: h, par: par)
        let fd = try #require(CMSampleBufferGetFormatDescription(bilder[0]))
        let format = VideoFormat(formatDescription: fd, codecType: kCMVideoCodecType_H264, configuration: nil, colourSource: .none,
                                 masteringSource: .none, lightLevelSource: .none,
                                 dimensions: CMVideoFormatDescriptionGetDimensions(fd), frameRate: 24000.0 / 1001)
        let wandler = try BildratenWandler(format: format, modus: .niedrigeLatenz, arbeitsgroesse: arbeitsgroesse, attrappe: attrappe)
        var ausgabe: [CMSampleBuffer] = []
        try await HaengerTests.fahre(wandler, bilder, ausgabe: &ausgabe)
        try await HaengerTests.abschliessen(wandler, ausgabe: &ausgabe)
        var geometrie: [String: BildGeometrie] = [:]
        for sb in ausgabe { if let g = BildGeometrie.aus(sb) { BildGeometrie.zaehle(g, in: &geometrie) } }
        let stat = wandler.statistik
        wandler.invalidate()
        return (geometrie, stat)
    }

    @Test func anamorphPAL() async throws {
        let (g, s) = try await fahre(w: 720, h: 576, par: (64, 45), arbeitsgroesse: nil)
        print("GEOMETRIE PAL: " + g.values.map(\.kurz).sorted().joined(separator: " | ") + " formatNeu \(s.formatNeu)")
        let q = try #require(g["quelle"]), z = try #require(g["zwischen"])
        #expect(q.par == "64:45" && q.anzeigeBreite == 1024 && q.anzeigeHoehe == 576, "\(q.kurz)")
        #expect(z.par == q.par && z.apertur == q.apertur, "\(z.kurz)")
        #expect(z.anzeigeBreite == q.anzeigeBreite && z.anzeigeHoehe == q.anzeigeHoehe, "\(z.kurz)")
        #expect(q.wechsel == 0 && z.wechsel == 0)
        #expect(z.anzahl > 40)
    }

    @Test func arbeitsgroesse1080in720() async throws {
        let (g, s) = try await fahre(w: 1920, h: 1080, par: nil, arbeitsgroesse: .p720)
        print("GEOMETRIE 1080p@720p: " + g.values.map(\.kurz).sorted().joined(separator: " | ") + " formatNeu \(s.formatNeu)")
        let q = try #require(g["quelle"]), z = try #require(g["zwischen"])
        #expect(z.breite == 1920 && z.hoehe == 1080)
        // Quadratische Pixel: der Encoder der Testquelle schreibt je nach Lauf kein PAR oder "1:1" an (26.11.2026 mit 1:1,
        // vorher ohne; Engine unveraendert). Gemeint ist: das Zwischenbild behaelt die Geometrie der Quelle, und 1:1 ist kein PAR
        #expect((z.par ?? "1:1") == "1:1" && (q.par ?? "1:1") == "1:1" && z.apertur == q.apertur, "\(z.kurz)")
        #expect(z.anzeigeBreite == 1920 && z.anzeigeHoehe == 1080, "\(z.kurz)")
        #expect(q.wechsel == 0 && z.wechsel == 0)
    }
}

import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import CineviaEngine

/// Kompakter Eingang der Glaettung (Befund 405b2b6, Speicher): Decoder 420v, RGhA erst vor dem Prozessor.
@Suite("Kompakter Eingang der Glaettung")
struct KompaktEingangTests {
    static var rghaAttribute: [String: Any] {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_64RGBAHalf,
         kCVPixelBufferWidthKey as String: 1920, kCVPixelBufferHeightKey as String: 1080]
    }

    /// Mittelwert R, G, B eines RGhA-Puffers (jeder 16. Punkt)
    static func rgb(_ p: CVPixelBuffer) -> (Double, Double, Double) {
        CVPixelBufferLockBaseAddress(p, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(p, .readOnly) }
        let base = CVPixelBufferGetBaseAddress(p)!
        let zeile = CVPixelBufferGetBytesPerRow(p)
        var r = 0.0, g = 0.0, b = 0.0, n = 0.0
        for y in stride(from: 0, to: CVPixelBufferGetHeight(p), by: 16) {
            let z = (base + y * zeile).assumingMemoryBound(to: Float16.self)
            for x in stride(from: 0, to: CVPixelBufferGetWidth(p), by: 16) {
                r += Double(z[x * 4]); g += Double(z[x * 4 + 1]); b += Double(z[x * 4 + 2]); n += 1
            }
        }
        return (r / n, g / n, b / n)
    }

    /// 420v wie vom Decoder: ueber die kompakte Ausgabe aus einem RGhA-Bild (BT.709, Angaben am Puffer)
    static func quelle420v(r: Float, g: Float, b: Float) throws -> CVPixelBuffer {
        let k = try #require(KompaktAusgabe(breite: 1920, hoehe: 1080, formatDescription: try KompaktAusgabeTests.formatBeschreibung(1920, 1080)))
        return try #require(k.wandle(try KompaktAusgabeTests.rgha(1920, 1080, r: r, g: g, b: b)))
    }

    @Test func wandeltNachRGhAMitFarbangaben() throws {
        let e = try #require(KompaktEingang(zielAttribute: Self.rghaAttribute))
        let q = try Self.quelle420v(r: 0.6, g: 0.2, b: 0.1)
        #expect(CVPixelBufferGetPixelFormatType(q) == KompaktEingang.format)
        let z = try #require(e.fuerProzessor(q))
        #expect(CVPixelBufferGetPixelFormatType(z) == kCVPixelFormatType_64RGBAHalf)
        #expect(CVPixelBufferGetIOSurface(z) != nil, "IOSurface fuer den Prozessor")
        let (r, g, b) = Self.rgb(z)
        print(String(format: "EINGANG 420v -> RGhA: %.3f %.3f %.3f (soll 0,6 0,2 0,1)", r, g, b))
        #expect(abs(r - 0.6) < 0.03 && abs(g - 0.2) < 0.03 && abs(b - 0.1) < 0.03)
        let prim = CVBufferCopyAttachment(z, kCVImageBufferColorPrimariesKey, nil) as? String
        #expect(prim == (kCVImageBufferColorPrimaries_ITU_R_709_2 as String), "Farbangaben der Quelle am RGhA-Puffer")
        let s = e.zustand
        #expect(s.aktiv && s.bilder == 1 && s.fehler == 0)
    }

    /// b eines Paares ist a des naechsten: eine Wandlung je Quellbild, die letzten zwei bleiben gemerkt
    @Test func folgebildWirdNichtZweimalGewandelt() throws {
        let e = try #require(KompaktEingang(zielAttribute: Self.rghaAttribute))
        let q1 = try Self.quelle420v(r: 0.5, g: 0.5, b: 0.5)
        let q2 = try Self.quelle420v(r: 0.4, g: 0.4, b: 0.4)
        let q3 = try Self.quelle420v(r: 0.3, g: 0.3, b: 0.3)
        let a1 = try #require(e.fuerProzessor(q1)), b1 = try #require(e.fuerProzessor(q2))   // Paar 1
        let a2 = try #require(e.fuerProzessor(q2)), b2 = try #require(e.fuerProzessor(q3))   // Paar 2
        #expect(a2 === b1)
        #expect(a1 !== b1 && b2 !== b1)
        #expect(e.zustand.bilder == 3 && e.zustand.wiederverwendet == 1)
        e.leeren()
        _ = try #require(e.fuerProzessor(q3))
        #expect(e.zustand.bilder == 4, "nach Reset neu gewandelt")
        // Schon RGhA (Decoder ohne kompakten Eingang): unveraendert
        let r = try KompaktAusgabeTests.rgha(64, 64, r: 0.1, g: 0.1, b: 0.1)
        #expect(e.fuerProzessor(r) === r)
    }

    /// SDR 8 Bit -> 420v; HDR und 10 Bit seit Engine 22 -> x420 (HDRKompaktTests); andere Prozessorformate nicht
    @Test func fuerSDRUndHDR() {
        func fmt(hdr: Bool, bits: Int?) -> VideoFormat {
            var ext: [String: Any] = [:]
            if hdr { ext[kCMFormatDescriptionExtension_TransferFunction as String] = kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ }
            if let bits { ext[kCMFormatDescriptionExtension_BitsPerComponent as String] = bits }
            var f: CMFormatDescription?
            CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault, codecType: kCMVideoCodecType_HEVC, width: 1920, height: 1080,
                                           extensions: ext as CFDictionary, formatDescriptionOut: &f)
            return VideoFormat(formatDescription: f!, codecType: kCMVideoCodecType_HEVC, configuration: nil, colourSource: .container,
                               masteringSource: .none, lightLevelSource: .none,
                               dimensions: CMVideoFormatDescriptionGetDimensions(f!), frameRate: 23.976)
        }
        let rgha = kCVPixelFormatType_64RGBAHalf
        #expect(KompaktEingang.grund(fuer: fmt(hdr: false, bits: nil), quellFormat: rgha) == nil)
        #expect(KompaktEingang.decoderFormat(fuer: fmt(hdr: false, bits: nil)) == KompaktEingang.format)
        #expect(KompaktEingang.grund(fuer: fmt(hdr: true, bits: 10), quellFormat: rgha) == nil)
        #expect(KompaktEingang.decoderFormat(fuer: fmt(hdr: true, bits: 10)) == KompaktEingang.format10)
        #expect(KompaktEingang.grund(fuer: fmt(hdr: false, bits: 10), quellFormat: rgha) == nil)
        #expect(KompaktEingang.decoderFormat(fuer: fmt(hdr: false, bits: 10)) == KompaktEingang.format10)
        #expect(KompaktEingang.grund(fuer: fmt(hdr: true, bits: 12), quellFormat: rgha) != nil)
        #expect(KompaktEingang.grund(fuer: fmt(hdr: false, bits: nil), quellFormat: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) != nil)
    }
}

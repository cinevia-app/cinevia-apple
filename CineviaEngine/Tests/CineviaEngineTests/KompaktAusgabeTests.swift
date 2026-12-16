import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import CineviaEngine

/// Kompakte Ausgabe der Glaettung (Befund 671e162, Speicher): RGhA -> 420v mit BT.709, Werte und Zeit je Bild.
@Suite("Kompakte Ausgabe der Glaettung")
struct KompaktAusgabeTests {
    static func rgha(_ w: Int, _ h: Int, r: Float, g: Float, b: Float) throws -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        let attrs: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary]
        CVPixelBufferCreate(kCFAllocatorDefault, w, h, kCVPixelFormatType_64RGBAHalf, attrs as CFDictionary, &pb)
        let p = try #require(pb)
        CVBufferSetAttachment(p, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(p, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVPixelBufferLockBaseAddress(p, [])
        let base = try #require(CVPixelBufferGetBaseAddress(p))
        let zeile = CVPixelBufferGetBytesPerRow(p)
        for y in 0..<h {
            let z = (base + y * zeile).assumingMemoryBound(to: Float16.self)
            for x in 0..<w { z[x * 4] = Float16(r); z[x * 4 + 1] = Float16(g); z[x * 4 + 2] = Float16(b); z[x * 4 + 3] = 1 }
        }
        CVPixelBufferUnlockBaseAddress(p, [])
        return p
    }

    static func formatBeschreibung(_ w: Int, _ h: Int) throws -> CMFormatDescription {
        var f: CMFormatDescription?
        let ext: [CFString: Any] = [kCMFormatDescriptionExtension_YCbCrMatrix: kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2,
                                    kCMFormatDescriptionExtension_ColorPrimaries: kCMFormatDescriptionColorPrimaries_ITU_R_709_2,
                                    kCMFormatDescriptionExtension_TransferFunction: kCMFormatDescriptionTransferFunction_ITU_R_709_2]
        CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault, codecType: kCMVideoCodecType_H264, width: Int32(w),
                                       height: Int32(h), extensions: ext as CFDictionary, formatDescriptionOut: &f)
        return try #require(f)
    }

    /// Mittelwerte von Y, Cb, Cr (8 Bit) eines 420v-Puffers
    static func ycc(_ p: CVPixelBuffer) -> (Double, Double, Double) {
        CVPixelBufferLockBaseAddress(p, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(p, .readOnly) }
        let y = CVPixelBufferGetBaseAddressOfPlane(p, 0)!.assumingMemoryBound(to: UInt8.self)
        let c = CVPixelBufferGetBaseAddressOfPlane(p, 1)!.assumingMemoryBound(to: UInt8.self)
        let yz = CVPixelBufferGetBytesPerRowOfPlane(p, 0), cz = CVPixelBufferGetBytesPerRowOfPlane(p, 1)
        let w = CVPixelBufferGetWidth(p), h = CVPixelBufferGetHeight(p)
        var sy = 0.0, sb = 0.0, sr = 0.0, n = 0.0, m = 0.0
        for j in stride(from: 0, to: h, by: 8) { for i in stride(from: 0, to: w, by: 8) { sy += Double(y[j * yz + i]); n += 1 } }
        for j in stride(from: 0, to: h / 2, by: 8) {
            for i in stride(from: 0, to: w / 2, by: 8) { sb += Double(c[j * cz + i * 2]); sr += Double(c[j * cz + i * 2 + 1]); m += 1 }
        }
        return (sy / n, sb / m, sr / m)
    }

    @Test func wandeltNach420vMitBT709() throws {
        let w = 1920, h = 1080
        let k = try #require(KompaktAusgabe(breite: w, hoehe: h, formatDescription: try Self.formatBeschreibung(w, h)))
        // Mittelgrau und ein Rot (R' 0,6, G' 0,2, B' 0,1), Werte wie RGhA aus dem Decoder (nichtlinear kodiert)
        for (r, g, b) in [(Float(0.5), Float(0.5), Float(0.5)), (0.6, 0.2, 0.1)] {
            let q = try Self.rgha(w, h, r: r, g: g, b: b)
            let z = try #require(k.wandle(q))
            #expect(CVPixelBufferGetPixelFormatType(z) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
            let (y, cb, cr) = Self.ycc(z)
            // BT.709, Videobereich
            let ey = 0.2126 * Double(r) + 0.7152 * Double(g) + 0.0722 * Double(b)
            let soll = (16 + 219 * ey, 128 + 224 * (Double(b) - ey) / 1.8556, 128 + 224 * (Double(r) - ey) / 1.5748)
            #expect(abs(y - soll.0) < 2 && abs(cb - soll.1) < 2 && abs(cr - soll.2) < 2, "Y \(y) Cb \(cb) Cr \(cr), soll \(soll)")
            let m = CVBufferCopyAttachment(z, kCVImageBufferYCbCrMatrixKey, nil) as? String
            #expect(m == (kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String))
        }
        // Dasselbe Quellbild zweimal: wiederverwendet, nicht noch einmal gewandelt
        let q = try Self.rgha(w, h, r: 0.3, g: 0.3, b: 0.3)
        let a = try #require(k.wandle(q)), b = try #require(k.wandle(q))
        #expect(a === b && k.zustand.wiederverwendet == 1)
        #expect(KompaktAusgabe.bytes(a) * 4 < KompaktAusgabe.bytes(q), "\(KompaktAusgabe.bytes(a)) gegen \(KompaktAusgabe.bytes(q))")
    }

    /// Zeit je Bild (1080p) als Zahl fuer die Doku; im VM ohne Aussage ueber den Mac, darum nur eine lose Grenze
    @Test func zeitJeBild() throws {
        let w = 1920, h = 1080
        let k = try #require(KompaktAusgabe(breite: w, hoehe: h, formatDescription: try Self.formatBeschreibung(w, h)))
        let quellen = try (0..<4).map { i in try Self.rgha(w, h, r: 0.1 * Float(i), g: 0.4, b: 0.6) }
        for i in 0..<60 { _ = k.wandle(quellen[i % 4]) }
        let s = k.zustand
        print("KompaktAusgabe 1080p RGhA -> 420v: \(s.bilder) Bilder, \(s.msMittel) ms im Mittel, hoechstens \(s.msMax) ms")
        #expect(s.bilder == 60 && s.fehler == 0 && s.aktiv)
        #expect(s.msMittel < 50)
    }

    /// Stufe an (HDR und 10 Bit seit Engine 22 nach x420: HDRKompaktTests)
    @Test func nurFuerSDR() {
        #expect(KompaktAusgabe.an)
    }
}

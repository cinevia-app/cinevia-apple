import CoreVideo
@testable import CineviaEngine
import Foundation
import Testing

/// Rechenzeit der Signatur je Bild an einem 4K-Bild mit 10 Bit (Befund des Owners: mit der Schnitterkennung kam das
/// MacBook Pro im Debug-Build nicht mehr nach). Der Test laeuft im Debug-Build wie die App beim Entwickeln.
@Suite("Signatur-Rechenzeit")
struct SignaturZeitTests {
    static func uhd(_ typ: OSType) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        let attr = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        CVPixelBufferCreate(kCFAllocatorDefault, 3840, 2160, typ, attr, &pb)
        guard let pb else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        if let p = CVPixelBufferGetBaseAddressOfPlane(pb, 0) ?? CVPixelBufferGetBaseAddress(pb) {
            let zeile = CVPixelBufferIsPlanar(pb) ? CVPixelBufferGetBytesPerRowOfPlane(pb, 0) : CVPixelBufferGetBytesPerRow(pb)
            for y in 0..<2160 { memset(p + y * zeile, Int32(y % 251), zeile) }
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        return pb
    }

    @Test func signatur4K() throws {
        for (name, typ) in [("10 Bit", kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange), ("8 Bit", kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
                            ("RGhA", kCVPixelFormatType_64RGBAHalf)] {
            let pb = try #require(Self.uhd(typ))
            #expect(Bildsignatur.aus(pb) != nil, "\(name) lesbar")
            let n = 50
            let m = Zeitmessung.messen { for _ in 0..<n { _ = Bildsignatur.aus(pb) } }
            let us = m.rechenUs / Double(n), uhrUs = m.uhrUs / Double(n)
            print("SIGNATUR \(name) 3840x2160: \(String(format: "%.0f", us)) us Rechenzeit je Bild, Uhr \(String(format: "%.0f", uhrUs)) us, "
                  + Zeitmessung.lastText)
            // Ohne -O waren es 1300 us (Befund 8051163); mit dem Modul `Bildmerkmale` rund 50. Geprueft wird die
            // Rechenzeit des Threads (die Signatur rechnet einfaedig): auf dem ausgelasteten Runner (CI 34090, Last bis
            // 64) zeigte die Uhr 342 us, weil der Thread auf einen Kern wartete, nicht weil der Code langsamer war
            #expect(us < 300, "\(name): \(us) us Rechenzeit je Bild (Uhr \(uhrUs) us)")
        }
    }

    @Test func urteilJePaar() {
        let a = SchnittTests.bild(grund: 0.1, quadrat: 40), b = SchnittTests.bild(grund: 0.12, quadrat: 46)
        var e = Schnitterkennung()
        let n = 2000
        let m = Zeitmessung.messen { for i in 0..<n { _ = i & 1 == 0 ? e.bewerte(a, b) : e.bewerte(b, a) } }
        let us = m.rechenUs / Double(n)
        print("URTEIL je Paar: \(String(format: "%.1f", us)) us Rechenzeit, Uhr \(String(format: "%.1f", m.uhrUs / Double(n))) us, "
              + Zeitmessung.lastText)
        // Rechenzeit des Threads statt Uhr (wie `signatur4K`)
        #expect(us < 20, "\(us) us Rechenzeit je Paar (ohne -O waren es 107)")
    }
}

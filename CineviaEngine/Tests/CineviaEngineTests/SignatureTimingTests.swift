import CoreVideo
@testable import CineviaEngine
import Foundation
import Testing

/// Compute time of the signature per frame on a 10-bit 4K frame (Owner's finding: with cut detection the MacBook Pro
/// could no longer keep up in the debug build). The test runs in the debug build like the app during development.
@Suite("Signature compute time")
struct SignatureTimingTests {
    static func uhd(_ type: OSType) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        let attr = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        CVPixelBufferCreate(kCFAllocatorDefault, 3840, 2160, type, attr, &pb)
        guard let pb else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        if let p = CVPixelBufferGetBaseAddressOfPlane(pb, 0) ?? CVPixelBufferGetBaseAddress(pb) {
            let line = CVPixelBufferIsPlanar(pb) ? CVPixelBufferGetBytesPerRowOfPlane(pb, 0) : CVPixelBufferGetBytesPerRow(pb)
            for y in 0..<2160 { memset(p + y * line, Int32(y % 251), line) }
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        return pb
    }

    @Test func signature4K() throws {
        for (name, type) in [("10 Bit", kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange), ("8 Bit", kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
                            ("RGhA", kCVPixelFormatType_64RGBAHalf)] {
            let pb = try #require(Self.uhd(type))
            #expect(FrameSignature.off(pb) != nil, "\(name) readable")
            let n = 50
            let m = Timing.measure { for _ in 0..<n { _ = FrameSignature.off(pb) } }
            let us = m.computeUs / Double(n), clockUs = m.clockUs / Double(n)
            print("SIGNATURE \(name) 3840x2160: \(String(format: "%.0f", us)) us compute time per frame, wall clock \(String(format: "%.0f", clockUs)) us, "
                  + Timing.loadText)
            // Without -O it was 1300 us (finding 8051163); with the module `FrameFeatures` about 50. What is checked is the
            // thread's compute time (the signature is single-threaded): on the busy runner (CI 34090, load up to
            // 64) the wall clock showed 342 us because the thread was waiting for a core, not because the code was slower
            #expect(us < 300, "\(name): \(us) us compute time per frame (wall clock \(clockUs) us)")
        }
    }

    @Test func verdictPerPair() {
        let a = CutTests.image(reason: 0.1, square: 40), b = CutTests.image(reason: 0.12, square: 46)
        var e = CutDetector()
        let n = 2000
        let m = Timing.measure { for i in 0..<n { _ = i & 1 == 0 ? e.assess(a, b) : e.assess(b, a) } }
        let us = m.computeUs / Double(n)
        print("VERDICT per pair: \(String(format: "%.1f", us)) us compute time, wall clock \(String(format: "%.1f", m.clockUs / Double(n))) us, "
              + Timing.loadText)
        // thread compute time instead of wall clock (like `signature4K`)
        #expect(us < 20, "\(us) us compute time per pair (without -O it was 107)")
    }
}

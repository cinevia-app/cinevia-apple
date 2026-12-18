import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import CineviaEngine

/// Compact output of smoothing (finding 671e162, memory): RGhA -> 420v with BT.709, values and time per frame.
@Suite("Smoothing compact output")
struct CompactOutputTests {
    static func rgha(_ w: Int, _ h: Int, r: Float, g: Float, b: Float) throws -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        let attrs: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary]
        CVPixelBufferCreate(kCFAllocatorDefault, w, h, kCVPixelFormatType_64RGBAHalf, attrs as CFDictionary, &pb)
        let p = try #require(pb)
        CVBufferSetAttachment(p, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(p, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVPixelBufferLockBaseAddress(p, [])
        let base = try #require(CVPixelBufferGetBaseAddress(p))
        let line = CVPixelBufferGetBytesPerRow(p)
        for y in 0..<h {
            let z = (base + y * line).assumingMemoryBound(to: Float16.self)
            for x in 0..<w { z[x * 4] = Float16(r); z[x * 4 + 1] = Float16(g); z[x * 4 + 2] = Float16(b); z[x * 4 + 3] = 1 }
        }
        CVPixelBufferUnlockBaseAddress(p, [])
        return p
    }

    static func formatDesc(_ w: Int, _ h: Int) throws -> CMFormatDescription {
        var f: CMFormatDescription?
        let ext: [CFString: Any] = [kCMFormatDescriptionExtension_YCbCrMatrix: kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2,
                                    kCMFormatDescriptionExtension_ColorPrimaries: kCMFormatDescriptionColorPrimaries_ITU_R_709_2,
                                    kCMFormatDescriptionExtension_TransferFunction: kCMFormatDescriptionTransferFunction_ITU_R_709_2]
        CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault, codecType: kCMVideoCodecType_H264, width: Int32(w),
                                       height: Int32(h), extensions: ext as CFDictionary, formatDescriptionOut: &f)
        return try #require(f)
    }

    /// Mean values of Y, Cb, Cr (8 bit) of a 420v buffer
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

    @Test func convertsTo420vWithBT709() throws {
        let w = 1920, h = 1080
        let k = try #require(CompactOutput(width: w, height: h, formatDescription: try Self.formatDesc(w, h)))
        // mid gray and a red (R' 0.6, G' 0.2, B' 0.1), values like RGhA from the decoder (nonlinearly encoded)
        for (r, g, b) in [(Float(0.5), Float(0.5), Float(0.5)), (0.6, 0.2, 0.1)] {
            let q = try Self.rgha(w, h, r: r, g: g, b: b)
            let z = try #require(k.convert(q))
            #expect(CVPixelBufferGetPixelFormatType(z) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
            let (y, cb, cr) = Self.ycc(z)
            // BT.709, video range
            let ey = 0.2126 * Double(r) + 0.7152 * Double(g) + 0.0722 * Double(b)
            let expected = (16 + 219 * ey, 128 + 224 * (Double(b) - ey) / 1.8556, 128 + 224 * (Double(r) - ey) / 1.5748)
            #expect(abs(y - expected.0) < 2 && abs(cb - expected.1) < 2 && abs(cr - expected.2) < 2, "Y \(y) Cb \(cb) Cr \(cr), expected \(expected)")
            let m = CVBufferCopyAttachment(z, kCVImageBufferYCbCrMatrixKey, nil) as? String
            #expect(m == (kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String))
        }
        // the same source frame twice: reused, not converted again
        let q = try Self.rgha(w, h, r: 0.3, g: 0.3, b: 0.3)
        let a = try #require(k.convert(q)), b = try #require(k.convert(q))
        #expect(a === b && k.state.reused == 1)
        #expect(CompactOutput.bytes(a) * 4 < CompactOutput.bytes(q), "\(CompactOutput.bytes(a)) vs. \(CompactOutput.bytes(q))")
    }

    /// Time per frame (1080p) as a number for the docs; in the VM it says nothing about the Mac, hence only a loose limit
    @Test func timePerFrame() throws {
        let w = 1920, h = 1080
        let k = try #require(CompactOutput(width: w, height: h, formatDescription: try Self.formatDesc(w, h)))
        let sources = try (0..<4).map { i in try Self.rgha(w, h, r: 0.1 * Float(i), g: 0.4, b: 0.6) }
        for i in 0..<60 { _ = k.convert(sources[i % 4]) }
        let s = k.state
        print("CompactOutput 1080p RGhA -> 420v: \(s.images) frames, \(s.msMean) ms on average, at most \(s.msMax) ms")
        #expect(s.images == 60 && s.failure == 0 && s.active)
        #expect(s.msMean < 50)
    }

    /// Stage on (HDR and 10 bit since Engine 22 to x420: HDRCompactTests)
    @Test func onlyForSDR() {
        #expect(CompactOutput.on)
    }
}

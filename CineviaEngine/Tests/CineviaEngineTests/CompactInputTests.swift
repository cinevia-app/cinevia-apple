import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import CineviaEngine

/// Compact input of smoothing (finding 405b2b6, memory): decoder 420v, RGhA only right before the processor.
@Suite("Compact input of smoothing")
struct CompactInputTests {
    static var rghaAttributes: [String: Any] {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_64RGBAHalf,
         kCVPixelBufferWidthKey as String: 1920, kCVPixelBufferHeightKey as String: 1080]
    }

    /// Mean R, G, B of an RGhA buffer (every 16th pixel)
    static func rgb(_ p: CVPixelBuffer) -> (Double, Double, Double) {
        CVPixelBufferLockBaseAddress(p, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(p, .readOnly) }
        let base = CVPixelBufferGetBaseAddress(p)!
        let line = CVPixelBufferGetBytesPerRow(p)
        var r = 0.0, g = 0.0, b = 0.0, n = 0.0
        for y in stride(from: 0, to: CVPixelBufferGetHeight(p), by: 16) {
            let z = (base + y * line).assumingMemoryBound(to: Float16.self)
            for x in stride(from: 0, to: CVPixelBufferGetWidth(p), by: 16) {
                r += Double(z[x * 4]); g += Double(z[x * 4 + 1]); b += Double(z[x * 4 + 2]); n += 1
            }
        }
        return (r / n, g / n, b / n)
    }

    /// 420v as from the decoder: via the compact output from an RGhA frame (BT.709, info attached to the buffer)
    static func source420v(r: Float, g: Float, b: Float) throws -> CVPixelBuffer {
        let k = try #require(CompactOutput(width: 1920, height: 1080, formatDescription: try CompactOutputTests.formatDesc(1920, 1080)))
        return try #require(k.convert(try CompactOutputTests.rgha(1920, 1080, r: r, g: g, b: b)))
    }

    @Test func convertsToRGhAWithColorInfo() throws {
        let e = try #require(CompactInput(targetAttributes: Self.rghaAttributes))
        let q = try Self.source420v(r: 0.6, g: 0.2, b: 0.1)
        #expect(CVPixelBufferGetPixelFormatType(q) == CompactInput.format)
        let z = try #require(e.forProcessor(q))
        #expect(CVPixelBufferGetPixelFormatType(z) == kCVPixelFormatType_64RGBAHalf)
        #expect(CVPixelBufferGetIOSurface(z) != nil, "IOSurface for the processor")
        let (r, g, b) = Self.rgb(z)
        print(String(format: "INPUT 420v -> RGhA: %.3f %.3f %.3f (expected 0.6 0.2 0.1)", r, g, b))
        #expect(abs(r - 0.6) < 0.03 && abs(g - 0.2) < 0.03 && abs(b - 0.1) < 0.03)
        let prim = CVBufferCopyAttachment(z, kCVImageBufferColorPrimariesKey, nil) as? String
        #expect(prim == (kCVImageBufferColorPrimaries_ITU_R_709_2 as String), "color info of the source on the RGhA buffer")
        let s = e.state
        #expect(s.active && s.images == 1 && s.failure == 0)
    }

    /// b of one pair is a of the next: one conversion per source frame, the last two stay remembered
    @Test func nextFrameIsNotConvertedTwice() throws {
        let e = try #require(CompactInput(targetAttributes: Self.rghaAttributes))
        let q1 = try Self.source420v(r: 0.5, g: 0.5, b: 0.5)
        let q2 = try Self.source420v(r: 0.4, g: 0.4, b: 0.4)
        let q3 = try Self.source420v(r: 0.3, g: 0.3, b: 0.3)
        let a1 = try #require(e.forProcessor(q1)), b1 = try #require(e.forProcessor(q2))   // pair 1
        let a2 = try #require(e.forProcessor(q2)), b2 = try #require(e.forProcessor(q3))   // pair 2
        #expect(a2 === b1)
        #expect(a1 !== b1 && b2 !== b1)
        #expect(e.state.images == 3 && e.state.reused == 1)
        e.empty()
        _ = try #require(e.forProcessor(q3))
        #expect(e.state.images == 4, "converted again after reset")
        // Already RGhA (decoder without compact input): unchanged
        let r = try CompactOutputTests.rgha(64, 64, r: 0.1, g: 0.1, b: 0.1)
        #expect(e.forProcessor(r) === r)
    }

    /// SDR 8 bit -> 420v; HDR and 10 bit since Engine 22 -> x420 (HDRKompaktTests); other processor formats not
    @Test func forSDRAndHDR() {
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
        #expect(CompactInput.reason(forValue: fmt(hdr: false, bits: nil), sourceFormat: rgha) == nil)
        #expect(CompactInput.decoderFormat(forValue: fmt(hdr: false, bits: nil)) == CompactInput.format)
        #expect(CompactInput.reason(forValue: fmt(hdr: true, bits: 10), sourceFormat: rgha) == nil)
        #expect(CompactInput.decoderFormat(forValue: fmt(hdr: true, bits: 10)) == CompactInput.format10)
        #expect(CompactInput.reason(forValue: fmt(hdr: false, bits: 10), sourceFormat: rgha) == nil)
        #expect(CompactInput.decoderFormat(forValue: fmt(hdr: false, bits: 10)) == CompactInput.format10)
        #expect(CompactInput.reason(forValue: fmt(hdr: true, bits: 12), sourceFormat: rgha) != nil)
        #expect(CompactInput.reason(forValue: fmt(hdr: false, bits: nil), sourceFormat: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) != nil)
    }
}

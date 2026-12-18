import CoreMedia
import CoreVideo
import Foundation
import Testing
import VideoToolbox
@testable import CineviaEngine

/// Finding Apple TV 13 (Owner, 11.11.2026): wrong picture format, black bar only on the left, with smoothing; what had
/// played was an anamorphic 720x576 (SAR 64:45) and 1080p at working size 720p. The renderer scales according to the
/// format description of each frame (PAR, clean aperture): interpolated frames must carry the same display size as the
/// originals, no matter what the processor does with the attachments of its targets.
@Suite("Geometry of the output frames (finding Apple TV 13)", .serialized)
struct FrameGeometryTests {
    static func buffer(_ w: Int, _ h: Int) throws -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
        return try #require(pb)
    }

    static func setPAR(_ pb: CVPixelBuffer, _ h: Int, _ v: Int) {
        CVBufferSetAttachment(pb, kCVImageBufferPixelAspectRatioKey, [
            kCVImageBufferPixelAspectRatioHorizontalSpacingKey: h,
            kCVImageBufferPixelAspectRatioVerticalSpacingKey: v] as CFDictionary, .shouldPropagate)
    }

    static func setAperture(_ pb: CVPixelBuffer, _ w: Double, _ h: Double, x: Double, y: Double) {
        CVBufferSetAttachment(pb, kCVImageBufferCleanApertureKey, [
            kCVImageBufferCleanApertureWidthKey: w, kCVImageBufferCleanApertureHeightKey: h,
            kCVImageBufferCleanApertureHorizontalOffsetKey: x, kCVImageBufferCleanApertureVerticalOffsetKey: y] as CFDictionary,
                              .shouldPropagate)
    }

    @Test func transferSameAndDifferentSize() throws {
        let original = try Self.buffer(720, 576)
        Self.setPAR(original, 64, 45)
        Self.setAperture(original, 704, 576, x: 0, y: 0)
        // Target of the same size without attachments: gets both
        let target = try Self.buffer(720, 576)
        FrameGeometry.transfer(from: original, on: target)
        let g = FrameGeometry.off(wasShown: target)
        #expect(g.par == "64:45" && g.aperture == "704x576 @ 0,0", "\(g.short)")
        #expect(g.displayWidth == 1001.2 && g.displayHeight == 576, "\(g.short)")
        // Target with wrong aperture (offset) and without PAR, different size: PAR like the original, aperture removed
        let small = try Self.buffer(640, 360)
        Self.setAperture(small, 1920, 1080, x: -40, y: 0)
        FrameGeometry.transfer(from: original, on: small)
        let k = FrameGeometry.off(wasShown: small)
        #expect(k.par == "64:45" && k.aperture == nil, "\(k.short)")
        // Original without PAR: a PAR on the target is removed
        let square = try Self.buffer(1920, 1080)
        let z2 = try Self.buffer(1920, 1080)
        Self.setPAR(z2, 4, 3)
        FrameGeometry.transfer(from: square, on: z2)
        #expect(FrameGeometry.off(wasShown: z2).par == nil)
    }

    /// Converter with a mock that spoils the attachments of its targets (PAR removed, aperture with offset as for a
    /// larger frame): all output frames still carry the display size of the original, no kind changes shape
    func drive(w: Int, h: Int, par: (h: Int, v: Int)?, workingSize: ResolutionClass?) async throws
        -> (geometry: [String: FrameGeometry], stat: FrameRateConverter.Stats) {
        let mock: FrameRateConverter.ProcessorMock = { _, _, targets, done in
            for z in targets {
                CVBufferRemoveAttachment(z, kCVImageBufferPixelAspectRatioKey)
                Self.setAperture(z, Double(CVPixelBufferGetWidth(z)) + 200, Double(CVPixelBufferGetHeight(z)), x: -100, y: 0)
            }
            done(nil)
        }
        let images = try StallTests.h264(count: 48, w: w, h: h, par: par)
        let fd = try #require(CMSampleBufferGetFormatDescription(images[0]))
        let format = VideoFormat(formatDescription: fd, codecType: kCMVideoCodecType_H264, configuration: nil, colourSource: .none,
                                 masteringSource: .none, lightLevelSource: .none,
                                 dimensions: CMVideoFormatDescriptionGetDimensions(fd), frameRate: 24000.0 / 1001)
        let converter = try FrameRateConverter(format: format, mode: .lowLatency, workingSize: workingSize, mock: mock)
        var output: [CMSampleBuffer] = []
        try await StallTests.drive(converter, images, output: &output)
        try await StallTests.complete(converter, output: &output)
        var geometry: [String: FrameGeometry] = [:]
        for sb in output { if let g = FrameGeometry.off(sb) { FrameGeometry.count(g, in: &geometry) } }
        let stat = converter.statsSnapshot
        converter.invalidate()
        return (geometry, stat)
    }

    @Test func anamorphicPAL() async throws {
        let (g, s) = try await drive(w: 720, h: 576, par: (64, 45), workingSize: nil)
        print("GEOMETRY PAL: " + g.values.map(\.short).sorted().joined(separator: " | ") + " newFormats \(s.newFormats)")
        let q = try #require(g["source"]), z = try #require(g["between"])
        #expect(q.par == "64:45" && q.displayWidth == 1024 && q.displayHeight == 576, "\(q.short)")
        #expect(z.par == q.par && z.aperture == q.aperture, "\(z.short)")
        #expect(z.displayWidth == q.displayWidth && z.displayHeight == q.displayHeight, "\(z.short)")
        #expect(q.change == 0 && z.change == 0)
        #expect(z.count > 40)
    }

    @Test func workingSize1080in720() async throws {
        let (g, s) = try await drive(w: 1920, h: 1080, par: nil, workingSize: .p720)
        print("GEOMETRY 1080p@720p: " + g.values.map(\.short).sorted().joined(separator: " | ") + " newFormats \(s.newFormats)")
        let q = try #require(g["source"]), z = try #require(g["between"])
        #expect(z.width == 1920 && z.height == 1080)
        // Square pixels: depending on the run the encoder of the test source writes no PAR or "1:1" (26.11.2026 with 1:1,
        // before without; engine unchanged). What matters: the interpolated frame keeps the geometry of the source, and 1:1 is no PAR
        #expect((z.par ?? "1:1") == "1:1" && (q.par ?? "1:1") == "1:1" && z.aperture == q.aperture, "\(z.short)")
        #expect(z.displayWidth == 1920 && z.displayHeight == 1080, "\(z.short)")
        #expect(q.change == 0 && z.change == 0)
    }
}

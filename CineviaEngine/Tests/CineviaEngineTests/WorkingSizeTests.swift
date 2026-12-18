import CoreMedia
import CoreVideo
import Foundation
import Testing
import VideoToolbox
@testable import CineviaEngine

/// Finding iPad 7 (iPad M1, probe 2): lowLatency 1080p fails at the processor's size limit (-19730, also with the
/// grid phases 0.25/0.75), 720p runs in 22.5 ms. Path: lowLatency with an internal working size of 720p, the
/// original frames stay 1080p.
@Suite("Working size of smoothing (lowLatency 720p for 1080p)", .serialized)
struct WorkingSizeTests {
    typealias E = SmoothingProbeResult.Entry
    static let film1080 = SmoothingSource(width: 1920, height: 1080, fps: 23.976)

    /// Probe of the iPad M1 from finding 7
    static let ipad = SmoothingProbeResult(device: "iPad13,8", system: "26.6", items: [
        E(mode: "highQuality", resolutionClass: "1080p", isRunnable: true, realtime24: false, msMean: 51.6, calls: 30, pixelFormat: "RGhA", tenBit: true),
        E(mode: "highQuality", resolutionClass: "2160p", isRunnable: true, realtime24: false, msMean: 200.4, calls: 30, pixelFormat: "RGhA", tenBit: true),
        E(mode: "highQuality", resolutionClass: "720p", isRunnable: true, realtime24: false, msMean: 83.1, calls: 30, pixelFormat: "RGhA", tenBit: true),
        E(mode: "highQuality", resolutionClass: "540p", isRunnable: true, realtime24: false, msMean: 58.7, calls: 30, pixelFormat: "RGhA", tenBit: true),
        E(mode: "lowLatency", resolutionClass: "1080p", isRunnable: false, reason: "processor fails (30 of 30 calls: -19730 x30)"),
        E(mode: "lowLatency", resolutionClass: "2160p", isRunnable: false, reason: "at most 1080p"),
        E(mode: "lowLatency", resolutionClass: "720p", isRunnable: true, realtime24: true, msMean: 22.5, calls: 30, pixelFormat: "420v", tenBit: false),
    ])

    @Test func ipadChoosesLowLatencyIn720p() {
        let a = AutoSmoothing(platform: .iOS, probe: Self.ipad)
        let w = a.choice(Self.film1080)
        #expect(w.mode == .lowLatency, "\(w.reason)")
        #expect(w.reason.hasPrefix("lowLatency 1080p at working size 720p: 22.5 ms per pair"), "\(w.reason)")
        #expect(w.reason.contains("instead of highQuality: highQuality 1080p: 51.6 ms"), "\(w.reason)")
        #expect(a.workingSize(forValue: .lowLatency, Self.film1080) == .p720)
        #expect(a.workingSize(forValue: .highQuality, Self.film1080) == nil)
        // 720p and DVD sources: their own row, without downscaling
        let dvd = SmoothingSource(width: 720, height: 576, fps: 25)
        #expect(a.choice(dvd).mode == .lowLatency)
        #expect(a.workingSize(forValue: .lowLatency, dvd) == nil)
        // HDR: lowLatency has only 8 bit, also in 720p
        #expect(a.choice(SmoothingSource(width: 1920, height: 1080, fps: 23.976, hdr: true)).mode == .off)
        // 2160p not down to 720p
        #expect(a.choice(SmoothingSource(width: 3840, height: 2160, fps: 23.976)).mode == .off)
    }

    /// If lowLatency runs in 1080p (Mac), the source size stays; without its own 720p row (old probe) no working
    /// size; a running measurement above the limit also blocks the working size
    @Test func onlyWhenFullSizeFails() {
        var p = Self.ipad
        p.items[4] = E(mode: "lowLatency", resolutionClass: "1080p", isRunnable: true, realtime24: true, msMean: 18, calls: 30, pixelFormat: "420v")
        #expect(AutoSmoothing(platform: .iOS, probe: p).workingSize(forValue: .lowLatency, Self.film1080) == nil)
        p = Self.ipad
        p.items.remove(at: 6)
        #expect(AutoSmoothing(platform: .iOS, probe: p).choice(Self.film1080).mode == .off)
        p = Self.ipad
        p.items[6].msRunning = 45
        p.items[6].msRunningDate = Date()
        p.items[6].msRunningBoot = SmoothingMeasurementRun.deviceBoot
        #expect(AutoSmoothing(platform: .iOS, probe: p).choice(Self.film1080).mode == .off)
    }

    @Test func workingDimensions() {
        #expect(FrameRateConverter.workingDimensions(width: 1920, height: 1080, resolutionClass: .p720)! == (1280, 720))
        // Scope 2.40:1 keeps the aspect ratio, even numbers
        #expect(FrameRateConverter.workingDimensions(width: 1920, height: 800, resolutionClass: .p720)! == (1280, 534))
        #expect(FrameRateConverter.workingDimensions(width: 1440, height: 1080, resolutionClass: .p720)! == (960, 720))
        #expect(FrameRateConverter.workingDimensions(width: 1280, height: 720, resolutionClass: .p720) == nil)
        #expect(FrameRateConverter.workingDimensions(width: 720, height: 576, resolutionClass: .p720) == nil)
    }

    /// Converter with a mock instead of the processor: the processor gets the pair in 720p, all output frames are 1080p
    /// (interpolated frames upscaled, originals unchanged)
    @Test func converterDownscalesAndUpscales() async throws {
        final class Sizes: @unchecked Sendable {
            let lock = NSLock()
            var intake: Set<String> = []
            var targets: Set<String> = []
            var calls = 0
        }
        let g = Sizes()
        @Sendable func mass(_ p: CVPixelBuffer) -> String { "\(CVPixelBufferGetWidth(p))x\(CVPixelBufferGetHeight(p))" }
        let mock: FrameRateConverter.ProcessorMock = { a, b, targets, done in
            g.lock.withLock {
                g.calls += 1
                g.intake.formUnion([mass(a), mass(b)])
                g.targets.formUnion(targets.map(mass))
            }
            // Fill the interpolated frame with gray (420v) so that the upscaling has something to do
            for z in targets {
                CVPixelBufferLockBaseAddress(z, [])
                memset(CVPixelBufferGetBaseAddressOfPlane(z, 0), 100, CVPixelBufferGetBytesPerRowOfPlane(z, 0) * CVPixelBufferGetHeight(z))
                memset(CVPixelBufferGetBaseAddressOfPlane(z, 1), 128, CVPixelBufferGetBytesPerRowOfPlane(z, 1) * CVPixelBufferGetHeight(z) / 2)
                CVPixelBufferUnlockBaseAddress(z, [])
            }
            done(nil)
        }
        let images = try StallTests.h264(count: 48, w: 1920, h: 1080)
        let fd = try #require(CMSampleBufferGetFormatDescription(images[0]))
        let format = VideoFormat(formatDescription: fd, codecType: kCMVideoCodecType_H264, configuration: nil, colourSource: .none,
                                 masteringSource: .none, lightLevelSource: .none,
                                 dimensions: CMVideoFormatDescriptionGetDimensions(fd), frameRate: 24000.0 / 1001)
        let w = try FrameRateConverter(format: format, mode: .lowLatency, workingSize: .p720, mock: mock)
        #expect(w.workingSize == .p720)
        var output: [CMSampleBuffer] = []
        try await StallTests.drive(w, images, output: &output)
        try await StallTests.complete(w, output: &output)
        let s = w.statsSnapshot
        let off = Set(output.compactMap { CMSampleBufferGetImageBuffer($0).map(mass) })
        print("WORKING SIZE: \(g.calls) calls, input \(g.intake), targets \(g.targets), output \(off) in \(output.count) frames, "
              + "\(s.interpolatedFrames) interpolated frames, \(s.workingSize ?? "-")")
        #expect(g.calls > 10)
        #expect(g.intake == ["1280x720"], "pair downscaled for the processor")
        #expect(g.targets == ["1280x720"])
        #expect(off == ["1920x1080"], "all output frames in source size")
        #expect(s.interpolatedFrames > 40)
        #expect(s.workingSize == "1280x720 instead of 1920x1080")
        #expect(StallTests.isMonotonic(output))
        // Without a working size (or with highQuality) everything stays as before
        let without = try FrameRateConverter(format: format, mode: .lowLatency, mock: mock)
        #expect(without.workingSize == nil && without.statsSnapshot.workingSize == nil)
        w.invalidate(); without.invalidate()
    }
}

import CoreMedia
import CoreVideo
import Foundation
import Testing
import VideoToolbox
@testable import CineviaEngine

/// Task Engine 33, item 2: 2160p sources with smoothing at working size 1080p or 720p. For this the probe measures rows
/// of their own ("2160p@1080p", "2160p@720p") with downscaling and upscaling; the automatic mode chooses from them as for
/// 1080p, the converter shows the originals at full size and upscales the interpolated frames; the memory budget keeps 4K tight.
@Suite("4K sources at working size", .serialized)
struct FourKWorkingSizeTests {
    typealias E = SmoothingProbeResult.Entry
    static let uhd24 = SmoothingSource(width: 3840, height: 2160, fps: 23.976)

    /// Apple TV 4K (A15) per finding 11 (1080p 81.2 ms, 2160p not runnable, 720p 21.8 ms), plus the new rows with
    /// an assumed scaling cost of 5 ms per pair
    static let appleTV = SmoothingProbeResult(device: "AppleTV14,1", system: "27.2", items: [
        E(mode: "lowLatency", resolutionClass: "1080p", isRunnable: true, realtime24: false, msMean: 81.2, calls: 24, pixelFormat: "420v"),
        E(mode: "lowLatency", resolutionClass: "2160p", isRunnable: false, reason: "at most 2073600 pixels"),
        E(mode: "lowLatency", resolutionClass: "720p", isRunnable: true, realtime24: true, msMean: 21.8, calls: 24, pixelFormat: "420v"),
        E(mode: "lowLatency", resolutionClass: "2160p@1080p", pixelFormat: "420v", reason: "not measured: 1080p already 81.2 ms per pair without scaling"),
        E(mode: "lowLatency", resolutionClass: "2160p@720p", isRunnable: true, realtime24: true, msMean: 26.8, calls: 24, pixelFormat: "420v"),
    ])

    /// Mac (finding 206b016: highQuality 1080p 30.9 ms, 2160p 80.5 ms) with the new rows
    static let mac = SmoothingProbeResult(device: "Mac15,7", system: "27.2", items: [
        E(mode: "highQuality", resolutionClass: "1080p", isRunnable: true, realtime24: true, msMean: 30.9, calls: 24, pixelFormat: "RGhA", tenBit: true),
        E(mode: "highQuality", resolutionClass: "2160p", isRunnable: true, realtime24: false, msMean: 80.5, calls: 24, pixelFormat: "RGhA", tenBit: true),
        E(mode: "highQuality", resolutionClass: "720p", isRunnable: true, realtime24: true, msMean: 14.0, calls: 24, pixelFormat: "RGhA", tenBit: true),
        E(mode: "highQuality", resolutionClass: "2160p@1080p", isRunnable: true, realtime24: true, msMean: 34.0, calls: 24, pixelFormat: "RGhA", tenBit: true),
        E(mode: "highQuality", resolutionClass: "2160p@720p", isRunnable: true, realtime24: true, msMean: 18.5, calls: 24, pixelFormat: "RGhA", tenBit: true),
        E(mode: "lowLatency", resolutionClass: "1080p", isRunnable: false, reason: "processor fails"),
        E(mode: "lowLatency", resolutionClass: "2160p", isRunnable: false, reason: "at most 2073600 pixels"),
        E(mode: "lowLatency", resolutionClass: "720p", isRunnable: false, reason: "processor fails"),
    ])

    @Test func appleTVChooses720pFor4K() {
        let a = AutoSmoothing(platform: .tvOS, probe: Self.appleTV)
        for fps in [23.976, 24.0] {
            let q = SmoothingSource(width: 3840, height: 2160, fps: fps)
            let w = a.choice(q)
            #expect(w.mode == .lowLatency, "\(w.reason)")
            #expect(w.reason.hasPrefix("lowLatency 2160p at working size 720p (interpolated frames upscaled"), "\(w.reason)")
            #expect(a.workingSize(forValue: .lowLatency, q) == .p720)
        }
        // scope (3840x1600) also falls into 2160p
        #expect(a.workingSize(forValue: .lowLatency, SmoothingSource(width: 3840, height: 1600, fps: 23.976)) == .p720)
        // HDR: lowLatency holds only 8 bit, also at working size (as with 1080p)
        let hdr = a.choice(SmoothingSource(width: 3840, height: 2160, fps: 23.976, hdr: true))
        #expect(hdr.mode == .off, "\(hdr.reason)")
        #expect(hdr.reason.contains("only 8 bit"), "\(hdr.reason)")
        // test mode: HDR with 8-bit interpolated frames only at working size from 2160p (1080p HDR stays off)
        AutoSmoothing.hdrEightBitInWorkingSize = true
        defer { AutoSmoothing.hdrEightBitInWorkingSize = false }
        let test = a.choice(SmoothingSource(width: 3840, height: 2160, fps: 23.976, hdr: true))
        #expect(test.mode == .lowLatency && test.reason.contains("interpolated frames 8 bit, originals 10 bit"), "\(test.reason)")
        #expect(a.choice(SmoothingSource(width: 1920, height: 1080, fps: 23.976, hdr: true)).mode == .off)
        // Dolby Vision never, 50p never
        #expect(a.choice(SmoothingSource(width: 3840, height: 2160, fps: 23.976, dolbyVision: true)).mode == .off)
        #expect(a.choice(SmoothingSource(width: 3840, height: 2160, fps: 50)).mode == .off)
        // 1080p unchanged: 720p row without scaling
        #expect(a.workingSize(forValue: .lowLatency, SmoothingSource(width: 1920, height: 1080, fps: 23.976)) == .p720)
    }

    /// Without the new rows (probe version 3) no smoothing for 4K, with a reason; likewise for a row that is too slow
    @Test func noRowNo4KSmoothing() {
        var p = Self.appleTV
        p.items.removeAll { $0.resolutionClass.contains("@") }
        let w = AutoSmoothing(platform: .tvOS, probe: p).choice(Self.uhd24)
        #expect(w.mode == .off)
        #expect(w.reason.contains("2160p@720p not probed"), "\(w.reason)")
        p = Self.appleTV
        p.items[4].msMean = 39
        let l = AutoSmoothing(platform: .tvOS, probe: p).choice(Self.uhd24)
        #expect(l.mode == .off)
        #expect(l.reason.contains("lowLatency 2160p@720p: 39.0 ms per pair, limit 37.5 ms"), "\(l.reason)")
        #expect(l.reason.contains("2160p@1080p: not measured"), "\(l.reason)")
    }

    /// Mac: highQuality at working size; 1080p above the reserve (34 ms > 29.2 ms), 720p with reserve -> 720p.
    /// HDR works (RGhA holds 10 bit). Running measurement of the 2160p@720p row above the limit -> 1080p in real time.
    @Test func macHighQualityAtWorkingSize() {
        let a = AutoSmoothing(platform: .macOS, probe: Self.mac)
        let w = a.choice(Self.uhd24)
        #expect(w.mode == .highQuality, "\(w.reason)")
        #expect(a.workingSize(forValue: .highQuality, Self.uhd24) == .p720)
        let hdr = a.choice(SmoothingSource(width: 3840, height: 2160, fps: 23.976, hdr: true))
        #expect(hdr.mode == .highQuality, "\(hdr.reason)")
        #expect(hdr.reason.contains("HDR with 10 bit"))
        var p = Self.mac
        p.items[3].msMean = 26
        #expect(AutoSmoothing(platform: .macOS, probe: p).workingSize(forValue: .highQuality, Self.uhd24) == .p1080,
                "1080p with reserve takes precedence")
        p = Self.mac
        p.items[4].msRunning = 40
        p.items[4].msRunningDate = Date()
        p.items[4].msRunningBoot = SmoothingMeasurementRun.deviceBoot
        #expect(AutoSmoothing(platform: .macOS, probe: p).workingSize(forValue: .highQuality, Self.uhd24) == .p1080)
        // 1080p sources keep highQuality at full size (no working size for highQuality from 1080p)
        #expect(a.workingSize(forValue: .highQuality, SmoothingSource(width: 1920, height: 1080, fps: 23.976)) == nil)
    }

    @Test func lines() {
        #expect(ResolutionClass.p2160.line(work: .p720) == "2160p@720p")
        #expect(ResolutionClass.p2160.line(work: nil) == "2160p")
        #expect(ResolutionClass.p1080.line(work: .p720) == "720p")
        #expect(Self.appleTV.item(.lowLatency, line: "2160p@720p")?.msMean == 26.8)
        #expect(Self.appleTV.item(.lowLatency, line: "720p")?.msMean == 21.8)
        #expect(FrameRateConverter.workingDimensions(width: 3840, height: 2160, resolutionClass: .p1080)! == (1920, 1080))
        #expect(FrameRateConverter.workingDimensions(width: 3840, height: 2160, resolutionClass: .p720)! == (1280, 720))
        #expect(FrameRateConverter.workingDimensions(width: 3840, height: 1600, resolutionClass: .p720)! == (1280, 534))
        // a probe result without msScaling (version 3) can still be read
        let old = #"{"mode":"lowLatency","resolutionClass":"720p","isRunnable":true,"realtime24":true,"calls":24,"failure":0,"tenBit":false}"#
        #expect((try? JSONDecoder().decode(E.self, from: Data(old.utf8)))?.msScaling == nil)
    }

    /// Memory budget: 1080p stays at 16 frames and 400 ms, 4K gets tighter, HDR tighter still
    @Test func memoryBudget() {
        let mb = { (w: Int, h: Int, f: OSType) in Double(w * h) * FrameRateConverter.bytesPerPixel(f) / 1_048_576 }
        let hd = FrameRateConverter.memoryBudget(frameMB: mb(1920, 1080, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange), rate: 59.94, prerollS: 0.4)
        #expect(hd.output == 16 && hd.prerollS == 0.4)
        let uhd = FrameRateConverter.memoryBudget(frameMB: mb(3840, 2160, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange), rate: 59.94, prerollS: 0.4)
        let hdr = FrameRateConverter.memoryBudget(frameMB: mb(3840, 2160, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange), rate: 59.94, prerollS: 0.4)
        print("BUDGET 4K 420v: \(uhd), 4K x420: \(hdr)")
        #expect(uhd.output == 9 && abs(uhd.prerollS - 0.3) < 0.01)
        #expect(hdr.output == 6 && hdr.prerollS == 0.2)
        // together at most roughly the budget (above it at the minimum preroll)
        #expect((Double(uhd.output) + uhd.prerollS * 59.94) * mb(3840, 2160, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) < 330)
    }

    /// Synthetic 2160p file through the converter (mock instead of processor): pair in 1280x720 or 1920x1080 (both modes),
    /// all output frames 3840x2160, memory budget set, time per pair measured with scaling, memory counted
    @Test(arguments: [(Smoothing.lowLatency, ResolutionClass.p720), (.highQuality, .p1080)])
    func converter4K(_ mode: Smoothing, _ work: ResolutionClass) async throws {
        final class Sizes: @unchecked Sendable {
            let lock = NSLock()
            var intake: Set<String> = []
            var calls = 0
        }
        let g = Sizes()
        @Sendable func mass(_ p: CVPixelBuffer) -> String { "\(CVPixelBufferGetWidth(p))x\(CVPixelBufferGetHeight(p))" }
        let mock: FrameRateConverter.ProcessorMock = { a, b, targets, done in
            g.lock.withLock { g.calls += 1; g.intake.formUnion([mass(a), mass(b)]) }
            for z in targets { FrameRateConverter.copy(b, z) }
            done(nil)
        }
        let images = try StallTests.h264(count: 48, w: 3840, h: 2160)
        let fd = try #require(CMSampleBufferGetFormatDescription(images[0]))
        let format = VideoFormat(formatDescription: fd, codecType: kCMVideoCodecType_H264, configuration: nil, colourSource: .none,
                                 masteringSource: .none, lightLevelSource: .none,
                                 dimensions: CMVideoFormatDescriptionGetDimensions(fd), frameRate: 24000.0 / 1001)
        let reason = FrameRateConverter.memoryMB()
        let w = try FrameRateConverter(format: format, mode: mode, workingSize: work, mock: mock)
        #expect(w.workingSize == work)
        // do not collect the output (4K: 12 MB per frame), only sizes and peak memory
        var off: Set<String> = [], formats: Set<String> = [], n = 0, peak = 0.0, peakStatistics: FrameRateConverter.Stats?
        func claim() {
            while let o = w.dequeue() {
                n += 1
                if let pb = CMSampleBufferGetImageBuffer(o) {
                    off.insert(mass(pb)); formats.insert(DecoderProbe.fourCC(CVPixelBufferGetPixelFormatType(pb)))
                }
            }
        }
        for sb in images {
            let to = Date().addingTimeInterval(30)
            while !w.isReadyForMoreMediaData {
                claim()
                try #require(Date() < to, "converter has not accepted anything for 30 s")
                try await Task.sleep(for: .milliseconds(1))
            }
            w.submit(sb)
            claim()
            let mb = FrameRateConverter.memoryMB() - reason
            if mb > peak { peak = mb; peakStatistics = w.statsSnapshot }
        }
        w.finish()
        let to = Date().addingTimeInterval(30)
        while !w.isDrained { claim(); try #require(Date() < to); try await Task.sleep(for: .milliseconds(2)) }
        claim()
        let s = w.statsSnapshot
        let holders = (peakStatistics?.memory.holders ?? []).map { "\($0.name) \($0.count) \(String(format: "%.0f", $0.mb)) MB" }
        print("FOURK \(mode.rawValue) \(work.rawValue): \(g.calls) calls, input \(g.intake), output \(off) \(formats) in \(n) frames, "
              + "\(s.interpolatedFrames) interpolated frames, \(s.workingSize ?? "-"), \(s.upscaling ?? "-"), budget \(s.outputLimit)/\(s.prerollMs) ms "
              + "(\(s.frameMB) MB per frame), input \(s.inputMsMean) ms, upscaling \(s.compactMsMean) ms, per pair with scaling "
              + "\(s.msPerPairWithScaling ?? -1) ms, memory peak \(String(format: "%.0f", peak)) MB above baseline, holders \(holders)")
        let (pw, ph) = try #require(FrameRateConverter.workingDimensions(width: 3840, height: 2160, resolutionClass: work))
        #expect(g.calls > 10)
        #expect(g.intake == ["\(pw)x\(ph)"], "pair at working size")
        #expect(off == ["3840x2160"], "originals and interpolated frames at full size")
        #expect(formats == ["420v"], "interpolated frames in the originals' format")
        #expect(s.interpolatedFrames > 40)
        #expect(s.source == "3840x2160")
        #expect(s.upscaling?.hasPrefix("\(pw)x\(ph) -> 3840x2160") == true)
        #expect(s.outputLimit == 9 && s.prerollMs == 300)
        #expect((s.msPerPairWithScaling ?? 0) >= s.processorMsMean)
        #expect(s.compactFrames >= s.interpolatedFrames, "every interpolated frame upscaled")
        #expect(s.processorErrors == 0)
        w.invalidate()
    }
}

import CoreMedia
import Foundation
import Testing
@testable import CineviaEngine

/// Finding iPad 9: 25 frames/s go to 60/s instead of 50/s on iPhone and iPad (the panel only knows divisors of 120 Hz).
/// The converter with a mock instead of the processor: even 60 grid, 2 to 3 interpolated frames per pair, source frames
/// only at the points where the grid hits them.
@Suite("Grid 25 to 60", .serialized)
struct Grid60Tests {
    struct Run {
        var output = 0, calls = 0, targetsPerCall: [Int: Int] = [:], targetRate = 0.0, firstTime = -1.0, lastTime = -1.0
        var beforeStartup: [Double] = [], afterStartup: [Double] = [], gapList: [(Double, Double)] = [], isMonotonic = false
        var s = FrameRateConverter.Stats()
        var freeRate = 0.0
    }

    /// Did the clock interfere with the run? The converter itself measures against the clock: a gap from `coldAfterS`
    /// (1 s) between two calls starts a new startup with source frames at their own time, a call over `callLimitS`
    /// (500 ms) goes into emergency mode. Both are correct when the test's thread gets no core for that long on a busy
    /// runner (CI 34090, load up to 64), and then the grid does not hold at those points.
    static func clockIntervened(_ s: FrameRateConverter.Stats) -> Bool {
        s.coldStartups > 0 || s.overdueCalls > 0 || s.emergencyPairs > 0 || s.skippedPairs > 0
    }

    static func clockText(_ s: FrameRateConverter.Stats) -> String {
        "cold startups \(s.coldStartups), overdue calls \(s.overdueCalls), emergency mode \(s.emergencyPairs), "
            + "skipped \(s.skippedPairs), \(Timing.loadText)"
    }

    /// `firstCallMs`: the first call (the prewarm) takes this long, as on the busy runner
    static func run(firstCallMs: Int = 0) async throws -> Run {
        final class Counter: @unchecked Sendable {
            let lock = NSLock()
            var calls = 0
            var targetsPerCall: [Int: Int] = [:]
        }
        let z = Counter()
        let mock: FrameRateConverter.ProcessorMock = { _, _, targets, done in
            let earliest = z.lock.withLock { () -> Bool in z.calls += 1; z.targetsPerCall[targets.count, default: 0] += 1; return z.calls == 1 }
            if earliest, firstCallMs > 0 { usleep(useconds_t(firstCallMs * 1000)) }
            for p in targets {
                CVPixelBufferLockBaseAddress(p, [])
                memset(CVPixelBufferGetBaseAddressOfPlane(p, 0), 90, CVPixelBufferGetBytesPerRowOfPlane(p, 0) * CVPixelBufferGetHeight(p))
                memset(CVPixelBufferGetBaseAddressOfPlane(p, 1), 128, CVPixelBufferGetBytesPerRowOfPlane(p, 1) * CVPixelBufferGetHeight(p) / 2)
                CVPixelBufferUnlockBaseAddress(p, [])
            }
            done(nil)
        }
        // 2 seconds of 25p (576p like the DVD conversion)
        let images = try StallTests.h264(count: 50, w: 1024, h: 576, frameDuration: CMTime(value: 1, timescale: 25))
        let fd = try #require(CMSampleBufferGetFormatDescription(images[0]))
        let format = VideoFormat(formatDescription: fd, codecType: kCMVideoCodecType_H264, configuration: nil, colourSource: .none,
                                 masteringSource: .none, lightLevelSource: .none,
                                 dimensions: CMVideoFormatDescriptionGetDimensions(fd), frameRate: 25)
        let w = try FrameRateConverter(format: format, mode: .lowLatency, mock: mock, raster: .sixty)
        var l = Run()
        l.targetRate = w.targetRate ?? 0
        var output: [CMSampleBuffer] = []
        try await StallTests.drive(w, images, output: &output)
        try await StallTests.complete(w, output: &output)
        let times = output.map(\.presentationTimeStamp.seconds)
        l.output = output.count
        l.firstTime = times.first ?? -1
        l.lastTime = times.last ?? -1
        l.s = w.statsSnapshot
        z.lock.withLock { l.calls = z.calls; l.targetsPerCall = z.targetsPerCall }
        // The startup passes source frames through at their own time until the prewarm is done (as with 24p); after
        // that every frame lies on the 60 grid. How many there are depends on when the prewarm call comes back on its
        // queue (1 or 2 locally, more on the busy runner): the test used to cut off at a fixed 0.08 s, and a third
        // startup frame at 0.08 s was not on the grid (CI 34090). What counts is the number the converter reports
        let q = l.s.warmup.sourceFrames
        l.beforeStartup = Array(times.prefix(q))
        l.afterStartup = Array(times.dropFirst(q))
        l.gapList = zip(l.afterStartup, l.afterStartup.dropFirst()).filter { abs($1 - $0 - 1.0 / 60) >= 0.0005 }
        l.isMonotonic = StallTests.isMonotonic(output)
        // The same with a free grid stays at 50/s (Apple TV, Mac in full screen)
        let freeSpace = try FrameRateConverter(format: format, mode: .lowLatency, mock: mock, raster: .freeSpace)
        l.freeRate = freeSpace.targetRate ?? 0
        w.invalidate(); freeSpace.invalidate()
        return l
    }

    @Test func converterTwentyFiveToSixty() async throws {
        try await Self.check(firstCallMs: 0)
    }

    /// The case from CI 34090 reproduced: the prewarm only comes back after 150 ms, the startup passes up to
    /// `startupMinSourceFrames` (4) source frames through, one of them at 0.08 s
    @Test func slowPrewarm() async throws {
        let q = try await Self.check(firstCallMs: 150)
        #expect(q >= 3, "startup with \(q) source frames")
    }

    @discardableResult
    static func check(firstCallMs: Int) async throws -> Int {
        Timing.observe()
        // Up to three runs: repeated only if the converter's statistics show that its clock interfered (see
        // `clockIntervened`); every run is printed
        var l = try await Self.run(firstCallMs: firstCallMs)
        var attempt = 1
        while Self.clockIntervened(l.s), attempt < 3 {
            print("GRID60 run \(attempt): clock interfered (\(Self.clockText(l.s))), next run")
            l = try await Self.run(firstCallMs: firstCallMs)
            attempt += 1
        }
        let s = l.s
        print("GRID60: \(l.output) frames from \(l.firstTime) to \(l.lastTime) s, \(l.calls) calls, targets per call \(l.targetsPerCall), "
              + "\(s.interpolatedFrames) interpolated frames, first call +\(firstCallMs) ms, run \(attempt); startup \(s.warmup.sourceFrames) source frames, before \(l.beforeStartup)")
        print("GRID60 after the startup \(l.afterStartup.count) frames, gaps: \(l.gapList), cuts \(s.cutsDetected), passed through \(s.passedThrough), "
              + "repeated \(s.retried), \(Self.clockText(s))")
        #expect(abs(l.targetRate - 60) < 0.001)
        #expect(abs(l.freeRate - 50) < 0.001)
        #expect(l.isMonotonic)
        if Self.clockIntervened(s) {
            // The clock interfered three times in a row: on a busy machine a measurement (printed above), without load
            // a failure (then the converter itself hangs)
            #expect(Timing.isBusy, "the clock interfered in three runs without the machine being busy: \(Self.clockText(s))")
            print("GRID60 recorded as a measurement: the clock interfered in three runs (\(Timing.loadText))")
            return l.s.warmup.sourceFrames
        }
        // After the startup every frame 1/60 s after the previous one, on the grid, up to 59/30 s (the last source frame
        // 1.96 s plus its duration); the first grid frame follows the last startup frame within its duration (1/25 s)
        // plus 1/60 s. With 2 startup frames there are 114 frames (as before), with one 116
        let q = s.warmup.sourceFrames
        #expect((1...4).contains(q), "startup with \(q) source frames")
        #expect(l.beforeStartup.enumerated().allSatisfy { abs($1 - Double($0) / 25) < 1e-6 }, "startup frames at their time: \(l.beforeStartup)")
        if let first = l.afterStartup.first, let lastSource = l.beforeStartup.last {
            #expect(first > lastSource && first <= lastSource + 1.0 / 25 + 1.0 / 60 + 1e-6, "first grid frame \(first)")
        }
        #expect(abs((l.afterStartup.last ?? 0) - 59.0 / 30) < 1e-6, "last \(l.afterStartup.last ?? -1)")
        // Grid frames from at most (q-1)/25 + 1/25 + 1/60 s to 59/30 s, so at least 114 - 2.5 per startup frame above 2
        let atLeast = Int((59.0 / 30 - Double(q) / 25 - 1.0 / 60) * 60 + 1e-6) + 1
        #expect(l.afterStartup.count >= atLeast, "\(l.afterStartup.count) frames after \(q) startup frames, at least \(atLeast)")
        if q == 2 { #expect(l.afterStartup.count == 114, "\(l.afterStartup.count)") }
        #expect(l.gapList.isEmpty, "\(l.gapList.prefix(5))")
        #expect(l.afterStartup.allSatisfy { abs(($0 * 60).rounded() - $0 * 60) < 1e-6 }, "not on the grid")
        // 2 or 3 interpolated frames per call (never 1 as with 25 -> 50)
        #expect(Set(l.targetsPerCall.keys).isSubset(of: [2, 3]), "\(l.targetsPerCall)")
        #expect(l.targetsPerCall[3, default: 0] > 0 && l.targetsPerCall[2, default: 0] > 0)
        // 12 output frames per 5 source frames, one of them a source frame: the rest is computed or repeated (the
        // single-color test frames jump in brightness, the cut detection holds the old frame there)
        // (with 114 frames after the startup at least 100, one fewer per additional frame in the startup)
        #expect(s.interpolatedFrames + s.retried >= l.afterStartup.count - 14, "\(s.interpolatedFrames) + \(s.retried)")
        #expect(s.skippedPairs == 0)
        return q
    }
}

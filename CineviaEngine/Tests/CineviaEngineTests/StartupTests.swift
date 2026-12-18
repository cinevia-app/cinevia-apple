@testable import CineviaEngine
import Testing

/// Startup of the converter after the reset (task Engine 21, item 2): finding 74f4bb5 on the Mac, continue watching from
/// 3000 s with a warm decoder: during the 34 ms of prewarming 21 source frames went through (the clock was stopped while
/// buffering), the first interpolated frame came 876 ms of material later (1648 ms after opening). Now the pairs after
/// the frames for the preroll wait.
@Suite("Startup: source frames up to the first interpolated frame")
struct StartupTests {
    @Test func decision() {
        let w = FrameRateConverter.startupWait
        // Prewarming is not running (not started yet or finished): never wait
        #expect(!w(false, 10, false, nil, 200, true))
        // Preroll needs 4 frames: the first 4 always go out
        #expect(!w(true, 0, false, nil, 200, true))
        #expect(!w(true, 3, false, nil, 200, true))
        // Clock is stopped (buffering) or missing: wait afterwards
        #expect(w(true, 4, false, nil, 200, true))
        // Clock is running: wait as long as the output reaches 200 ms ahead of the clock, otherwise the next source frame
        #expect(w(true, 6, true, 250, 200, true))
        #expect(!w(true, 6, true, 150, 200, true))
        #expect(!w(true, 6, true, nil, 200, true))
        // 0 turns waiting off (behavior up to Engine 20)
        #expect(!w(true, 10, false, nil, 0, true))
    }

    /// Simulated startup: pairs arrive from the decoder `arrivalMs` apart, prewarming starts with the first pair and
    /// lasts `prewarmMs`, the clock runs from `clockFromMs` (nil: stopped). Counts the source frames up to the end of
    /// prewarming like `handle` (pairs wait, one check every 10 ms).
    private func sourceFrames(arrivalMs: Double, prewarmMs: Double, clockFromMs: Double?, frameMs: Double = 1001.0 / 24) -> Int {
        var n = 0, arrived = 0
        var t = 0.0
        while t < prewarmMs {
            while Double(arrived) * arrivalMs <= t { arrived += 1 }
            let running = clockFromMs.map { t >= $0 } ?? false
            // End of the last emitted source frame minus clock (the clock starts at the first frame)
            let lead = running ? Double(n) * frameMs - (t - clockFromMs!) : nil
            if n < arrived, !FrameRateConverter.startupWait(prewarmRunning: true, sourceFrames: n, clockRunning: running,
                                                                 leadMs: lead, prerollMs: 200) {
                n += 1
                continue
            }
            t += n < arrived ? 10 : min(10, Double(arrived) * arrivalMs - t + 0.001)
        }
        return n
    }

    @Test func continueWatchingWarmDecoder() {
        // 74f4bb5 from 3000 s: 21 pairs in 34 ms, clock stopped until buffered. Now 4, first interpolated frame 167 ms after start
        let n = sourceFrames(arrivalMs: 34.0 / 21, prewarmMs: 34, clockFromMs: nil)
        #expect(n == 4)
    }

    @Test func openColdDecoder() {
        // 74f4bb5 from 0 s: the decoder is new, 2-3 pairs in 33 ms (below the preroll); that does not change
        #expect(sourceFrames(arrivalMs: 16, prewarmMs: 33, clockFromMs: nil) == 3)
    }

    @Test func coldPrewarmWhileTickRunning() {
        // Prewarming after idle 485 ms, clock runs from 100 ms: the source frames go out at their time (lead 200 ms),
        // the picture does not freeze; by 485 ms (485 - 100 + 200) / 41.7, about 14-15 frames, are due
        let n = sourceFrames(arrivalMs: 2, prewarmMs: 485, clockFromMs: 100)
        #expect(n >= 14 && n <= 16)
    }
}

/// Cold processor after a gap (finding f657137: after a 15 s pause 376 ms on the first call, submitted as continuous,
/// then 5 skipped frames)
@Suite("Startup after a gap")
struct StartupAfterGapTests {
    @Test func isCold() {
        #expect(!FrameRateConverter.isCold(gapS: nil, limitS: 1))       // no call yet: the reset startup applies
        #expect(!FrameRateConverter.isCold(gapS: 0.042, limitS: 1))     // flowing every 42 ms
        #expect(!FrameRateConverter.isCold(gapS: 0.5, limitS: 1))       // a few cuts in a row
        #expect(FrameRateConverter.isCold(gapS: 15, limitS: 1))         // pause 15 s
        #expect(!FrameRateConverter.isCold(gapS: 15, limitS: 0))        // SMOOTHING_COLD_S=0: off
    }

    @Test func noPrerollNoMinimumCount() {
        // After the pause the output reaches 400 ms ahead: wait until it drops below 200 ms, then source frames
        #expect(FrameRateConverter.startupWait(prewarmRunning: true, sourceFrames: 0, clockRunning: true, leadMs: 400,
                                              prerollMs: 200, preroll: false))
        #expect(!FrameRateConverter.startupWait(prewarmRunning: true, sourceFrames: 0, clockRunning: true, leadMs: 150,
                                               prerollMs: 200, preroll: false))
        // Pause still ongoing (clock stopped): wait
        #expect(FrameRateConverter.startupWait(prewarmRunning: true, sourceFrames: 0, clockRunning: false, leadMs: nil,
                                              prerollMs: 200, preroll: false))
    }
}

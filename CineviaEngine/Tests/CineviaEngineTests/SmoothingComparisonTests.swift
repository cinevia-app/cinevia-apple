import CoreMedia
import Foundation
import Testing
@testable import CineviaEngine

/// A/B comparison of the visual check (task Engine 27, item 3): interpolated frames off and on again, without restart,
/// without changing the display rate, independent of idle. With the processor mock from `StallTests` (VM without processor).
@Suite("Smoothing A/B comparison", .serialized)
struct SmoothingComparisonTests {
    struct Run {
        var callsBefore = 0, callsOff = 0, callsAfter = 0, interpolatedBefore = 0, output = 0
        var switchMs = 0.0, backMs = 0.0, rateUnchanged = false, comparisonNotIdle = false, isMonotonic = false
        var s1 = FrameRateConverter.Stats(), s2 = FrameRateConverter.Stats()
        /// Before each switch the test waits until no pair is open anymore (`waitForQuiet`). Formerly 2 s, unchecked,
        /// and the frames picked up meanwhile were lost; now 20 s, collected, and the result counts
        var waitDone = [false, false]
    }

    /// Waits (at most 20 s) until no pair is open anymore, twice in a row 10 ms apart (the prewarm can still trigger a
    /// pair after the first look), and collects the output meanwhile.
    /// `NebenlaeufigkeitTests.waitFor` discards what it picks up: how many frames fell into that window depended on the
    /// clock, and the total fluctuated (267 in 1w (5), 273 and 283 here)
    static func waitForQuiet(_ w: FrameRateConverter, _ output: inout [CMSampleBuffer]) async throws -> Bool {
        let to = Timing.clock() + 20
        var quiet = 0
        while quiet < 2, Timing.clock() < to {
            while let o = w.dequeue() { output.append(o) }
            let s = w.statsSnapshot
            quiet = s.inProgress == 0 && s.pendingPairs == 0 ? quiet + 1 : 0
            try await Task.sleep(for: .milliseconds(10))
        }
        while let o = w.dequeue() { output.append(o) }
        return quiet >= 2
    }

    /// `firstCallS`: the prewarm (first call) takes this long, as on the busy runner
    /// `pauseInComparisonS`: the test stays in comparison this long before switching back on (runner without a core)
    static func run(firstCallS: Double = 0, pauseInComparisonS: Double = 0) async throws -> Run {
        let images = try StallTests.h264(count: 144)
        let mock = StallTests.Mock(hangAt: firstCallS > 0 ? 1 : nil, hangS: firstCallS)
        let w = try StallTests.converter(images, mock)
        let rateBefore = w.targetRate
        var l = Run()
        var output: [CMSampleBuffer] = []
        // First third with interpolated frames
        try await StallTests.drive(w, images.prefix(48), output: &output)
        l.waitDone[0] = try await Self.waitForQuiet(w, &output)
        l.callsBefore = mock.count
        l.interpolatedBefore = w.statsSnapshot.interpolatedFrames
        // Second third: comparison off
        l.switchMs = StallTests.ms { w.comparisonOff = true }
        l.comparisonNotIdle = w.comparisonOff && !w.idle
        l.rateUnchanged = w.targetRate == rateBefore
        try await StallTests.drive(w, images[48..<96], output: &output)
        l.waitDone[1] = try await Self.waitForQuiet(w, &output)
        l.callsOff = mock.count - l.callsBefore
        l.s1 = w.statsSnapshot
        if pauseInComparisonS > 0 { try await Task.sleep(for: .seconds(pauseInComparisonS)) }
        // Third third: on again, the same converter
        l.backMs = StallTests.ms { w.comparisonOff = false }
        try await StallTests.drive(w, images[96...], output: &output)
        try await StallTests.complete(w, output: &output)
        l.s2 = w.statsSnapshot
        l.callsAfter = mock.count - l.callsBefore - l.callsOff
        l.output = output.count
        l.isMonotonic = StallTests.isMonotonic(output)
        return l
    }

    @Test func offAndOnAgainWithoutRestart() async throws {
        try await Self.check(firstCallS: 0)
    }

    /// As on the busy runner: the prewarm only comes back after 150 ms, the startup passes more source frames through
    /// (finding 1w (5): 267 instead of >= 270 frames)
    @Test func slowPrewarm() async throws {
        let q = try await Self.check(firstCallS: 0.15)
        #expect(q >= 3, "startup with \(q) source frames")
    }

    /// If the comparison stays longer than `coldAfterS` (1 s) without a processor call (on the busy runner 48 frames can
    /// be enough for that), the processor is cold afterwards and the converter starts up again with a startup. That
    /// costs no frames: the cold startup does not explain finding 1w (5) (267); see `waitForQuiet`
    @Test func coldStartupAfterLongComparison() async throws {
        let l = try await Self.run(pauseInComparisonS: FrameRateConverter.coldAfterS + 0.2)
        let s2 = l.s2
        print("COMPARISON with pause: \(l.output) frames, interpolated frames \(l.s1.interpolatedFrames) -> \(s2.interpolatedFrames), startup \(s2.warmup.mode) "
              + "\(s2.warmup.sourceFrames) source frames, gap \(s2.warmup.afterGapS ?? -1) s, " + Grid60Tests.clockText(s2))
        #expect(s2.coldStartups == 1, "one cold startup after the pause")
        #expect(s2.warmup.mode == "after_gap" && (s2.warmup.afterGapS ?? 0) >= FrameRateConverter.coldAfterS)
        #expect(s2.interpolatedFrames > l.s1.interpolatedFrames + 40, "interpolated frames again afterwards")
        #expect(l.isMonotonic && s2.comparisonSwitches == 2)
        #expect(l.output >= 270, "output \(l.output)")
    }

    @discardableResult
    static func check(firstCallS: Double) async throws -> Int {
        Timing.observe()
        // Like `Grid60Tests`: repeated (up to three times) only if the converter's clock interfered
        // (cold startup or emergency mode output source frames instead of interpolated frames)
        var l = try await Self.run(firstCallS: firstCallS)
        var attempt = 1
        while Grid60Tests.clockIntervened(l.s2), attempt < 3 {
            print("COMPARISON run \(attempt): clock interfered (\(Grid60Tests.clockText(l.s2))), \(l.output) frames, next run")
            l = try await Self.run(firstCallS: firstCallS)
            attempt += 1
        }
        let s1 = l.s1, s2 = l.s2
        print(String(format: "COMPARISON: calls before %d, in comparison %d, after %d; comparison frames %d, idle frames %d, interpolated frames %d -> %d -> %d, switches %d, %d frames, switching %.2f/%.2f ms, startup %d source frames, run %d",
                     l.callsBefore, l.callsOff, l.callsAfter, s1.comparisonFrames, s1.idleFrames,
                     l.interpolatedBefore, s1.interpolatedFrames, s2.interpolatedFrames, s2.comparisonSwitches, l.output, l.switchMs, l.backMs, s1.warmup.sourceFrames, attempt)
              + ", " + Grid60Tests.clockText(s2))
        // What does not depend on the clock always holds
        #expect(l.waitDone == [true, true], "all pairs done before switching: \(l.waitDone)")
        #expect(l.comparisonNotIdle, "comparison is not idle")
        #expect(l.rateUnchanged, "the display rate stays")
        #expect(l.callsOff <= 1, "no processor call during comparison (at most the one already running)")
        #expect(s1.comparisonFrames >= 40, "the source frames keep running")
        #expect(s1.idleFrames == 0, "does not count as idle (the automatic mode evaluates its share)")
        #expect(s2.comparisonSwitches == 2 && !s2.comparisonOff)
        #expect(l.isMonotonic, "sequence stays ascending across both switches")
        // Switching only takes the lock: 50 ms. On a busy machine the thread waits for a core; then 500 ms (the
        // converter's call limit), hanging would be far above that
        let limitMs = Timing.isBusy ? 500.0 : 50
        #expect(l.switchMs < limitMs && l.backMs < limitMs, "\(l.switchMs)/\(l.backMs) ms, limit \(limitMs), \(Timing.loadText)")
        if Grid60Tests.clockIntervened(s2) {
            #expect(Timing.isBusy, "the clock interfered in three runs without the machine being busy: \(Grid60Tests.clockText(s2))")
            print("COMPARISON recorded as a measurement: the clock interfered in three runs (\(Timing.loadText))")
            return s1.warmup.sourceFrames
        }
        #expect(l.callsBefore > 20, "with interpolated frames before")
        #expect(s2.interpolatedFrames > s1.interpolatedFrames + 40, "interpolated frames again afterwards, without a new converter")
        // 144 source frames: 48 in comparison at their time, 96 at 59.94 (2.5 each) -> about 48 + 240
        #expect(l.output >= 270, "output \(l.output)")
        return s1.warmup.sourceFrames
    }

    /// Power saving or fallback take idle back; the comparison stays off until someone switches it
    @Test func idleEndDoesNotLiftComparison() async throws {
        let images = try StallTests.h264(count: 72)
        let mock = StallTests.Mock(hangAt: nil)
        let w = try StallTests.converter(images, mock)
        var output: [CMSampleBuffer] = []
        w.comparisonOff = true
        w.idle = true
        try await StallTests.drive(w, images.prefix(24), output: &output)
        w.idle = false
        let before = mock.count
        try await StallTests.drive(w, images[24...], output: &output)
        try await StallTests.complete(w, output: &output)
        let s = w.statsSnapshot
        print("COMPARISON after idle: calls \(mock.count - before), idle frames \(s.idleFrames), comparison frames \(s.comparisonFrames)")
        #expect(mock.count - before == 0, "comparison off stays off, even when idle ends")
        #expect(s.idleFrames > 0 && s.comparisonFrames > 0)
        #expect(StallTests.isMonotonic(output))
    }
}

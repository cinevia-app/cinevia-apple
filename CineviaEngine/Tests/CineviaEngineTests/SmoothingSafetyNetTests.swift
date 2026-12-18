@testable import CineviaEngine
import Foundation
import CoreMedia
import Testing

/// Smoothing safety net (Owner's finding, build 8051163: "92 of 232 frames late" already during startup).
/// Simulated are the feeder's counters at 59.94 output frames per second, checked every 0.1 s as in the clock.
@Suite("Smoothing safety net")
struct SmoothingSafetyNetTests {
    /// Runs the net for `duration` seconds; `lateFraction(t)` says which fraction of the frames around t arrives late.
    /// Returns: time of the switch-off or nil.
    static func run(_ network: inout SmoothingSafetyNet, fromPoint t0: Double = 0, duration: Double, late: inout Double, off: inout Double,
                     lateFraction: (Double) -> Double) -> Double? {
        var t = t0
        while t < t0 + duration {
            t += 0.1
            off += 5.994
            late += 5.994 * lateFraction(t)
            if network.check(late: Int(late), emitted: Int(off), now: t) { return t }
        }
        return nil
    }

    @Test func startupAsInFindingDoesNotCount() {
        var n = SmoothingSafetyNet(), s = 0.0, a = 0.0
        n.warmup("resumed", now: 0)
        // first 3.9 s: 92 of 232 late (startup, display mode), on time afterwards
        let fromPoint = Self.run(&n, duration: 120, late: &s, off: &a) { $0 < 3.9 ? 0.4 : 0 }
        #expect(fromPoint == nil, "switched off at \(fromPoint ?? -1) s: \(n.snapshot)")
        #expect(n.snapshot.verdict == "observed")
        #expect(n.snapshot.lateDuringStartup > 50, "\(n.snapshot.lateDuringStartup) during startup")
        #expect(n.snapshot.reason == nil)
    }

    @Test func deviceTooSlowTurnsOffAfterStartup() throws {
        var n = SmoothingSafetyNet(), s = 0.0, a = 0.0
        n.mode = .disable
        n.warmup("resumed", now: 0)
        let fromPoint = Self.run(&n, duration: 60, late: &s, off: &a) { _ in 0.5 }
        let t = try #require(fromPoint)
        #expect(t > SmoothingSafetyNet.startupS && t < SmoothingSafetyNet.startupS + SmoothingSafetyNet.windowS, "after \(t) s")
        // task Engine 18: fallback to the original rate (idle), no switch-off for the file
        #expect(n.snapshot.verdict == "idle" && n.snapshot.fallbacks == 1)
        #expect(n.snapshot.reason?.contains("device cannot keep up") == true && n.snapshot.reason?.contains("resumed") == true
                && n.snapshot.reason?.contains("original rate") == true, "\(n.snapshot.reason ?? "-")")
        // no second verdict while idle
        let again = n.check(late: 10_000, emitted: 10_001, now: 100)
        #expect(!again)
    }

    @Test func isolatedOutliersNeverSwitchOff() {
        // one late frame per 5 s over 20 minutes: previously (90 since the start) switched off after 7.5 minutes
        var n = SmoothingSafetyNet(), s = 0.0, a = 0.0
        n.warmup("resumed", now: 0)
        let fromPoint = Self.run(&n, duration: 1200, late: &s, off: &a) { $0.truncatingRemainder(dividingBy: 5) < 0.1 ? 1 / 5.994 : 0 }
        #expect(fromPoint == nil, "switched off at \(fromPoint ?? -1) s")
        #expect(Int(s) >= 200)
    }

    @Test func displayModeStartsNewStartup() {
        var n = SmoothingSafetyNet(), s = 0.0, a = 0.0
        n.warmup("resumed", now: 0)
        #expect(Self.run(&n, duration: 30, late: &s, off: &a) { _ in 0 } == nil)
        #expect(n.snapshot.verdict == "observed")
        // display mode switch: 2 s dark, everything late
        n.warmup("display_mode", now: 30)
        #expect(n.snapshot.verdict == "startup" && n.snapshot.startupReason == "display_mode")
        let fromPoint = Self.run(&n, fromPoint: 30, duration: 30, late: &s, off: &a) { $0 < 32 ? 1 : 0 }
        #expect(fromPoint == nil, "switched off at \(fromPoint ?? -1) s: \(n.snapshot)")
        #expect(n.snapshot.lateDuringStartup >= 100)
    }

    @Test func shortDipBelowLimit() {
        // everything late for 1 s (60 frames): below the limit of 90, no switch-off
        var n = SmoothingSafetyNet(), s = 0.0, a = 0.0
        n.warmup("resumed", now: 0)
        let fromPoint = Self.run(&n, duration: 60, late: &s, off: &a) { $0 > 20 && $0 < 21 ? 1 : 0 }
        #expect(fromPoint == nil)
        #expect(n.snapshot.highestShare > 0.1 && n.snapshot.highestShare < SmoothingSafetyNet.limitShare, "\(n.snapshot.highestShare)")
    }

    /// Finding 36bca63, beginning: when enqueued, 90 of 92 frames 148 ms after their PTS (pipeline latency), the renderer
    /// drops nothing and shows 60/s. The measure is now the renderer: no verdict against smoothing.
    @Test func pipelineLatencyWithoutDropsStaysOn() {
        var n = SmoothingSafetyNet()
        #expect(n.mode == .disable)
        n.warmup("play", now: 0)
        var t = 0.0, off = 0
        var disabled = false
        while t < 120 {
            t += 0.1; off += 6
            let m = SmoothingSafetyNet.MeasurementRun(emitted: off, lateTotal: off, lateSignificant: off, lateMsSum: Double(off) * 148,
                                           lateMsMax: 243, discarded: 0)
            if n.check(m, now: t) { disabled = true }
        }
        #expect(!disabled)
        #expect(n.snapshot.verdict == "observed" && n.snapshot.rendererCounter, "\(n.snapshot)")
        #expect(n.snapshot.delayMsMean == 148, "pipeline latency remains as a number: \(n.snapshot.delayMsMean)")
    }

    /// Finding 36bca63 after 7.5 minutes: the renderer drops 28.5 of 60 frames per second. The net switches off.
    @Test func rendererDropsSwitchOff() throws {
        var n = SmoothingSafetyNet()
        n.warmup("play", now: 0)
        var t = 0.0, off = 0, discarded = 0.0
        var fromPoint: Double?
        while t < 60, fromPoint == nil {
            t += 0.1; off += 6
            if t > 20 { discarded += 2.85 }
            let m = SmoothingSafetyNet.MeasurementRun(emitted: off, lateTotal: off, lateSignificant: off, lateMsSum: Double(off) * 795,
                                           lateMsMax: 900, discarded: Int(discarded))
            if n.check(m, now: t) { fromPoint = t }
        }
        let t0 = try #require(fromPoint)
        // since the second finding the cadence window (10 s, 10 %) judges before the old 6 s window (25 %); cause: everything
        // reaches the renderer clearly late
        #expect(t0 > 20 && t0 < 24, "switched off after \(t0) s")
        #expect(n.snapshot.reason?.contains("cadence breaks") == true, "\(n.snapshot.reason ?? "-")")
    }

    /// Without renderer counters (older systems) no verdict, even if everything is enqueued late
    @Test func noRendererCountersNoVerdict() {
        var n = SmoothingSafetyNet()
        n.warmup("resumed", now: 0)
        var t = 0.0, off = 0
        var disabled = false
        while t < 30 {
            t += 0.1; off += 6
            if n.check(SmoothingSafetyNet.MeasurementRun(emitted: off, lateTotal: off, lateSignificant: off, lateMsSum: Double(off) * 1500,
                                               lateMsMax: 1600, discarded: nil), now: t) { disabled = true }
        }
        #expect(!disabled)
        #expect(!n.snapshot.rendererCounter && n.snapshot.verdict != "disabled")
    }

    /// Report mode: if the renderer drops, smoothing stays on and the net reports
    @Test func reportInsteadOfDisable() {
        var n = SmoothingSafetyNet()
        n.mode = .report
        n.warmup("display_mode", now: 0)
        var t = 0.0, off = 0
        var disabled = false
        while t < 30 {
            t += 0.1; off += 6
            if n.check(SmoothingSafetyNet.MeasurementRun(emitted: off, discarded: off / 2), now: t) { disabled = true }
        }
        #expect(!disabled)
        #expect(n.snapshot.verdict == "would_disable" && n.snapshot.messages >= 3, "\(n.snapshot)")
        #expect(n.snapshot.reason?.contains("only reported") == true)
    }

    /// Startup only ends once the converter has delivered (converter setup takes seconds the first time)
    @Test func startupWaitsForOutput() {
        var n = SmoothingSafetyNet()
        n.mode = .disable
        n.warmup("resumed", now: 0)
        // 5 s without output, then everything clearly late, but only judged after 60 frames
        for i in 1...50 { _ = n.check(late: 0, emitted: 0, now: Double(i) * 0.1) }
        #expect(n.snapshot.verdict == "startup")
        var off = 0, t = 5.0
        while off < 54 { t += 0.1; off += 6; _ = n.check(late: off, emitted: off, now: t) }
        #expect(n.snapshot.verdict == "startup", "not yet 60 frames: \(n.snapshot)")
    }

    /// Idle: renderer-dropped frames every 0.5 s; `isNoisy(t)` says whether frames are dropped around t (5 per 0.5 s).
    /// Returns: time of the resume or nil.
    static func idle(_ n: inout SmoothingSafetyNet, fromPoint t0: Double, duration: Double, discarded v: inout Int,
                     isNoisy: (Double) -> Bool) -> Double? {
        var t = t0
        while t < t0 + duration {
            t += 0.5
            if isNoisy(t) { v += 5 }
            if n.checkIdle(discarded: v, now: t) { return t }
        }
        return nil
    }

    /// Fallback, 2 minutes calm, resume with a new startup. Finding 206b016: while idle the renderer kept dropping
    /// (5 frames per 0.5 s), `ruhig_s` stayed at 0 for 8 minutes. Dropped frames no longer count while idle,
    /// only the device load: resume after 2 minutes even though the renderer drops the whole time.
    @Test func idleAndResume() throws {
        var n = SmoothingSafetyNet(), v = 1000
        n.mode = .disable
        n.resting("Test", now: 0, discarded: v)
        #expect(n.snapshot.verdict == "idle" && n.snapshot.restartInS == SmoothingSafetyNet.calmS)
        // display mode switches: no startup while idle
        n.warmup("display_mode", now: 1)
        #expect(n.snapshot.verdict == "idle")
        n.last(SmoothingLoad(systemPercent: 6.2, ownPercent: 2.8, cores: 12))
        let t = try #require(Self.idle(&n, fromPoint: 0, duration: 400, discarded: &v) { _ in true })
        #expect(abs(t - SmoothingSafetyNet.calmS) <= 1, "resume at \(t) s")
        #expect(n.snapshot.verdict == "startup" && n.snapshot.startupReason == "restart" && n.snapshot.restarts == 1)
        #expect(n.snapshot.reason == nil && n.snapshot.lastFallback == "Test")
    }

    /// Single dropped frames (below the tolerance) do not interrupt the idle
    @Test func idleToleratesSingleFrames() throws {
        var n = SmoothingSafetyNet(), v = 0, t = 0.0
        n.resting("Test", now: 0, discarded: 0)
        var wieder: Double?
        while t < 200, wieder == nil {
            t += 0.5
            if Int(t * 2) % 40 == 0 { v += 1 }   // one frame per 20 s
            if n.checkIdle(discarded: v, now: t) { wieder = t }
        }
        let w = try #require(wieder)
        #expect(abs(w - SmoothingSafetyNet.calmS) <= 0.5, "\(w)")
    }

    /// After the third fallback it stays at the original rate (no oscillating over a whole movie)
    @Test func thirdFallbackIsFinal() {
        var n = SmoothingSafetyNet(), v = 0
        n.mode = .disable
        for i in 0..<SmoothingSafetyNet.maxFallbacks {
            n.resting("fallback \(i + 1)", now: Double(i) * 1000, discarded: v)
            if i < SmoothingSafetyNet.maxFallbacks - 1 {
                let w = Self.idle(&n, fromPoint: Double(i) * 1000, duration: 300, discarded: &v) { _ in false }
                #expect(w != nil)
            }
        }
        #expect(n.snapshot.verdict == "disabled" && n.snapshot.fallbacks == 3 && n.snapshot.restarts == 2, "\(n.snapshot)")
        #expect(n.snapshot.reason?.contains("until the end") == true)
        let r = n.checkIdle(discarded: 0, now: 99_999), p = n.check(late: 10_000, emitted: 10_001, now: 99_999)
        #expect(!r && !p)
    }

    /// Runs the net with measurements every 0.1 s: per second `discarded(t)` and `withoutInterpolatedFrame(t)` frames of 59.94
    static func cadenceRun(_ n: inout SmoothingSafetyNet, duration: Double, discarded: (Double) -> Double,
                           withoutInterpolatedFrame: (Double) -> Double) -> Double? {
        var t = 0.0, off = 0.0, v = 0.0, u = 0.0
        while t < duration {
            t += 0.1; off += 5.994; v += discarded(t) / 10; u += withoutInterpolatedFrame(t) / 10
            if n.check(SmoothingSafetyNet.MeasurementRun(emitted: Int(off), discarded: Int(v), skipped: Int(u)), now: t) { return t }
        }
        return nil
    }

    /// Second finding 68af257 (foreign load): 6 dropped/s and about 30 pairs per 15 s without an interpolated frame per second
    /// (422-506 pairs in 15 s, 2-3 frames per pair): dropped share 10 %, the old 25 % verdict never kicked in. Now after
    /// startup and one cadence window.
    @Test func foreignLoadBreaksCadence() throws {
        var n = SmoothingSafetyNet()
        n.mode = .disable
        n.warmup("resumed", now: 0)
        n.last(SmoothingLoad(systemPercent: 100, ownPercent: 4, cores: 16))
        let t = try #require(Self.cadenceRun(&n, duration: 60, discarded: { _ in 6 }, withoutInterpolatedFrame: { _ in 30 * 2.5 / 15 }))
        #expect(t < SmoothingSafetyNet.startupS + SmoothingSafetyNet.cadenceWindowS + 1.5, "verdict after \(t) s")
        #expect(n.snapshot.verdict == "idle" && n.snapshot.reason?.contains("cadence breaks") == true, "\(n.snapshot.reason ?? "-")")
        #expect(n.snapshot.reason?.contains("foreign load") == true, "\(n.snapshot.reason ?? "-")")
    }

    /// Finding 1 (10 minutes calm, 0 dropped, 0 without interpolated frame) and a cadence just below the limit: no verdict
    @Test func calmRunJustBelowLimit() {
        var n = SmoothingSafetyNet()
        n.mode = .disable
        n.warmup("resumed", now: 0)
        #expect(Self.cadenceRun(&n, duration: 600, discarded: { _ in 0 }, withoutInterpolatedFrame: { _ in 0 }) == nil)
        var m = SmoothingSafetyNet()
        m.mode = .disable
        m.warmup("resumed", now: 0)
        // 5 of 60 per second (8 %)
        #expect(Self.cadenceRun(&m, duration: 120, discarded: { _ in 2 }, withoutInterpolatedFrame: { _ in 3 }) == nil, "\(m.snapshot)")
        #expect(m.snapshot.cadenceHighestShare > 0.05 && m.snapshot.cadenceHighestShare < SmoothingSafetyNet.cadenceShare)
    }

    /// Finding 1 at 853 s: burst with 93 dropped in 6 s (processor max 126 ms, 12 pairs without interpolated frame)
    @Test func burstAsInFinding() throws {
        var n = SmoothingSafetyNet()
        n.mode = .disable
        n.warmup("resumed", now: 0)
        let t = try #require(Self.cadenceRun(&n, duration: 120, discarded: { $0 > 60 && $0 < 66 ? 15.5 : 0 },
                                             withoutInterpolatedFrame: { $0 > 60 && $0 < 70 ? 3 : 0 }))
        #expect(t > 60 && t < 64, "verdict at \(t) s")
    }

    /// Finding 206b016: a burst of 12 % in 3 s (22 of 176; Spotlight and a VM after the restart), otherwise calm with
    /// 0-2 dropped per 3 s. The 10 s window absorbs it (3-4 %), smoothing stays on. If it persists, it judges
    /// after about 10 s.
    @Test func shortBurstDoesNotBreakOff() throws {
        var n = SmoothingSafetyNet()
        n.mode = .disable
        n.warmup("resumed", now: 0)
        #expect(Self.cadenceRun(&n, duration: 400, discarded: { t in t > 340 && t < 343 ? 7.3 : (Int(t) % 3 == 0 ? 0.6 : 0) },
                                withoutInterpolatedFrame: { _ in 0 }) == nil, "\(n.snapshot.reason ?? "-")")
        #expect(n.snapshot.cadenceHighestShare < SmoothingSafetyNet.cadenceShare, "\(n.snapshot.cadenceHighestShare)")
        // shortly after a playback restart (19 of 164 in 3 s, second part of the finding): likewise
        var m = SmoothingSafetyNet()
        m.mode = .disable
        m.warmup("resumed", now: 0)
        #expect(Self.cadenceRun(&m, duration: 60, discarded: { t in t > 4 && t < 7 ? 6.3 : 0 }, withoutInterpolatedFrame: { _ in 0 }) == nil)
        // persistent 12 % with a cause (foreign load): verdict after about 10 s
        var a = SmoothingSafetyNet()
        a.mode = .disable
        a.warmup("resumed", now: 0)
        a.last(SmoothingLoad(systemPercent: 95, ownPercent: 10, cores: 12))
        let t = try #require(Self.cadenceRun(&a, duration: 120, discarded: { t in t > 30 ? 7.3 : 0 }, withoutInterpolatedFrame: { _ in 0 }))
        #expect(t > 37 && t < 42, "verdict at \(t) s")
        // likewise with frames without interpolated frame (latency limit, 1.5/s) as the cause
        var b = SmoothingSafetyNet()
        b.mode = .disable
        b.warmup("resumed", now: 0)
        let tb = try #require(Self.cadenceRun(&b, duration: 120, discarded: { t in t > 30 ? 6 : 0 }, withoutInterpolatedFrame: { t in t > 30 ? 1.5 : 0 }))
        #expect(tb > 37 && tb < 42, "verdict at \(tb) s")
    }

    /// Finding 671e162 (testmac, calm device, 1000 s without a finding): "60 of 599 frames in 10 s" dropped by the renderer
    /// alone, 0 without interpolated frame, lead above 330 ms. Without a cause no fallback, not even when persistent at 12 %;
    /// it is counted in `cadenceWithoutCause`. From 25 % in 6 s the renderer window still judges.
    @Test func droppedWithoutCauseDoesNotAbort() throws {
        var n = SmoothingSafetyNet()
        n.mode = .disable
        n.warmup("resumed", now: 0)
        n.last(SmoothingLoad(systemPercent: 22, ownPercent: 6, cores: 12))
        // the section from the finding (6/s for 10 s), then 1.5/s as at the end of the export, then persistently 12 %
        #expect(Self.cadenceRun(&n, duration: 300, discarded: { t in t > 100 && t < 110 ? 6 : (t > 200 ? 7.3 : 1.5) },
                                withoutInterpolatedFrame: { t in t > 150 && t < 151 ? 5 : 0 }) == nil, "\(n.snapshot.reason ?? "-")")
        #expect(n.snapshot.verdict == "observed" && n.snapshot.fallbacks == 0)
        #expect(n.snapshot.cadenceWithoutCause >= 1 && n.snapshot.cadenceWithoutCauseHighestShare >= SmoothingSafetyNet.cadenceShare, "\(n.snapshot)")
        #expect(n.snapshot.cadenceHighestShare < SmoothingSafetyNet.cadenceShare, "\(n.snapshot.cadenceHighestShare)")
        // renderer alone above 25 %: the renderer window still applies
        var m = SmoothingSafetyNet()
        m.mode = .disable
        m.warmup("resumed", now: 0)
        let t = try #require(Self.cadenceRun(&m, duration: 60, discarded: { t in t > 20 ? 20 : 0 }, withoutInterpolatedFrame: { _ in 0 }))
        #expect(t > 20 && t < 28 && m.snapshot.reason?.contains("renderer dropped") == true, "\(t) \(m.snapshot.reason ?? "-")")
    }

    /// Resume only once the device is calm too (foreign load keeps it idle)
    @Test func restartWaitsForQuietDevice() {
        var n = SmoothingSafetyNet(), v = 0
        n.resting("Test", now: 0, discarded: 0)
        n.last(SmoothingLoad(systemPercent: 98, ownPercent: 3, cores: 16))
        #expect(Self.idle(&n, fromPoint: 0, duration: 300, discarded: &v) { _ in false } == nil)
        n.last(SmoothingLoad(systemPercent: 30, ownPercent: 3, cores: 16))
        let w = Self.idle(&n, fromPoint: 300, duration: 300, discarded: &v) { _ in false }
        #expect(w.map { abs($0 - 300 - SmoothingSafetyNet.calmS) <= 1 } == true, "\(w ?? -1)")
    }

    /// Finding 206b016: while idle the source frames carried the grid duration (16.7 ms) at a 41.7 ms interval; the renderer
    /// showed them early and dropped. Now every frame carries the interval to the next frame.
    @Test func idleDurationIsSourceInterval() {
        let r = CMTime(value: 1001, timescale: 60000)   // grid 59.94
        let a = CMTime(value: 1001 * 100, timescale: 24000), b = CMTime(value: 1001 * 101, timescale: 24000)
        let d = FrameRateConverter.idleDuration(a: a, b: b, last: r)
        #expect(abs(d.seconds - 1001.0 / 24000) < 1e-9, "\(d.seconds)")
        // without a next frame the last one seen, likewise for a nonsensical interval (jump, gap of 1 s or more)
        #expect(FrameRateConverter.idleDuration(a: a, b: nil, last: d) == d)
        #expect(FrameRateConverter.idleDuration(a: a, b: a, last: d) == d)
        #expect(FrameRateConverter.idleDuration(a: a, b: CMTimeAdd(a, CMTime(value: 5, timescale: 1)), last: d) == d)
    }

    @Test func loadCause() {
        #expect(SmoothingLoad(systemPercent: 100, ownPercent: 4, cores: 16).cause?.contains("foreign load") == true)
        #expect(SmoothingLoad(systemPercent: 90, ownPercent: 60, cores: 4).cause?.contains("app 60") == true)
        #expect(SmoothingLoad(systemPercent: 40, ownPercent: 4, cores: 16, thermal: "serious").cause?.contains("thermals serious") == true)
        #expect(SmoothingLoad(systemPercent: 40, ownPercent: 4, cores: 16).quiet)
        var m = SmoothingLoad.Meter()
        _ = m.measure()
        Thread.sleep(forTimeInterval: 0.3)
        var l = m.measure()
        // during a parallel release build once nil after 0.3 s (the system counters stood still): re-measure up to ten times
        for _ in 0..<10 where l == nil { Thread.sleep(forTimeInterval: 0.3); l = m.measure() }
        #expect(l != nil && (l?.systemPercent ?? -1) >= 0 && (l?.cores ?? 0) > 0)
    }
}

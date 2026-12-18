@testable import CineviaEngine
import Testing

/// Latency limit of the converter (finding 36bca63: fell back from 140 to 800 ms within 7.5 minutes, the renderer
/// dropped 28 frames/s). Simulated: one pair per 41.7 ms of source (23.976), the processor needs 43 ms, so slightly too slow.
@Suite("Smoothing latency limit")
struct LatencyLimitTests {
    /// Lead of the first interpolated time over the clock after `pairs` pairs; returns minimum lead and fraction skipped
    static func run(processorMs: Double, limitOn: Bool, pairs: Int = 24 * 600) -> (minimum: Double, end: Double, fraction: Double) {
        let sourceMs = 1001.0 / 24, frameMs = 1001.0 / 60
        var a = FrameRateConverter.CatchUp()
        var lead = 140.0   // as at the start on the MacBook Pro
        var minimum = lead, skipped = 0
        for _ in 0..<pairs {
            let u = limitOn && a.shouldSkip(leadMs: lead, processorMs: processorMs, frameMs: frameMs)
            if u { skipped += 1 }
            // a pair costs the processor time (skipped: almost nothing), the clock advances one source frame duration;
            // the lead cannot grow beyond the queues (16 output frames)
            lead = min(16 * frameMs, lead + sourceMs - (u ? 1 : processorMs))
            minimum = min(minimum, lead)
        }
        return (minimum, lead, Double(skipped) / Double(pairs))
    }

    @Test func withoutLimitConverterFallsBack() {
        let r = Self.run(processorMs: 43, limitOn: false)
        #expect(r.end < -1000, "10 minutes without limit: \(r.end) ms")
    }

    @Test func withLimitLeadIsKeptAndLittleIsSkipped() {
        let r = Self.run(processorMs: 43, limitOn: true)
        // the lead never drops below the processor time: every interpolated frame arrives before its clock tick
        #expect(r.minimum > 40, "smallest lead \(r.minimum) ms")
        #expect(r.fraction < 0.05, "skipped \(r.fraction * 100) %")
    }

    @Test func fastEnoughSkipsNothing() {
        let r = Self.run(processorMs: 30, limitOn: true)
        #expect(r.fraction == 0)
    }

    @Test func farTooSlowSkipsEveryOther() {
        // 80 ms per pair (almost twice too slow): about half of the pairs without interpolated frames, but no backlog
        let r = Self.run(processorMs: 80, limitOn: true)
        #expect(r.minimum > 0 && r.fraction > 0.3 && r.fraction < 0.7, "\(r)")
    }
}

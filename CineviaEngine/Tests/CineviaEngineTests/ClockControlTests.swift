import Foundation
import Testing
@testable import CineviaEngine

/// Finding 3 (c730204): the main thread hung for about 10 s per restart in `setRate` (AudioQueue waited for the audio
/// device), the clock-stopped watchdog repeated it every 5 s. Now everything that reaches the AudioQueue runs on the clock
/// queue; the engine waits with a time limit and keeps the main thread free.
@Suite("Clock queue and watchdog levels", .serialized)
struct ClockControlTests {
    final class Counter: @unchecked Sendable {
        let lock = NSLock()
        var values: [String] = []
        func remember(_ s: String) { lock.withLock { values.append(s) } }
        var all: [String] { lock.withLock { values } }
    }

    @Test func fastCall() async {
        let t = ClockControl()
        let z = Counter()
        #expect(await t.run("rate 1") { z.remember("a") })
        #expect(z.all == ["a"])
        #expect(!t.attached)
        #expect(t.snapshot.calls == 1 && t.snapshot.overdue == 0)
    }

    /// Like `setRate` in finding 3: the call hangs for 3 s (previously 1.5 s: the window between "counts as hanging" after 1 s
    /// and "returned" was 0.5 s wide and was missed in the parallel suite because the test's sleep ended later). The main thread stays free, `run` reports
    /// false after the limit, `attached` is set, the following calls then run in their order.
    @MainActor @Test func hangingCallDoesNotBlockMainThread() async throws {
        Timing.observe()
        let t = ClockControl()
        let z = Counter()
        var mainThreadTicks = 0
        var largestGapMs = 0.0
        let pulse = Task { @MainActor in
            var last = Date()
            while !Task.isCancelled {
                mainThreadTicks += 1
                largestGapMs = max(largestGapMs, Date().timeIntervalSince(last) * 1000)
                last = Date()
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        // Control: the same pulse on a thread of its own that has nothing to do with the clock queue or the main thread. Its
        // gap shows how long the whole process got no compute time (check run 52, evidence2-engine-3, load 32:
        // return after 1616 ms even off the main thread, pulse gap 2192 ms). Only what goes beyond that is
        // attributed to the clock queue.
        let controlPulse = ControlPulse()
        defer { controlPulse.stop() }
        // The call hangs until the test releases it (at least 3 s): with a fixed 3 s it was over under load before
        // `attached` was checked
        let go = Counter()
        let hangSwitch = HangSwitch()
        // Measure the return off the main thread: on the main thread the test only got its turn when other
        // @MainActor tests of the parallel suite released it (evidence4-engine-3: 1284 ms with a 300 ms limit). Whether the
        // main thread stays free is shown by the pulse below.
        let (ok, ms) = await Task.detached {
            let t0 = Date()
            let ok = await t.run("clock 0 setup", limit: 0.3) {
                hangSwitch.set()
                let to = Date().addingTimeInterval(30)
                while Date() < to, !go.all.contains("go") { Thread.sleep(forTimeInterval: 0.005) }
                z.remember("hangs")
            }
            return (ok, Date().timeIntervalSince(t0) * 1000)
        }.value
        #expect(!ok)
        // limit 300 ms, stall 3 s: back after 600 ms, under load 1200 ms (see `Timing.limit`)
        #expect(ms < Timing.limit(600, underLoad: 1200) + controlPulse.largestGapMs,
                "back after \(ms) ms, process stalled up to \(Int(controlPulse.largestGapMs)) ms, \(Timing.loadText)")
        t.enqueue("flush") { z.remember("flush") }
        t.enqueue("clock 1 set up") { z.remember("set up") }
        try await Task.sleep(for: .milliseconds(900))
        #expect(t.attached, "after 1 s the call counts as hanging")
        #expect(t.snapshot.running == "clock 0 setup")
        #expect(t.snapshot.overdue == 1 && t.snapshot.lastOverdue == "clock 0 setup")
        // Until it is back (at least a 3 s stall from its start on the clock queue, as in finding 3; previously counted from
        // enqueueing, under load it started later: durationMsMax under 2900, evidence3-engine-2)
        let untilFree = Date().addingTimeInterval(30)
        while let rest = hangSwitch.rest(3.0), rest > 0, Date() < untilFree { try await Task.sleep(for: .milliseconds(Int(rest * 1000) + 20)) }
        go.remember("go")
        #expect(await t.run("wait", limit: 5) {})
        pulse.cancel()
        #expect(z.all == ["hangs", "flush", "set up"])
        #expect(!t.attached)
        #expect(t.snapshot.durationMsMax >= 2900)
        let controlGap = controlPulse.largestGapMs
        print("CLOCK: main thread \(mainThreadTicks) ticks, largest gap \(Int(largestGapMs)) ms, control \(Int(controlGap)) ms")
        // A blocked main thread would show a gap of 3 s (the call hangs at least that long) and at most
        // one tick; under load 2000 ms instead of 1000 and 3 ticks instead of 5. If the whole process stalled (control), that does
        // not count against the main thread; the gap always stays under 2900 ms
        #expect(mainThreadTicks >= Int(Timing.limit(5, underLoad: 3)), "\(mainThreadTicks) ticks, \(Timing.loadText)")
        #expect(largestGapMs < max(Timing.limit(1000, underLoad: 2000), controlGap + 500) && largestGapMs < 2900,
                "main thread kept running: gap \(largestGapMs) ms, control \(controlGap) ms, \(Timing.loadText)")
    }

    /// The pattern from finding 3: a path of the AudioQueue in turn waits for the main thread (`DispatchQueue.main.sync`).
    /// If `setRate` ran on the main thread that would be a deadlock; on the clock queue the engine waits with `await`.
    @MainActor @Test func callThatWaitsForMainThread() async {
        let t = ClockControl()
        let z = Counter()
        let ok = await t.run("rate 0 pause", limit: 2) {
            DispatchQueue.main.sync { z.remember("on the main thread") }
            z.remember("done")
        }
        #expect(ok)
        #expect(z.all == ["on the main thread", "done"])
    }

    @Test func timeLimit() async {
        Timing.observe()
        #expect(await ClockControl.withTimeLimit(1) { try? await Task.sleep(for: .milliseconds(10)) })
        let t0 = Date()
        #expect(await !ClockControl.withTimeLimit(0.2) { try? await Task.sleep(for: .seconds(2)) })
        // limit 0.2 s vs. 2 s sleep; under load 1.8 s instead of 1 s
        #expect(Date().timeIntervalSince(t0) < Timing.limit(1, underLoad: 1.8), Comment(rawValue: Timing.loadText))
    }

    @Test func watchdogLevels() {
        #expect(StallLevel.forValue(now: 100, earlier: []) == .rebuild)
        // finding 3: a stall every 15 s
        #expect(StallLevel.forValue(now: 115, earlier: [100]) == .smoothingOffNewAudio)
        #expect(StallLevel.forValue(now: 130, earlier: [100, 115]) == .withoutAudio)
        // one more than a minute ago does not count
        #expect(StallLevel.forValue(now: 200, earlier: [100]) == .rebuild)
        #expect(StallLevel.forValue(now: 200, earlier: [100, 150]) == .smoothingOffNewAudio)
    }
}

/// Pulse on a thread of its own (every 20 ms): largest gap = longest time without compute time for the process
final class ControlPulse: @unchecked Sendable {
    private let lock = NSLock()
    private var gap = 0.0, off = false
    var largestGapMs: Double { lock.withLock { gap } }
    init() {
        Thread.detachNewThread { [self] in
            var last = Date()
            while !lock.withLock({ off }) {
                Thread.sleep(forTimeInterval: 0.02)
                let now = Date()
                let ms = now.timeIntervalSince(last) * 1000
                lock.withLock { gap = max(gap, ms) }
                last = now
            }
        }
    }
    func stop() { lock.withLock { off = true } }
}

/// Start of a call on the clock queue (set by the call itself)
final class HangSwitch: @unchecked Sendable {
    private let lock = NSLock()
    private var fromPoint: Date?
    func set() { lock.withLock { fromPoint = Date() } }
    /// Seconds until `s` after the start; before the start `s` itself
    func rest(_ s: Double) -> Double? { lock.withLock { fromPoint.map { s - Date().timeIntervalSince($0) } ?? s } }
}

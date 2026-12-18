import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import CineviaEngine

/// Wait relationships of the engine with an artificially hanging counterpart (docs/engine-concurrency.md). Each check
/// makes a counterpart hang and measures whether the accesses made by the main thread and the feeder still return
/// immediately. Limit per access 100 ms (in normal flow under 1 ms; load in the VM included), on a busy
/// machine 1000 ms (CI 34090, load up to 64): still below the 2 s the counterpart hangs.
@Suite("Concurrency: wait relationships with a hanging counterpart", .serialized)
struct ConcurrencyTests {
    static var limitMs: Double { Timing.limit(100, underLoad: 1000) }

    /// Accesses the engine makes from the main thread (display, diagnostics, idle) and the feeder; slowest in ms
    static func reads(_ w: FrameRateConverter) -> (ms: Double, which: String) {
        var worst = (0.0, "-")
        func miss(_ name: String, _ f: () -> Void) {
            let ms = StallTests.ms(f)
            if ms > worst.0 { worst = (ms, name) }
        }
        miss("stats") { _ = w.statsSnapshot }
        miss("isReadyForMoreMediaData") { _ = w.isReadyForMoreMediaData }
        miss("isDrained") { _ = w.isDrained }
        miss("nextPTS") { _ = w.nextPTS }
        miss("outputPending") { _ = w.outputPending }
        miss("dequeue") { _ = w.dequeue() }
        miss("read ruhe") { _ = w.idle }
        miss("set takt") { w.tick = w.tick }
        return worst
    }

    /// Waits until `condition` holds (at most `s` seconds), dequeuing meanwhile
    static func waitFor(_ w: FrameRateConverter, _ s: Double, _ condition: () -> Bool) async throws -> Bool {
        let to = Date().addingTimeInterval(s)
        while !condition(), Date() < to {
            while w.dequeue() != nil {}
            try await Task.sleep(for: .milliseconds(2))
        }
        return condition()
    }

    /// Just numbers for a stall: hangs once on the n-th call for `s` seconds
    final class TestHook: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        private var _attached = false, _wasHit = false, _go = false
        let atPoint: Int, s: Double
        init(atPoint: Int, s: Double) { self.atPoint = atPoint; self.s = s }
        var attached: Bool { lock.withLock { _attached } }
        var wasHit: Bool { lock.withLock { _wasHit } }
        /// Ends the stall before `s` (like `StallTests.Mock.release`)
        func release() { lock.withLock { _go = true } }
        /// The stall lasts at least `s` and until this many measurements were taken during the stall (at most 30 s)
        var measuredAtLeast = 0
        private var _measured = 0
        func measured() { lock.withLock { _measured += 1 } }
        func maybeHang() {
            let now = lock.withLock { () -> Bool in n += 1; return n == atPoint }
            guard now else { return }
            lock.withLock { _attached = true; _wasHit = true }
            let fromPoint = Date()
            while Date().timeIntervalSince(fromPoint) < 30, !lock.withLock({ _go }) {
                let enough = lock.withLock { _measured >= measuredAtLeast }
                if Date().timeIntervalSince(fromPoint) >= s, enough { break }
                Thread.sleep(forTimeInterval: 0.005)
            }
            lock.withLock { _attached = false }
        }
    }

    // MARK: - W2 main thread -> converter.invalidate -> processor call (violation V2, fixed)

    /// Until Engine 26 `invalidate` waited up to 3 s for a running call, on the main thread (close,
    /// open, switch). Now it returns immediately; the teardown waits off to the side until the call is back.
    @Test func invalidateDoesNotWaitForCall() async throws {
        let images = try StallTests.h264(count: 48)
        let mock = StallTests.Mock(hangAt: 4, hangS: 30)
        let w = try StallTests.converter(images, mock)
        var output: [CMSampleBuffer] = []
        // frames in groups of six until the fourth call hangs (at most 20 s per group). Previously a fixed 24 frames and 5 s:
        // under load (parallel release build, load 35) the startup runs with more source frames, and 24 frames did not
        // yield four calls
        var driven = 0
        while !mock.attached, driven < images.count {
            try await StallTests.drive(w, images[driven..<min(driven + 6, images.count)], output: &output)
            driven = min(driven + 6, images.count)
            if driven >= 24 { _ = try await Self.waitFor(w, 2) { mock.attached } }
        }
        try #require(try await Self.waitFor(w, 20) { mock.attached }, "call does not hang after \(driven) frames (\(Timing.loadText))")
        let runningBefore = w.callsInFlight
        let ms = StallTests.ms { w.invalidate() }
        let runningAfter = w.callsInFlight
        let secondTime = StallTests.ms { w.invalidate() }
        let (accessMs, which) = Self.reads(w)
        mock.release()
        // the teardown waits until the hanging call is back (then the session ends; in the VM there is none)
        let freeSpace = try await Self.waitFor(w, Timing.limit(5, underLoad: 20)) { w.callsInFlight == 0 }
        print(String(format: "CONCURRENCY invalidate: %.1f ms (second time %.1f ms), calls running %d -> %d, free after the stall: %@, slowest access afterwards %.1f ms (%@)",
                     ms, secondTime, runningBefore, runningAfter, freeSpace ? "yes" : "no", accessMs, which))
        #expect(ms < Self.limitMs, "invalidate waited \(ms) ms for the call")
        #expect(runningAfter >= 1, "the call was still running at invalidate")
        #expect(secondTime < 10)
        #expect(accessMs < Self.limitMs)
        #expect(freeSpace, "the counter reached 0 after the stall")
        #expect(w.statsSnapshot.finished)
    }

    /// Release without `invalidate` (the last holder lets go while a call hangs): `deinit` does not wait
    @Test func releaseDoesNotWaitForCall() async throws {
        let images = try StallTests.h264(count: 36)
        let mock = StallTests.Mock(hangAt: 3, hangS: 30)
        var w: FrameRateConverter? = try StallTests.converter(images, mock)
        var output: [CMSampleBuffer] = []
        try await StallTests.drive(w!, images.prefix(24), output: &output)
        try #require(try await Self.waitFor(w!, 5) { mock.attached }, "call does not hang")
        output.removeAll()
        weak var weak = w
        let ms = StallTests.ms { w = nil }
        print(String(format: "CONCURRENCY deinit: %.1f ms, converter still alive: %@", ms, weak != nil ? "yes" : "no"))
        #expect(ms < Self.limitMs)
        // the call returns without anything crashing (completion with weak self)
        mock.release()
        let to = Date().addingTimeInterval(10)
        while mock.attached, Date() < to { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(!mock.attached)
    }

    // MARK: - W4 converter lock -> GPU conversion of the output (violation V1, fixed)

    /// The output conversion (compact output, GPU, its own lock) ran for source frames under the converter's
    /// lock. If it hangs, the main thread and the feeder must not wait along.
    @Test func hangingOutputConversionDoesNotStopConverter() async throws {
        let images = try StallTests.h264(count: 72)
        let mock = StallTests.Mock(hangAt: nil)
        let w = try StallTests.converter(images, mock)
        // measured in a task of its own while the conversion hangs; the stall lasts at least 2 s and until
        // this task has measured five times. Previously only in `drive` when dequeuing (check run 52, evidence0-engine-2: nothing
        // to dequeue, 0 measurements) or with a fixed 2 s (evidence2-engine-3: over before anything was measured); a long
        // stall released after `drive` did not work: while it hangs the converter accepts nothing (evidence3-engine-3)
        let checkmark = TestHook(atPoint: 30, s: 2)
        checkmark.measuredAtLeast = 5
        w.outputConversionForTest = { pb in checkmark.maybeHang(); return nil }
        let meter = Task.detached { () -> (Int, (Double, String)) in
            var n = 0
            var worst = (0.0, "-")
            let to = Date().addingTimeInterval(60)
            while Date() < to {
                if checkmark.attached {
                    n += 1
                    let z = Self.reads(w)
                    if z.ms > worst.0 { worst = z }
                    checkmark.measured()
                } else if checkmark.wasHit {
                    break
                }
                try? await Task.sleep(for: .milliseconds(5))
            }
            return (n, worst)
        }
        var output: [CMSampleBuffer] = []
        try await StallTests.drive(w, images, output: &output)
        let idleMs = StallTests.ms { w.idle = true } + StallTests.ms { w.idle = false }
        try await StallTests.complete(w, output: &output)
        let (during, worst) = await meter.value
        print(String(format: "CONCURRENCY output conversion: did hang %@, %d accesses during, slowest %.1f ms (%@), idle on/off %.1f ms, %d frames",
                     checkmark.wasHit ? "yes" : "no", during, worst.0, worst.1, idleMs, output.count))
        #expect(checkmark.wasHit)
        #expect(during > 0, "measured during the stall (output dequeued or accesses)")
        #expect(worst.0 < Self.limitMs)
        #expect(idleMs < Self.limitMs)
        #expect(StallTests.isMonotonic(output))
    }

    // MARK: - W5 converter -> clock (synchronizer clock), not under the lock

    /// The synchronizer's clock depends on the audio path (finding c730204-3). If reading the clock hangs in the work loop,
    /// dequeuing, submitting and stats do not wait for it.
    @Test func hangingTickDoesNotStopConverter() async throws {
        let images = try StallTests.h264(count: 72)
        let mock = StallTests.Mock(hangAt: nil)
        let w = try StallTests.converter(images, mock)
        // a fixed 2 s here: if reading the clock hangs, the work loop stops and the converter accepts nothing (long stalls
        // with `release` therefore did not work; measuring also happens at completion)
        let checkmark = TestHook(atPoint: 40, s: 2)
        let start = Date()
        w.readClockForTest = {
            checkmark.maybeHang()
            // clock runs from the start, 2 s preroll: no latency limit
            return .init(running: true, time: CMTime(seconds: Date().timeIntervalSince(start) - 2, preferredTimescale: 600))
        }
        var output: [CMSampleBuffer] = []
        var worst = (0.0, "-")
        var during = 0
        try await StallTests.drive(w, images, output: &output) { _ in
            guard checkmark.attached else { return }
            during += 1
            let z = Self.reads(w)
            if z.ms > worst.0 { worst = z }
        }
        if !checkmark.wasHit || during == 0 {
            // the stall only came at completion: measure there
            _ = try await Self.waitFor(w, 3) { checkmark.attached }
            if checkmark.attached { worst = Self.reads(w); during = 1 }
        }
        try await StallTests.complete(w, output: &output)
        print(String(format: "CONCURRENCY clock: did hang %@, %d measurements during, slowest access %.1f ms (%@), %d frames",
                     checkmark.wasHit ? "yes" : "no", during, worst.0, worst.1, output.count))
        #expect(checkmark.wasHit)
        #expect(during > 0)
        #expect(worst.0 < Self.limitMs)
        #expect(StallTests.isMonotonic(output))
    }

    // MARK: - W12 engine operations -> network wait (violation V3, fixed)

    /// Source whose response only arrives after `s` seconds (like a server with `503 file_moving` or a restart);
    /// the wait is cancellable like `Task.sleep` in `FileMotion.waitFor` and `NetworkReconnect`
    final class HangingSource: ByteSource, @unchecked Sendable {
        let s: Double
        private let lock = NSLock()
        private var _canceled = false, _asked = false
        init(s: Double) { self.s = s }
        var canceled: Bool { lock.withLock { _canceled } }
        var asked: Bool { lock.withLock { _asked } }
        var description: String { "hanging source" }
        var isRemote: Bool { true }
        private func waitFor() async throws {
            lock.withLock { _asked = true }
            do { try await Task.sleep(for: .seconds(s)) } catch { lock.withLock { _canceled = true }; throw error }
            throw ByteSourceError.readFailed(60)
        }
        func length() async throws -> Int64? { try await waitFor(); return nil }
        func read(at offset: Int64, count: Int) async throws -> Data { try await waitFor(); return Data() }
    }

    /// An open hangs on the network; close and the next open of the same engine (the app has one) do not wait
    /// for it. Until Engine 26 they only ran after the wait ended (30 s here, up to 5 min in the app).
    @Test(.enabled(if: TestData.present))
    @MainActor
    func closeDoesNotWaitForHangingOpen() async throws {
        // run the process's first decoder probe beforehand (about 30 s in VideoToolbox in the VM), otherwise the test measures it too
        _ = await Task.detached { VideoDecoderSupport.available }.value
        let e = PlaybackEngine(audioOff: true)
        let q = HangingSource(s: 30)
        e.open(source: q)
        for _ in 0..<100 where !q.asked { try await Task.sleep(for: .milliseconds(10)) }
        try #require(q.asked, "source not asked")
        let t0 = Date()
        e.close()
        e.open(url: TestData.url("h264_aac.mkv"))
        try await Task.sleep(for: .milliseconds(50))
        for _ in 0..<500 where e.state != .paused && e.state != .ready { try await Task.sleep(for: .milliseconds(10)) }
        let s = Date().timeIntervalSince(t0)
        print(String(format: "CONCURRENCY operations: next open ready after %.2f s (%@), source cancelled: %@", s, "\(e.state)",
                     q.canceled ? "yes" : "no"))
        #expect(q.canceled, "the hanging open was cancelled")
        #expect(e.state == .paused || e.state == .ready, "state \(e.state)")
        #expect(s < 5, "next open only after \(s) s")
        if case .failed = e.state { Issue.record("cancelled open reports an error") }
        e.close()
    }

    // MARK: - CallCounter (teardown waits without a thread)

    @Test func callCounterReportsOnce() async throws {
        final class Tally: @unchecked Sendable { let lock = NSLock(); var n = 0; func plus() { lock.withLock { n += 1 } } }
        let z = CallCounter()
        // without running calls: immediately
        let immediately = Tally()
        z.whenFree(deadlineS: 5) { immediately.plus() }
        #expect(immediately.lock.withLock { immediately.n } == 1)
        // with a running call: at its end, not again after the deadline
        let atEnd = Tally()
        z.beginning(); z.beginning()
        z.whenFree(deadlineS: 0.3) { atEnd.plus() }
        z.end()
        #expect(atEnd.lock.withLock { atEnd.n } == 0, "a call is still running")
        z.end()
        #expect(atEnd.lock.withLock { atEnd.n } == 1)
        try await Task.sleep(for: .milliseconds(500))
        #expect(atEnd.lock.withLock { atEnd.n } == 1, "the deadline does not fire a second time")
        // call never returns: after the deadline
        let deadline = Tally()
        z.beginning()
        let deadlineStart = Date()
        z.whenFree(deadlineS: 0.2) { deadline.plus() }
        try await Task.sleep(for: .milliseconds(400))
        // the deadline timer runs, like the teardown it triggers (`endSession`), with QoS utility: under load the system
        // defers cleanup (check run 52, evidence4-engine-1/-2, load 22 to 28: not yet after 5 s). What is checked
        // is "exactly once after the deadline", not the timing: wait up to 30 s, print the delay
        for _ in 0..<1500 where deadline.lock.withLock({ deadline.n }) == 0 { try await Task.sleep(for: .milliseconds(20)) }
        print(String(format: "CALLCOUNTER deadline 0.2 s fired after %.2f s, %@", Date().timeIntervalSince(deadlineStart), Timing.loadText))
        #expect(deadline.lock.withLock { deadline.n } == 1, Comment(rawValue: Timing.loadText))
        z.end()
        #expect(deadline.lock.withLock { deadline.n } == 1)
        #expect(z.count == 0)
    }
}

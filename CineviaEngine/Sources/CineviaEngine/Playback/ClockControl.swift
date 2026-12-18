import Foundation

/// Finding 3 (c730204, testmac): on every restart the main thread stood still for about 10 s in
/// `AVSampleBufferRenderSynchronizer setRate` -> `FigAudioQueuePause` -> `AudioQueueGetCurrentTime` -> `dispatch_sync`
/// onto the AudioQueue's queue, which itself was waiting in `AudioQueueStart` for an IO cycle of the audio device (which
/// never came). The clock-stalled watchdog restarted after 5 s, the next `setRate` hung again: a stall loop with a
/// blocked main thread.
///
/// Everything that can reach the AudioQueue (setting the rate, flushing the renderer, swapping the renderer) therefore
/// runs here on its own serial queue. The engine waits with `await` and a time limit: the main thread never blocks, and
/// a hanging call is visible as such (`attached`) instead of the watchdog repeating it.
final class ClockControl: @unchecked Sendable {
    /// After this time a call counts as hanging; `run` then returns (the call keeps running).
    /// In normal flow `setRate` takes under 1 ms, a flush a few ms; 1 s is far from that and shorter than the watchdog (5 s).
    static let limitS = (ProcessInfo.processInfo.environment["ENGINE_CLOCK_LIMIT_MS"].flatMap(Double.init) ?? 1000) / 1000

    struct Status: Sendable, Equatable {
        /// Whether a call is running right now and since when (seconds)
        var running: String?
        var runningSinceS: Double?
        /// Calls that `run` could not wait for up to the limit, with the last hanging one
        var overdue = 0
        var lastOverdue: String?
        var durationMsMax = 0.0
        var calls = 0
    }

    private let queue = DispatchQueue(label: "cinevia.takt", qos: .userInteractive)
    private let lock = NSLock()
    private var running: (name: String, since: Date)?
    private var _snapshot = Status()

    var snapshot: Status {
        lock.withLock {
            var s = _snapshot
            s.running = running?.name
            s.runningSinceS = running.map { (Date().timeIntervalSince($0.since) * 10).rounded() / 10 }
            return s
        }
    }

    /// Is a call hanging right now (longer than the limit)?
    var attached: Bool {
        lock.withLock { running.map { Date().timeIntervalSince($0.since) >= Self.limitS } ?? false }
    }

    /// Without waiting: for callers that are not `async` (play, pause). Same order as `run`.
    func enqueue(_ name: String, _ op: @escaping @Sendable () -> Void, following: (@Sendable () -> Void)? = nil) {
        queue.async { [weak self] in
            guard let self else { return }
            self.lock.withLock { self.running = (name, Date()); self._snapshot.calls += 1 }
            let t = Date()
            op()
            let ms = Date().timeIntervalSince(t) * 1000
            self.lock.withLock { self.running = nil; self._snapshot.durationMsMax = max(self._snapshot.durationMsMax, (ms * 10).rounded() / 10) }
            following?()
        }
    }

    /// `op` on the clock queue; true if it finished within `limit`. Otherwise false: it (or a call before it) hangs
    /// and keeps running, subsequent calls wait behind it in the same order.
    func run(_ name: String, limit: Double = ClockControl.limitS, _ op: @escaping @Sendable () -> Void) async -> Bool {
        let e = OnceFlag()
        return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            e.set(c)
            enqueue(name, op, following: { e.done(true) })
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + limit) { [weak self] in
                guard e.done(false) else { return }
                guard let self else { return }
                self.lock.withLock {
                    self._snapshot.overdue += 1
                    self._snapshot.lastOverdue = self.running?.name ?? name
                }
            }
        }
    }

    /// `op` with a time limit: true if it finished in time; otherwise it keeps running unobserved
    static func withTimeLimit(_ limit: Double, _ op: @escaping @Sendable () async -> Void) async -> Bool {
        let e = OnceFlag()
        return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            e.set(c)
            Task.detached { await op(); e.done(true) }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + limit) { e.done(false) }
        }
    }

    /// `op` on `queue` with a time limit, without a detour through the cooperative thread pool: true if it finished in
    /// time. `withTimeLimit` starts `op` in a Task and needs a free thread of the pool for that; if it is busy (engine
    /// suite in parallel under load: audio device "not responding" after 5.4 s), the work starts too late
    static func onQueue(_ queue: DispatchQueue, limit: Double, _ op: @escaping @Sendable () -> Void) async -> Bool {
        let e = OnceFlag()
        return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            e.set(c)
            queue.async { op(); e.done(true) }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + limit) { e.done(false) }
        }
    }

    /// A continuation exactly once
    private final class OnceFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var c: CheckedContinuation<Bool, Never>?
        func set(_ c: CheckedContinuation<Bool, Never>) { lock.withLock { self.c = c } }
        /// true if this report triggered the continuation
        @discardableResult func done(_ ok: Bool) -> Bool {
            guard let f = lock.withLock({ () -> CheckedContinuation<Bool, Never>? in defer { c = nil }; return c }) else { return false }
            f.resume(returning: ok)
            return true
        }
    }
}

/// Stages of the clock-stalled watchdog (finding 3): do not repeat the same blockage every 5 s. First stall: restart
/// 1 s further on (as before). Second within `windowS`: smoothing off and a new audio path (new audio renderer).
/// Third: continue without audio (video on the synchronizer's clock), with a notice.
enum StallLevel: String, Sendable, Equatable {
    case rebuild = "new_resume"
    case smoothingOffNewAudio = "smoothing_off_audio_new"
    case withoutAudio = "without_audio"

    static let windowS = 60.0

    /// Stage for a stall at time `now`, after the earlier stalls `earlier` (points in time in seconds)
    static func forValue(now: Double, earlier: [Double]) -> StallLevel {
        let inWindowCount = earlier.filter { now - $0 < windowS }.count
        switch inWindowCount {
        case 0: return .rebuild
        case 1: return .smoothingOffNewAudio
        default: return .withoutAudio
        }
    }
}

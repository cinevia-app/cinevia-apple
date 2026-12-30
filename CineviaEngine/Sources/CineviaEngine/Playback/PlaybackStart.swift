import Foundation

/// Measurement of start and seeking (task Engine 20, item 3): from opening or seeking to the first displayed frame and
/// to the first interpolated frame of the smoothing. Times in milliseconds since `open()` or `seek(to:)`.
///
/// "Displayed" is computed, not sampled: a frame with PTS p is on screen as soon as it is at the renderer and the clock
/// reaches p, i.e. at max(enqueued, clock running + (p - clock time at startup)). The HUD's sampling
/// (`displayedPixelBuffer`) is not readable on every path (docs/offen.md 0v (1)); the clock is.
public struct PlaybackStart: Sendable, Codable, Equatable {
    /// "open", "seek" or the reason for a restart outside a start (audio track, offset, fallback …)
    public var kind: String
    public var targetS: Double
    /// Demuxer ready (only when opening)
    public var readyMs: Double?
    /// Every restart in this start: reason, target, begin, converter (setup or reset), seek in the demuxer, reserve there
    public var resumes: [Resume] = []
    /// "normal" or "smoothing <mode>" at the last restart
    public var method = ""
    /// First visible frame at the renderer (last restart)
    public var firstFrameMs: Double?
    /// Clock running (rate > 0) after the last restart
    public var playMs: Double?
    /// First frame displayed (computed, see above); nil while the clock stands still
    public var shownMs: Double?
    /// First interpolated frame at the renderer and displayed (only with smoothing)
    public var pairQueuedMs: Double?
    public var pairMs: Double?
    /// Converter startup after the last restart (source frames first or immediately, prewarming, hidden frames)
    public var warmup: FrameRateConverter.Warmup?

    public struct Resume: Sendable, Codable, Equatable {
        public var reason: String
        public var targetS: Double
        public var beginMs: Double
        /// From the start of the choice until the converter was ready (reset, takeover or waiting for the setup)
        public var converterMs: Double?
        /// Duration of the setup itself (in the background from opening, as soon as the format was known); only if the
        /// restart had to wait for it
        public var setupMs: Double?
        /// true: the feeder read and buffered while the converter was being set up (`ConverterPromise`); converterMs then ran
        /// alongside the reserve, not before it
        public var converterParallel: Bool?
        public var seekMs: Double?
        public var reserveMs: Double?
        /// Previous feeder stopped, clock and renderers emptied (since the beginning of the start)
        public var stoppedMs: Double?
        public var flushedMs: Double?
        /// First sound packet of this run at the renderer
        public var firstAudioMs: Double?
        /// The clock really moves (the renderers may hold it back after the rate is set)
        public var clockMs: Double?
        /// After a jump the picture starts first: when the sound ran beside it, and how far off (sound minus picture)
        public var audioJoinedMs: Double?
        /// Waiting for the source between the seek and the start
        public var readWaitMs: Double?
        public var audioDifferenceMs: Double?
    }

    public init(kind: String, targetS: Double) {
        self.kind = kind
        self.targetS = targetS
    }

    /// One line for HUD and log: "seek 1234.5 s: frame 210 ms, smooth 450 ms (2× restarted)"
    public var short: String {
        var t = String(format: "%@ %.1f s: ", kind, targetS)
        if let g = shownMs { t += String(format: "frame %.0f ms", g) } else if let e = firstFrameMs { t += String(format: "frame ready %.0f ms", e) } else { t += "frame …" }
        if method.hasPrefix("smoothing") {
            if let p = pairMs { t += String(format: ", smooth %.0f ms", p) } else { t += ", smooth …" }
        }
        if resumes.count > 1 { t += " (\(resumes.count)× restarted)" }
        return t
    }
}

/// Keeps track of `PlaybackStart` (engine, main thread). Times from `systemUptime`.
final class StartMeter {
    private(set) var current: PlaybackStart?
    private(set) var history: [PlaybackStart] = []
    private var beginning = 0.0
    /// Clock started: system time and clock time at that moment
    private var tick: (uptime: Double, time: Double)?
    private var isCompleted = false
    static let historyMax = 8

    private func ms(_ uptime: Double) -> Double { ((uptime - beginning) * 10000).rounded() / 10 }

    /// Opening or seeking begins a new start
    func begin(_ kind: String, target: Double, now: Double = ProcessInfo.processInfo.systemUptime) {
        store()
        current = PlaybackStart(kind: kind, targetS: (target * 10).rounded() / 10)
        beginning = now
        tick = nil
        isCompleted = false
    }

    /// `seek(to:)`: a new start, unless the current one has not yet displayed its first frame (then the restart belongs
    /// to it, for example the jump to the continue-watching position right after opening)
    func seekRequested(target: Double, now: Double = ProcessInfo.processInfo.systemUptime) {
        if current == nil || isCompleted { begin("seek", target: target, now: now) }
    }

    func ready(now: Double = ProcessInfo.processInfo.systemUptime) {
        current?.readyMs = ms(now)
    }

    /// Restart: belongs to the current start as long as its first frame has not been displayed; otherwise a new one
    func resumes(_ reason: String, target: Double, now: Double = ProcessInfo.processInfo.systemUptime) {
        if current == nil || isCompleted { begin(reason, target: target, now: now) }
        current?.resumes.append(.init(reason: reason, targetS: (target * 10).rounded() / 10, beginMs: ms(now)))
        current?.firstFrameMs = nil; current?.playMs = nil; current?.shownMs = nil
        current?.pairQueuedMs = nil; current?.pairMs = nil; current?.warmup = nil
        tick = nil
    }

    /// Modify the last restart
    private func last(_ f: (inout PlaybackStart.Resume) -> Void) {
        guard var a = current, !a.resumes.isEmpty else { return }
        f(&a.resumes[a.resumes.count - 1])
        current = a
    }

    func converter(_ duration: Double, method: String, setUp: Double? = nil, parallel: Bool = false) {
        last {
            $0.converterMs = (duration * 10000).rounded() / 10
            $0.setupMs = setUp.map { ($0 * 10000).rounded() / 10 }
            $0.converterParallel = parallel ? true : nil
        }
        current?.method = method
    }

    func scrubTo(_ duration: Double) {
        last { $0.seekMs = (duration * 10000).rounded() / 10 }
    }

    func stopped(now: Double = ProcessInfo.processInfo.systemUptime) { let m = ms(now); last { $0.stoppedMs = m } }
    func flushed(now: Double = ProcessInfo.processInfo.systemUptime) { let m = ms(now); last { $0.flushedMs = m } }
    func waited(_ ms: Double) { last { $0.readWaitMs = (ms * 10).rounded() / 10 } }
    func audioJoined(difference: Double, now: Double = ProcessInfo.processInfo.systemUptime) {
        let m = ms(now)
        last { $0.audioJoinedMs = m; $0.audioDifferenceMs = (difference * 10000).rounded() / 10 }
    }
    func firstAudio(_ uptime: Double) { let m = ms(uptime); last { $0.firstAudioMs = m } }

    /// Observed instead of assumed: at `uptime` the clock left `time`. Also corrects a start that already counted as done.
    func clockMoved(uptime: Double, time: Double, firstVisible: (uptime: Double, pts: Double)?) {
        let m = ms(uptime)
        last { $0.clockMs = m }
        tick = (uptime, time)
        if let e = firstVisible { current?.shownMs = ms(max(e.uptime, uptime + max(0, e.pts - time))) }
    }

    func burst(now: Double = ProcessInfo.processInfo.systemUptime) {
        let m = ms(now)
        last { $0.reserveMs = m }
    }

    /// Clock starts (rate from 0 to > 0, or clock set with a rate)
    func clockRunning(time: Double, now: Double = ProcessInfo.processInfo.systemUptime) {
        guard current != nil, tick == nil, time.isFinite else { return }
        tick = (now, time)
        current?.playMs = ms(now)
    }

    func clockStopped() {
        if !isCompleted { tick = nil; current?.playMs = nil }
    }

    /// Recompute the state with the numbers of the feeder (first visible frame) and the converter (startup)
    func update(firstVisible: (uptime: Double, pts: Double)?, warmup: FrameRateConverter.Warmup?,
                       now: Double = ProcessInfo.processInfo.systemUptime) {
        guard var a = current, !isCompleted else { return }
        if let e = firstVisible { a.firstFrameMs = ms(e.uptime) }
        if let warmup { a.warmup = warmup }
        if let t = tick, let e = firstVisible {
            a.shownMs = ms(max(e.uptime, t.uptime + max(0, e.pts - t.time)))
        }
        if let l = warmup, let z = l.firstInterpolatedFrameMs, let p = l.firstInterpolatedFramePTS {
            let queued = l.resetUptime + z / 1000
            a.pairQueuedMs = ms(queued)
            if let t = tick { a.pairMs = ms(max(queued, t.uptime + max(0, p - t.time))) }
        }
        current = a
        // Done when the first frame (and with smoothing the first interpolated frame) is displayed, or after 30 s
        let smooth = a.method.hasPrefix("smoothing") && a.warmup?.firstCallError == nil
        if a.shownMs != nil, !smooth || a.pairMs != nil { isCompleted = true }
        if now - beginning > 30 { isCompleted = true }
    }

    private func store() {
        guard let a = current else { return }
        history.append(a)
        if history.count > Self.historyMax { history.removeFirst(history.count - Self.historyMax) }
        current = nil
    }

    /// Recent starts, the current one last
    var all: [PlaybackStart] { history + (current.map { [$0] } ?? []) }
}

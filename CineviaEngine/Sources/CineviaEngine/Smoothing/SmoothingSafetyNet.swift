import Foundation

/// Smoothing safety net: if the device cannot keep up (output frames reach the renderer after their time),
/// the engine switches smoothing off for the file and keeps playing normally.
///
/// Owner's finding (debug build 8051163, MacBook Pro 120 Hz): smoothing switched itself off again immediately, "92 of
/// 232 frames too late". Until then every late frame since the start counted, including those of the startup (converter
/// fills up, display mode switches, clock starts) and isolated outliers of a long playback. Now:
/// - Startup: after start, seeking, resuming after pause or buffering and a display mode change, the net does not judge
///   for `startupS` seconds.
/// - After that a sliding window of `windowS` seconds counts: it switches off only if in it at least
///   `limitLate` frames and at least `limitShare` of all output frames came too late.
/// - State and reason are in `diagnose` under `smoothing_numbers` (safety net).
///
/// Second finding (debug build 20c9adf): "90 of 90 frames in 2 s too late", the renderer dropped nothing. Therefore:
/// - "too late" only counts frames that reached the renderer more than one frame duration after their PTS (against its
///   clock); the renderer shows slightly late frames on the next tick, they only appear in the diagnostics.
/// - The startup only ends once `startupMinFrames` frames have been output as well (otherwise the converter is not yet
///   delivering).
/// Third finding (36bca63): the measurement at enqueue (PTS against clock) showed the pipeline latency (140 ms), not
/// whether a frame was missing at the display tick; after 7.5 minutes the renderer dropped 28 frames/s. Therefore:
/// - "too late" now means: the renderer dropped the frame (`AVVideoPerformanceMetrics.numberOfDroppedFrames`,
///   the same source as `renderer_verworfen` in the HUD). Without these counters the net does not judge.
/// - The measurement at enqueue is listed separately as pipeline latency in the diagnostics.
/// - The net switches off again; `SMOOTHING_NETWORK=report` (app environment) only reports.
///
/// Automatic mode (task Engine 18): "switch off" now means **rest**, without restart and without dropouts. The converter
/// outputs each source frame at its own time (original rate, the display follows with a matching cadence), the
/// processor rests. If the device is then calm for `calmS` seconds (no foreign load, thermals at most fair), smoothing
/// starts again (new startup). Frames dropped by the renderer do not count while resting: the processor is not running
/// then, they say nothing about it (finding 206b016: the resting path dropped frames itself, `ruhig_s` stayed at 0 for
/// 8 minutes, the restart never came). After `maxFallbacks` fallbacks in one playback it stays at the original rate
/// (`disabled`).
public struct SmoothingSafetyNet: Sendable {
    public enum ReactionMode: String, Sendable, Codable { case report, disable }
    public static let defaultMode: ReactionMode = ProcessInfo.processInfo.environment["SMOOTHING_NETWORK"] == "report" ? .report : .disable
    public static let startupS = 3.0
    public static let startupMinFrames = 60
    public static let windowS = 6.0
    public static let limitLate = 90
    public static let limitShare = 0.25
    /// Resting: calm for this long, then restart; what counts as not calm; from which fallback on it is final
    public static let calmS = 120.0
    public static let maxFallbacks = 3
    /// Cadence breaks (Owner's second finding with 68af257 under foreign load: 6 dropped/s, 422-506 skipped pairs
    /// in 15 s, shown 36-47 of 60/s, highest dropped share 0.187, the 25 % verdict never triggered): in a window
    /// of `cadenceWindowS` seconds at least `cadenceShare` of the output frames dropped or without an interpolated frame
    /// (latency limit), and at least `cadenceMinFrames`. Calm runs had 0 and 0 (10 minutes, finding 1), the spike
    /// at 853 s 93 dropped in 6 s (25 %), foreign load 10 % dropped plus 30-50 % without an interpolated frame.
    ///
    /// Window 10 s instead of 3 s (finding 206b016 on the Mac, highQuality at 67-74 % of the budget): a short burst of
    /// 12 % in 3 s (22 of 176, Spotlight after the restart; then 19 of 164 shortly after a playback restart) broke
    /// smoothing off, while the same title ran 14 minutes with 68af257. Over 10 s that is 3-4 %; sustained foreign load
    /// with 30-50 % defective frames reaches 10 % of the window after 2-3 s. The window is the hysteresis.
    ///
    /// Cause required (finding 671e162 on the Mac, calm device, foreign load 9-16 %): "60 of 599 frames in 10 s" (10.0
    /// %)
    /// were frames dropped by the renderer alone; in the same section 0 frames without an interpolated frame, processor
    /// at
    /// most 58 ms, smallest lead 333 ms. The pipeline was on time, resting does not help against such dropping (it goes
    /// through the same renderer; 206b016 dropped while resting itself). Therefore dropped frames only count if in the
    /// window smoothing also shows distress: at least `cadenceCauseFrames` frames without an interpolated frame (latency
    /// limit; a single catch-up phase has 2-5), as many enqueued more than one frame duration too late, or foreign
    /// load/thermals (`loadCause`). Without a cause only the renderer window judges
    /// (`limitShare` 25 % in `windowS`), the dropped frames are listed in `cadenceWithoutCause`. All findings with real
    /// distress had a cause: spike 68af257 (12 pairs, about 30 frames in 10 s), foreign load (422-506 in 15 s, system
    /// 100 %).
    public static let cadenceWindowS = 10.0
    public static let cadenceShare = 0.10
    public static let cadenceMinFrames = 30
    public static let cadenceCauseFrames = 10

    /// For diagnostics and HUD
    public struct Status: Sendable, Codable, Equatable {
        /// `ReactionMode`: "report" or "disable" (default; SMOOTHING_NETWORK=report)
        public var mode = SmoothingSafetyNet.defaultMode.rawValue
        /// "startup", "observed", "would_disable" (only reported), "idle" (original rate, restart after `calmS`),
        /// "disabled" (original rate until the end of playback)
        public var verdict = "startup"
        /// How often the net would have switched off (mode report)
        public var messages = 0
        /// Dropped by the renderer (since its start) and whether it provides counters
        public var rendererDropped: Int?
        public var rendererCounter = false
        /// Pipeline latency at enqueue since the feeder's last start: frames enqueued after their PTS, of those more
        /// than
        /// one frame duration, mean and largest delay, mean and smallest lead of the frames enqueued on time (ms).
        /// No verdict from this: the renderer shows slightly late frames on the next tick.
        public var lateTotal = 0
        public var lateSignificant = 0
        public var delayMsMean = 0.0
        public var delayMsMax = 0.0
        public var leadMsMean: Double?
        public var leadMsMin: Double?
        /// Why the last startup began (start, restart, display_mode, power_saving ...)
        public var startupReason = "start"
        /// Remaining startup duration in seconds (0 outside of it)
        public var startupRemainingS = 0.0
        /// In the sliding window (after the startup): too late and output
        public var windowsLate = 0
        public var windowsOutput = 0
        /// Late frames during startups (not scored)
        public var lateDuringStartup = 0
        /// Highest share of late frames in a full window so far (0...1)
        public var highestShare = 0.0
        /// Reason for switching off
        public var reason: String?
        public var limitLate = SmoothingSafetyNet.limitLate
        public var limitShare = SmoothingSafetyNet.limitShare
        public var startupS = SmoothingSafetyNet.startupS
        public var windowS = SmoothingSafetyNet.windowS
        /// Fallbacks to the original rate and restarts in this playback
        public var fallbacks = 0
        public var restarts = 0
        /// Mode switches without restart (switch)
        public var change = 0
        /// Cadence in the window `cadenceWindowS`: dropped plus without interpolated frame, against output; highest
        /// share so far
        public var cadenceDefect = 0
        public var cadenceOutput = 0
        public var cadenceHighestShare = 0.0
        /// In the window: of those dropped and without interpolated frame; whether there was a cause (otherwise dropped
        /// do not count)
        public var cadenceDropped = 0
        public var cadenceWithoutInterpolatedFrame = 0
        public var cadenceCause: String?
        /// How often dropped frames without a cause would have reached the limit (formerly a fallback), and the
        /// highest share of dropped frames without a cause
        public var cadenceWithoutCause = 0
        public var cadenceWithoutCauseHighestShare = 0.0
        /// Device load (system, app, foreign load, thermals) and the cause, if it is one
        public var last: SmoothingLoad?
        public var loadCause: String?
        /// While resting: calm since when (seconds) and how long until the restart
        public var calmS: Double?
        public var restartInS: Double?
        public var calmRequiredS = SmoothingSafetyNet.calmS
        /// Reason for the last fallback (kept after the restart)
        public var lastFallback: String?
    }

    public private(set) var snapshot = Status()
    /// Report or switch off (default from `SMOOTHING_NETWORK`)
    public var mode: ReactionMode = SmoothingSafetyNet.defaultMode { didSet { snapshot.mode = mode.rawValue } }
    private var startupUntil = 0.0
    /// Counter state at the end of the last startup, or samples (time, too late, output) after it
    private var samples: [(t: Double, late: Int, emitted: Int)] = []
    private var startupBase: (late: Int, emitted: Int)?
    /// Output frames at the first check during startup (the startup ends only `startupMinFrames` later)
    private var startupStartOutput: Int?
    /// Resting: calm since when, samples of the dropped frames in the window
    private var calmSince = 0.0
    private var cadenceSamples: [(t: Double, v: Int, u: Int, s: Int, a: Int)] = []
    private var uncausedAboveLimit = false

    public init() {}

    /// Feeder counters since its start
    public struct MeasurementRun: Sendable {
        public var emitted = 0
        public var lateTotal = 0
        public var lateSignificant = 0
        public var lateMsSum = 0.0
        public var lateMsMax = 0.0
        public var leadMsSum = 0.0
        public var leadMsMin: Double?
        /// Dropped by the renderer (cumulative), nil without counters
        public var discarded: Int?
        /// Output frames without interpolated frame due to the latency limit (cumulative, the converter's
        /// `skippedFrames`)
        public var skipped: Int?
        public init(emitted: Int = 0, lateTotal: Int = 0, lateSignificant: Int = 0, lateMsSum: Double = 0, lateMsMax: Double = 0,
                    leadMsSum: Double = 0, leadMsMin: Double? = nil, discarded: Int? = nil, skipped: Int? = nil) {
            self.discarded = discarded
            self.skipped = skipped
            self.emitted = emitted; self.lateTotal = lateTotal; self.lateSignificant = lateSignificant
            self.lateMsSum = lateMsSum; self.lateMsMax = lateMsMax
            self.leadMsSum = leadMsSum; self.leadMsMin = leadMsMin
        }
    }

    /// Checks with all numbers: "too late" are the frames dropped by the renderer, against those submitted. The numbers
    /// at enqueue only go into the diagnostics (pipeline latency). Without renderer counters, no verdict.
    public mutating func check(_ m: MeasurementRun, now: Double) -> Bool {
        snapshot.rendererDropped = m.discarded
        snapshot.rendererCounter = m.discarded != nil
        snapshot.lateTotal = m.lateTotal
        snapshot.lateSignificant = m.lateSignificant
        snapshot.delayMsMean = m.lateTotal > 0 ? (m.lateMsSum / Double(m.lateTotal) * 10).rounded() / 10 : 0
        snapshot.delayMsMax = (m.lateMsMax * 10).rounded() / 10
        let onTime = m.emitted - m.lateTotal
        snapshot.leadMsMean = onTime > 0 ? (m.leadMsSum / Double(onTime) * 10).rounded() / 10 : nil
        snapshot.leadMsMin = m.leadMsMin.map { ($0 * 10).rounded() / 10 }
        guard let v = m.discarded else { return false }
        if check(late: v, emitted: m.emitted, now: now) { return true }
        return checkCadence(discarded: v, withoutInterpolatedFrame: m.skipped ?? 0, lateEnqueued: m.lateSignificant,
                            emitted: m.emitted, now: now)
    }

    /// Cadence after the startup: window of `cadenceWindowS` seconds over dropped frames and frames output without an
    /// interpolated frame (both cumulative). Dropped frames only count with a cause (see `cadenceCauseFrames`). true:
    /// fallback (or in mode melden only reported, then false).
    mutating func checkCadence(discarded: Int, withoutInterpolatedFrame: Int, lateEnqueued: Int = 0, emitted: Int, now: Double) -> Bool {
        guard snapshot.verdict == "observed" || snapshot.verdict == "would_disable" else { cadenceSamples = []; return false }
        if let l = cadenceSamples.last, discarded < l.v || withoutInterpolatedFrame < l.u || lateEnqueued < l.s || emitted < l.a {
            cadenceSamples = []
        }
        cadenceSamples.append((now, discarded, withoutInterpolatedFrame, lateEnqueued, emitted))
        while cadenceSamples.count > 2, now - cadenceSamples[1].t >= Self.cadenceWindowS { cadenceSamples.removeFirst() }
        guard let first = cadenceSamples.first, now - first.t >= Self.cadenceWindowS * 0.9 else { return false }
        let v = discarded - first.v, u = withoutInterpolatedFrame - first.u, sp = lateEnqueued - first.s, a = emitted - first.a
        // Causes: latency limit triggered, frames reached the renderer more than one frame duration late, device loaded
        let causes = [u >= Self.cadenceCauseFrames ? "\(u) without interpolated frame" : nil,
                        sp >= Self.cadenceCauseFrames ? "\(sp) enqueued too late" : nil,
                        snapshot.loadCause].compactMap { $0 }
        let cause: String? = causes.isEmpty ? nil : causes.joined(separator: "; ")
        let d = cause != nil ? v + u : u
        snapshot.cadenceDefect = d; snapshot.cadenceOutput = a
        snapshot.cadenceDropped = v; snapshot.cadenceWithoutInterpolatedFrame = u; snapshot.cadenceCause = cause
        let fraction = a > 0 ? Double(d) / Double(a) : 0
        snapshot.cadenceHighestShare = max(snapshot.cadenceHighestShare, (fraction * 1000).rounded() / 1000)
        if cause == nil {
            let droppedOnly = a > 0 ? Double(v + u) / Double(a) : 0
            snapshot.cadenceWithoutCauseHighestShare = max(snapshot.cadenceWithoutCauseHighestShare, (droppedOnly * 1000).rounded() / 1000)
            // Formerly a fallback; now only counted, once per crossing (the window keeps running so that a cause
            // that comes right after does not wait 10 s for a new window)
            let over = v + u >= Self.cadenceMinFrames && droppedOnly >= Self.cadenceShare
            if over && !uncausedAboveLimit { snapshot.cadenceWithoutCause += 1 }
            uncausedAboveLimit = over
        } else {
            uncausedAboveLimit = false
        }
        guard d >= Self.cadenceMinFrames, fraction >= Self.cadenceShare else { return false }
        let text = String(format: "cadence breaks: %d of %d frames in %.0f s dropped or without interpolated frame (%.0f %%, limit %.0f %%)",
                          d, a, now - first.t, fraction * 100, Self.cadenceShare * 100)
            + (cause.map { "; \($0)" } ?? "")
        cadenceSamples = [(now, discarded, withoutInterpolatedFrame, lateEnqueued, emitted)]
        if mode == .report {
            snapshot.verdict = "would_disable"
            snapshot.messages += 1
            snapshot.reason = text + ", only reported (SMOOTHING_NETWORK=melden)"
            return false
        }
        resting(text, now: now, discarded: nil)
        return true
    }

    /// Device load for diagnostics and reasons (the engine measures about every second)
    public mutating func last(_ l: SmoothingLoad?) {
        snapshot.last = l
        snapshot.loadCause = l?.cause
    }

    /// New startup from `now` (seconds, monotonic). The feeder's counters keep running; scoring starts only after it.
    public mutating func warmup(_ reason: String, now: Double) {
        guard snapshot.verdict != "disabled", snapshot.verdict != "idle" else { return }
        startupUntil = now + Self.startupS
        startupStartOutput = nil
        cadenceSamples = []
        snapshot.startupReason = reason
        snapshot.verdict = "startup"
        samples = []
        startupBase = nil
    }

    /// Reset for a new file or a new smoothing mode
    public mutating func new() {
        self = SmoothingSafetyNet()
    }

    /// Checks the feeder's counters (since its start). true: switch smoothing off (once; then "abgeschaltet").
    public mutating func check(late: Int, emitted: Int, now: Double) -> Bool {
        guard snapshot.verdict != "disabled", snapshot.verdict != "idle" else { return false }
        if snapshot.verdict == "startup", startupStartOutput == nil || emitted < (startupStartOutput ?? 0) {
            startupStartOutput = emitted
        }
        let littleOutput = snapshot.verdict == "startup" && emitted - (startupStartOutput ?? emitted) < Self.startupMinFrames
        if now < startupUntil || littleOutput {
            snapshot.startupRemainingS = startupUntil - now
            // Baseline: what was late up to here does not count
            if let b = startupBase { snapshot.lateDuringStartup += max(0, late - b.late) }
            startupBase = (late, emitted)
            return false
        }
        if snapshot.verdict == "startup" {
            if let b = startupBase { snapshot.lateDuringStartup += max(0, late - b.late) }
            snapshot.verdict = "observed"
            snapshot.startupRemainingS = 0
            samples = [(now, late, emitted)]
            startupBase = nil
            return false
        }
        // Counters smaller than last time: new feeder without startup (should not happen), restart the window
        if let l = samples.last, late < l.late || emitted < l.emitted { samples = [] }
        samples.append((now, late, emitted))
        // Window: oldest sample that is at most `windowS` ago
        while samples.count > 2, now - samples[1].t >= Self.windowS { samples.removeFirst() }
        guard let first = samples.first else { return false }
        let s = max(0, late - first.late), a = max(0, emitted - first.emitted)
        snapshot.windowsLate = s
        snapshot.windowsOutput = a
        let fraction = a > 0 ? Double(s) / Double(a) : 0
        if now - first.t >= Self.windowS * 0.5 { snapshot.highestShare = max(snapshot.highestShare, fraction) }
        guard s >= Self.limitLate, fraction >= Self.limitShare else {
            if snapshot.verdict == "would_disable" { snapshot.verdict = "observed" }
            return false
        }
        let text = "device cannot keep up: renderer dropped \(s) of \(a) frames in \(Int((now - first.t).rounded())) s"
            + " (pipeline latency at enqueue mean \(snapshot.delayMsMean) ms, max \(snapshot.delayMsMax) ms;"
            + " after \(snapshot.startupReason), startup \(Int(Self.startupS)) s not scored)"
            + (snapshot.loadCause.map { "; \($0)" } ?? "")
        if mode == .report {
            // report only: count once per window, start a new window
            snapshot.verdict = "would_disable"
            snapshot.messages += 1
            snapshot.reason = text + ", only reported (SMOOTHING_NETWORK=melden)"
            samples = [(now, late, emitted)]
            return false
        }
        resting(text, now: now, discarded: late)
        return true
    }

    /// Fallback to the original rate (converter rests). From `maxFallbacks` on, final for this playback.
    public mutating func resting(_ text: String, now: Double, discarded: Int?) {
        snapshot.fallbacks += 1
        snapshot.lastFallback = text
        calmSince = now
        snapshot.calmS = 0
        if snapshot.fallbacks >= Self.maxFallbacks {
            snapshot.verdict = "disabled"
            snapshot.restartInS = nil
            snapshot.reason = text + ", original rate until the end (fallback \(snapshot.fallbacks))"
        } else {
            snapshot.verdict = "idle"
            snapshot.restartInS = Self.calmS
            snapshot.reason = text + ", original rate; new attempt after \(Int(Self.calmS / 60)) minutes calm"
        }
    }

    /// While resting: true if the device was calm for `calmS` seconds (restart; the net begins a startup).
    /// Calm means: no foreign load, thermals at most fair, no Low Power Mode (`SmoothingLoad.quiet`). Without
    /// a load measurement only time counts. Dropped frames are only recorded, not counted (see above).
    public mutating func checkIdle(discarded: Int?, now: Double) -> Bool {
        guard snapshot.verdict == "idle" else { return false }
        snapshot.rendererDropped = discarded
        // Restart only once the device is calm: otherwise it tips over again right away (second finding: foreign load
        // for
        // minutes). The cause of the fallback is then gone; startup and window check the cadence again afterwards.
        if let l = snapshot.last, !l.quiet { calmSince = now }
        let quiet = now - calmSince
        snapshot.calmS = (quiet * 10).rounded() / 10
        snapshot.restartInS = max(0, ((Self.calmS - quiet) * 10).rounded() / 10)
        guard quiet >= Self.calmS else { return false }
        snapshot.restarts += 1
        snapshot.verdict = "observed"
        snapshot.reason = nil
        snapshot.calmS = nil
        snapshot.restartInS = nil
        warmup("restart", now: now)
        return true
    }

    /// Mode switch done (switch, e.g. highQuality -> lowLatency after a spike): from resting into a new
    /// startup, the number of fallbacks is kept
    public mutating func afterSwitch(_ reason: String, now: Double) {
        guard snapshot.verdict != "disabled" else { return }
        snapshot.change += 1
        snapshot.verdict = "observed"
        snapshot.reason = nil; snapshot.calmS = nil; snapshot.restartInS = nil
        warmup(reason, now: now)
    }

    /// Processor fails: also switched off, reason from outside
    public mutating func disabled(_ reason: String) {
        snapshot.verdict = "disabled"
        snapshot.reason = reason
    }
}

import CineviaEngine
import CineviaControl
import Foundation

/// Sleep timer: pauses playback after a time, at the end of the current chapter or at the end of the title
/// (then without the next file in the queue). With minutes, the audio fades down over the last 10 s and is afterwards
/// set back to the old value. Control: get_sleep_timer/set_sleep_timer, elements sleep_timer:*.
@Observable @MainActor
final class SleepTimer {
    enum Kind: String { case minutes, chapterEnd, titleEnd }

    private(set) var kind: Kind?
    /// Point in time for `minutes`
    private(set) var end: Date?
    /// Position at which playback pauses (chapter end)
    private(set) var endPosition: Double?
    /// Last triggered (for display and log)
    private(set) var triggered: Date?
    @ObservationIgnored private var tick: Task<Void, Never>?
    @ObservationIgnored private var volumeBefore: Float?
    static let hide = 10.0
    static let minuteChoices = [15, 30, 45, 60, 90]

    var active: Bool { kind != nil }

    func start(minutes: Int, engine: PlaybackEngine) {
        off(engine: engine)
        kind = .minutes
        end = Date().addingTimeInterval(Double(minutes) * 60)
        startTicking(engine)
    }

    func startUntilChapterEnd(engine: PlaybackEngine) throws {
        let t = engine.currentTime
        guard let i = engine.chapters.lastIndex(where: { $0.start.seconds <= t + 0.01 }) else {
            throw ControlError("no_chapters", "This file has no chapters; use minutes or title_end.", status: 409)
        }
        let c = engine.chapters[i]
        let next = i + 1 < engine.chapters.count ? engine.chapters[i + 1].start.seconds : nil
        off(engine: engine)
        kind = .chapterEnd
        endPosition = c.end?.seconds ?? next ?? engine.duration
        startTicking(engine)
    }

    func startUntilTitleEnd(engine: PlaybackEngine) {
        off(engine: engine)
        kind = .titleEnd
        endPosition = engine.duration > 0 ? engine.duration : nil
        startTicking(engine)
    }

    func off(engine: PlaybackEngine) {
        tick?.cancel()
        tick = nil
        if let v = volumeBefore { engine.volume = v }
        volumeBefore = nil
        kind = nil
        end = nil
        endPosition = nil
    }

    /// Seconds until pausing
    func rest(engine: PlaybackEngine) -> Double? {
        switch kind {
        case .minutes?: end.map { max(0, $0.timeIntervalSinceNow) }
        case .chapterEnd?, .titleEnd?:
            endPosition.map { max(0, ($0 - engine.currentTime) / Double(max(engine.playbackRate, 0.01))) }
        case nil: nil
        }
    }

    func snapshot(engine: PlaybackEngine) -> SleepTimerState {
        guard let kind else { return SleepTimerState(active: false) }
        return SleepTimerState(active: true, kind: kind.rawValue, remainingS: rest(engine: engine).map { ($0 * 10).rounded() / 10 },
                              ends: end.map { $0.formatted(.iso8601) })
    }

    private func startTicking(_ engine: PlaybackEngine) {
        tick = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, !Task.isCancelled else { return }
                self.check(engine)
            }
        }
    }

    private func check(_ engine: PlaybackEngine) {
        guard let kind, let r = rest(engine: engine) else { return }
        if kind == .minutes, r <= Self.hide, engine.state == .playing {
            if volumeBefore == nil { volumeBefore = engine.volume }
            engine.volume = (volumeBefore ?? 1) * Float(max(0, r / Self.hide))
        }
        // Title end: the end itself stops the engine; triggered here only means "no next file"
        let done = kind == .titleEnd ? engine.state == .ended : r <= 0.15
        guard done else { return }
        LaunchArguments.log("SLEEP_TIMER \(kind.rawValue) at \(TimeFormat.text(engine.currentTime))")
        engine.pause()
        triggered = Date()
        off(engine: engine)
    }
}

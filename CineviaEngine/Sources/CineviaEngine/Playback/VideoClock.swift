import CoreMedia
import Foundation

/// Clock of the picture. Normally it follows the synchronizer, whose clock is that of the sound as it is heard. The audio
/// output takes about 350 ms to start (Apple TV, HDMI), so after a jump the picture runs on the host clock at once and
/// follows the sound again as soon as that runs beside it.
final class VideoClock: @unchecked Sendable {
    let timebase: CMTimebase
    private let lock = NSLock()
    private var _isFree = false

    init() {
        var tb: CMTimebase?
        CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &tb)
        timebase = tb!
    }

    /// Runs on its own instead of following the sound
    var isFree: Bool { lock.withLock { _isFree } }
    var time: CMTime { CMTimebaseGetTime(timebase) }

    /// Same time as `master` from now on, whatever that does (rate, pause, jumps)
    func follow(_ master: CMTimebase) {
        lock.withLock {
            CMTimebaseSetSourceTimebase(timebase, master)
            let t = CMTimebaseGetTime(master)
            CMTimebaseSetRateAndAnchorTime(timebase, rate: 1, anchorTime: t, immediateSourceTime: t)
            _isFree = false
        }
    }

    /// Free from the sound: from `time` with `rate` (0 holds) on the host clock
    func run(from time: CMTime, rate: Double) {
        lock.withLock {
            let host = CMClockGetHostTimeClock()
            if !_isFree { CMTimebaseSetSourceClock(timebase, host) }
            CMTimebaseSetRateAndAnchorTime(timebase, rate: rate, anchorTime: time, immediateSourceTime: CMClockGetTime(host))
            _isFree = true
        }
    }

    /// Change the speed without a step (only while free)
    func setRate(_ rate: Double) { lock.withLock { if _isFree { CMTimebaseSetRate(timebase, rate: rate) } } }

    /// What to do about `difference` (sound minus picture, seconds) before the picture follows the sound again
    enum Approach: Equatable { case follow, speed(Double) }

    /// Up to 12 ms nobody sees the step; up to 0.4 s the picture catches up or waits a little over a few seconds.
    static func approach(_ difference: Double) -> Approach {
        if abs(difference) <= 0.012 || abs(difference) > 0.4 { return .follow }
        return .speed(1 + max(-0.08, min(0.08, difference)))
    }
}

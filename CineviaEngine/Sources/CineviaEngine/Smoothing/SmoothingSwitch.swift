import CoreMedia
import Foundation

/// Switch between two converters: changes the smoothing mode during playback without a restart (Owner's finding
/// with 68af257: highQuality on the Mac at 84 % of the time budget, one spike was enough to switch off; "on a spike
/// first to lowLatency instead of off").
///
/// Sequence: `prepare(new)` attaches a fully set up converter. From the next keyframe on it additionally receives
/// every compressed frame (its decoder needs a clean start). As soon as it has its first output frame (PTS =
/// threshold), the old one receives nothing more (`finish`), still outputs everything before the threshold, and the
/// switch switches over. What the old one already handed to the renderer, the new one skips (PTS stays ascending).
/// A seek discards the switch together with the feeder; the engine then sets up the new mode directly.
public final class SmoothingSwitch: SecondaryVideoPath, @unchecked Sendable {
    private let lock = NSLock()
    private var _active: FrameRateConverter
    private var incoming: FrameRateConverter?
    private var incomingStarted = false
    private var threshold: CMTime?
    private var lastOutput: CMTime = .invalid
    private var inputEnded = false
    private var _onOutput: (@Sendable () -> Void)?
    /// After switching over (on the feeder's queue): the new converter is now active
    public var onSwitch: (@Sendable (FrameRateConverter) -> Void)?
    /// Frames of the new converter that the old one had already shown (skipped), and of the old one after the threshold
    public private(set) var droppedOnSwitch = 0

    public init(_ w: FrameRateConverter) { _active = w }

    public var active: FrameRateConverter { lock.withLock { _active } }
    /// Is a switch in progress (prepared, not yet switched over)?
    public var isSwitchInProgress: Bool { lock.withLock { incoming != nil } }

    public var onOutput: (@Sendable () -> Void)? {
        get { lock.withLock { _onOutput } }
        set {
            let (a, k) = lock.withLock { () -> (FrameRateConverter, FrameRateConverter?) in _onOutput = newValue; return (_active, incoming) }
            a.onOutput = newValue
            k?.onOutput = newValue
        }
    }

    /// Attaches the new converter (clock set, resting off). One already prepared is replaced.
    public func prepare(_ new: FrameRateConverter) {
        let old = lock.withLock { () -> FrameRateConverter? in
            guard !inputEnded else { return new }
            let a = incoming
            incoming = new; incomingStarted = false; threshold = nil
            return a
        }
        new.onOutput = onOutput
        old?.invalidate()
    }

    /// Abandons the switch (the prepared converter is released)
    public func cancel() {
        let k = lock.withLock { () -> FrameRateConverter? in
            guard threshold == nil else { return nil }
            let k = incoming; incoming = nil; return k
        }
        k?.invalidate()
    }

    public var isReadyForMoreMediaData: Bool {
        checkThreshold()
        let (a, k, started, s) = lock.withLock { (_active, incoming, incomingStarted, threshold) }
        guard let k, started else { return a.isReadyForMoreMediaData }
        if s != nil { return k.isReadyForMoreMediaData }
        return a.isReadyForMoreMediaData && k.isReadyForMoreMediaData
    }

    public var isDrained: Bool {
        let (a, k) = lock.withLock { (_active, incoming) }
        return a.isDrained && (k?.isDrained ?? true)
    }

    public var nextPTS: CMTime? {
        let (a, s) = lock.withLock { (_active, threshold) }
        return s == nil ? a.nextPTS : nil
    }

    public var prerollS: Double { lock.withLock { _active }.prerollS }

    public func submit(_ sb: CMSampleBuffer) {
        let (a, k, s) = lock.withLock { () -> (FrameRateConverter, FrameRateConverter?, CMTime?) in
            if let _ = incoming, !incomingStarted, Self.isKeyFrameSample(sb) { incomingStarted = true }
            return (_active, incomingStarted ? incoming : nil, threshold)
        }
        if s == nil { a.submit(sb) }
        k?.submit(sb)
        checkThreshold()
    }

    public func finish() {
        let (a, k, s, started) = lock.withLock { () -> (FrameRateConverter, FrameRateConverter?, CMTime?, Bool) in
            inputEnded = true
            return (_active, incoming, threshold, incomingStarted)
        }
        if s == nil { a.finish() }
        if let k {
            if started { k.finish() } else { cancel() }
        }
    }

    public func dequeue() -> CMSampleBuffer? {
        checkThreshold()
        while true {
            let (a, k, s) = lock.withLock { (_active, incoming, threshold) }
            guard let s, let k else {
                guard let sb = a.dequeue() else { return nil }
                return output(sb)
            }
            // Switching over: the old one still outputs what lies before the threshold
            if let sb = a.dequeue() {
                if CMTimeCompare(sb.presentationTimeStamp, s) < 0 { return output(sb) }
                lock.withLock { droppedOnSwitch += 1 }
                continue
            }
            guard a.isDrained else { return nil }
            let change = lock.withLock { () -> Bool in
                guard _active === a else { return false }
                _active = k; incoming = nil; threshold = nil
                return true
            }
            if change {
                a.onOutput = nil
                DispatchQueue.global(qos: .utility).async { a.invalidate() }
                onSwitch?(k)
            }
        }
    }

    /// What the renderer already has, not again (the new converter begins at the keyframe, which can lie before the
    /// old one's last frame)
    private func output(_ sb: CMSampleBuffer) -> CMSampleBuffer? {
        let ok = lock.withLock { () -> Bool in
            let t = sb.presentationTimeStamp
            if lastOutput.isValid, CMTimeCompare(t, lastOutput) <= 0 { droppedOnSwitch += 1; return false }
            lastOutput = t
            return true
        }
        return ok ? sb : dequeue()
    }

    /// Once the new converter has its first frame: set the threshold, the old one receives nothing more
    private func checkThreshold() {
        let old = lock.withLock { () -> FrameRateConverter? in
            guard threshold == nil, let k = incoming, incomingStarted, let p = k.nextPTS else { return nil }
            threshold = p
            return inputEnded ? nil : _active
        }
        old?.finish()
    }

    static func isKeyFrameSample(_ sb: CMSampleBuffer) -> Bool {
        guard let a = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]])?.first else { return true }
        if a[kCMSampleAttachmentKey_DoNotDisplay] as? Bool == true { return false }
        return a[kCMSampleAttachmentKey_NotSync] as? Bool != true
    }
}

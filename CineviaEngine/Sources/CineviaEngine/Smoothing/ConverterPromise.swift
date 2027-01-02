import CoreMedia
import Foundation

/// Sets up a converter in the background (on open, as soon as the format is known). The result can be queried without
/// waiting (`result`), so resuming does not have to wait for the setup (task Engine 28, item 2: 1.44 s on the
/// Apple TV for the first 720x576 source, because the processor recompiles its model per size).
final class ConverterPreparation: @unchecked Sendable {
    let mode: Smoothing
    let format: VideoFormat
    let beginning = ProcessInfo.processInfo.systemUptime
    private let lock = NSLock()
    private var _result: Result<FrameRateConverter, Error>?
    private var _duration: Double?
    private var isDismissed = false

    /// The setup blocks its thread, possibly for good (the processor does not answer): therefore on a thread of its own and
    /// not on one of the few that all tasks share
    init(mode: Smoothing, format: VideoFormat, setUp: @escaping @Sendable () throws -> FrameRateConverter) {
        self.mode = mode
        self.format = format
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let r = Result { try setUp() }
            let now = ProcessInfo.processInfo.systemUptime
            let isLate = lock.withLock { _result = r; _duration = now - beginning; return isDismissed }
            if isLate, case .success(let w) = r { w.invalidate() }
        }
    }

    /// nil while the setup is running
    var result: Result<FrameRateConverter, Error>? { lock.withLock { _result } }
    /// Duration of the setup itself (without waiting before it), once done
    var duration: Double? { lock.withLock { _duration } }

    func matches(_ mode: Smoothing, _ vf: VideoFormat) -> Bool {
        self.mode == mode && CMFormatDescriptionEqual(format.formatDescription, otherFormatDescription: vf.formatDescription)
    }

    /// Seconds since the beginning of the setup
    var age: Double { ProcessInfo.processInfo.systemUptime - beginning }

    /// Discard: release the converter, as soon as the setup is through (does not wait)
    func dismiss() {
        let r = lock.withLock { isDismissed = true; return _result }
        guard case .success(let w)? = r else { return }
        DispatchQueue.global(qos: .utility).async { w.invalidate() }
    }
}

/// Secondary video path whose converter is still being set up: the feeder already reads and buffers (network, demuxer,
/// audio), the path only takes frames once `set` plugs in the finished path (switch around the converter). If the
/// setup fails, it stays empty (`failed`); the engine then resumes without smoothing.
public final class ConverterPromise: SecondaryVideoPath, @unchecked Sendable {
    private let lock = NSLock()
    private var target: (any SecondaryVideoPath)?
    private var _failed = false
    private var inputEnded = false
    private var _onOutput: (@Sendable () -> Void)?

    public init() {}

    /// Setup still running (neither plugged in nor failed)
    public var pending: Bool { lock.withLock { target == nil && !_failed } }
    public var failed: Bool { lock.withLock { _failed } }
    public var isAwaitingSetup: Bool { pending }

    /// Plugs in the finished path; the feeder is woken up and pushes the buffered frames
    public func set(_ method: any SecondaryVideoPath) {
        let (o, end) = lock.withLock { () -> ((@Sendable () -> Void)?, Bool) in
            target = method
            return (_onOutput, inputEnded)
        }
        method.onOutput = o
        if end { method.finish() }
        o?()
    }

    public func fail() {
        let o = lock.withLock { () -> (@Sendable () -> Void)? in _failed = true; return _onOutput }
        o?()
    }

    public var onOutput: (@Sendable () -> Void)? {
        get { lock.withLock { _onOutput } }
        set {
            let z = lock.withLock { () -> (any SecondaryVideoPath)? in _onOutput = newValue; return target }
            z?.onOutput = newValue
        }
    }

    private var current: (any SecondaryVideoPath)? { lock.withLock { target } }

    public var isReadyForMoreMediaData: Bool { current?.isReadyForMoreMediaData ?? false }

    public var isDrained: Bool {
        let (z, g) = lock.withLock { (target, _failed) }
        return z?.isDrained ?? g
    }

    public func submit(_ sb: CMSampleBuffer) { current?.submit(sb) }

    public func finish() {
        let z = lock.withLock { () -> (any SecondaryVideoPath)? in inputEnded = true; return target }
        z?.finish()
    }

    public func dequeue() -> CMSampleBuffer? { current?.dequeue() }

    public var nextPTS: CMTime? { current?.nextPTS }

    public var prerollS: Double { current?.prerollS ?? Feeder.converterPrerollS }
}

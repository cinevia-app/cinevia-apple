import CoreMedia
import CoreVideo
import Foundation
import IOSurface
import VideoToolbox

/// Motion smoothing (Spike 7): off, or which configuration of the VideoToolbox frame processor.
/// - `lowLatency`: `VTLowLatencyFrameInterpolationConfiguration` (macOS/iOS/tvOS 26; output 8-bit 4:2:0)
/// - `highQuality`: `VTFrameRateConversionConfiguration` (macOS 15.4 / iOS 26, not tvOS; output RGBA half float)
public enum Smoothing: String, Sendable, CaseIterable, Codable {
    case off, lowLatency, highQuality
}

public enum SmoothingError: Error, CustomStringConvertible {
    case notAvailable(String)
    case configuration(String)
    case decoder(OSStatus)
    case processor(String)
    case sourceFastEnough(Double)
    /// The second path decodes on its own; the RPU would be lost (profile 5 would have wrong colors).
    case dolbyVision(String)

    public var description: String {
        switch self {
        case let .notAvailable(s): "Smoothing not available: \(s)"
        case let .configuration(s): "Smoothing: configuration rejected: \(s)"
        case let .decoder(st): "Smoothing: VTDecompressionSession \(st) (\(DecoderProbe.name(of: st)))"
        case let .processor(s): "Smoothing: frame processor: \(s)"
        case let .sourceFastEnough(fps): String(format: "Smoothing: source already has %.2f fps", fps)
        case let .dolbyVision(s): "Smoothing: not with \(s)"
        }
    }
}

/// Second video path: own VTDecompressionSession -> CVPixelBuffer (color attachments stay) -> frame processor creates
/// interpolated frames on a fixed output grid (e.g. 59.94 fps) -> uncompressed CMSampleBuffers in PTS order
/// for the video renderer. The clock still comes from the synchronizer; the converter only sets the PTS.
///
/// Flow per frame: `submit` (compressed, decode order) -> decoder callback -> sort buffer by PTS ->
/// pair (previous, current) -> grid times in the interval: phase near 0 = pass the source frame through, otherwise
/// interpolated frame -> results per pair in order -> `dequeue` by the feeder when the renderer is ready.
public final class FrameRateConverter: @unchecked Sendable {
    public struct Stats: Sendable, Codable {
        public var mode = ""
        public var outputFormat = ""
        public var decoderFormat = ""
        /// Working size of the processor when smaller than the source (lowLatency on the iPad M1: "1280x720 instead
        /// of 1920x1080"); nil: source size
        public var workingSize: String?
        /// Source size ("3840x2160") and, at working size, how the interpolated frames get back to the source size
        /// ("1280x720 -> 3840x2160, VTPixelTransferSession like the output stage")
        public var source: String?
        public var upscaling: String?
        /// Memory budget by frame size (task Engine 33): output frames in the converter and preroll at the renderer
        public var outputLimit = 0
        public var prerollMs = 0.0
        public var frameMB = 0.0
        /// Time per pair as the probe measures it for the "2160p@…" lines: processor plus downscaling (one frame) plus
        /// upscaling (interpolated frames per call); nil without working size
        public var msPerPairWithScaling: Double?
        /// Frame duration of the output in seconds and the target rate derived from it
        public var targetFrameDuration = 0.0
        public var targetRate: Double { targetFrameDuration > 0 ? 1 / targetFrameDuration : 0 }
        public var submitted = 0
        public var decoded = 0
        public var decoderErrors = 0
        /// Frames without a reference after seeking (RASL behind a CRA, -17694); the display layer silently drops them
        public var referenceMissing = 0
        /// Frames that left the sort buffer too late (PTS smaller than already emitted): dropped
        public var tooLate = 0
        public var passedThrough = 0
        public var interpolatedFrames = 0
        public var emitted = 0
        public var processorCalls = 0
        public var processorErrors = 0
        public var lastError: String?
        /// Format descriptions rebuilt because the remembered one no longer matched the frame (other PAR, aperture, color)
        public var newFormats = 0
        /// Compute time per processor call (one pair, 1-3 interpolated frames), milliseconds
        public var processorMsMean = 0.0
        public var processorMsMax = 0.0
        /// From submitting the compressed frame to the finished interval after it (sort buffer + decoder + processor), ms
        public var latencyMsMean = 0.0
        public var latencyMsMax = 0.0
        public var pendingOutput = 0
        public var pendingPairs = 0
        public var inProgress = 0
        /// Setup (decoder + processor session) in milliseconds
        public var setupDurationMs = 0.0
        public var finished = false
        /// Free pool buffers released (`clearPools`): how often and why the last time (ruhe, leerlauf)
        public var poolsCleared = 0
        public var poolsClearedReason: String?
        /// Decoder pool at the last clearing: "geleert", "not reachable (pool without IOSurface)" (software decoder in the VM:
        /// the session does not name the pool it outputs from), "no pool (status n)" or "other type"
        /// (task Engine 28, item 5); after that the decoder's surfaces before and after clearing and, if none went,
        /// "the decoder holds them" (finding 11, Apple TV: 16 -> 16 surfaces, 47.9 MB; free only means "not in use")
        public var decoderPoolDrain: String?
        /// Cut detection (CutDetector.swift): pairs at which a cut or a hard brightness jump was detected,
        /// pairs in the hysteresis tail, and output frames that repeat the old frame there instead of blending
        public var cutsDetected = 0
        public var brightnessJumps = 0
        public var tail = 0
        public var retried = 0
        /// Frames without a readable signature (format) and time per signature in microseconds
        public var withoutSignature = 0
        public var signatureUsMean = 0.0
        /// Longest signature in microseconds (own queue, not in the decoder callback)
        public var signatureUsMax = 0.0
        /// Presentation time of the last cut and its value (`FrameComparison.value`) with the median before it
        public var lastCutS: Double?
        public var lastCutValue: Double?
        public var lastCutMedian: Double?
        public var cutDetection = true
        /// Latency limit (finding 36bca63: the converter fell back from 140 to 800 ms in 7.5 minutes, the renderer dropped
        /// 28/s): pairs without interpolated frames because the lead over the clock was not enough for a processor call, the
        /// output frames there (old frame repeated on the grid), how often catching up began, and the lead of the
        /// last pair and the smallest one (ms, first interpolated time against the playback clock)
        public var skippedPairs = 0
        public var skippedFrames = 0
        public var catchUpPhases = 0
        public var leadMsLast: Double?
        public var leadMsMin: Double?
        /// Estimate of the processor time per pair (moving), basis of the limit
        public var processorMsEstimate = 0.0
        /// Idle (fallback by the safety net): source frames at their own time, no processor; this many frames
        public var idle = false
        public var idleFrames = 0
        /// A/B comparison in test mode: interpolated frames currently off (`comparisonOff`), switches since creation
        public var comparisonOff = false
        public var comparisonSwitches = 0
        /// Source frames without interpolated frame because of the comparison (not in `idleFrames`: auto mode evaluates their share)
        public var comparisonFrames = 0
        /// History every `profileIntervalS` seconds (at most `profilePoints`): where the latency grows
        public var history: [ProfilePoint] = []
        /// Processor peaks (finding 671e162: a single one of 485 ms): the last `maxPeaks` calls above
        /// `peakMs`, with kind (first after idle/reset, non-sequential, sequential) and state at the time; total count
        public var peaks: [Peak] = []
        public var peaksTotal = 0
        /// Calls with `submissionMode` random (first after reset or idle, gap due to a cut or catching up)
        public var nonContiguous = 0
        /// Startups after a gap without a call (`coldAfterS`: pause, idle, buffering)
        public var coldStartups = 0
        /// Calls above `callLimitS` (finding f657137-2: 6.6 s): abandoned, their pair and the following ones went out as
        /// source frames (emergency mode) until the call came back; the engine then sends the converter into idle
        public var overdueCalls = 0
        public var emergencyPairs = 0
        public var lastOverdueCallMs: Double?
        /// Memory per holder (task Engine 19 (c)), determined when reading the stats
        public var memory = Memory()
        /// Compact output (420v instead of RGhA), see `CompactOutput`
        public var compactActive = false
        public var compactFormat: String?
        public var compactFrames = 0
        public var compactMsMean = 0.0
        public var compactMsMax = 0.0
        public var compactErrors = 0
        public var compactReason: String?
        /// Compact input (decoder 420v, RGhA only before the processor), see `CompactInput`
        public var isInputActive = false
        public var inputFrames = 0
        public var inputReused = 0
        public var inputMsMean = 0.0
        public var inputMsMax = 0.0
        public var inputErrors = 0
        public var inputReason: String?
        /// Startup after the last reset (start, seek; task Engine 20, item 3)
        public var warmup = Warmup()
    }

    /// Startup after `reset()` (or setup): times in ms since the reset. With `startupSource` the converter emits the
    /// first pairs as source frames at their time (as in idle) and warms up the processor on the side with a
    /// call whose result is discarded; only after that does it compute interpolated frames. That way the first frame
    /// does not wait for the first (cold) processor call.
    public struct Warmup: Sendable, Codable, Equatable {
        /// "source" (source frames until the end of prewarming), "immediate" (interpolated frames right away) or "after_gap"
        public var mode = ""
        /// `systemUptime` at the reset (reference for the times below)
        public var resetUptime = 0.0
        /// Hidden frames (from the keyframe to the target), decoded before the first visible one
        public var hidden = 0
        public var firstDecodedMs: Double?
        /// First frame to the feeder (dequeue) and its PTS
        public var firstOutputMs: Double?
        public var firstOutputPTS: Double?
        /// Source frames that went through without interpolated frames during startup
        public var sourceFrames = 0
        /// From here on pairs waited for the end of prewarming (`startupWait`) instead of going out as source frames
        public var waitStartMs: Double?
        /// Startup without reset because the processor is cold (`coldAfterS` without a call: pause, idle, buffering): gap in s
        public var afterGapS: Double?
        /// First processor call after the reset (prewarming or first pair): start, duration
        public var firstCallStartMs: Double?
        public var firstCallMs: Double?
        public var firstCallError: String?
        /// First interpolated frame to the feeder and its PTS
        public var firstInterpolatedFrameMs: Double?
        public var firstInterpolatedFramePTS: Double?
    }

    /// A processor call above `peakMs`
    public struct Peak: Sendable, Codable {
        /// Seconds since setup, PTS of the pair
        public var t = 0.0
        public var pts = 0.0
        public var ms = 0.0
        /// "after_rest", "after_reset", "not_continuous", "continuous"
        public var kind = ""
        public var leadMs: Double?
        public var pendingOutput = 0
        public var memoryMB = 0.0
    }

    /// Who holds the frame buffers? Count and MB (IOSurface size) per holder; a buffer attached in several places
    /// counts once in `uniqueMB`. `remainderMB` = process - base - unique: processor internal, free buffers in the pools
    /// (decoder, target, compact), decoder internal, everything else of the app since setup.
    public struct Memory: Sendable, Codable {
        public struct BufferHolder: Sendable, Codable {
            public var name = ""
            public var count = 0
            public var mb = 0.0
            public var formats = ""
            /// Pools only: of those, free in the pool (alive, nobody holds the buffer) and new allocations since setup
            public var freeSpace = 0
            public var freeMB = 0.0
            public var new = 0
            /// Own pools only (Engine 24, item 3): of those, set volatile (do not count in the footprint)
            public var volatile = 0
            public var volatileMB = 0.0
        }
        public var processMB = 0.0
        /// Process before setting up the converter and growth from the setup (decoder, processor session)
        public var baseMB = 0.0
        public var setupMB = 0.0
        public var holders: [BufferHolder] = []
        public var uniqueCount = 0
        public var uniqueMB = 0.0
        public var remainderMB = 0.0
        /// Pools in flow (`PoolCounter`): distinct IOSurfaces of the last 10 s per pool (decoder, inbound, target,
        /// compact), in use or free; merged with the holders (each surface once) and the remainder without them
        public var pools: [BufferHolder] = []
        public var withPoolsMB = 0.0
        public var remainderWithoutPoolsMB = 0.0
        /// Free buffers volatile (Engine 24, item 3, `SMOOTHING_POOL_VOLATILE`): on, currently volatile in MB, switches
        /// set volatile, made non-volatile again when taken out, of those emptied by the kernel
        public var volatilePoolsOn = false
        public var volatilePoolsMB = 0.0
        public var volatileSet = 0
        public var volatileFixed = 0
        public var volatileEmptied = 0
        /// Process memory per region (ledger and regions by tag, `MemoryRegions`); only in `statsSnapshot`
        public var ranges: MemoryRegions?
    }

    /// A point in the history: numbers of the section since the previous point and state of the queues
    public struct ProfilePoint: Sendable, Codable {
        /// Seconds since setting up the converter
        public var t: Double
        public var pairs = 0
        public var interpolated = 0
        public var skipped = 0
        /// Source frames in idle (original rate, fallback of the safety net)
        public var idle = 0
        public var processorMsMean = 0.0
        public var processorMsMax = 0.0
        public var latencyMsMean = 0.0
        public var signatureUsMean = 0.0
        /// Smallest lead over the clock in the section (ms), negative = behind the clock
        public var leadMsMin: Double?
        public var pendingPairs = 0
        public var pendingOutput = 0
        public var decodesInProgress = 0
        public var sortBuffer = 0
        /// Process memory (phys_footprint) in MB, of that in smoothing frame buffers (unique) and frames at the renderer
        public var memoryMB = 0.0
        public var framesMB = 0.0
        public var rendererFrames = 0
    }

    private struct Frame {
        var buffer: CVPixelBuffer
        /// Version for output (compact output), converted outside the lock (`forOutput`); otherwise `buffer`
        var output: CVPixelBuffer
        var pts: CMTime
        var hidden: Bool
        var submitted: Date
        var signature: FrameSignature?
    }

    private struct Pair {
        var index: Int
        var a: Frame
        var b: Frame?   // nil: end, only pass a through
        var isFirstAfterReset: Bool
    }

    /// A running processor call; CoreVideo/CoreMedia objects only move between the processor callback and lock.
    private struct Job: @unchecked Sendable {
        var paar: Pair
        var targets: [CVPixelBuffer]
        var times: [CMTime]
        var done: [CMSampleBuffer]
    }

    public let mode: Smoothing
    public let format: VideoFormat
    /// Frame duration of the output (grid), e.g. 1001/60000
    public let outputDuration: CMTime
    /// Depth of the sort buffer (B-frames); the decoder delivers in decode order
    public let sortDepth: Int

    /// Called after each new output frame (not on any particular thread).
    /// Playback clock: the engine sets the synchronizer's timebase. If a pair's lead over the clock is not enough
    /// for a processor call, the converter repeats the old frame on the grid until it has caught up.
    public var tick: CMTimebase? {
        get { lock.withLock { _tick } }
        set { lock.withLock { _tick = newValue } }
    }

    public var onOutput: (@Sendable () -> Void)? {
        get { lock.withLock { _onOutput } }
        set { lock.withLock { _onOutput = newValue } }
    }
    private var _onOutput: (@Sendable () -> Void)?

    /// State of the clock, read **outside** `lock` (docs/engine-concurrency.md, W5): the synchronizer's clock
    /// hangs on the audio path; whoever reads it should not hold a lock that the feeder or the
    /// main thread wait for. Under `lock` the last read state applies (`lastClock`).
    struct ClockState: Sendable {
        var running: Bool
        var time: CMTime
    }
    private var lastClock: ClockState?

    /// Tests only (concurrency): replaces reading the clock or converting the output to simulate a hanging
    /// counterpart (`ConcurrencyTests`)
    var readClockForTest: (@Sendable () -> ClockState?)? {
        get { lock.withLock { _readClockForTest } }
        set { lock.withLock { _readClockForTest = newValue } }
    }
    private var _readClockForTest: (@Sendable () -> ClockState?)?
    var outputConversionForTest: (@Sendable (CVPixelBuffer) -> CVPixelBuffer?)? {
        get { lock.withLock { _outputConversionForTest } }
        set { lock.withLock { _outputConversionForTest = newValue } }
    }
    private var _outputConversionForTest: (@Sendable (CVPixelBuffer) -> CVPixelBuffer?)?

    /// Never call under `lock`
    private func readClock() -> ClockState? {
        let (tb, test) = lock.withLock { (_tick, _readClockForTest) }
        if let test { return test() }
        guard let tb else { return nil }
        return ClockState(running: CMTimebaseGetRate(tb) > 0, time: CMTimebaseGetTime(tb))
    }

    /// Never call under `lock`: version of a frame for output (compact output converts on the GPU and waits
    /// for its lock; finding f657137-2 was exactly such a wait under the converter's lock)
    private func forOutput(_ q: CVPixelBuffer) -> CVPixelBuffer {
        let test = lock.withLock { _outputConversionForTest }
        let z = (test.map { $0(q) } ?? isCompact?.convert(q)) ?? q
        if z !== q { poolCounter.observe("compact", z) }
        return z
    }

    /// Running and queued processor calls, also after `invalidate` (there the delayed `endSession` waits
    /// for them without blocking a thread)
    private let calls = CallCounter()
    /// For tests: running processor calls
    var callsInFlight: Int { calls.count }
    /// The teardown after `invalidate` waits at most this long for running calls before it ends the session
    /// (finding f657137-2: one call took 6.6 s)
    static let teardownDeadlineS = 10.0

    /// Finished output frames in the converter. 16 as until 68af257 (14 minutes without a dropped frame): 8 (with 200 ms preroll and
    /// 4 decodes) saved no memory on the Mac (finding 206b016: 1.1 instead of 1.2 GB) and coincided with the first
    /// dropped frames; the buffer absorbs processor peaks. `SMOOTHING_OUTPUT` for comparison.
    static let maxOutput = ProcessInfo.processInfo.environment["SMOOTHING_OUTPUT"].flatMap(Int.init) ?? 16
    static let maxPairsWaiting = 3

    /// Memory for waiting output frames in the converter and at the renderer together (task Engine 33: Apple TV 4 GB,
    /// footprint under 800 MB even with 4K). At 1080p 420v (3.1 MB) 16 frames and 400 ms remain (around 40 frames,
    /// 124 MB); only large frames get tighter: 4K 420v (12.4 MB) 8 frames and 267 ms, 4K x420 (24.9 MB) 6 frames and
    /// 200 ms. `SMOOTHING_FRAME_MB` for comparison.
    static let frameBudgetMB = ProcessInfo.processInfo.environment["SMOOTHING_FRAME_MB"].flatMap(Double.init) ?? 320
    static let minimumOutput = 6
    static let minimumLeadInS = 0.2

    /// Output limit and preroll for frames of this size (MB per frame) at the output rate `rate` (frames/s).
    /// The budget splits about 1 : 2 between output and preroll (like 16 frames to 400 ms at 59.94).
    static func memoryBudget(frameMB: Double, rate: Double, prerollS: Double = Feeder.converterPrerollS,
                               frameBudgetMB: Double = frameBudgetMB) -> (output: Int, prerollS: Double) {
        let full = Double(maxOutput) + prerollS * rate
        guard frameMB > 0, rate > 0, full * frameMB > frameBudgetMB else { return (maxOutput, prerollS) }
        let images = frameBudgetMB / frameMB
        let output = min(maxOutput, max(minimumOutput, Int((images / 3).rounded())))
        let leadIn = min(prerollS, max(minimumLeadInS, (images - Double(output)) / rate))
        return (output, (leadIn * 1000).rounded() / 1000)
    }

    /// Output frames in the converter at most (memory budget by frame size)
    public let outputLimit: Int
    /// Output preroll at the renderer (seconds; the feeder reads it); 0 = no limit
    public let prerollS: Double
    /// Processor calls run one after another: during work the frame processor takes the input frames' attachments
    /// (color info) and puts them back afterwards; a parallel call would see the next frame without color info.
    /// A second call also brought no throughput on the M5 Max (109 instead of 113 frames/s).
    static let maxInFlight = ProcessInfo.processInfo.environment["SMOOTHING_IN_PROGRESS"].flatMap(Int.init) ?? 1
    static let maxDecodesInFlight = 6
    /// There are no more grid times per interval than this (gaps in the material, chapter boundaries)
    static let maxFramesPerInterval = 8
    /// Below this phase the source frame is passed through instead of interpolated
    static let passThroughPhase: Double = 0.05
    static let debug = ProcessInfo.processInfo.environment["SMOOTHING_DEBUG"] != nil
    /// Latency limit on (`SMOOTHING_CATCH_UP=0` turns it off for comparison)
    static let catchUpEnabled = ProcessInfo.processInfo.environment["SMOOTHING_CATCH_UP"] != "0"
    /// From this lead above the limit interpolation resumes (hysteresis, ms): two output frames
    static let catchUpReserveFrames = 2.0
    static let profileIntervalS = 10.0
    static let profilePoints = 90
    /// Cut detection on (default); `SMOOTHING_CUTS=0` computes every pair as before
    static let cutDetectionOn = ProcessInfo.processInfo.environment["SMOOTHING_CUTS"] != "0"
    /// From here a call counts as a peak (two source frames at 24p); this many are remembered
    static let peakMs = 80.0
    /// Startup with source frames (default) or right away with interpolated frames (`SMOOTHING_STARTUP=immediately`, for comparison)
    public static let startupSourceDefault = ProcessInfo.processInfo.environment["SMOOTHING_STARTUP"] != "immediate"
    /// During startup at most this many source frames go out without need: the feeder only starts the clock with 4 visible
    /// frames at the renderer (`Feeder.isPrerolled`). Further pairs wait for the end of prewarming (finding 74f4bb5:
    /// when resuming from 3000 s, 21 source frames went through in the 34 ms of prewarming, first interpolated frame 1648 ms)
    public static let startupMinSourceFrames = 4
    /// ... unless the clock is running and what was emitted reaches less than this far ahead of the clock: then the next
    /// source frame goes out at its time (cold prewarming, 485 ms after idle). `SMOOTHING_STARTUP_PREROLL_MS`, 0 = never wait
    /// After this long without a processor call the processor counts as cold (finding f657137: after a 15 s pause 376 ms on the first
    /// call, which went as sequential, then 5 skipped frames). In flow a call comes every 42 ms; after
    /// such a gap a startup with prewarming begins as after the reset. `SMOOTHING_COLD_S`, 0 = never
    /// A processor call may not take longer than this (finding f657137-2: 6.6 s, clock stopped, stall loop): after that
    /// it counts as abandoned, output continues with source frames (emergency mode). In flow 30 ms, cold after idle 485 ms
    /// (that is the prewarming, for which the limit does not apply). `SMOOTHING_CALL_LIMIT_MS`, 0 = no watchdog
    public static let callLimitS = (ProcessInfo.processInfo.environment["SMOOTHING_CALL_LIMIT_MS"].flatMap(Double.init) ?? 500) / 1000
    public static let coldAfterS = ProcessInfo.processInfo.environment["SMOOTHING_COLD_S"].flatMap(Double.init) ?? 1
    public static let startupPrerollMs = ProcessInfo.processInfo.environment["SMOOTHING_STARTUP_PREROLL_MS"].flatMap(Double.init) ?? 200
    static let maxPeaks = 12

    private let lock = NSLock()
    private let session: VTDecompressionSession
    private var processor: AnyObject?
    private var pool: CVPixelBufferPool?
    private var generation = 0
    private var sortBuffer: [Frame] = []
    private var priorFrame: Frame?
    private var pairs: [Pair] = []
    private var nextPairIndex = 0
    private var nextOutputIndex = 0
    private var results: [Int: [CMSampleBuffer]] = [:]
    private var output: [CMSampleBuffer] = []
    private var decodesInProgress = 0
    private var inProgress = 0
    private var inputEnded = false
    private var lastOutputPTS: CMTime = .invalid
    private var formatCache: [String: CMVideoFormatDescription] = [:]
    /// Color attachments of the first decoded frame (PQ, BT.2020, mastering, CLL) for target buffers without their own
    private var colorAttachments: CFDictionary?
    private var stat = Stats()
    private var cutDetector = CutDetector()
    private var signatureUsSum = 0.0
    private var signatureUsMax = 0.0
    private var signatureN = 0
    /// Playback clock (synchronizer) for the latency limit; nil = no limit
    private var _tick: CMTimebase?
    private var catchUp = CatchUp()
    private var _idle = false
    /// Distance of the last two source frames (duration of the last frame in idle when there is no next frame)
    private var lastSourceDuration = CMTime(value: 1001, timescale: 24000)
    private var processorMsEstimate = 40.0
    private let createdAt = Date()
    private var profileSince = Date()
    private var profileBase = ProfilePoint(t: 0)
    private var profileProcessorMsSum = 0.0, profileProcessorN = 0, profileProcessorMax = 0.0
    private var profileLatencySum = 0.0, profileLatencyN = 0, profileSignatureSum = 0.0, profileSignatureN = 0
    private var profileLeadMin: Double?
    private var history: [ProfilePoint] = []
    /// Signatures of the cut detection, serial in callback order, outside the decoder callback
    private let signatureQueue = DispatchQueue(label: "cinevia.smoothing.signatur", qos: .userInitiated)
    private var processorMsSum = 0.0
    private var latencyMsSum = 0.0
    private var latencyN = 0
    /// Next frame of the last processor call: only if the next pair connects there is the call sequential
    /// (`submissionMode` sequential). Not after idle, a cut (no call) or catching up (finding 671e162: 485 ms on the
    /// first call after 2 minutes of idle, which went as sequential)
    private var lastProcessorB: CMTime = .invalid
    private var afterIdle = false
    /// Startup (see `Warmup`): source frames until prewarming is done; time of the reset
    private var _startupSource = FrameRateConverter.startupSourceDefault
    private var warmupActive = FrameRateConverter.startupSourceDefault
    private var prewarmStarted = false
    /// During startup pairs wait: a check is scheduled (see `startupWait`)
    private var startupAlarmSet = false
    /// Startup after the reset (preroll needs source frames) or after a gap (the output already reaches ahead)
    private var startupAfterReset = true
    /// End of the last processor call (prewarming too): for `coldAfterS`
    private var lastCallEnd: Date?
    /// Pools in flow (finding f657137, remainder 608 MB)
    let poolCounter = PoolCounter()
    /// Free buffers of the own pools volatile (task Engine 24, item 3); input and output fetch via the same one
    let volatile = VolatilePools()
    /// Finding f657137-2: work ran on the caller's thread (feeder when fetching, main thread in the idle setter,
    /// decoder), the processor call with the input conversion (GPU) as well; a slow call thus stopped the
    /// renderer's supply or the main thread. Now: `handle` always on `work`, calls on `processorQueue`.
    private let work = DispatchQueue(label: "cinevia.smoothing.arbeit", qos: .userInteractive)
    /// Idle and power saving: release free pool buffers (task Engine 22). Last access (submit, dequeue), whether a
    /// check is scheduled, whether clearing already happened since the last access, start of idle
    private var lastActivity = Date()
    private var idleScheduled = false
    private var flushedSinceActivity = false
    private var idleSince: Date?
    private var idleCleared = false
    /// After this long without access (pause, end, buffering) or this long in idle the converter releases free pool buffers
    static let idleS = ProcessInfo.processInfo.environment["SMOOTHING_IDLE_S"].flatMap(Double.init) ?? 1.5
    private let processorQueue = DispatchQueue(label: "cinevia.smoothing.prozessor", qos: .userInteractive)
    private var workScheduled = false
    /// The running processor call (watchdog): pair, start, source frames and interpolated times for emergency mode
    private struct Ongoing {
        var index: Int
        var beginning: Date
        var done: [CMSampleBuffer]
        var between: [(CMTime, Double)]
        var a: CVPixelBuffer
        var b: CVPixelBuffer
        var givenUp = false
    }
    private var running: Ongoing?
    /// Tests only (VM without frame processor): instead of VTFrameProcessor; gets the RGhA inputs and the targets
    typealias ProcessorMock = @Sendable (_ a: CVPixelBuffer, _ b: CVPixelBuffer, _ targets: [CVPixelBuffer],
                                             _ done: @escaping @Sendable (Error?) -> Void) -> Void
    private let mock: ProcessorMock?
    private var resetTime = Date()
    /// PTS of the first interpolated frame after the reset (for `Warmup.firstInterpolatedFrameMs` when fetching)
    private var firstInterpolatedPTS: CMTime = .invalid
    /// Working size of the processor (nil: source size); for the running measurement (line of the probe)
    public let workingSize: ResolutionClass?
    /// Width of the source (output frames at working size must have it after the output stage)
    private let sourceWidth: Int
    /// Compact output (nil: RGhA stays) and reason if not
    private let isCompact: CompactOutput?
    private var compactReason: String?
    /// Compact input (nil: the decoder delivers the processor's source format) and reason if not
    private let intake: CompactInput?
    private var inputReason: String?
    private let baseMB: Double
    private var setupMB = 0.0
    /// Handed to the renderer and not yet past (end after the clock): buffer, end, bytes
    /// Handed-out frames for the "renderer" holder, **without** holding on to them (task Engine 22: until then
    /// the list held up to 240 buffers strongly and was only cleaned up when reading the stats; at 1080p 420v up to around
    /// 700 MB in the remainder that nobody needed)
    private struct HandedOut {
        let bufferEntry: BufferEntry
        weak var flaeche: IOSurface?
        let end: CMTime
    }
    private var handedOut: [HandedOut] = []
    /// A frame buffer for counting: key (IOSurface ID, otherwise address), bytes, format
    struct BufferEntry: Hashable {
        let key: UInt64
        let surfaceID: UInt32?
        let bytes: Int
        let format: OSType
        init(_ pb: CVPixelBuffer) {
            if let s = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() {
                surfaceID = IOSurfaceGetID(s); key = UInt64(IOSurfaceGetID(s)) | (1 << 40)
            } else {
                surfaceID = nil; key = UInt64(UInt(bitPattern: Unmanaged.passUnretained(pb).toOpaque()))
            }
            bytes = CompactOutput.bytes(pb)
            format = CVPixelBufferGetPixelFormatType(pb)
        }
    }

    // MARK: - Availability

    /// Does the processor for this mode exist on this device (API present and `isSupported`)?
    public static func available(_ mode: Smoothing) -> Bool {
        if mode != .off, environmentMock != nil { return true }
        switch mode {
        case .off: return true
        case .highQuality:
            #if (os(macOS) || os(iOS)) && !targetEnvironment(simulator)
            if #available(macOS 15.4, iOS 26, *) { return VTFrameRateConversionConfiguration.isSupported }
            #endif
            return false
        case .lowLatency:
            #if !targetEnvironment(simulator)
            if #available(macOS 26, iOS 26, tvOS 26, *) { return VTLowLatencyFrameInterpolationConfiguration.isSupported }
            #endif
            return false
        }
    }

    /// What the device's display can show evenly (finding iPad 9)
    public enum OutputGrid: String, Sendable {
        /// The display also runs 50 Hz or a multiple (TV on the Apple TV, Mac in full screen with 50 Hz mode)
        case freeSpace
        /// The display only knows divisors of 120 Hz (iPhone and iPad, with and without ProMotion): 50 frames/s would
        /// alternately get 2 and 3 ticks there (at 60 Hz every fifth doubled), so 25 -> 60
        case sixty

        /// Grid of this device; for testing `SMOOTHING_RASTER` (`60` or `freeSpace`)
        public static var device: OutputGrid {
            switch ProcessInfo.processInfo.environment["SMOOTHING_RASTER"] {
            case "60", "sixty": return .sixty
            case "50", "free": return .freeSpace
            default: break
            }
            #if os(iOS)
            return .sixty
            #else
            return .freeSpace
            #endif
        }
    }

    /// Output grid for a source rate: 25 -> 50 (on iPhone and iPad 60, `OutputGrid`), everything else below 48 ->
    /// 59.94. Sources from 48 fps stay as they are.
    public static func outputDuration(forSourceRate fps: Double?, raster: OutputGrid = .device) throws -> CMTime {
        let f = fps ?? 24
        if f >= 48 { throw SmoothingError.sourceFastEnough(f) }
        if abs(f - 25) < 0.1 { return CMTime(value: 1, timescale: raster == .sixty ? 60 : 50) }
        return CMTime(value: 1001, timescale: 60000)
    }

    /// Interpolated frames per interval for the processor setup: the most that occur in an interval
    /// (23.976 -> 59.94: 2; 25 -> 50: 1; 25 -> 60: 2 to 3 grid times per interval, so 2). The processor also takes more
    /// or fewer phases per call than set up (tested with 1 and 3 at 2).
    static func interpolatedFramesPerInterval(sourceRate: Double, outputDuration: Double) -> Int {
        guard sourceRate > 0, outputDuration > 0 else { return 1 }
        return max(1, Int(((1 / sourceRate) / outputDuration - 1e-6).rounded(.up)) - 1)
    }

    // MARK: - Setup

    /// Sets up decoder and processor. Takes several seconds the first time per size (model is prepared),
    /// so do not call on the main thread.
    ///
    /// `workingSize` (only `lowLatency`, finding iPad 7): the processor computes in this size class instead of
    /// the source size. The decoder stays at the source size, the input stage downscales the pair for the
    /// processor, the output stage upscales the interpolated frames; the original frames go out unchanged.
    public convenience init(format: VideoFormat, mode: Smoothing, sortDepth: Int = 4, workingSize: ResolutionClass? = nil) throws {
        try self.init(format: format, mode: mode, sortDepth: sortDepth, workingSize: workingSize, mock: Self.environmentMock)
    }

    /// Only for measurements without a frame processor (VM, simulator; task Engine 33: 4K memory with a real decoder and
    /// renderer): `SMOOTHING_MOCK_MS=<ms>` replaces the processor with a mock that takes that long and copies the
    /// second frame of the pair into every target. The rest (decoder, input, output, pools, renderer) is real.
    static let environmentMock: ProcessorMock? = {
        guard let ms = ProcessInfo.processInfo.environment["SMOOTHING_MOCK_MS"].flatMap(Double.init), ms >= 0 else { return nil }
        let q = DispatchQueue(label: "cinevia.smoothing.mock", qos: .userInteractive)
        return { _, b, targets, done in
            q.asyncAfter(deadline: .now() + ms / 1000) {
                for z in targets { copy(b, z) }
                done(nil)
            }
        }
    }()

    /// Copy planes of the same size and format row by row (mock)
    static func copy(_ from: CVPixelBuffer, _ after: CVPixelBuffer) {
        guard CVPixelBufferGetPixelFormatType(from) == CVPixelBufferGetPixelFormatType(after),
              CVPixelBufferGetWidth(from) == CVPixelBufferGetWidth(after), CVPixelBufferGetHeight(from) == CVPixelBufferGetHeight(after) else { return }
        CVPixelBufferLockBaseAddress(from, .readOnly); CVPixelBufferLockBaseAddress(after, [])
        defer { CVPixelBufferUnlockBaseAddress(after, []); CVPixelBufferUnlockBaseAddress(from, .readOnly) }
        let levels = CVPixelBufferIsPlanar(from) ? CVPixelBufferGetPlaneCount(from) : 1
        for e in 0..<levels {
            let planar = CVPixelBufferIsPlanar(from)
            guard let q = planar ? CVPixelBufferGetBaseAddressOfPlane(from, e) : CVPixelBufferGetBaseAddress(from),
                  let z = planar ? CVPixelBufferGetBaseAddressOfPlane(after, e) : CVPixelBufferGetBaseAddress(after) else { continue }
            let qz = planar ? CVPixelBufferGetBytesPerRowOfPlane(from, e) : CVPixelBufferGetBytesPerRow(from)
            let zz = planar ? CVPixelBufferGetBytesPerRowOfPlane(after, e) : CVPixelBufferGetBytesPerRow(after)
            let h = planar ? CVPixelBufferGetHeightOfPlane(from, e) : CVPixelBufferGetHeight(from)
            for y in 0..<h { memcpy(z + y * zz, q + y * qz, min(qz, zz)) }
        }
    }

    /// Processor size for a source `w` x `h` in the class `resolutionClass`: aspect ratio stays, even numbers,
    /// never larger than the source. nil: the source already fits.
    public static func workingDimensions(width w: Int, height h: Int, resolutionClass: ResolutionClass) -> (Int, Int)? {
        let (kw, kh) = resolutionClass.probeSize
        let f = min(Double(kw) / Double(w), Double(kh) / Double(h))
        guard f < 1 else { return nil }
        func roundedEven(_ x: Double) -> Int { max(2, Int((x / 2).rounded()) * 2) }
        return (roundedEven(Double(w) * f), roundedEven(Double(h) * f))
    }

    /// With `mock` (tests) without frame processor: decoder, compact input, pools and output as usual
    init(format: VideoFormat, mode: Smoothing, sortDepth: Int = 4, workingSize: ResolutionClass? = nil,
         mock: ProcessorMock?, raster: OutputGrid = .device) throws {
        let t0 = Date()
        self.mock = mock
        baseMB = Self.memoryMB()
        self.mode = mode
        self.format = format
        self.sortDepth = sortDepth
        if let dv = format.dolbyVision, dv.output != nil { throw SmoothingError.dolbyVision(dv.description) }
        outputDuration = try Self.outputDuration(forSourceRate: format.frameRate, raster: raster)
        let w = Int(format.dimensions.width), h = Int(format.dimensions.height)
        // Working size (pw x ph) of the processor; equal to the source without `workingSize`
        // Both modes (task Engine 33: 2160p in 1080p or 720p); which working size is eligible for which source
        // is decided by auto mode (`ResolutionClass.workingSizes`)
        let mass = workingSize.flatMap { Self.workingDimensions(width: w, height: h, resolutionClass: $0) }
        let (pw, ph) = mass ?? (w, h)
        self.workingSize = mass == nil ? nil : workingSize
        sourceWidth = w
        var sourceAttributes: [String: Any] = [:]
        var targetAttributes: [String: Any] = [:]
        switch mode {
        case .off:
            throw SmoothingError.configuration("mode off")
        case .highQuality where mock != nil:
            let rgha: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_64RGBAHalf,
                                       kCVPixelBufferWidthKey as String: pw, kCVPixelBufferHeightKey as String: ph]
            sourceAttributes = rgha
            targetAttributes = rgha
        case .lowLatency where mock != nil:
            let nv12: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                       kCVPixelBufferWidthKey as String: pw, kCVPixelBufferHeightKey as String: ph]
            sourceAttributes = nv12
            targetAttributes = nv12
        case .highQuality:
            #if (os(macOS) || os(iOS)) && !targetEnvironment(simulator)
            guard #available(macOS 15.4, iOS 26, *) else { throw SmoothingError.notAvailable("needs macOS 15.4 / iOS 26") }
            guard VTFrameRateConversionConfiguration.isSupported else { throw SmoothingError.notAvailable("VTFrameRateConversionConfiguration.isSupported=false") }
            let q: VTFrameRateConversionConfiguration.QualityPrioritization =
                ProcessInfo.processInfo.environment["ENGINE_SMOOTHING_QUALITY"] == "1" ? .quality : .normal
            guard let c = VTFrameRateConversionConfiguration(frameWidth: pw, frameHeight: ph, usePrecomputedFlow: false,
                                                             qualityPrioritization: q, revision: .revision1) else {
                throw SmoothingError.configuration("VTFrameRateConversionConfiguration \(pw)x\(ph)")
            }
            sourceAttributes = c.sourcePixelBufferAttributes
            targetAttributes = c.destinationPixelBufferAttributes
            let p = VTFrameProcessor()
            do { try p.startSession(configuration: c) } catch { throw SmoothingError.processor("startSession: \(error)") }
            processor = p
            #else
            throw SmoothingError.notAvailable("VTFrameRateConversionConfiguration does not exist on tvOS/in the simulator")
            #endif
        case .lowLatency:
            #if !targetEnvironment(simulator)
            guard #available(macOS 26, iOS 26, tvOS 26, *) else { throw SmoothingError.notAvailable("needs macOS/iOS/tvOS 26") }
            guard VTLowLatencyFrameInterpolationConfiguration.isSupported else { throw SmoothingError.notAvailable("VTLowLatencyFrameInterpolationConfiguration.isSupported=false") }
            // Size limit (ask macOS/iOS/tvOS 27; on the M5 Max 1920 points edge, 2 073 600 points = 1080p). Above that the
            // session seemingly starts, every call then fails with -19730 "Processor is not initialized".
            if #available(macOS 27, iOS 27, tvOS 27, *) {
                if let maxPx = VTLowLatencyFrameInterpolationConfiguration.maximumPixelCount(forSpatialScaleFactor: 1), pw * ph > maxPx {
                    throw SmoothingError.notAvailable("lowLatency at most \(maxPx) pixels (\(pw)x\(ph) are \(pw * ph))")
                }
            } else if pw * ph > 2_073_600 {
                throw SmoothingError.notAvailable("lowLatency at most 1080p (\(pw)x\(ph))")
            }
            // Number of interpolated frames per interval (23.976 -> 59.94: 2; 25 -> 50: 1; 25 -> 60: 2)
            let n = Self.interpolatedFramesPerInterval(sourceRate: format.frameRate ?? 24, outputDuration: outputDuration.seconds)
            guard let c = VTLowLatencyFrameInterpolationConfiguration(frameWidth: pw, frameHeight: ph, numberOfInterpolatedFrames: n) else {
                throw SmoothingError.configuration("VTLowLatencyFrameInterpolationConfiguration \(pw)x\(ph) n=\(n)")
            }
            sourceAttributes = c.sourcePixelBufferAttributes
            targetAttributes = c.destinationPixelBufferAttributes
            let p = VTFrameProcessor()
            do { try p.startSession(configuration: c) } catch { throw SmoothingError.processor("startSession: \(error)") }
            processor = p
            #else
            throw SmoothingError.notAvailable("frame processor does not exist in the simulator")
            #endif
        }

        // Decoder outputs directly in the processor's source format (IOSurface, so no copying is needed)
        var decoderAttributes = sourceAttributes
        // Compact input: for SDR with 8 bits the decoder decodes to 420v, RGhA only before the processor call
        let sourceFormat = (sourceAttributes[kCVPixelBufferPixelFormatTypeKey as String] as? NSNumber)?.uint32Value
            ?? (sourceAttributes[kCVPixelBufferPixelFormatTypeKey as String] as? [NSNumber])?.first?.uint32Value
        if mass != nil {
            // Working size: the decoder delivers the source size compactly (420v, for HDR and 10 bits x420, so the
            // originals keep their 10 bits), the input stage downscales (averaging) into the processor's format
            let df = CompactInput.decoderFormat(forValue: format)
            var target = sourceAttributes
            target[kCVPixelBufferWidthKey as String] = pw
            target[kCVPixelBufferHeightKey as String] = ph
            guard sourceFormat != nil, let e = CompactInput(targetAttributes: target, sourceFormat: df, scaling: true) else {
                throw SmoothingError.configuration("input stage for the working size \(pw)x\(ph)")
            }
            intake = e
            e.volatile = volatile
            decoderAttributes[kCVPixelBufferPixelFormatTypeKey as String] = df
            decoderAttributes[kCVPixelBufferWidthKey as String] = w
            decoderAttributes[kCVPixelBufferHeightKey as String] = h
        } else if let qf = sourceFormat, let g = CompactInput.reason(forValue: format, sourceFormat: qf) {
            intake = nil; inputReason = g
        } else if sourceFormat == nil {
            intake = nil; inputReason = "processor source format unknown"
        } else if let e = CompactInput(targetAttributes: sourceAttributes, sourceFormat: CompactInput.decoderFormat(forValue: format)) {
            intake = e
            e.volatile = volatile
            decoderAttributes[kCVPixelBufferPixelFormatTypeKey as String] = e.sourceFormat
        } else {
            intake = nil; inputReason = "VTPixelTransferSession not available"
        }
        decoderAttributes[kCVPixelBufferIOSurfacePropertiesKey as String] = [:] as CFDictionary
        decoderAttributes[kCVPixelBufferMetalCompatibilityKey as String] = true
        var s: VTDecompressionSession?
        let st = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: format.formatDescription,
                                              decoderSpecification: nil, imageBufferAttributes: decoderAttributes as CFDictionary,
                                              outputCallback: nil, decompressionSessionOut: &s)
        guard st == noErr, let s else { throw SmoothingError.decoder(st) }
        session = s

        var targetPool = targetAttributes
        targetPool[kCVPixelBufferIOSurfacePropertiesKey as String] = [:] as CFDictionary
        targetPool[kCVPixelBufferMetalCompatibilityKey as String] = true
        var pool: CVPixelBufferPool?
        // With compact output the RGhA targets go back right after the call: no fixed minimum of 6 buffers
        // (100 MB at 1080p, remainder outside the holders in 405b2b6), the pool grows on demand and releases unused ones
        let targetIsRGhA = ((targetAttributes[kCVPixelBufferPixelFormatTypeKey as String] as? NSNumber)?.uint32Value
            ?? (targetAttributes[kCVPixelBufferPixelFormatTypeKey as String] as? [NSNumber])?.first?.uint32Value) == kCVPixelFormatType_64RGBAHalf
        let compactPossible = targetIsRGhA && CompactOutput.reason(forValue: format, sourceFormat: kCVPixelFormatType_64RGBAHalf) == nil
        let poolAttrs: [String: Any] = compactPossible ? [:] : [kCVPixelBufferPoolMinimumBufferCountKey as String: 6]
        CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttrs as CFDictionary, targetPool as CFDictionary, &pool)
        guard let pool else { throw SmoothingError.configuration("CVPixelBufferPool for the target") }
        self.pool = pool

        stat.mode = mode.rawValue
        stat.targetFrameDuration = outputDuration.seconds
        stat.outputFormat = (targetAttributes[kCVPixelBufferPixelFormatTypeKey as String]).flatMap(Self.formatName) ?? "?"
        stat.workingSize = mass.map { "\($0.0)x\($0.1) instead of \(w)x\(h)" }
        stat.decoderFormat = intake.map { DecoderProbe.fourCC($0.sourceFormat) }
            ?? (sourceAttributes[kCVPixelBufferPixelFormatTypeKey as String]).flatMap(Self.formatName) ?? "?"
        stat.setupDurationMs = Date().timeIntervalSince(t0) * 1000
        stat.warmup.mode = Self.startupSourceDefault ? "source" : "immediate"
        stat.warmup.resetUptime = ProcessInfo.processInfo.systemUptime - Date().timeIntervalSince(t0)
        setupMB = Self.memoryMB() - baseMB
        // Compact output if the processor delivers RGhA and the material is SDR
        let targetFormat = (targetAttributes[kCVPixelBufferPixelFormatTypeKey as String] as? NSNumber)?.uint32Value
            ?? (targetAttributes[kCVPixelBufferPixelFormatTypeKey as String] as? [NSNumber])?.first?.uint32Value
        if let m = mass, targetFormat != nil {
            // Working size: the output stage upscales the interpolated frames to the source size, in the originals' format
            // (420v or x420); mandatory, does not switch itself off
            let af = CompactOutput.targetFormat(forValue: format)
            guard let k = CompactOutput(width: w, height: h, formatDescription: format.formatDescription, targetFormat: af, required: true) else {
                throw SmoothingError.configuration("output stage for the working size \(pw)x\(ph)")
            }
            isCompact = k
            k.volatile = volatile
            stat.upscaling = "\(m.0)x\(m.1) -> \(w)x\(h) (\(DecoderProbe.fourCC(af)), VTPixelTransferSession like the output stage)"
        } else if targetFormat == kCVPixelFormatType_64RGBAHalf {
            if let g = CompactOutput.reason(forValue: format, sourceFormat: kCVPixelFormatType_64RGBAHalf) {
                isCompact = nil; compactReason = g
            } else if let k = CompactOutput(width: w, height: h, formatDescription: format.formatDescription,
                                             targetFormat: CompactOutput.targetFormat(forValue: format)) {
                isCompact = k
                k.volatile = volatile
            } else {
                isCompact = nil; compactReason = "VTPixelTransferSession not available"
            }
        } else {
            isCompact = nil
            compactReason = targetFormat.map { "output already \(DecoderProbe.fourCC($0))" }
        }
        // Memory budget by the format in which the output frames wait (task Engine 33)
        let outputFormat = isCompact.map { _ in CompactOutput.targetFormat(forValue: format) } ?? targetFormat ?? CompactInput.format
        let frameMB = Double(w * h) * Self.bytesPerPixel(outputFormat) / 1_048_576
        let frame = Self.memoryBudget(frameMB: frameMB, rate: 1 / outputDuration.seconds)
        outputLimit = frame.output
        prerollS = Feeder.converterPrerollS > 0 ? frame.prerollS : 0
        stat.outputLimit = outputLimit
        stat.prerollMs = (prerollS * 1000).rounded()
        stat.frameMB = (frameMB * 10).rounded() / 10
        stat.source = "\(w)x\(h)"
    }

    /// Bytes per pixel in memory (420v 1.5; x420 3, 16 bits per value; RGhA 8)
    static func bytesPerPixel(_ f: OSType) -> Double {
        switch f {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange: 1.5
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange: 3
        case kCVPixelFormatType_64RGBAHalf: 8
        default: 4
        }
    }

    private static func formatName(_ v: Any) -> String? {
        if let arr = v as? [NSNumber] { return arr.map { DecoderProbe.fourCC($0.uint32Value) }.joined(separator: ",") }
        if let n = v as? NSNumber { return DecoderProbe.fourCC(n.uint32Value) }
        return nil
    }

    deinit {
        if let a = beginTeardown() { DispatchQueue.global(qos: .utility).async { Self.finishTeardown(a) } }
    }

    /// Releases decoder and processor. After that the converter accepts nothing. Returns immediately.
    ///
    /// The engine calls this on the main thread (close, open, switch). Until Engine 26 it waited there up to 3 s
    /// for running processor calls and then for the decoder (docs/engine-concurrency.md, violation V2): a
    /// hanging call (finding f657137-2: 6.6 s) thus stopped the main thread. Now: here only what never waits
    /// (discard state, clear target pool); decoder, pools of the conversion stages and the processor session are torn down by
    /// `finishTeardown` on a global queue, without holding on to the converter itself.
    ///
    /// The processor session only ends when no call is running anymore (`calls`, at most `teardownDeadlineS`), and then
    /// delayed: VideoToolbox keeps working in its own block after our completion handler (the processor's
    /// mutex); `endSession` or release at that moment crashes in
    /// `-[VTFrameProcessor processWithParameters:completionHandler:]` (FigSimpleMutexLock on NULL, twice at 2160p).
    public func invalidate() {
        guard let a = beginTeardown() else { return }
        DispatchQueue.global(qos: .utility).async { Self.finishTeardown(a) }
    }

    /// What the teardown after `invalidate` needs, without the converter
    private struct Teardown: @unchecked Sendable {
        let session: VTDecompressionSession
        let processor: AnyObject?
        let intake: CompactInput?
        let isCompact: CompactOutput?
        let calls: CallCounter
    }

    /// Synchronous part, waits for nothing: nil if already ended
    private func beginTeardown() -> Teardown? {
        lock.lock()
        if stat.finished { lock.unlock(); return nil }
        generation += 1
        stat.finished = true
        let p = processor
        processor = nil
        // Release right away what the converter holds (finding afd5091-5: when opening the next file the process was
        // still at 684 MB, peak 1072 MB): queues, results, input, target pool. Otherwise only when the object
        // goes, and some stragglers (feeder, switch, renderer tasks) still hold it.
        sortBuffer.removeAll(); priorFrame = nil; pairs.removeAll(); results.removeAll(); output.removeAll()
        handedOut.removeAll(); running = nil
        let target = pool
        lock.unlock()
        intake?.empty()
        if let target { CVPixelBufferPoolFlush(target, []) }
        return Teardown(session: session, processor: p, intake: intake, isCompact: isCompact, calls: calls)
    }

    /// Away from the caller: wait for and close the decoder (waits for its callbacks), clear the pools of the conversion stages
    /// (wait for a running GPU conversion), end the processor session after the last call
    private static func finishTeardown(_ a: Teardown) {
        VTDecompressionSessionWaitForAsynchronousFrames(a.session)
        VTDecompressionSessionInvalidate(a.session)
        a.intake?.clearPool()
        a.isCompact?.clearPool()
        #if !targetEnvironment(simulator)
        if #available(macOS 15.4, iOS 26, tvOS 26, *), let p = a.processor {
            let box = Straggler(p)
            a.calls.whenFree(deadlineS: teardownDeadlineS) {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
                    (box.object as? VTFrameProcessor)?.endSession()
                }
            }
        }
        #endif
    }

    /// Keeps the processor alive until the delayed `endSession`.
    private final class Straggler: @unchecked Sendable {
        let object: AnyObject
        init(_ o: AnyObject) { object = o }
    }

    // MARK: - State

    /// Idle (task Engine 18, fallback without dropouts): no interpolated frames, every source frame at its own PTS
    /// (original rate), no processor call. The path stays the same, nothing is set up anew: the frames before the
    /// switch lie on the grid before the PTS of the next source frame, the sequence stays ascending; the same applies
    /// back (the last source frame stays until the first grid time of the next pair). Also applies across `reset()`.
    public var idle: Bool {
        get { lock.withLock { _idle } }
        set {
            lock.withLock {
                guard newValue != _idle else { return }
                _idle = newValue
                stat.idle = newValue
                idleSince = newValue ? Date() : nil
                idleCleared = false
                if newValue { scheduleIdle() }
                // Start anew after idle: baseline of the cut detection and latency limit are stale
                if !newValue { cutDetector.reset(); catchUp = CatchUp(); afterIdle = true; lastProcessorB = .invalid }
            }
            if !newValue { handle() }
        }
    }

    /// A/B comparison for visual inspection (task Engine 27, item 3, test mode only): like idle (source frames at
    /// their time, no processor call, switching without restart in both directions), but independent of it: power saving,
    /// safety net and fallback set `idle`, never this switch. `targetRate` stays, so the display does not
    /// switch: the Owner sees the same display once with and once without interpolated frames.
    public var comparisonOff: Bool {
        get { lock.withLock { _comparisonOff } }
        set {
            let changed = lock.withLock { () -> Bool in
                guard newValue != _comparisonOff else { return false }
                _comparisonOff = newValue
                stat.comparisonOff = newValue
                stat.comparisonSwitches += 1
                if !newValue, !_idle { cutDetector.reset(); catchUp = CatchUp(); afterIdle = true; lastProcessorB = .invalid }
                return true
            }
            if changed, !newValue { handle() }
        }
    }
    private var _comparisonOff = false
    /// Under lock: is the converter currently computing no interpolated frames (idle or A/B comparison)?
    private var isIdleNow: Bool { _idle || _comparisonOff }

    /// Output rate while the converter computes interpolated frames; nil in idle (then the source rate applies)
    public var targetRate: Double? {
        lock.withLock { _idle || outputDuration.seconds <= 0 ? nil : 1 / outputDuration.seconds }
    }

    /// Processor error in short: code and underlying code (VM: -19740 with -6), otherwise the description
    public static func errorText(_ error: Error) -> String {
        let f = error as NSError
        var t = "\(f.code)"
        if let u = f.userInfo[NSUnderlyingErrorKey] as? NSError { t += " (underlying \(u.domain) \(u.code))" }
        return t + " " + f.domain
    }

    /// Duration of a source frame in idle: distance to the next frame, without a next frame (end, gap) the last one seen
    public static func idleDuration(a: CMTime, b: CMTime?, last: CMTime) -> CMTime {
        guard let b else { return last }
        let d = CMTimeSubtract(b, a)
        return d.seconds > 0 && d.seconds < 1 ? d : last
    }

    /// Rate of the output grid, also in idle (for the display, which does not switch in idle)
    public var gridRate: Double? {
        lock.withLock { outputDuration.seconds <= 0 ? nil : 1 / outputDuration.seconds }
    }

    public var statsSnapshot: Stats {
        // Measure regions outside the lock (walking regions: a few ms), at most once per second
        let ranges = MemoryRegions.measureBuffered()
        // Nobody reads the clock here (W5): the "renderer" holder computes with the state of the last work round
        var st: Stats = lock.withLock {
            var s = stat
            s.pendingOutput = output.count; s.pendingPairs = pairs.count; s.inProgress = inProgress
            s.processorMsMean = stat.processorCalls > 0 ? processorMsSum / Double(stat.processorCalls) : 0
            s.latencyMsMean = latencyN > 0 ? latencyMsSum / Double(latencyN) : 0
            s.signatureUsMean = signatureN > 0 ? signatureUsSum / Double(signatureN) : 0
            s.signatureUsMax = signatureUsMax
            s.processorMsEstimate = (processorMsEstimate * 10).rounded() / 10
            s.history = history
            s.cutDetection = Self.cutDetectionOn
            s.memory = memoryState()
            if let k = isCompact?.state {
                s.compactActive = k.active; s.compactFormat = k.format; s.compactFrames = k.images
                s.compactMsMean = k.msMean; s.compactMsMax = k.msMax; s.compactErrors = k.failure
                s.compactReason = k.reason
            } else {
                s.compactReason = compactReason
            }
            if let e = intake?.state {
                s.isInputActive = e.active; s.inputFrames = e.images; s.inputReused = e.reused
                s.inputMsMean = e.msMean; s.inputMsMax = e.msMax; s.inputErrors = e.failure; s.inputReason = e.reason
            } else {
                s.inputReason = inputReason
            }
            // Like the probe of the "2160p@…" lines: processor plus scaling per call (downscaling and upscaling
            // spread over the calls)
            if workingSize != nil, s.processorCalls > 0 {
                let n = Double(s.processorCalls)
                let sk = s.inputMsMean * Double(s.inputFrames) / n + s.compactMsMean * Double(s.compactFrames) / n
                s.msPerPairWithScaling = ((s.processorMsMean + sk) * 10).rounded() / 10
            }
            return s
        }
        st.memory.ranges = ranges
        return st
    }

    /// Does the converter still accept compressed frames (decoder, pairs and output not full)?
    public var isReadyForMoreMediaData: Bool {
        lock.withLock {
            !inputEnded && output.count < outputLimit && pairs.count < Self.maxPairsWaiting && decodesInProgress < Self.maxDecodesInFlight
        }
    }

    /// All submitted material is through, nothing is waiting anymore
    public var isDrained: Bool {
        lock.withLock { inputEnded && output.isEmpty && pairs.isEmpty && inProgress == 0 && decodesInProgress == 0 && sortBuffer.isEmpty && priorFrame == nil }
    }

    /// For seeking: discard everything, ignore late callbacks. The next pair call counts as a new sequence.
    public func reset() {
        lock.withLock {
            generation += 1
            sortBuffer.removeAll(); priorFrame = nil; pairs.removeAll(); results.removeAll(); output.removeAll()
            intake?.empty()
            nextPairIndex = 0; nextOutputIndex = 0
            decodesInProgress = 0; inProgress = 0
            inputEnded = false
            lastOutputPTS = .invalid
            cutDetector.reset()
            catchUp = CatchUp()
            lastProcessorB = .invalid
            handedOut.removeAll()
            running = nil
            restartStartup()
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
    }

    /// Under lock: startup begins anew (reset, setup)
    private func restartStartup() {
        resetTime = Date()
        warmupActive = _startupSource
        startupAfterReset = true
        prewarmStarted = false
        firstInterpolatedPTS = .invalid
        stat.warmup = Warmup()
        stat.warmup.mode = _startupSource ? "source" : "immediate"
        stat.warmup.resetUptime = ProcessInfo.processInfo.systemUptime
    }

    /// Under lock: startup after a gap without a call (cold processor), without reset: the output before the gap stays,
    /// the next pairs go out as source frames at their time, alongside a call with `.random` prewarms
    private func startupAfterGap(_ s: Double) {
        resetTime = Date()
        warmupActive = true
        startupAfterReset = false
        prewarmStarted = false
        lastProcessorB = .invalid
        stat.coldStartups += 1
        stat.warmup = Warmup()
        stat.warmup.mode = "after_gap"
        stat.warmup.afterGapS = (s * 10).rounded() / 10
        stat.warmup.resetUptime = ProcessInfo.processInfo.systemUptime
        // Measure the first interpolated frame after the gap (`firstInterpolatedFrameMs` from here)
        firstInterpolatedPTS = .invalid
    }

    /// Testable without a processor: is the processor cold after `gapS` seconds without a call?
    public static func isCold(gapS: Double?, limitS: Double = coldAfterS) -> Bool {
        guard limitS > 0, let l = gapS else { return false }
        return l >= limitS
    }

    /// Startup with source frames (see `Warmup`); applies from the next reset
    public var startupSource: Bool {
        get { lock.withLock { _startupSource } }
        set { lock.withLock { _startupSource = newValue } }
    }

    private func msSinceReset(_ d: Date = Date()) -> Double { (d.timeIntervalSince(resetTime) * 10000).rounded() / 10 }

    // MARK: - Input

    /// Compressed frame in decode order. `DoNotDisplay` frames are decoded (references) but not output.
    public func submit(_ sb: CMSampleBuffer) {
        let hidden = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]])?
            .first?[kCMSampleAttachmentKey_DoNotDisplay] as? Bool == true
        let gen = lock.withLock { decodesInProgress += 1; stat.submitted += 1; activity(); return generation }
        let submitted = Date()
        var info = VTDecodeInfoFlags()
        let st = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sb, flags: [._EnableAsynchronousDecompression],
                                                   infoFlagsOut: &info) { [weak self] status, _, image, pts, _ in
            self?.decoded(gen: gen, status: status, image: image, pts: pts, hidden: hidden, submitted: submitted)
        }
        if st != noErr {
            lock.withLock { decodesInProgress = max(0, decodesInProgress - 1); stat.decoderErrors += 1; stat.lastError = "DecodeFrame \(st)" }
        }
    }

    /// End of the material: drain the decoder, emit the sort buffer, pass the last frame through.
    public func finish() {
        VTDecompressionSessionFinishDelayedFrames(session)
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        // Sort in frames whose signature is still in progress first
        signatureQueue.sync {}
        lock.lock()
        inputEnded = true
        while let b = sortBuffer.first {
            sortBuffer.removeFirst()
            next(b)
        }
        if let v = priorFrame {
            pairs.append(Pair(index: nextPairIndex, a: v, b: nil, isFirstAfterReset: false))
            nextPairIndex += 1
            priorFrame = nil
        }
        lock.unlock()
        handle()
    }

    /// Decoder callback. With cut detection every frame moves through its own queue `signatureQueue`: there
    /// the signature is computed (module `FrameFeatures`, around 50 us per 4K frame), the decoder does not wait for it, and the
    /// order of the callbacks is preserved (serial). Until the frame is sorted in, it counts in `decodesInProgress`
    /// (back pressure on `isReadyForMoreMediaData`). Likewise with compact output, even without cut detection: there
    /// the version for output is made (`forOutput`, may wait for the GPU); in the callback itself `reset()` on the
    /// main thread would wait for it via `VTDecompressionSessionWaitForAsynchronousFrames` (docs/engine-concurrency.md).
    private func decoded(gen: Int, status: OSStatus, image: CVImageBuffer?, pts: CMTime, hidden: Bool, submitted: Date) {
        guard Self.cutDetectionOn || isCompact != nil, status == noErr, let image else {
            // Without compact output `forOutput` converts nothing (except in the test)
            let off = status == noErr ? image.map(forOutput) : nil
            insertSorted(gen: gen, status: status, image: image, output: off, pts: pts, hidden: hidden,
                         submitted: submitted, signature: nil, signatureUs: nil)
            return
        }
        let straggler = Straggler(image)
        signatureQueue.async { [weak self] in
            guard let self else { return }
            // After seeking the frame is discarded anyway: do not compute
            guard self.lock.withLock({ gen == self.generation }) else { return }
            let pb = straggler.object as! CVPixelBuffer
            let off = self.forOutput(pb)
            var signature: FrameSignature?
            var us: Double?
            // hidden frames are never shown and need none
            if Self.cutDetectionOn, !hidden {
                let t0 = DispatchTime.now().uptimeNanoseconds
                signature = FrameSignature.off(pb)
                us = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1000
            }
            self.insertSorted(gen: gen, status: status, image: pb, output: off, pts: pts, hidden: hidden,
                              submitted: submitted, signature: signature, signatureUs: us)
        }
    }

    private func insertSorted(gen: Int, status: OSStatus, image: CVImageBuffer?, output off: CVPixelBuffer?, pts: CMTime,
                              hidden: Bool, submitted: Date, signature: FrameSignature?, signatureUs: Double?) {
        lock.lock()
        guard gen == generation else { lock.unlock(); return }
        decodesInProgress = max(0, decodesInProgress - 1)
        guard status == noErr, let image else {
            if status == kVTVideoDecoderReferenceMissingErr {
                stat.referenceMissing += 1
            } else {
                stat.decoderErrors += 1; stat.lastError = "decoder callback \(status) (\(DecoderProbe.name(of: status)))"
            }
            lock.unlock(); return
        }
        stat.decoded += 1
        poolCounter.observe("decoder", image)
        if hidden, stat.warmup.firstDecodedMs == nil { stat.warmup.hidden += 1 }
        if !hidden, stat.warmup.firstDecodedMs == nil { stat.warmup.firstDecodedMs = msSinceReset() }
        if colorAttachments == nil { colorAttachments = CVBufferCopyAttachments(image, .shouldPropagate) }
        if let us = signatureUs {
            signatureUsSum += us
            signatureN += 1
            profileSignatureSum += us; profileSignatureN += 1
            signatureUsMax = max(signatureUsMax, us)
            if signature == nil { stat.withoutSignature += 1 }
        }
        let straggler = Frame(buffer: image, output: off ?? image, pts: pts, hidden: hidden, submitted: submitted, signature: signature)
        let i = sortBuffer.firstIndex { $0.pts > pts } ?? sortBuffer.endIndex
        sortBuffer.insert(straggler, at: i)
        while sortBuffer.count > sortDepth {
            let b = sortBuffer.removeFirst()
            next(b)
        }
        lock.unlock()
        handle()
    }

    /// Under lock: next frame in PTS order; forms a pair with the previous one.
    private func next(_ b: Frame) {
        if let v = priorFrame {
            guard b.pts > v.pts else { stat.tooLate += 1; return }
            if !v.hidden {
                pairs.append(Pair(index: nextPairIndex, a: v, b: b, isFirstAfterReset: nextPairIndex == 0))
                nextPairIndex += 1
            }
        } else if lastOutputPTS.isValid, b.pts <= lastOutputPTS {
            stat.tooLate += 1; return
        }
        priorFrame = b
    }

    // MARK: - Processor

    /// Grid times in the interval [a, b): (time, phase). Phase near 0 means pass the source frame through.
    func gridTimes(a: CMTime, b: CMTime?) -> [(CMTime, Double)] { Self.gridTimes(a: a, b: b, outputDuration: outputDuration) }

    /// What is shown at a grid time
    public enum Step: Equatable, Sendable {
        /// Pass source frame a or b through (phase near 0 or 1, or a at a cut)
        case sourceA, sourceB
        /// Compute an interpolated frame with this phase
        case between(Double)
    }

    /// Plan for an interval: without a cut, source frames at the edges and interpolated frames in between; at a cut
    /// (`retry`) the old frame a at every grid time before b, the new one shows the next interval from b. The times
    /// stay the same (even grid).
    public static func plan(_ times: [(CMTime, Double)], retry: Bool) -> [(CMTime, Step)] {
        times.map { t, p in
            if retry { return (t, .sourceA) }
            if p < passThroughPhase { return (t, .sourceA) }
            if p > 1 - passThroughPhase { return (t, .sourceB) }
            return (t, .between(p))
        }
    }

    /// Grid times in the interval [a, b) for an output frame duration
    /// Without interpolated frames: the nearest source frame per grid time (latency limit)
    public static func planNext(_ times: [(CMTime, Double)]) -> [(CMTime, Step)] {
        times.map { t, p in (t, p < 0.5 ? .sourceA : .sourceB) }
    }

    public static func gridTimes(a: CMTime, b: CMTime?, outputDuration: CMTime) -> [(CMTime, Double)] {
        let d = outputDuration.seconds
        let n0 = Int64((a.seconds / d - 1e-6).rounded(.up))
        guard let b else {
            return [(CMTime(value: n0 * outputDuration.value, timescale: outputDuration.timescale), 0)]
        }
        let len = b.seconds - a.seconds
        var out: [(CMTime, Double)] = []
        var n = n0
        while out.count < Self.maxFramesPerInterval {
            let t = CMTime(value: n * outputDuration.value, timescale: outputDuration.timescale)
            guard t.seconds < b.seconds - 1e-6 else { break }
            out.append((t, len > 0 ? (t.seconds - a.seconds) / len : 0))
            n += 1
        }
        return out
    }

    // MARK: - Clearing pools (task Engine 22)

    /// Under lock: an access (submit, dequeue); schedules the idle check
    private func activity() {
        lastActivity = Date()
        flushedSinceActivity = false
        scheduleIdle()
    }

    /// Under lock: schedule a check after `idleS` (at most one; no permanent timer, the next access schedules anew)
    private func scheduleIdle(afterS: Double = idleS) {
        guard Self.idleS > 0, !idleScheduled, !stat.finished else { return }
        idleScheduled = true
        work.asyncAfter(deadline: .now() + max(0.05, afterS) + 0.05) { [weak self] in self?.checkIdle() }
    }

    /// Without access since `idleS` (pause, end of file, buffering) or this long in idle: release free buffers. Never
    /// in flow: there the pool needs its buffers again right away (allocating a new 1080p surface costs more than
    /// holding it). Finding in the VM (`MemoryRegionsTests`): without clearing, 34 free decoder and 49 free
    /// output buffers (250 MB) stayed around permanently after the flow; the pools release nothing on their own as long as nobody fetches new buffers.
    private func checkIdle() {
        let reason: String? = lock.withLock {
            idleScheduled = false
            guard !stat.finished else { return nil }
            let now = Date()
            let still = now.timeIntervalSince(lastActivity)
            if still >= Self.idleS {
                guard !flushedSinceActivity else { return nil }
                flushedSinceActivity = true
                return "idle"
            }
            if _idle, !idleCleared, let r = idleSince, now.timeIntervalSince(r) >= Self.idleS {
                idleCleared = true
                return "rest"
            }
            // Access since scheduling: schedule again for the end of the period (otherwise the last access would stay
            // without a check if it fell into one already scheduled)
            var rest = Self.idleS - still
            if _idle, !idleCleared, let r = idleSince { rest = min(rest, Self.idleS - now.timeIntervalSince(r)) }
            scheduleIdle(afterS: rest)
            return nil
        }
        if let reason { clearPools(reason: reason) }
    }

    /// Release free buffers of all pools (`CVPixelBufferPoolFlush` excessBuffers): decoder (pool of the VTDecompressionSession),
    /// compact input, target pool, compact output. Buffers in use stay; they come back to the pool later and
    /// are released or reused at the next clearing.
    func clearPools(reason: String) {
        intake?.clearPool()
        isCompact?.clearPool()
        let target: CVPixelBufferPool? = lock.withLock { pool }
        if let target { CVPixelBufferPoolFlush(target, [.excessBuffers]) }
        // Decoder surfaces before and after clearing (finding 11: "geleert", but 16 surfaces 47.9 MB stayed, free 7)
        let before = poolCounter.snapshot().pools.first { $0.name == "decoder" }
        var dp: CFTypeRef?
        let st = VTSessionCopyProperty(session, key: kVTDecompressionPropertyKey_PixelBufferPool, allocator: kCFAllocatorDefault,
                                       valueOut: &dp)
        let decoder: String
        if st == noErr, let dp, CFGetTypeID(dp) == CVPixelBufferPoolGetTypeID() {
            let p = dp as! CVPixelBufferPool
            CVPixelBufferPoolFlush(p, [.excessBuffers])
            // The decoder outputs IOSurfaces (decoderAttribute). A pool without IOSurface properties is not the one
            // it outputs from: in the VM (software decoder, task Engine 28 item 5) the session delivers a side pool
            // whose buffers have no IOSurface; the decoder holds the output surfaces internally until the end of the session.
            let attr = CVPixelBufferPoolGetPixelBufferAttributes(p) as? [String: Any]
            decoder = attr?[kCVPixelBufferIOSurfacePropertiesKey as String] != nil ? "purged" : "not reachable (pool without IOSurface)"
        } else if st == noErr, dp != nil {
            decoder = "other type"
        } else {
            decoder = "no pool (status \(st))"
        }
        // Numbers instead of guessing: if the flush releases nothing, the decoder holds the surfaces itself (reference frames and
        // output; only invalidate releases them). "Free" only means: currently not in use (IOSurfaceIsInUse).
        var text = decoder
        if let before {
            let after = poolCounter.snapshot().pools.first { $0.name == "decoder" }
            let n = after?.count ?? 0, mb = after?.mb ?? 0
            text += String(format: ", surfaces %d -> %d (%.1f -> %.1f MB)", before.count, n, before.mb, mb)
            if decoder == "purged", n >= before.count, before.count > 0 { text += ", the decoder holds them" }
        }
        lock.withLock { stat.poolsCleared += 1; stat.poolsClearedReason = reason; stat.decoderPoolDrain = text }
    }

    /// Trigger work: never on the caller's thread (see `work`), scheduled at most once
    private func handle() {
        let shouldPlan = lock.withLock { () -> Bool in
            guard !workScheduled else { return false }
            workScheduled = true
            return true
        }
        guard shouldPlan else { return }
        work.async { [weak self] in
            guard let self else { return }
            self.lock.withLock { self.workScheduled = false }
            self.processNow()
        }
    }

    /// Under lock: is the call running longer than `callLimitS`? The first time it is abandoned: its pair goes out with
    /// the nearest source frame per grid time (as when catching up), so the output continues in order;
    /// if it comes back later, its result is discarded.
    private func callOverdue() -> Bool {
        guard Self.callLimitS > 0, let l = running else { return false }
        let duration = Date().timeIntervalSince(l.beginning)
        guard duration >= Self.callLimitS else { return false }
        if !l.givenUp {
            running?.givenUp = true
            stat.overdueCalls += 1
            stat.lastOverdueCallMs = (duration * 10000).rounded() / 10
            stat.lastError = String(format: "processor call over %.0f ms: emergency mode with source frames", Self.callLimitS * 1000)
            var all = l.done
            for (t, p) in l.between {
                if let sb = sampleBuffer(p < 0.5 ? l.a : l.b, pts: t, cacheKey: "source") { all.append(sb); stat.skippedFrames += 1 }
            }
            all.sort { CMTimeCompare($0.presentationTimeStamp, $1.presentationTimeStamp) < 0 }
            results[l.index] = all
            emit()
        }
        return true
    }

    private func processNow() {
        while true {
            // Read the clock before the lock (W5); under the lock this state applies for startup, latency limit and lead
            let t = readClock()
            lock.lock()
            lastClock = t
            if warmupActive, !isIdleNow, !pairs.isEmpty {
                if startupPairWaiting() {
                    lock.unlock()
                    setStartupAlarm()
                    return
                }
                startupPair()
                continue
            }
            // Idle needs no processor: it does not wait for a running call (finding f657137-2)
            guard !pairs.isEmpty else { lock.unlock(); return }
            var emergencyMode = false
            if !isIdleNow, inProgress >= Self.maxInFlight {
                guard callOverdue() else { lock.unlock(); return }
                emergencyMode = true
            }
            // Cold processor after a gap (pause, idle, buffering): startup with prewarming instead of a cold call
            if !isIdleNow, !emergencyMode, _startupSource, pairs[0].b != nil, let e = lastCallEnd,
               Self.isCold(gapS: Date().timeIntervalSince(e)) {
                startupAfterGap(Date().timeIntervalSince(e))
                lock.unlock()
                continue
            }
            let paar = pairs.removeFirst()
            let gen = generation
            if isIdleNow {
                // Original rate: source frame a at its time, b comes as a of the next pair
                var done: [CMSampleBuffer] = []
                // Duration = distance to the next source frame, not the grid duration: with 16.7 ms per frame at 41.7 ms distance
                // the renderer showed the frames prematurely one after another and then dropped (finding 206b016: 8.9 dropped/s,
                // measured one change every 2 ticks at 120 Hz instead of every 5)
                let duration = Self.idleDuration(a: paar.a.pts, b: paar.b?.pts, last: lastSourceDuration)
                lastSourceDuration = duration
                if let sb = sampleBuffer(paar.a.output, pts: paar.a.pts, cacheKey: "source", duration: duration) {
                    done.append(sb)
                    if _idle { stat.idleFrames += 1 } else { stat.comparisonFrames += 1 }
                }
                profilePointDue()
                results[paar.index] = done
                emit()
                let cb = _onOutput
                lock.unlock()
                cb?()
                continue
            }
            let times = gridTimes(a: paar.a.pts, b: paar.b?.pts)
            // Cut between a and b: no interpolated frames, the old frame stays until the cut (b.pts), the new one from there;
            // the grid times stay the same (Owner's finding: blended frames at cuts)
            let verdict: CutDetector.Verdict = paar.b == nil ? .interpolate : cutDetector.assess(paar.a.signature, paar.b?.signature)
            if verdict.retry { countCut(verdict, paar) }
            let shouldSkip = emergencyMode || (!verdict.retry && paar.b != nil && latencyLimit(times))
            if emergencyMode { stat.emergencyPairs += 1 } else if shouldSkip { stat.skippedPairs += 1 }
            profilePointDue()
            // When catching up the nearest source frame (like 3:2 without smoothing), at a cut the old one
            let steps = shouldSkip ? Self.planNext(times) : Self.plan(times, retry: verdict.retry)
            let between: [(CMTime, Double)] = steps.compactMap { t, s in if case .between(let p) = s { return (t, p) } else { return nil } }
            var done: [CMSampleBuffer] = []
            for ((t, s), (_, p)) in zip(steps, times) {
                let source: Frame
                switch s {
                case .sourceA: source = paar.a
                case .sourceB: source = paar.b ?? paar.a
                case .between: continue
                }
                guard let sb = sampleBuffer(source.output, pts: t, cacheKey: "source") else { continue }
                done.append(sb)
                if shouldSkip && p >= Self.passThroughPhase {
                    stat.skippedFrames += 1
                } else if verdict.retry && p >= Self.passThroughPhase {
                    stat.retried += 1
                } else {
                    stat.passedThrough += 1
                }
            }
            guard let b = paar.b, !between.isEmpty, let pool else {
                results[paar.index] = done
                emit()
                let cb = _onOutput
                lock.unlock()
                cb?()
                continue
            }
            // Target buffers from the pool, take over color attachments from the source frame (PQ, BT.2020, mastering, CLL)
            var targets: [CVPixelBuffer] = []
            for _ in between {
                guard let pb = volatile.fetch("target", pool) else { break }
                poolCounter.observe("target", pb)
                CVBufferPropagateAttachments(paar.a.buffer, pb)
                if let fa = colorAttachments, CFDictionaryGetCount(CVBufferCopyAttachments(pb, .shouldPropagate)) == 0 {
                    CVBufferSetAttachments(pb, fa, .shouldPropagate)
                }
                targets.append(pb)
            }
            guard targets.count == between.count else {
                stat.processorErrors += 1; stat.lastError = "no target buffer"
                results[paar.index] = done; emit()
                let cb = _onOutput
                lock.unlock()
                cb?()
                continue
            }
            inProgress += 1
            calls.beginning()
            stat.processorCalls += 1
            if stat.warmup.firstCallStartMs == nil { stat.warmup.firstCallStartMs = msSinceReset() }
            let isContinuous = !paar.isFirstAfterReset && lastProcessorB.isValid && CMTimeCompare(paar.a.pts, lastProcessorB) == 0
            let kind = paar.isFirstAfterReset ? "after_reset" : (afterIdle ? "after_rest" : (isContinuous ? "continuous" : "not_continuous"))
            if !isContinuous { stat.nonContiguous += 1 }
            afterIdle = false
            lastProcessorB = b.pts
            let currentLead = lastClock.map { CMTimeSubtract(between[0].0, $0.time).seconds * 1000 }
            running = Ongoing(index: paar.index, beginning: Date(), done: done, between: between, a: paar.a.output, b: b.output)
            lock.unlock()
            // Watchdog: after the limit check whether the call is still running (then emergency mode)
            if Self.callLimitS > 0 {
                work.asyncAfter(deadline: .now() + Self.callLimitS + 0.01) { [weak self] in self?.handle() }
            }

            let t0 = Date()
            let phases = between.map { Float($0.1) }
            let job = Job(paar: paar, targets: targets, times: between.map(\.0), done: done)
            let completion: @Sendable (Error?) -> Void = { [weak self] error in
                guard let self else { return }
                let ms = Date().timeIntervalSince(t0) * 1000
                // Convert compactly before the lock is taken (the RGhA targets go back to the pool afterwards)
                let targets = error == nil ? job.targets.map(self.forOutput) : job.targets
                // PAR and aperture like the original (finding Apple TV 12.11.2026, bars on the left): do not rely on
                // processor and output stage passing the attachments on correctly
                if error == nil { for z in targets { FrameGeometry.transfer(from: job.paar.a.output, on: z) } }
                // Working size: without upscaling the interpolated frames would not match the originals (output stage
                // failed): like a processor error, the pair goes out without interpolated frames
                var error = error
                if error == nil, self.workingSize != nil, targets.contains(where: { CVPixelBufferGetWidth($0) != self.sourceWidth }) {
                    error = SmoothingError.configuration("upscaling failed")
                }
                lock.lock()
                guard gen == generation else { lock.unlock(); return }
                inProgress -= 1
                lastCallEnd = Date()
                let givenUp = running?.index == job.paar.index && running?.givenUp == true
                if running?.index == job.paar.index { running = nil }
                if givenUp {
                    // Its slot went out in emergency mode with source frames: discard the result, record the time
                    processorMsSum += ms
                    stat.processorMsMax = max(stat.processorMsMax, ms)
                    stat.lastOverdueCallMs = (ms * 10).rounded() / 10
                    let cb = _onOutput
                    lock.unlock()
                    cb?()
                    handle()
                    return
                }
                processorMsSum += ms
                stat.processorMsMax = max(stat.processorMsMax, ms)
                if ms >= Self.peakMs {
                    stat.peaksTotal += 1
                    var sp = Peak()
                    sp.t = (Date().timeIntervalSince(createdAt) * 10).rounded() / 10
                    sp.pts = (job.paar.a.pts.seconds * 1000).rounded() / 1000
                    sp.ms = (ms * 10).rounded() / 10
                    sp.kind = kind
                    sp.leadMs = currentLead.flatMap { $0.isFinite ? ($0 * 10).rounded() / 10 : nil }
                    sp.pendingOutput = output.count
                    sp.memoryMB = Self.memoryMB()
                    stat.peaks.append(sp)
                    if stat.peaks.count > Self.maxPeaks { stat.peaks.removeFirst(stat.peaks.count - Self.maxPeaks) }
                }
                processorMsEstimate += (ms - processorMsEstimate) * 0.1
                profileProcessorMsSum += ms; profileProcessorN += 1; profileProcessorMax = max(profileProcessorMax, ms)
                if stat.warmup.firstCallMs == nil {
                    stat.warmup.firstCallMs = (ms * 10).rounded() / 10
                    if let error { stat.warmup.firstCallError = Self.errorText(error) }
                }
                var all = job.done
                if let error {
                    stat.processorErrors += 1
                    stat.lastError = Self.errorText(error)
                } else {
                    for (pb, t) in zip(targets, job.times) {
                        if let sb = sampleBuffer(pb, pts: t, cacheKey: "target") { all.append(sb); stat.interpolatedFrames += 1 }
                    }
                    if !firstInterpolatedPTS.isValid, let t = job.times.first { firstInterpolatedPTS = t }
                }
                let lat = Date().timeIntervalSince(job.paar.a.submitted) * 1000
                latencyMsSum += lat; latencyN += 1; stat.latencyMsMax = max(stat.latencyMsMax, lat)
                profileLatencySum += lat; profileLatencyN += 1
                all.sort { CMTimeCompare($0.presentationTimeStamp, $1.presentationTimeStamp) < 0 }
                if Self.debug {
                    print(String(format: "[Converter] pair %d a=%.4f b=%.4f phases %@ -> %d frames %@ error=%@", job.paar.index, job.paar.a.pts.seconds,
                                 job.paar.b?.pts.seconds ?? -1, "\(phases)", all.count,
                                 all.map { String(format: "%.4f", $0.presentationTimeStamp.seconds) }.joined(separator: " "), error.map { "\($0)" } ?? "-"))
                }
                results[job.paar.index] = all
                emit()
                let cb = _onOutput
                lock.unlock()
                cb?()
                handle()
            }
            let first = !isContinuous
            let counter = calls
            let end: @Sendable (Error?) -> Void = { error in completion(error); counter.end() }
            processorQueue.async { [weak self] in
                guard let self else { counter.end(); return }
                if !self.startProcessor(a: paar.a, b: b, phases: phases, targets: targets, first: first, completion: end) {
                    end(SmoothingError.processor("parameters rejected (phases \(phases))"))
                }
            }
        }
    }

    /// Startup decision, testable without a processor: does the next pair wait for the end of prewarming instead of going
    /// out as a source frame? Only while prewarming is running (otherwise there would be nothing to wait for) and
    /// `startupMinSourceFrames` are already out (preroll). If the clock is stopped (buffer, pause) or missing (offline),
    /// nobody needs more frames: wait. If it is running, the next source frame goes out as soon as what was emitted lies less than
    /// `startupPrerollMs` ahead of the clock (`leadMs`: end of the last emitted frame minus clock).
    /// After a gap (`preroll` false) the minimum count does not apply: the output before the gap already reaches ahead.
    public static func startupWait(prewarmRunning: Bool, sourceFrames: Int, clockRunning: Bool, leadMs: Double?,
                                    prerollMs: Double = startupPrerollMs, preroll: Bool = true) -> Bool {
        guard prerollMs > 0, prewarmRunning, !preroll || sourceFrames >= startupMinSourceFrames else { return false }
        guard clockRunning else { return true }
        guard let v = leadMs, v.isFinite else { return false }
        return v >= prerollMs
    }

    /// Under lock: `startupWait` for the next pair with the current state
    private func startupPairWaiting() -> Bool {
        let running = lastClock?.running ?? false
        var lead: Double?
        if running, let t = lastClock, lastOutputPTS.isValid {
            lead = CMTimeSubtract(CMTimeAdd(lastOutputPTS, lastSourceDuration), t.time).seconds * 1000
        }
        let waitFor = Self.startupWait(prewarmRunning: prewarmStarted, sourceFrames: stat.warmup.sourceFrames,
                                       clockRunning: running, leadMs: lead, preroll: startupAfterReset)
        if waitFor, stat.warmup.waitStartMs == nil { stat.warmup.waitStartMs = msSinceReset() }
        return waitFor
    }

    /// Waiting during startup: check every 10 ms (the clock may start, what was emitted shrinks) until prewarming
    /// is done; its end calls `handle` anyway. At most one check scheduled.
    private func setStartupAlarm() {
        let positions = lock.withLock { () -> Bool in
            guard !startupAlarmSet else { return false }
            startupAlarmSet = true
            return true
        }
        guard positions else { return }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.01) { [weak self] in
            guard let self else { return }
            self.lock.withLock { self.startupAlarmSet = false }
            self.handle()
        }
    }

    /// Under lock (releases it): a pair during startup. Source frame a goes out at its time (as in idle, duration
    /// until b), independent of running calls. With the first pair that has a next frame, prewarming starts: a real
    /// call with this pair (`submissionMode` random), whose interpolated frames are discarded. When it is done (even with
    /// an error), startup ends; the next pair computes interpolated frames and connects sequentially if it is the
    /// following pair. The latency limit then applies as usual (the clock is then usually already running).
    private func startupPair() {
        let paar = pairs.removeFirst()
        let gen = generation
        let duration = Self.idleDuration(a: paar.a.pts, b: paar.b?.pts, last: lastSourceDuration)
        lastSourceDuration = duration
        var done: [CMSampleBuffer] = []
        if let sb = sampleBuffer(paar.a.output, pts: paar.a.pts, cacheKey: "source", duration: duration) {
            done.append(sb); stat.warmup.sourceFrames += 1; stat.passedThrough += 1
        }
        results[paar.index] = done
        emit()
        var prewarm: (a: Frame, b: Frame, phases: [Float], targets: [CVPixelBuffer])?
        if !prewarmStarted, let b = paar.b, let pool, inProgress < Self.maxInFlight {
            let phases = gridTimes(a: paar.a.pts, b: b.pts).map(\.1)
                .filter { $0 >= Self.passThroughPhase && $0 <= 1 - Self.passThroughPhase }.map { Float($0) }
            var targets: [CVPixelBuffer] = []
            for _ in phases {
                guard let pb = volatile.fetch("target", pool) else { break }
                poolCounter.observe("target", pb)
                targets.append(pb)
            }
            if !phases.isEmpty, targets.count == phases.count {
                prewarmStarted = true
                inProgress += 1
                calls.beginning()
                stat.warmup.firstCallStartMs = msSinceReset()
                lastProcessorB = b.pts
                prewarm = (paar.a, b, phases, targets)
            }
        }
        let cb = _onOutput
        lock.unlock()
        cb?()
        guard let v = prewarm else { return }
        let t0 = Date()
        let pts = v.a.pts
        let end: @Sendable (Error?) -> Void = { [weak self] error in
            guard let self else { return }
            let ms = Date().timeIntervalSince(t0) * 1000
            self.lock.lock()
            guard gen == self.generation else { self.lock.unlock(); return }
            self.inProgress -= 1
            self.lastCallEnd = Date()
            self.stat.warmup.firstCallMs = (ms * 10).rounded() / 10
            if let error { self.stat.warmup.firstCallError = Self.errorText(error) }
            if ms >= Self.peakMs {
                self.stat.peaksTotal += 1
                var sp = Peak()
                sp.t = (Date().timeIntervalSince(self.createdAt) * 10).rounded() / 10
                sp.pts = (pts.seconds * 1000).rounded() / 1000
                sp.ms = (ms * 10).rounded() / 10
                sp.kind = "startup"
                sp.pendingOutput = self.output.count
                sp.memoryMB = Self.memoryMB()
                self.stat.peaks.append(sp)
                if self.stat.peaks.count > Self.maxPeaks { self.stat.peaks.removeFirst(self.stat.peaks.count - Self.maxPeaks) }
            }
            self.warmupActive = false
            self.lock.unlock()
            self.handle()
        }
        let counter = calls
        let endCounted: @Sendable (Error?) -> Void = { error in end(error); counter.end() }
        processorQueue.async { [weak self] in
            guard let self else { counter.end(); return }
            if !self.startProcessor(a: v.a, b: v.b, phases: v.phases, targets: v.targets, first: true, completion: endCounted) {
                endCounted(SmoothingError.processor("prewarming rejected (phases \(v.phases))"))
            }
        }
    }

    /// Under lock: latency limit for a pair with interpolated frames. Lead = first interpolated time minus clock; if it is not
    /// enough for the estimated processor time plus one output frame, catching up begins (no interpolated frames, the old
    /// frame stays on the grid, no processor call); it ends when the lead is again two output frames above the
    /// limit. Without a clock or with a stopped clock (preroll, pause) no limit.
    private func latencyLimit(_ times: [(CMTime, Double)]) -> Bool {
        guard Self.catchUpEnabled, let tk = lastClock, tk.running,
              let first = times.first(where: { $0.1 >= Self.passThroughPhase && $0.1 <= 1 - Self.passThroughPhase }) else { return false }
        let lead = CMTimeSubtract(first.0, tk.time).seconds * 1000
        guard lead.isFinite else { return false }
        stat.leadMsLast = (lead * 10).rounded() / 10
        stat.leadMsMin = min(stat.leadMsMin ?? lead, lead)
        profileLeadMin = min(profileLeadMin ?? lead, lead)
        let before = catchUp.active
        let u = catchUp.shouldSkip(leadMs: lead, processorMs: processorMsEstimate, frameMs: outputDuration.seconds * 1000)
        if u && !before { stat.catchUpPhases += 1 }
        return u
    }

    /// Latency limit decision, testable without a processor
    public struct CatchUp: Sendable {
        public private(set) var active = false
        public init() {}
        /// true: this pair without interpolated frames. Begins when the lead falls below processor time plus one frame,
        /// ends when it is again `catchUpReserveFrames` frames above that.
        public mutating func shouldSkip(leadMs: Double, processorMs: Double, frameMs: Double) -> Bool {
            let limit = processorMs + frameMs
            if active {
                if leadMs > limit + FrameRateConverter.catchUpReserveFrames * frameMs { active = false }
            } else if leadMs < limit {
                active = true
            }
            return active
        }
    }

    /// Under lock: every `profileIntervalS` seconds a point into the history (numbers since the previous point)
    private func profilePointDue() {
        let now = Date()
        guard now.timeIntervalSince(profileSince) >= Self.profileIntervalS else { return }
        var p = ProfilePoint(t: (now.timeIntervalSince(createdAt) * 10).rounded() / 10)
        p.pairs = stat.processorCalls + stat.skippedPairs - profileBase.pairs
        p.interpolated = stat.interpolatedFrames - profileBase.interpolated
        p.skipped = stat.skippedPairs - profileBase.skipped
        p.idle = stat.idleFrames - profileBase.idle
        p.processorMsMean = profileProcessorN > 0 ? (profileProcessorMsSum / Double(profileProcessorN) * 10).rounded() / 10 : 0
        p.processorMsMax = (profileProcessorMax * 10).rounded() / 10
        p.latencyMsMean = profileLatencyN > 0 ? (profileLatencySum / Double(profileLatencyN) * 10).rounded() / 10 : 0
        p.signatureUsMean = profileSignatureN > 0 ? (profileSignatureSum / Double(profileSignatureN)).rounded() : 0
        p.leadMsMin = profileLeadMin.map { ($0 * 10).rounded() / 10 }
        p.pendingPairs = pairs.count; p.pendingOutput = output.count; p.decodesInProgress = decodesInProgress
        p.sortBuffer = sortBuffer.count
        p.memoryMB = Self.memoryMB()
        let sp = memoryState(processMB: p.memoryMB)
        p.framesMB = sp.uniqueMB
        p.rendererFrames = sp.holders.first { $0.name == "renderer" }?.count ?? 0
        history.append(p)
        if history.count > Self.profilePoints { history.removeFirst(history.count - Self.profilePoints) }
        // Basis for the next section (counter values, not section values)
        profileBase.pairs = stat.processorCalls + stat.skippedPairs
        profileBase.interpolated = stat.interpolatedFrames
        profileBase.skipped = stat.skippedPairs
        profileBase.idle = stat.idleFrames
        profileSince = now
        profileProcessorMsSum = 0; profileProcessorN = 0; profileProcessorMax = 0
        profileLatencySum = 0; profileLatencyN = 0; profileSignatureSum = 0; profileSignatureN = 0
        profileLeadMin = nil
    }

    /// Under lock: memory per holder. Renderer = handed out and not yet past (end after the clock; without a clock
    /// the last 24); output = waiting in the converter; results = finished pairs waiting for an earlier one; pairs and
    /// sort buffer = source frames (with the previous one). Running calls additionally hold their targets (not counted,
    /// at most 3 from the target pool, in the remainder).
    private func memoryState(processMB: Double? = nil) -> Memory {
        if _tick != nil || _readClockForTest != nil, let now = lastClock?.time {
            handedOut.removeAll { CMTimeCompare($0.end, now) < 0 }
        }
        var watched = Set<UInt64>()
        var uniqueBytes = 0
        var allHolderItems: [BufferEntry] = []
        func holders(_ name: String, _ buffer: [BufferEntry]) -> Memory.BufferHolder {
            allHolderItems += buffer
            var h = Memory.BufferHolder(name: name)
            var bytes = 0
            var formats: [String: Int] = [:]
            // Each frame once per holder (b of a pair is a of the next; counted twice until 405b2b6)
            var inHolder = Set<UInt64>()
            for p in buffer where inHolder.insert(p.key).inserted {
                h.count += 1; bytes += p.bytes
                formats[DecoderProbe.fourCC(p.format), default: 0] += 1
                if watched.insert(p.key).inserted { uniqueBytes += p.bytes }
            }
            h.mb = (Double(bytes) / 1_048_576 * 10).rounded() / 10
            h.formats = formats.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
            return h
        }
        // At the renderer: not yet past (without a clock the last 24) and still alive (buffers without IOSurface: count)
        let living = handedOut.filter { $0.flaeche != nil || $0.bufferEntry.surfaceID == nil }
        let renderer = _tick == nil ? Array(living.suffix(24)) : living
        var sources = pairs.flatMap { [$0.a.buffer] + ($0.b.map { [$0.buffer] } ?? []) }
        if let v = priorFrame { sources.append(v.buffer) }
        var sp = Memory()
        sp.holders = [
            holders("renderer", renderer.map(\.bufferEntry)),
            holders("output", output.compactMap { CMSampleBufferGetImageBuffer($0) }.map(BufferEntry.init)),
            holders("results", results.values.flatMap { $0.compactMap { CMSampleBufferGetImageBuffer($0) } }.map(BufferEntry.init)),
            holders("pairs", sources.map(BufferEntry.init)),
            holders("sort_buffer", sortBuffer.map(\.buffer).map(BufferEntry.init)),
        ]
        var run = Memory.BufferHolder(name: "decodes_in_work")
        run.count = decodesInProgress
        sp.holders.append(run)
        sp.processMB = processMB ?? Self.memoryMB()
        sp.baseMB = (baseMB * 10).rounded() / 10
        sp.setupMB = (setupMB * 10).rounded() / 10
        sp.uniqueCount = watched.count
        sp.uniqueMB = (Double(uniqueBytes) / 1_048_576 * 10).rounded() / 10
        sp.remainderMB = ((sp.processMB - sp.baseMB - sp.uniqueMB) * 10).rounded() / 10
        // Add the pools: each surface once (holder buffers come from the pools)
        // Sweep first: what became free since the last fetch (pause, end of the flow) now becomes volatile
        volatile.sweepAll()
        let fl = volatile.snapshot()
        let ps = poolCounter.snapshot()
        sp.pools = ps.pools.map { h in
            var h = h
            h.volatile = fl.count[h.name] ?? 0
            h.volatileMB = fl.mb[h.name] ?? 0
            return h
        }
        sp.volatilePoolsOn = volatile.on
        sp.volatilePoolsMB = (fl.mbTotal * 10).rounded() / 10
        sp.volatileSet = fl.isSet; sp.volatileFixed = fl.fixed; sp.volatileEmptied = fl.flushed
        var surfaces = ps.surfaces
        var withoutSurface = 0
        for p in allHolderItems {
            if let id = p.surfaceID { surfaces[id] = p.bytes } else { withoutSurface += p.bytes }
        }
        let with = Double(surfaces.values.reduce(0, +) + withoutSurface) / 1_048_576
        sp.withPoolsMB = (with * 10).rounded() / 10
        sp.remainderWithoutPoolsMB = ((sp.processMB - sp.baseMB - with) * 10).rounded() / 10
        return sp
    }

    /// Process memory (phys_footprint, as Xcode and Activity Monitor show it) in MB
    /// Process footprint in MB (`phys_footprint`, as the tvOS/iOS memory limit counts it)
    public static var currentFootprintMB: Double { memoryMB() }

    static func memoryMB() -> Double {
        var info = task_vm_info_data_t()
        var n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) }
        }
        return r == KERN_SUCCESS ? (Double(info.phys_footprint) / 1_048_576 * 10).rounded() / 10 : 0
    }

    /// Under lock: counters and last cut for diagnostics and HUD
    private func countCut(_ u: CutDetector.Verdict, _ paar: Pair) {
        switch u {
        case .cut: stat.cutsDetected += 1
        case .brightnessJump: stat.brightnessJumps += 1
        case .tail: stat.tail += 1
        case .interpolate: return
        }
        if u != .tail {
            stat.lastCutS = paar.b?.pts.seconds
            stat.lastCutValue = cutDetector.lastComparison.map { Double($0.value) }
            stat.lastCutMedian = Double(cutDetector.median)
        }
        if Self.debug, let v = cutDetector.lastComparison {
            print(String(format: "[Converter] %@ at %.3f s: value %.3f (histogram %.3f, blocks %.3f, brightness %.3f)", u.rawValue,
                         paar.b?.pts.seconds ?? -1, v.value, v.histogram, v.blocks, v.brightness))
        }
    }

    /// Starts a processor call; false if the parameters could not be built.
    private func startProcessor(a: Frame, b: Frame, phases: [Float], targets: [CVPixelBuffer], first: Bool,
                                 completion: @escaping @Sendable (Error?) -> Void) -> Bool {
        if let mock {
            guard let aPB = intake.map({ $0.forProcessor(a.buffer) }) ?? a.buffer,
                  let bPB = intake.map({ $0.forProcessor(b.buffer) }) ?? b.buffer else { return false }
            if intake != nil {
                if aPB !== a.buffer { poolCounter.observe("inbound", aPB) }
                if bPB !== b.buffer { poolCounter.observe("inbound", bPB) }
            }
            mock(aPB, bPB, targets, completion)
            return true
        }
        #if targetEnvironment(simulator)
        return false
        #else
        // Compact input: convert the pair to RGhA only here (b is a of the next pair and is not converted twice)
        guard let aPB = intake.map({ $0.forProcessor(a.buffer) }) ?? a.buffer,
              let bPB = intake.map({ $0.forProcessor(b.buffer) }) ?? b.buffer else { return false }
        if intake != nil {
            if aPB !== a.buffer { poolCounter.observe("inbound", aPB) }
            if bPB !== b.buffer { poolCounter.observe("inbound", bPB) }
        }
        // Read under the lock: `invalidate` takes it away there (no new call after that)
        guard #available(macOS 15.4, iOS 26, tvOS 26, *), let p = lock.withLock({ processor }) as? VTFrameProcessor,
              let source = VTFrameProcessorFrame(buffer: aPB, presentationTimeStamp: a.pts),
              let next = VTFrameProcessorFrame(buffer: bPB, presentationTimeStamp: b.pts) else { return false }
        let targetFrames = zip(targets, phases).compactMap { pb, ph -> VTFrameProcessorFrame? in
            let t = CMTimeAdd(a.pts, CMTimeMultiplyByFloat64(CMTimeSubtract(b.pts, a.pts), multiplier: Double(ph)))
            return VTFrameProcessorFrame(buffer: pb, presentationTimeStamp: t)
        }
        guard targetFrames.count == targets.count else { return false }
        switch mode {
        case .highQuality:
            #if os(macOS) || os(iOS)
            guard let params = VTFrameRateConversionParameters(sourceFrame: source, nextFrame: next, opticalFlow: nil,
                                                               interpolationPhase: phases,
                                                               submissionMode: first ? .random : .sequential,
                                                               destinationFrames: targetFrames) else { return false }
            p.process(parameters: params) { _, error in completion(error) }
            return true
            #else
            return false
            #endif
        case .lowLatency:
            guard #available(macOS 26, iOS 26, tvOS 26, *),
                  let params = VTLowLatencyFrameInterpolationParameters(sourceFrame: next, previousFrame: source,
                                                                        interpolationPhase: phases, destinationFrames: targetFrames) else { return false }
            p.process(parameters: params) { _, error in completion(error) }
            return true
        case .off:
            return false
        }
        #endif
    }

    /// Under lock: push finished pairs into the output in order.
    private func emit() {
        while let r = results[nextOutputIndex] {
            results[nextOutputIndex] = nil
            nextOutputIndex += 1
            for sb in r {
                let t = sb.presentationTimeStamp
                if lastOutputPTS.isValid, CMTimeCompare(t, lastOutputPTS) <= 0 { stat.tooLate += 1; continue }
                lastOutputPTS = t
                output.append(sb)
            }
        }
    }

    /// Under lock: CMSampleBuffer around a pixel buffer, format description built once per buffer kind. `pb` is already
    /// the version for output (`forOutput`, outside the lock): no conversion ever happens here.
    private func sampleBuffer(_ pb: CVPixelBuffer, pts: CMTime, cacheKey: String, duration: CMTime? = nil) -> CMSampleBuffer? {
        let key = "\(cacheKey)-\(CVPixelBufferGetPixelFormatType(pb))-\(CVPixelBufferGetWidth(pb))x\(CVPixelBufferGetHeight(pb))"
        var fd = formatCache[key]
        // The format description comes from the attachments (PAR, aperture, color): if the remembered one no longer matches the
        // frame (other attachments), rebuild it, otherwise the renderer scales after the first frame of this kind
        if let f = fd, !CMVideoFormatDescriptionMatchesImageBuffer(f, imageBuffer: pb) {
            fd = nil
            stat.newFormats += 1
        }
        if fd == nil {
            var f: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb, formatDescriptionOut: &f)
            fd = f
            formatCache[key] = f
        }
        guard let fd else { return nil }
        var timing = CMSampleTimingInfo(duration: duration ?? outputDuration, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        let st = CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb, formatDescription: fd,
                                                 sampleTiming: &timing, sampleBufferOut: &sb)
        if let sb {
            CMSetAttachment(sb, key: FrameGeometry.kindKey, value: (cacheKey == "target" ? "between" : "source") as CFString,
                            attachmentMode: kCMAttachmentMode_ShouldNotPropagate)
        } else {
            stat.lastError = String(format: "CMSampleBufferCreateReadyWithImageBuffer %d (%@)", st, key)
            if Self.debug { print("[Converter] " + stat.lastError!) }
        }
        return sb
    }

    // MARK: - Output

    /// Next output frame in PTS order (uncompressed), nil if nothing is ready right now.
    public func dequeue() -> CMSampleBuffer? {
        let sb = lock.withLock { () -> CMSampleBuffer? in
            guard !output.isEmpty else { return nil }
            activity()
            stat.emitted += 1
            let sb = output.removeFirst()
            if stat.warmup.firstOutputMs == nil {
                stat.warmup.firstOutputMs = msSinceReset()
                stat.warmup.firstOutputPTS = (sb.presentationTimeStamp.seconds * 1000).rounded() / 1000
            }
            if stat.warmup.firstInterpolatedFrameMs == nil, firstInterpolatedPTS.isValid, CMTimeCompare(sb.presentationTimeStamp, firstInterpolatedPTS) >= 0 {
                stat.warmup.firstInterpolatedFrameMs = msSinceReset()
                stat.warmup.firstInterpolatedFramePTS = (firstInterpolatedPTS.seconds * 1000).rounded() / 1000
            }
            if let pb = CMSampleBufferGetImageBuffer(sb) {
                let d = sb.duration.isValid && sb.duration.seconds > 0 ? sb.duration : outputDuration
                handedOut.append(HandedOut(bufferEntry: BufferEntry(pb), flaeche: CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue(),
                                                   end: CMTimeAdd(sb.presentationTimeStamp, d)))
                if handedOut.count > 240 { handedOut.removeFirst(handedOut.count - 240) }
            }
            return sb
        }
        if sb != nil { handle() }
        return sb
    }

    public var outputPending: Int { lock.withLock { output.count } }

    /// PTS of the next output frame without fetching it (feeder preroll limit, switch)
    public var nextPTS: CMTime? { lock.withLock { output.first?.presentationTimeStamp } }
}

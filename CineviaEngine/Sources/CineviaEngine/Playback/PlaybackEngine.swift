import AVFoundation
import CoreMedia
import Foundation
import Observation
import VideoToolbox

/// Track for display.
public struct TrackSummary: Identifiable, Sendable, Hashable {
    public var number: UInt64
    public var kind: String
    public var codec: String
    public var language: String
    public var name: String?
    public var isDefault: Bool
    /// Can the engine play this track?
    public var isPlayable: Bool
    public var detail: String
    /// Why not playable, for the UI (audio: "not playable, needs the converter")
    public var note: String?
    /// Image subtitles that the server delivers as PNG (`addServerSubtitles`), instead of our own decoder
    public var isServerImages = false
    /// Subtitle file next to the movie that the server delivers as text (`addServerTextSubtitles`, track from 10001)
    public var isServerFile = false
    /// Subtitles for the hearing impaired (SDH; so far only from the name of a subtitle file)
    public var isSDH = false
    /// Obtained by the server via text recognition from an image track (`recognize_subtitles`, file `….ocr.vtt`): may contain
    /// recognition errors, the image track remains the reference
    public var isRecognized = false
    /// Plays, but audibly limited (DTS via our own core decoder): the track list shows "Limited audio"
    public var isLimited = false
    /// Audio track from the server's audio file (companion audio, E-AC-3)
    public var isCompanion = false
    /// Audio channels as far as known
    public var channels: Int?
    public var id: UInt64 { number }
}

/// Numbers for diagnostics and log (Simulator, Mac, later Apple TV).
public struct PlaybackDiagnostics: Sendable, Codable {
    public var state: String
    public var time: Double
    public var rate: Float
    public var duration: Double
    public var videoEnqueued = 0
    public var videoHidden = 0
    public var audioEnqueued = 0
    public var audioDropped = 0
    public var videoQueued = 0
    public var audioQueued = 0
    public var endOfStream = false
    public var videoRendererStatus = ""
    public var videoRendererError: String?
    public var audioRendererStatus = ""
    public var audioRendererError: String?
    public var readyForDisplay = false
    public var displayedPixelFormat: String?
    public var displayedSize: String?
    /// Display aspect ratio after pixel aspect ratio ("16:9") and the PAR itself ("64:45", nil = square);
    /// displayedAspect from the attachment of the displayed frame (the layer scales by it), otherwise from the format
    public var displayedAspect: String?
    public var pixelAspect: String?
    public var displayedTransfer: String?
    /// The displayed frame carries a Dolby Vision RPU (VideoToolbox attaches it when it takes the DV path)
    public var displayedDolbyVision: Bool?
    public var displayedPrimaries: String?
    /// Geometry of the displayed frame and of the enqueued frames per kind (source, between, image, stream; finding Apple TV
    /// 13): size, PAR, aperture and display size by which the layer scales; `change` > 0 means the shape
    /// changed within a kind
    public var displayedGeometry: FrameGeometry?
    public var frameGeometry: [FrameGeometry]?
    public var videoFormat: String?
    /// Container reader ("Matroska", "MP4/MOV (ISO-BMFF, isom)", "MPEG-TS/M2TS", ...; task Engine 36)
    public var reader: String?
    public var audioFormat: String?
    public var feederFailure: String?
    /// Software audio decoder (DTS core): frames, CPU, fallback method
    public var audioDecoder: String?
    /// Choice when opening ("System language de", "Default track", ...) and audio tracks without playback
    public var audioChoice: String?
    /// Displayed image subtitle rectangle in the stream's coordinate space ("x,y w×h / 1920×1080")
    public var subtitleImage: String?
    public var audioNotPlayable: [String]?
    public var videoProblem: String?
    public var ioReads = 0
    public var ioBytes: Int64 = 0
    /// Waiting for the source and read-ahead (process-wide, since start)
    public var io: IOMeter.Snapshot?
    /// Lead of the read data ahead of the clock (s), buffering, number of dropouts since opening
    public var ahead: Double?
    public var buffering = false
    public var stalls = 0
    /// Restarts since opening and the latest reasons ("Audio output flushed 1800.1 s", "Jump", ...)
    public var restarts = 0
    public var restartReasons: [String] = []
    /// Discarded audio frames of this run: broken (AC-3 truncated, without sync) or duplicate timestamp
    public var audioBroken = 0
    public var audioDuplicate = 0
    /// Clock stood still for 5 s while "playing" and was restarted (since opening)
    public var stallCount = 0
    /// Finding 3: the first stalls with state (why did the clock stop first?) and the watchdog's stage
    public var firstStalls: [String]?
    /// Clock queue (setRate, flush, audio path): is a call running/hanging, overdue calls, longest call
    public var tick: [String: String]?
    /// Audio output hung three times: playback without audio (video on the synchronizer's clock); in the test mode
    /// without audio "Audio off (test mode)"
    public var audioOff: String?
    /// Test mode without audio (`-audio off`, `app.audio_off`, `ENGINE_AUDIO_OFF=1`): no audio renderer, no AudioQueue
    public var audioOffTestMode: Bool?
    public var audioPathRenewals = 0
    /// Task Engine 22, item 4: notice to the user (`AudioProblem`: responding_not, stopped_repeated) and the latest checks
    /// of the audio device (occasion: finding, device, samples in the window, duration)
    public var audioProblem: String?
    public var audioDeviceChecks: [String]?
    /// Power for the automatic mode (iPhone/iPad): state, reason without smoothing, converter idles because of it
    public var smoothingPower: SmoothingPower?
    public var smoothingPowerReason: String?
    public var smoothingPowerIdle = false
    /// Idle without fallback (task Engine 24, item 2): display, thermals, power; reason and whether the converter idles
    /// because of it
    public var smoothingPowerSaving: SmoothingPowerSaving?
    public var smoothingPowerSavingReason: String?
    public var smoothingPowerSavingIdle = false
    /// Played angle and number of angles of the file (1 without), last error when switching
    public var angle = 1
    public var angleCount = 1
    public var angleError: String?
    /// Mac: audio output device and switches since start (audio follows the default device)
    public var audioDevice: String?
    public var audioDeviceChanges = 0
    /// Chosen playback rate (rate above is the actual one, 0 when paused/buffering) and volume
    public var playbackRate: Float = 1
    public var volume: Float = 1
    /// How far video and audio have gone to the renderers (presentation time, audio with offset), seconds
    public var videoReadUntil: Double?
    public var audioReadUntil: Double?
    /// First audio packet since the last start or jump (with offset), seconds
    public var audioStart: Double?
    /// Audio and subtitle offset in seconds (positive = later)
    public var audioOffset: Double = 0
    public var subtitleOffset: Double = 0
    public var subtitleTrack: UInt64?
    public var subtitleText: String?
    public var subtitles: SubtitleStore.Statistics?
    /// Source of the chosen image subtitle: "own decoder" or "Server images"
    public var subtitleSource: String?
    /// Server image subtitles of the chosen track (schedule, loaded, in flight, cache)
    public var serverSubtitles: ServerBitmapSubtitleTrack.Stats?
    /// Subtitle file from the server for the chosen track (state, cues, bytes)
    public var serverSubtitleFile: ServerTextSubtitleTrack.Stats?
    /// Valid PGS display set of the chosen track: "time width×height n images [x,y wxh …]"
    public var pgs: String?
    /// Motion smoothing (spike 7): requested, actually active, reason for deviation, converter numbers
    public var smoothing: String?
    public var activeSmoothing: String?
    public var smoothingProblem: String?
    /// Choice for the current file (automatic or fixed) with reason; smoothing idles (original rate after fallback)
    public var smoothingChoice: SmoothingDecision?
    public var smoothingIdle: Bool?
    /// A/B comparison of the visual check: interpolated frames currently off (nil without converter)
    public var smoothingComparisonOff: Bool?
    public var smoothingLog: [String]?
    public var converter: FrameRateConverter.Stats?
    /// Start and seeking (task Engine 20, item 3): the latest starts, the current one last
    public var playbackStarts: [PlaybackStart]?
    /// Prewarmed processor configurations (detail page) with duration: "lowLatency 720x576 n=1: 1440 ms"
    public var prewarmed: [String]?
    /// Converter numbers when the safety net switched it off (then `converter` is nil)
    public var lastConverter: FrameRateConverter.Stats?
    /// Smoothing safety net: startup, window, verdict, reason
    public var smoothingSafetyNet: SmoothingSafetyNet.Status?
    /// Hard telecine as 24p (NTSC MPEG-2 at 29.97): numbers of the path, locked or not
    public var telecine: InverseTelecine.Stats?
    /// Interlaced MPEG-2 at 25 frames/s (PAL): own path with deinterlacing (film 25p, video 50p), numbers and mode
    public var interlaced: Deinterlacer.Stats?
    /// VC-1: numbers of the engine's own decoder
    public var vc1: VC1VideoPath.Stats?
    /// Converter output frames that reached the renderer after their PTS (too late, hardly shown)
    public var videoLate = 0
    /// Audio buffer and underruns (audio under load, run AG)
    public var audioBuffer: AudioBufferStatus?
    /// Interventions in rate, clock, volume and offset per minute (spike AC-3)
    public var audioRegulation: AudioRegulation?
    /// HLS path (task Engine 52): description while it plays, otherwise the reason of the last fallback
    public var hls: String?
}

/// Audio buffer: how much audio lies ahead of the clock and whether the renderer ran empty.
public struct AudioBufferStatus: Sendable, Codable, Equatable {
    /// Audio read ahead of the clock (queue and renderer), seconds
    public var seconds: Double?
    /// Of that already at the renderer, seconds
    public var rendererSeconds: Double?
    /// Audio packets that reached the renderer after their time, how often that started (since opening), longest
    /// lateness (this run)
    public var late = 0
    public var underruns = 0
    public var lateMaxMs = 0.0
    /// Audio packets whose timestamp was joined to the exact end of the previous one (container rounded), largest
    /// correction, and real jumps (> 2 ms, this run). Without joining these would be gaps or overlaps.
    public var retimed = 0
    public var retimeMaxMs = 0.0
    public var discontinuities = 0
    /// "Audio output flushed automatically" since opening (output switched or frame not playable)
    public var autoFlushes = 0
    /// Paused for buffering since opening (reserve below `pufferung.anhalten`)
    public var bufferingStops = 0
    /// Buffering profile in effect ("local", "network", "network under load") with its numbers
    public var bufferingProfile: String = ""
}

/// How much the engine reads before the start and when it pauses to buffer. More on the network than locally; if the
/// server is under load (`PlaybackEngine.serverLast`), even more: rather a few seconds of "Buffering" than audio with gaps.
public struct BufferingProfile: Sendable, Equatable, Codable {
    public var name: String
    /// That many seconds of video and audio read past the start before the clock runs (0 = only first frames, some audio)
    public var prebuffer: Double
    /// Below this lead the clock pauses, from `next` on it runs again (seconds)
    public var pauseControl: Double
    public var next: Double
    /// At most this many seconds in the queues ahead of the renderers
    public var burst: Double
    /// Network read-ahead in blocks of 4 MiB (`IOSettings.httpReadAheadBlocks`)
    public var networkBlocks: Int

    public static let local = BufferingProfile(name: "local", prebuffer: 0, pauseControl: 0.1, next: 1, burst: 2, networkBlocks: 2)
    public static let network = BufferingProfile(name: "network", prebuffer: 3, pauseControl: 0.5, next: 3, burst: 6, networkBlocks: 3)
    public static let networkUnderLoad = BufferingProfile(name: "network under load", prebuffer: 5, pauseControl: 0.5, next: 5, burst: 10,
                                                networkBlocks: 6)
    /// Server reached over the internet: the line varies more than a home network
    public static let internet = BufferingProfile(name: "internet", prebuffer: 6, pauseControl: 0.5, next: 8, burst: 12, networkBlocks: 8)

    public var description: String {
        String(format: "%@ (pre %.0f s, pause %.1f s, resume %.0f s, reserve %.0f s, %d blocks)", name, prebuffer, pauseControl, next,
               burst, networkBlocks)
    }
}

/// Playback engine: Matroska demuxing, video via AVSampleBufferDisplayLayer (decoded with VideoToolbox),
/// audio via AVSampleBufferAudioRenderer, shared clock via AVSampleBufferRenderSynchronizer.
@Observable @MainActor
public final class PlaybackEngine {
    public enum State: Equatable, Sendable {
        case idle, loading, ready, playing, paused, ended
        case failed(String)
    }

    public private(set) var state: State = .idle
    public private(set) var currentTime: Double = 0
    public private(set) var duration: Double = 0
    public private(set) var tracks: [TrackSummary] = []
    public private(set) var chapters: [Chapter] = []
    public private(set) var selectedAudioTrack: UInt64?
    /// How the audio track was chosen when opening (diagnostics)
    @ObservationIgnored private var audioChoice = ""
    /// Companion audio (task Engine 54): audio tracks from the server's audio files for the next `open(url:)`, with
    /// header and session of the version
    @ObservationIgnored var companionAudioOffer: (tracks: [CompanionAudioTrack], header: [String: String], session: URLSession?)?
    /// Companion audio tracks whose audio file failed in this file (do not choose them again by itself)
    @ObservationIgnored private var companionAudioFailed: Set<UInt64> = []
    /// Visible notice when the audio file is missing or fails ("Companion audio failed: …"); nil while all is well
    public private(set) var companionAudioProblem: String?
    /// The same as a kind for the UI
    public private(set) var companionAudioDisruption: CompanionAudioDisruption?
    /// How audio is currently playing (measurement run, diagnostics)
    public var audioPath: AudioPath {
        if let h = hls { return h.audioIsCompanion ? .companionAudioHLS : selectedAudioTrack == nil ? .without : .hls }
        guard let n = selectedAudioTrack, audioOff == nil, let t = demuxTracks.first(where: { $0.number == n }) else { return .without }
        if t.companionAudio { return .companionAudioOwn }
        return AudioTrackChoice.isLimited(t) ? .dtsCoreEstimated : .sameFile
    }
    /// The chosen audio is limited (DTS via our own core decoder): the UI shows it
    public var isAudioLimited: Bool { audioPath == .dtsCoreEstimated }
    public private(set) var selectedSubtitleTrack: UInt64?
    /// Currently visible text subtitle (by the synchronizer's clock, 50 ms grid)
    public private(set) var subtitleText: String?
    /// Image subtitle (PGS) of the chosen track at the current time
    public private(set) var subtitleImage: SubtitleImage?
    /// Chosen server image track is waiting because the server is still reading it (503 subtitle_being_read):
    /// progress in percent (-1: unspecified), otherwise nil
    public private(set) var subtitleWaitingPercent: Int?
    public private(set) var videoTrack: UInt64?
    public private(set) var videoFormat: VideoFormat?
    public private(set) var title: String?
    public private(set) var isSeeking = false
    /// Clock paused because the data cannot keep up (network); continues at 1 s lead
    public private(set) var isBuffering = false {
        didSet {
            // Duration of hitches for the playback metrics
            guard isBuffering != oldValue else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if isBuffering { hitchStart = now } else if let b = hitchStart {
                hitchStart = nil
                lastHitchMs = (now - b) * 1000
                hitchMsSum += (now - b) * 1000
            }
        }
    }
    @ObservationIgnored private var hitchStart: Double?
    @ObservationIgnored private var lastHitchMs: Double?
    @ObservationIgnored private var hitchMsSum = 0.0
    /// Playback metrics of the last second (task Engine 52): network, demuxer, buffer, hitches, discarded
    /// frames, CPU. Renewed every second while a file is open; plus a line in the log (category `playback`).
    public private(set) var measuredValues: PlaybackMetrics?
    /// Second path (task Engine 52, part 2): AVPlayer for HLS from the server while it plays; the UI then shows
    /// its video (AVPlayerLayer) instead of the display layer. nil = own engine.
    public private(set) var hlsPlayer: AVPlayer?
    /// Why the HLS path last gave up (fallback to the own engine), for diagnostics
    public private(set) var hlsFallback: String?
    @ObservationIgnored var hls: HLSPath?
    @ObservationIgnored private var meter = PlaybackMeter()
    @ObservationIgnored private var measurementLoop: Task<Void, Never>?
    /// Also write metrics to the log (default on; `ENGINE_METRICS_LOG=0` off)
    nonisolated static let metricsLog = ProcessInfo.processInfo.environment["ENGINE_METRICS_LOG"] != "0"
    /// Chosen playback rate (0.75…2); applies while playing, also after seeking and buffering.
    /// Audio keeps its pitch (the renderer's spectral time stretching).
    public private(set) var playbackRate: Float = 1
    /// Below 0.75 the time stretching sounds audibly artificial; hence not slower
    nonisolated public static let playbackRateRange: ClosedRange<Float> = 0.75...2
    /// Volume 0…1 (only this renderer, not the system volume)
    public var volume: Float = 1 {
        didSet {
            let v = min(max(volume.isFinite ? volume : 1, 0), 1)
            if v != volume { volume = v }
            if oldValue != v {
                audioRegulation.count(.volume, near: currentTime, String(format: "%.3f→%.3f", oldValue, v))
            }
            // Via the clock queue: the volume also reaches the AudioQueue (finding 3)
            let a = NonSendableBox(audioRenderer)
            if let h = hls { h.attachPlayer.volume = v; return }
            guard audioOff == nil else { return }   // neuerTonRenderer takes over the volume
            tick.enqueue("volume") { a.value.volume = v }
        }
    }
    public private(set) var stalls = 0
    /// Server reports load (`GET /server` `last`): read ahead and prebuffer more. Set by the app from the library.
    /// The server is reached over the internet (set by the app before opening)
    public var isServerAway = false {
        didSet { if isServerAway != oldValue { applyBufferingProfile() } }
    }
    public var serverUnderLoad = false {
        didSet { if serverUnderLoad != oldValue { applyBufferingProfile() } }
    }
    /// Fixed buffering (measurement, engine-probe ENGINE_BUFFERING); nil = by source and `serverUnderLoad`
    public var bufferingProfileOverride: BufferingProfile? {
        didSet { applyBufferingProfile() }
    }
    public private(set) var bufferingProfile: BufferingProfile = .local
    /// Display size from the server (`tech.video.display_width`/`display_height`) of the current file
    /// (`open(… display:)`): fallback when container and VUI state no aspect ratio
    @ObservationIgnored private var displayHint: (width: Int, height: Int)?
    /// The aspect ratio of the current file comes from the server (diagnostics)
    public private(set) var aspectRatioFromServer = false
    @ObservationIgnored private var isSourceOnNetwork = false
    @ObservationIgnored private var audioFlushes = 0
    /// Interventions in rate, clock, volume and offset (spike AC-3)
    @ObservationIgnored private var audioRegulation = AudioRegulationCounter()
    /// Underruns and late audio packets of earlier runs since opening (every jump builds a new feeder)
    @ObservationIgnored private var audioBefore = (underrunCount: 0, late: 0)
    /// Audio offset in seconds (positive = audio later), -5…5 in 10 ms steps. Works via the timestamps of the
    /// audio packets (no resampling); a change restarts at the current position. If the audio is later, it is
    /// missing after every seek for the duration of the offset (the feeder reads from the keyframe of the target time).
    public private(set) var audioOffset: Double = 0
    /// Subtitle offset in seconds (positive = subtitles later), -5…5 in 10 ms steps; takes effect immediately.
    public private(set) var subtitleOffset: Double = 0
    nonisolated public static let offsetRange: ClosedRange<Double> = -5...5
    /// Rounded to 10 ms and limited to ±5 s
    nonisolated public static func normalizedOffset(_ s: Double) -> Double {
        guard s.isFinite else { return 0 }
        return (min(max(s, offsetRange.lowerBound), offsetRange.upperBound) * 100).rounded() / 100
    }
    /// Video track present but not playable (e.g. no decoder); audio then runs alone.
    public private(set) var videoProblem: String?
    /// Motion smoothing (spike 7), opt-in: interpolated frames to 59.94 or 50 fps via the second video path
    /// (`FrameRateConverter`). A change during playback restarts at the current position.
    public var smoothing: Smoothing = .off {
        didSet {
            guard smoothing != oldValue, autoSmoothing == nil else { return }
            isSmoothingLocked = false; setupFailed = nil
            network.new(); lastConverter = nil
            if demuxer != nil {
                // Reason in the restart log (there with the position): Owner's finding, position after switching
                // 751 instead of around 6020 s
                restartReason = "Smoothing \(smoothing.rawValue)"
                seek(to: currentTime)
            }
        }
    }
    /// Smoothing automatic mode (task Engine 18): when set, the engine chooses the mode per file itself
    /// (`AutoSmoothing.choice`: platform, probe, size, frame rate, HDR, Dolby Vision); `smoothing` does not apply then.
    /// nil: fixed mode from `smoothing` (expert choice under diagnostics, launch argument, engine-probe). A new probe or
    /// a change only restarts at the position if the mode for the current file changes.
    public var autoSmoothing: AutoSmoothing? {
        didSet {
            guard autoSmoothing != oldValue, demuxer != nil, !autoSmoothingSilent else { return }
            let new = decision(videoFormat)
            guard new.mode != (smoothingDecision?.mode ?? .off) else {
                smoothingDecision = new
                return
            }
            isSmoothingLocked = false; setupFailed = nil
            network.new(); lastConverter = nil
            restartReason = "Smoothing \(new.automatic ? "automatic " : "")\(new.mode.rawValue)"
            seek(to: currentTime)
        }
    }
    @ObservationIgnored private var autoSmoothingSilent = false
    /// New numbers for the automatic mode (running measurement), apply from the next choice; the current playback does
    /// not restart (it switches by itself via the switcher if needed)
    public func autoSmoothingWithoutRestart(_ a: AutoSmoothing) {
        autoSmoothingSilent = true
        autoSmoothing = a
        autoSmoothingSilent = false
    }
    /// What is chosen for the current file (mode, automatic or fixed, reason); nil without playback
    public private(set) var smoothingDecision: SmoothingDecision?
    /// Smoothing idles (safety net fallback): original rate without restart, restart after 2 calm minutes
    public private(set) var smoothingIdle = false

    /// A/B comparison for the visual check (task Engine 27, item 3; the app only offers it in test mode):
    /// interpolated frames off, without restart and without switching the display (`FrameRateConverter.comparisonOff`).
    /// Applies to the current file, also across seeks and a mode change of the switcher; the next open starts with "on".
    public private(set) var smoothingComparisonOff = false

    /// What the comparison overlay shows: state and the numbers of the running converter
    public struct SmoothingComparison: Sendable, Equatable {
        /// Interpolated frames currently off (comparison)
        public var off: Bool
        /// Converter mode (lowLatency, highQuality)
        public var mode: String
        /// Working size of the processor ("1280x720 instead of 1920x1080"), nil = source size
        public var workingSize: String?
        /// Processor time per frame pair: moving and mean since creation (ms)
        public var processorMs: Double
        public var processorMsMean: Double
        /// Output rate with interpolated frames (frames/s) and rate of the source
        public var outputFramesPerS: Double?
        public var sourceFramesS: Double?
        /// Whether smoothing idles anyway (power saving, fallback), with reason
        public var isIdle: Bool
        public var problem: String?
        public var switchCount: Int
    }

    /// State for the overlay; nil without a running converter
    public var smoothingComparison: SmoothingComparison? {
        guard let w = converter else { return nil }
        let st = w.statsSnapshot
        return SmoothingComparison(off: smoothingComparisonOff, mode: w.mode.rawValue, workingSize: st.workingSize,
                                  processorMs: st.processorCalls > 0 ? (st.processorMsEstimate * 10).rounded() / 10 : 0,
                                  processorMsMean: (st.processorMsMean * 10).rounded() / 10,
                                  outputFramesPerS: w.gridRate.map { ($0 * 100).rounded() / 100 },
                                  sourceFramesS: videoFormat?.frameRate.map { ($0 * 1000).rounded() / 1000 },
                                  isIdle: smoothingIdle, problem: smoothingProblem, switchCount: st.comparisonSwitches)
    }

    /// Interpolated frames off or back on (A/B). nil if no smoothing runs (then there is nothing to compare).
    @discardableResult
    public func toggleSmoothingComparison() -> SmoothingComparison? {
        guard let w = converter else { return nil }
        smoothingComparisonOff.toggle()
        w.comparisonOff = smoothingComparisonOff
        logSmoothingEvent(smoothingComparisonOff ? "Comparison: interpolated frames off" : "Comparison: interpolated frames on")
        return smoothingComparison
    }

    /// Switcher of the running feeder (mode change without restart) and the mode switched to for this file
    @ObservationIgnored private var switcher: SmoothingSwitch?
    @ObservationIgnored private var modeOverride: Smoothing?
    /// Since when the moving processor time has been above the budget (running measurement)
    @ObservationIgnored private var overBudgetSince: Double?
    /// Overdue processor calls that already led to idling (finding f657137-2)
    /// per converter (the switcher's change brings a new one with its own counters)
    @ObservationIgnored private var overdueSeen: (converter: ObjectIdentifier, count: Int)?
    @ObservationIgnored private var loadMeter = SmoothingLoad.Meter()
    @ObservationIgnored private var loadLastAt = 0.0
    /// This long above the budget, then switch to a faster mode (seconds)
    static let overBudgetS = 30.0
    /// Mean processor time per pair of a playback (from 100 calls), for the app: it remembers it for the probe
    /// (`SmoothingProbeResult.Entry.msRunning`), the next choice takes the higher number. With a verdict whether the
    /// run is usable (`SmoothingMeasurementRun.unhealthy`: display hidden, audio problem, load, emergency mode, idle share).
    @ObservationIgnored public var processorMeasurement: (@MainActor (SmoothingMeasurement) -> Void)?
    /// Reasons per converter why its measurement is not usable (new with every converter)
    @ObservationIgnored private var measurementRun = SmoothingMeasurementRun()

    private func reportMeasurement(_ w: FrameRateConverter?) {
        guard let w, let vf = videoFormat else { return }
        let st = w.statsSnapshot
        guard st.processorCalls >= 100 else { return }
        let unhealthy = measurementRun.unhealthy(overdue: st.overdueCalls, emergencyPairs: st.emergencyPairs,
                                   idleFrames: st.idleFrames, emitted: st.emitted)
        // At working size the measurement applies to that row of the probe: 1080p at 720p the 720p row (processor only),
        // 2160p the row "2160p@…" with downscaling and upscaling (as the probe measures it, Engine 33)
        let source = ResolutionClass.from(width: Int(vf.dimensions.width), height: Int(vf.dimensions.height))
        let resolutionClass = w.workingSize ?? source
        let line = source.line(work: w.workingSize)
        let ms = line.contains("@") ? (st.msPerPairWithScaling ?? st.processorMsMean) : st.processorMsMean
        processorMeasurement?(SmoothingMeasurement(mode: w.mode, resolutionClass: resolutionClass, line: line,
                                            ms: (ms * 10).rounded() / 10, calls: st.processorCalls, unhealthy: unhealthy))
    }

    /// New converter: reasons from scratch, note the state that already applies right away
    private func startNewMeasurementRun() {
        measurementRun = SmoothingMeasurementRun()
        measurementRunState()
    }

    private func measurementRunState() {
        if let a = displayHidden { measurementRun.remember("Display: \(a)") }
        if let t = audioProblem { measurementRun.remember("Audio problem: \(t.rawValue)") }
    }

    /// Switch to a faster mode without restart (switcher) if the automatic mode has one. true: prepared.
    private func downgrade(_ reason: String, runningMs: Double) -> Bool {
        guard let a = autoSmoothing, let w = converter, let vf = videoFormat, let switcher, !switcher.isSwitchInProgress, modeOverride == nil,
              let new = a.fallback(forValue: w.mode, SmoothingSource(vf), runningMs: runningMs) else { return false }
        modeOverride = new
        reportMeasurement(w)
        logSmoothingEvent("Switch to \(new.rawValue) (\(reason))")
        let tb = videoClock.timebase
        let work = workingSize(new, vf)
        Task { [weak self] in
            do {
                let x = try await Task.detached(priority: .userInitiated) { try FrameRateConverter(format: vf, mode: new, workingSize: work) }.value
                guard let self, self.switcher === switcher else { x.invalidate(); return }
                x.tick = tb
                x.comparisonOff = self.smoothingComparisonOff
                switcher.prepare(x)
            } catch {
                self?.logSmoothingEvent("Switch failed: \(error)")
                self?.modeOverride = nil
            }
        }
        return true
    }

    /// For measurements (engine-probe `SMOOTHING_SWITCH`): switch to `mode` via the switcher now, even to the same
    /// mode; idling is carried over (in the VM the processor fails, but the switcher can still be checked this way).
    public func switchSmoothingForTesting(_ mode: Smoothing) {
        guard let switcher, let vf = videoFormat, let old = converter else { return }
        let idle = old.idle, tb = videoClock.timebase
        logSmoothingEvent("Test switch to \(mode.rawValue)")
        let work = workingSize(mode, vf)
        Task { [weak self] in
            guard let x = try? await Task.detached(priority: .userInitiated, operation: {
                try FrameRateConverter(format: vf, mode: mode, workingSize: work)
            }).value else {
                self?.logSmoothingEvent("Test switch: converter not set up"); return
            }
            guard let self, self.switcher === switcher else { x.invalidate(); return }
            x.tick = tb
            x.idle = idle
            x.comparisonOff = self.smoothingComparisonOff
            switcher.prepare(x)
        }
    }

    /// The switcher has switched: the new converter is active
    private func switchFinished(_ new: FrameRateConverter) {
        guard let switcher, switcher.active === new, converter !== new else { return }
        converter = new
        startNewMeasurementRun()
        activeSmoothing = new.mode
        if var e = smoothingDecision {
            e.mode = new.mode
            e.reason += "; switched to \(new.mode.rawValue) without restart"
            smoothingDecision = e
        }
        smoothingProblem = nil
        network.afterSwitch("switch", now: ProcessInfo.processInfo.systemUptime)
        overBudgetSince = nil
        updateTargetRate()
        logSmoothingEvent("switched to \(new.mode.rawValue), \(switcher.droppedOnSwitch) frames discarded twice")
    }

    /// Smoothing fallbacks and restarts with position (at most 20, for diagnostics)
    @ObservationIgnored private var smoothingLog: [String] = []
    private func logSmoothingEvent(_ was: String) {
        smoothingLog.append("\(was) \(String(format: "%.1f", currentTime)) s")
        if smoothingLog.count > 20 { smoothingLog.removeFirst() }
    }

    /// Working size of the processor for a converter (finding iPad 7): as the automatic mode chooses it; fixed for
    /// comparison and measurements with `SMOOTHING_WORKING_SIZE=720p` or `1080p` (lowLatency; for 2160p sources both
    /// modes, Engine 33; only if the source is larger)
    private func workingSize(_ mode: Smoothing, _ vf: VideoFormat) -> ResolutionClass? {
        workingSize(mode, SmoothingSource(vf))
    }

    private func workingSize(_ mode: Smoothing, _ q: SmoothingSource) -> ResolutionClass? {
        if let fixed = ProcessInfo.processInfo.environment["SMOOTHING_WORKING_SIZE"].flatMap(ResolutionClass.init(rawValue:)) {
            return mode == .lowLatency || ResolutionClass.from(width: q.width, height: q.height) == .p2160 ? fixed : nil
        }
        return autoSmoothing?.workingSize(forValue: mode, q)
    }

    // MARK: Prewarming per size (task Engine 28, item 2)

    /// Configurations of this process already prewarmed (or failed while doing so); the system remembers the model
    /// across process starts, a second prewarm then costs only milliseconds
    @ObservationIgnored private var prewarmed: Set<ConverterConfiguration> = []
    @ObservationIgnored private var prewarmQueue: [ConverterConfiguration] = []
    @ObservationIgnored private var isPrewarming = false
    /// Only for tests: instead of the frame processor
    @ObservationIgnored var prewarmer: (@Sendable (ConverterConfiguration) throws -> Double)?
    /// The latest prewarms for diagnostics: "lowLatency 720x576 n=1: 1440 ms"
    @ObservationIgnored public private(set) var prewarmLog: [String] = []

    /// Prewarm processor models for these sources (detail page: the versions of the title), one after another in the
    /// background at low priority, each configuration once per process. Not during playback (the GPU belongs to it);
    /// what is pending then is dropped and comes back with the next call. Returns the newly queued ones.
    @discardableResult
    public func prewarm(_ sources: [SmoothingSource]) -> [ConverterConfiguration] {
        var new: [ConverterConfiguration] = []
        for q in sources {
            let mode: Smoothing
            if let a = autoSmoothing { mode = a.choice(q).mode } else { mode = smoothing }
            guard mode != .off, FrameRateConverter.available(mode) || prewarmer != nil,
                  let k = FrameRateConverter.configuration(q, mode: mode, workingSize: workingSize(mode, q)),
                  !prewarmed.contains(k), !prewarmQueue.contains(k) else { continue }
            prewarmQueue.append(k)
            new.append(k)
        }
        continuePrewarm()
        return new
    }

    private func continuePrewarm() {
        guard !isPrewarming, !prewarmQueue.isEmpty else { return }
        if state == .playing || isSeeking {
            notePrewarm("\(prewarmQueue.map(\.description).joined(separator: ", ")): not alongside playback")
            prewarmQueue = []
            return
        }
        let k = prewarmQueue.removeFirst()
        isPrewarming = true
        let f = prewarmer ?? { try FrameRateConverter.prewarm($0) }
        Task.detached(priority: .utility) { [weak self] in
            let r = Result { try f(k) }
            await self?.prewarmFinished(k, r)
        }
    }

    private func prewarmFinished(_ k: ConverterConfiguration, _ r: Result<Double, Error>) {
        isPrewarming = false
        // An error also counts as done: the setup at start then reports it itself
        prewarmed.insert(k)
        switch r {
        case .success(let s): notePrewarm(String(format: "%@: %.0f ms", k.description, s * 1000))
        case .failure(let e): notePrewarm("\(k): \(e)")
        }
        continuePrewarm()
    }

    private func notePrewarm(_ t: String) {
        prewarmLog.append(t)
        if prewarmLog.count > 12 { prewarmLog.removeFirst(prewarmLog.count - 12) }
    }

    /// Mode for a video format: automatic or fixed choice
    private func decision(_ vf: VideoFormat?) -> SmoothingDecision {
        // The converter decodes with VideoToolbox, which has no VC-1.
        if vf?.codecType == VideoDecoderSupport.vc1 { return .init(mode: .off, automatic: autoSmoothing != nil, reason: "VC-1") }
        if var a = autoSmoothing {
            guard let vf else { return .init(mode: .off, automatic: true, reason: "no video") }
            let stream = SmoothingPower.now()
            a.stream = stream
            smoothingPower = stream
            smoothingPowerReason = stream.reason(a.platform)
            return a.choice(SmoothingSource(vf))
        }
        return .init(mode: smoothing, automatic: false, reason: smoothing == .off ? "fixed off" : "fixed choice (expert choice)")
    }

    /// Does the app want smoothing at all (automatic or fixed mode)? For the version choice (60p version first)
    public var requestedSmoothing: Bool { autoSmoothing != nil || smoothing != .off }

    /// Picture in picture (iOS, macOS): the picture-in-picture controller shows the display layer; the second video path
    /// (smoothing) idles meanwhile, the engine plays on the normal path. A change restarts at the position if it changes
    /// something.
    public var pictureInPicture = false {
        didSet {
            guard pictureInPicture != oldValue else { return }
            if demuxer != nil, (smoothingDecision?.mode ?? smoothing) != .off, !isSmoothingLocked {
                restartReason = "Picture in picture \(pictureInPicture ? "on" : "off")"
                seek(to: currentTime)
            }
        }
    }
    /// Actually active mode; `off` with `smoothingProblem` if the device lacks the processor,
    /// the source is already fast enough, or the setup failed.
    public private(set) var activeSmoothing: Smoothing = .off
    public private(set) var smoothingProblem: String?

    /// Layer for the UI. The engine does not decode itself: the layer passes the compressed
    /// frames on to VideoToolbox and keeps the HDR information of the format description.
    @ObservationIgnored public let displayLayer = AVSampleBufferDisplayLayer()
    /// var: the audio path can be rebuilt (finding 3, watchdog stage 2)
    @ObservationIgnored private var audioRenderer = AVSampleBufferAudioRenderer()
    /// Everything that can reach the AudioQueue runs here instead of on the main thread (finding 3)
    @ObservationIgnored private let tick = ClockControl()
    /// Rate as the engine last set it (the synchronizer's getter can wait during a hanging
    /// `setRate`); time directly from the timebase
    @ObservationIgnored private var clockRate: Float = 0
    @ObservationIgnored private var audioFlushToken: NSObjectProtocol?
    /// Output device the engine gave to the renderer (nil: default)
    @ObservationIgnored private var audioDeviceUID: String?
    /// Watchdog stalls (uptime) for the stages, the first ones with state, audio path in progress, without audio
    @ObservationIgnored private var stallTimes: [Double] = []
    @ObservationIgnored private var firstStalls: [String] = []
    @ObservationIgnored private var audioPathInProgress = false
    @ObservationIgnored private var audioOff: String?
    @ObservationIgnored private var audioPathRenewals = 0
    /// Check the audio device (task Engine 22, item 4): CoreAudio on the Mac, otherwise nil; latest checks for
    /// diagnostics, device already reselected in this file, check running, deadline for the first IO cycle after restart
    @ObservationIgnored private let audioDeviceChecker = AudioDeviceChecker.standard()
    @ObservationIgnored private var audioDeviceChecks: [AudioDeviceCheck] = []
    @ObservationIgnored private var audioDeviceReselected = false
    @ObservationIgnored private var isAudioDeviceCheckRunning = false
    @ObservationIgnored private var firstIOCycle: (spot: Double, deadline: Date)?
    /// For the user: audio is missing because the audio output does not respond (the app shows the notice)
    public private(set) var audioProblem: AudioProblem?
    /// Power (task Engine 21, item 4): state at the last check, reason, converter idles because of it
    public private(set) var smoothingPower: SmoothingPower?
    public private(set) var smoothingPowerReason: String?
    /// Converter idles because of power (part of power saving)
    public var smoothingPowerIdle: Bool { smoothingPowerSavingIdle && smoothingPowerReason != nil }
    /// Energy (task Engine 26, item 4): battery, power, thermals and smoothing over time while playing
    /// (every 30 s and on every change; not observed, the app reads it for diagnostics and learning)
    @ObservationIgnored public private(set) var powerHistory = PowerHistory()
    /// Consumption measured on this device with and without smoothing (the app remembers and sets it): with it,
    /// smoothing idles without power when the battery would not last to the end of the movie with it (`BatteryRange`)
    @ObservationIgnored public var powerConsumption: PowerConsumption?
    /// Smoothing currently idles because of the range (for headroom at restart)
    public private(set) var smoothingRangeIdle = false
    @ObservationIgnored private var lastHistoryTime = 0.0
    /// Idle without fallback (task Engine 24, item 2): state at the last check and whether the converter idles because
    /// of it
    public private(set) var smoothingPowerSaving: SmoothingPowerSaving?
    public private(set) var smoothingPowerSavingIdle = false
    /// From the app: why nobody sees the picture ("Window occluded", "Screen off", "App in background" ...),
    /// nil: visible. The converter then idles (no processor call) and starts again without restart when visible.
    public var displayHidden: String? {
        didSet {
            guard displayHidden != oldValue else { return }
            logSmoothingEvent("Display: \(displayHidden ?? "visible")")
            measurementRunState()
            if converter != nil, !isSmoothingLocked { checkPowerSaving() }
        }
    }
    @ObservationIgnored private var lastPowerCheck = 0.0
    @ObservationIgnored private var synchronizer = AVSampleBufferRenderSynchronizer()
    /// Clock of the video renderer; follows `synchronizer` except right after a jump
    @ObservationIgnored private let videoClock = VideoClock()
    @ObservationIgnored private var joinTask: Task<Void, Never>?
    /// `synchronizer` has run with sound: its audio output has to be stopped before it can start elsewhere
    @ObservationIgnored private var hasAudioStarted = false
    /// The audio output needs this long to start (Apple TV over HDMI 350 ms); the sound joins that much later
    nonisolated static let audioLead = 0.45
    @ObservationIgnored var demuxer: (any MediaDemuxer)?
    /// Name of the reader for diagnostics
    @ObservationIgnored private var readerName: String?
    @ObservationIgnored var feeder: Feeder?
    @ObservationIgnored var demuxTracks: [MediaTrack] = []
    @ObservationIgnored private let audioFormats = AudioFormatCache()
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var subtitleObserver: Any?
    @ObservationIgnored public let subtitles = SubtitleStore()
    /// Image subtitles from the server per track number (`addServerSubtitles`), valid until the next open
    @ObservationIgnored private var serverSubtitles: [UInt64: ServerBitmapSubtitleTrack] = [:]
    /// Subtitle files from the server per track number (`addServerTextSubtitles`), valid until the next open
    @ObservationIgnored private var serverTexts: [UInt64: ServerTextSubtitleTrack] = [:]
    /// Chosen server track shows only entries with `forced` (automatic choice without subtitle language)
    public private(set) var subtitleForcedOnly = false
    @ObservationIgnored private var operations: Task<Void, Never>?
    @ObservationIgnored private var notificationTokens: [NSObjectProtocol] = []
    /// Playback is requested, even while the engine is still filling its buffer (`state` ready or paused)
    @ObservationIgnored public private(set) var wantsPlay = false
    @ObservationIgnored private var restartReason: String?
    @ObservationIgnored private var lastFlush: (time: Date, target: Double)?
    @ObservationIgnored private var consecutiveFlushes = 0
    /// Watchdog: last position at which the clock kept running while "playing", and when
    @ObservationIgnored private var clockMark: (spot: Double, time: Date)?
    @ObservationIgnored private var stallCount = 0
    /// This long the clock may stop while "playing" (without buffering), then the engine restarts 1 s further on
    static let stallSeconds = 5.0
    @ObservationIgnored private(set) var restarts = 0
    @ObservationIgnored private var restartReasons: [String] = []
    @ObservationIgnored private var bufferMonitor: Task<Void, Never>?
    @ObservationIgnored private var lastAhead: Double?
    @ObservationIgnored private var converter: FrameRateConverter? {
        didSet { updateTargetRate() }
    }
    @ObservationIgnored private var targetRatePlan: Double?
    /// Output rate the converter will have for this format (nil: no smoothing possible)
    static func scheduledTargetRate(_ f: VideoFormat) -> Double? {
        (try? FrameRateConverter.outputDuration(forSourceRate: f.frameRate)).map { 1 / $0.seconds }
    }

    /// Target rate by converter and idling (while idle the source rate applies, the display follows)
    private func updateTargetRate() {
        // Without a converter the plan applies (setup still running), with a converter its rate (nil while idle)
        let z = converter.map { $0.targetRate } ?? targetRatePlan
        if z != converterTargetRate { converterTargetRate = z }
        let r = converter?.idle ?? false
        if r != smoothingIdle { smoothingIdle = r }
        // Display: during temporary idling it stays at the smoothing rate (on the Apple TV every change would be
        // an HDMI switch with a black picture, at the fallback and once more at the restart); only once smoothing is
        // finally off for this playback, switch once to the original rate
        let a = r && !isSmoothingLocked ? (converter?.gridRate ?? targetRatePlan) : z
        if a != displayTargetRate { displayTargetRate = a }
    }
    /// Rate the display should be matched to ("match frame rate"): the smoothing target rate, also while it
    /// temporarily idles; nil without smoothing (then the rate of the stream)
    public private(set) var displayTargetRate: Double?
    /// Target rate of motion smoothing (output frames per second) while the converter runs; otherwise nil.
    /// Observed (stored, not computed from the converter): the playback view re-matches the display mode with it
    /// as soon as smoothing turns on or off (Owner's finding: 59.94 frames/s on a 47.95 Hz display).
    public private(set) var converterTargetRate: Double?
    /// Hard telecine reversal for MPEG-2 at 29.97 (only without smoothing)
    @ObservationIgnored private var telecinePath: InverseTelecine?
    /// Deinterlacing for MPEG-2 at 25 frames/s (only without smoothing)
    @ObservationIgnored private var deinterlacerPath: Deinterlacer?
    /// VC-1, decoded by the engine itself
    @ObservationIgnored private var vc1Path: VC1VideoPath?
    /// Method for interlaced video (default motion adaptive; `ENGINE_INTERLACING=feldverdopplung`, `=0` off)
    public var deinterlaceMethod: Deinterlacer.DeinterlaceMethod? = {
        switch ProcessInfo.processInfo.environment["ENGINE_INTERLACING"] {
        case "0", "off": return nil
        case "field_doubling": return .fieldDoubling
        default: return .motionAdaptive
        }
    }()
    /// Smoothing switched off for this file because the device could not keep up (see `SmoothingSafetyNet`)
    @ObservationIgnored private var isSmoothingLocked = false
    /// Smoothing safety net (startup, moving window, reason) and the converter's last numbers after switching
    /// off (otherwise `smoothing_numbers` would then be empty)
    @ObservationIgnored private var network = SmoothingSafetyNet()
    @ObservationIgnored private var lastConverter: FrameRateConverter.Stats?
    /// Measure start and seeking (PlaybackStart.swift)
    @ObservationIgnored let startMeter = StartMeter()
    /// Position at which `open` starts (continue watching); applies to the next open
    @ObservationIgnored private var startPosition: Double?
    /// Frames discarded according to the renderer (AVVideoPerformanceMetrics), queried every 0.5 s, for the safety net
    @ObservationIgnored private var rendererDropped: Int?
    @ObservationIgnored private var isRendererQueryRunning = false
    @ObservationIgnored private var lastRendererQuery = 0.0
    /// Processor errors from which smoothing switches off (when more than half of the calls fail)
    static let maxProcessorErrors = 24

    /// Below this lead the clock pauses, from the second it continues (seconds)
    static let stallThreshold = 0.1
    static let resumeThreshold = 1.0

    private var videoRenderer: AVSampleBufferVideoRenderer { displayLayer.sampleBufferRenderer }

    /// `audioOff`: test mode without audio (app launch argument `-audio off`, `ENGINE_AUDIO_OFF=1`): no audio renderer in
    /// the synchronizer, no AudioQueue, no access to the audio system; the clock runs on the synchronizer's clock as in
    /// the third watchdog stage. For smoothing runs on a device with a broken audio system (task Engine 23,
    /// item 2); toggle with `setAudioOffTestMode`.
    public init(audioOff: Bool = ProcessInfo.processInfo.environment["ENGINE_AUDIO_OFF"] == "1") {
        audioOffTestMode = audioOff
        if audioOff { self.audioOff = Self.audioOffTestModeText }
        VideoDecoderSupport.prewarm()
        displayLayer.videoGravity = .resizeAspect
        #if os(iOS) || os(tvOS)
        displayLayer.preventsDisplaySleepDuringVideoPlayback = true
        #endif
        // Bit-exact at rate 1.0 (spike AC-3, `engine-probe zeitstrecken`), at 0.75…2 it keeps the pitch
        audioRenderer.audioTimePitchAlgorithm = AudioRegulationCounter.algorithmFromEnvironment()
        audioRegulation.algorithm = audioRenderer.audioTimePitchAlgorithm.rawValue
        displayLayer.controlTimebase = videoClock.timebase
        videoClock.follow(synchronizer.timebase)
        if !audioOff { synchronizer.addRenderer(audioRenderer) }
        observeTime()
        bufferMonitor = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                self?.checkBuffer()
            }
        }
        if !audioOff { observeAudioOutput() }
        observeAudio()
    }

    private func observeTime() {
        timeObserver = synchronizer.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t) }
        }
        subtitleObserver = synchronizer.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.updateSubtitle(t) }
        }
    }

    /// Text in `audioOff` (diagnostics, HUD) while the test mode without audio applies
    public static let audioOffTestModeText = "Audio off (test mode)"
    /// Test mode without audio (only Debug and Release-Test set it; the engine itself knows no build type)
    public private(set) var audioOffTestMode: Bool

    /// On the Mac: read the default output device and observe switches (CoreAudio; not in the test mode without audio)
    private func observeAudioOutput() {
        #if os(macOS)
        guard audioOutput == nil else { return }
        audioDevice = AudioOutput.defaultDevice()?.name
        audioOutput = AudioOutput { [weak self] uid, name in self?.outputChanged(uid: uid, name: name) }
        #endif
    }

    /// Turn the test mode without audio on or off (control `app.audio_off`). If a file is playing, the engine restarts at
    /// the current position: on removes the audio renderer from the synchronizer (on the clock queue), off with a new
    /// renderer. If audio was already off because of a problem (`audioProblem`), the notice stays until the next file.
    public func setAudioOffTestMode(_ on: Bool) {
        guard on != audioOffTestMode else { return }
        audioOffTestMode = on
        let open = demuxer != nil && (state == .playing || state == .paused)
        if on {
            if audioOff == nil {
                let a = NonSendableBox(audioRenderer), s = NonSendableBox(synchronizer)
                tick.enqueue("remove audio (test mode)") {
                    s.value.removeRenderer(a.value, at: CMTimebaseGetTime(s.value.timebase), completionHandler: nil)
                }
            }
            audioOff = Self.audioOffTestModeText
            logSmoothingEvent("Audio off (test mode)")
        } else {
            observeAudioOutput()
            if audioOff == Self.audioOffTestModeText { restoreAudio() }
            logSmoothingEvent("Audio back on (test mode ended)")
        }
        guard open else { return }
        restartReason = on ? "Audio off (test mode)" : "Audio back on (test mode)"
        seek(to: currentTime)
    }

    /// If the audio output flushes itself (device switch), audio anew from the current time; per audio renderer
    private func observeAudio() {
        if let t = audioFlushToken { NotificationCenter.default.removeObserver(t) }
        audioFlushToken = NotificationCenter.default.addObserver(forName: .AVSampleBufferAudioRendererWasFlushedAutomatically,
                                                                 object: audioRenderer, queue: .main) { [weak self] _ in
            // Output has switched (e.g. HDMI, AirPods): re-feed audio from the current time.
            MainActor.assumeIsolated {
                guard let self, self.demuxer != nil else { return }
                // If it flushes again right after such a restart at the same position (broken frame that the check
                // does not detect), playback hangs in a loop: after the third time 1 s further on.
                let now = Date()
                if let l = self.lastFlush, now.timeIntervalSince(l.time) < 1.5, abs(self.currentTime - l.target) < 0.5 {
                    self.consecutiveFlushes += 1
                } else {
                    self.consecutiveFlushes = 1
                }
                var target = self.currentTime
                if self.consecutiveFlushes >= 3 {
                    target += 1
                    self.consecutiveFlushes = 0
                    self.restartReason = "Audio output flushes repeatedly, 1 s further"
                } else {
                    self.restartReason = "Audio output flushed automatically"
                }
                self.audioFlushes += 1
                self.lastFlush = (now, target)
                self.seek(to: target)
            }
        }
    }

    #if os(macOS)
    @ObservationIgnored private var audioOutput: AudioOutput?
    /// Name of the output device audio is currently playing on (diagnostics), and number of switches since start
    public private(set) var audioDevice: String?
    public private(set) var audioDeviceChanges = 0

    /// Default output device switched: renderer to the new device, audio anew from the current time
    private func outputChanged(uid: String?, name: String?) {
        guard uid != audioDeviceUID || audioDeviceUID == nil else { return }
        audioDevice = name
        audioDeviceChanges += 1
        let flushes = audioFlushes
        audioDeviceUID = uid
        let a = NonSendableBox(audioRenderer)
        tick.enqueue("audio device") { a.value.audioOutputDeviceUniqueID = uid }
        guard demuxer != nil, state == .playing || state == .paused else { return }
        // If the renderer does not flush itself (then the observer above re-feeds), re-feed here
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, self.audioFlushes == flushes, self.demuxer != nil else { return }
            self.restartReason = "Output device switched (\(name ?? "?"))"
            self.seek(to: self.currentTime)
        }
    }
    #endif

    private func applyBufferingProfile() {
        bufferingProfile = bufferingProfileOverride ?? (!isSourceOnNetwork ? .local : isServerAway ? .internet : serverUnderLoad ? .networkUnderLoad : .network)
        if isSourceOnNetwork || bufferingProfileOverride != nil { IOSettings.httpReadAheadBlocks = isSavingLine ? 1 : bufferingProfile.networkBlocks }
    }

    // MARK: - Opening

    /// File, playlist (.mpls) or Blu-ray folder (local or HTTP with "/" at the end).
    /// `session`: own URLSession for HTTPS with a pinned key (library server).
    /// `playlist`: for Blu-ray (folder, disc image) the playlist, e.g. from the server's catalog; otherwise the main playlist.
    /// `audioOffset`/`subtitleOffset`: offset for this file (e.g. stored per version), applies from the first frame.
    /// `display`: display size according to the server (`tech.video.display_width`/`display_height`), fallback for the
    /// aspect ratio.
    /// `fromPoint`: start right at this position (continue watching) instead of starting at 0 and seeking afterwards: the first
    /// frame comes after one restart instead of two (task Engine 20, item 3).
    public func open(url: URL, headers: [String: String] = [:], session: URLSession? = nil, playlist: String? = nil,
                     audioOffset: Double = 0, subtitleOffset: Double = 0, display: (width: Int, height: Int)? = nil,
                     fromPoint: Double? = nil, hls hlsURL: URL? = nil, companionAudio: [CompanionAudioTrack] = []) {
        companionAudioOffer = companionAudio.isEmpty ? nil : (companionAudio, headers, session)
        resetJumps()
        startPreloading()
        scenes = SceneFrames { try await MediaOpener.open(url: url, headers: headers, session: session, playlist: playlist) }
        // UHD disc image as HLS from the server (task Engine 52): AVPlayer, fallback to `url` with the own engine
        if let hlsURL {
            openHLS(HLSPath.Target(hls: hlsURL, fallback: url, header: headers, session: session, playlist: playlist,
                                audioOffset: audioOffset, subtitleOffset: subtitleOffset, display: display,
                                companionAudio: companionAudio), fromPoint: fromPoint)
            return
        }
        hlsFallback = nil   // otherwise the diagnostics show the reason of an earlier movie
        // Playback starts with angle 1; `selectAngle` reopens the same source with another one
        let new: @Sendable (Int) async throws -> any MediaDemuxer = { w in
            try await MediaOpener.open(url: url, headers: headers, session: session, playlist: playlist, angle: w)
        }
        // With companion audio, `withCompanionAudio` attaches the audio files (also after an angle change)
        openAngle = new
        startPosition = fromPoint.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
        open(description: url.isFileURL ? url.lastPathComponent : url.absoluteString, remote: !url.isFileURL, display: display,
             audioOffset: audioOffset, subtitleOffset: subtitleOffset) {
            try await new(1)
        }
    }

    /// Attaches the companion audio files to the disc image's demuxer. If none can be opened, the file plays on
    /// without companion audio (visible in `companionAudioProblem`, the source tracks remain selectable).
    private func withCompanionAudio(_ d: any MediaDemuxer) async -> any MediaDemuxer {
        guard let a = companionAudioOffer, !a.tracks.isEmpty else { return d }
        do {
            let b = try await CompanionAudioDemuxer.open(main: d, tracks: a.tracks, headers: a.header, session: a.session)
            await b.reportOnFailure { [weak self] outage, number in
                Task { @MainActor in self?.companionAudioFails(outage, number: number) }
            }
            return b
        } catch {
            companionAudioProblem = "Audio file unavailable: \(error)"
            companionAudioDisruption = .audioFileMissing
            PlaybackMetrics.log.notice("companion_audio_missing grund=\(String(describing: error), privacy: .public)")
            return d
        }
    }

    /// The audio file no longer delivers: report it visibly and fall back to the source track (DTS core, limited),
    /// otherwise keep playing without audio; never stop silently (task Engine 54, item 2)
    private func companionAudioFails(_ a: CompanionAudioFailure, number: UInt64) {
        guard selectedAudioTrack == number, hls == nil else { return }
        companionAudioFailed.insert(number)
        let source = demuxTracks.first { $0.number == number }?.derivedFrom
        let fallback = source.flatMap { q in demuxTracks.first { $0.number == q && AudioTrackChoice.isPlayable($0) } }
        companionAudioProblem = "Companion audio failed: \(a.reason)" + (fallback != nil ? " – playing the original track" : " – without audio")
        companionAudioDisruption = fallback != nil ? .failedOriginal : .failedWithoutAudio
        PlaybackMetrics.log.notice("companion_audio_failure grund=\(a.reason, privacy: .public) rueckfall=\(fallback.map { String($0.number) } ?? "-", privacy: .public)")
        restartReason = "Companion audio failed"
        selectedAudioTrack = fallback?.number
        seek(to: currentTime)
    }

    /// Number of angles of the current file (Blu-ray, DVD; 1 without) and the one played (from 1)
    public private(set) var angleCount = 1
    public private(set) var angle = 1
    /// Last error when switching the angle (diagnostics)
    public private(set) var angleError: String?
    @ObservationIgnored var openAngle: (@Sendable (Int) async throws -> any MediaDemuxer)?

    /// Recreate server image tracks (schedule with `?angle=`), e.g. after an angle change
    @ObservationIgnored private var makeServerTrack: (@MainActor (URL) -> ServerBitmapSubtitleTrack)?

    private func configureServerTrack(_ track: ServerBitmapSubtitleTrack, number: UInt64) -> ServerBitmapSubtitleTrack {
        track.loaded = { [weak self] in
            Task { @MainActor in
                guard let self, self.selectedSubtitleTrack == number else { return }
                self.updateSubtitle(self.clockTime())
            }
        }
        return track
    }

    /// Schedule URL for an angle: `angle=n` from 2, none for 1 (as older servers know it)
    nonisolated static func withAngle(_ url: URL, _ w: Int) -> URL {
        guard var k = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return url }
        var q = (k.queryItems ?? []).filter { $0.name != "angle" }
        if w > 1 { q.append(URLQueryItem(name: "angle", value: String(w))) }
        k.queryItems = q.isEmpty ? nil : q
        return k.url ?? url
    }

    /// Switch angle (from 1): reopen the same source with the angle and continue at the current position. Tracks and
    /// chapters are the same for all angles (Blu-ray: STN per PlayItem, DVD: title); chosen tracks stay.
    public func selectAngle(_ n: Int) {
        guard hls == nil, n != angle, (1...max(1, angleCount)).contains(n), let new = openAngle else { return }
        let fromPoint = currentTime
        enqueue { [self] in
            do {
                let d = await withCompanionAudio(try await new(n))
                await stopFeeder()
                demuxer = d
                angle = await d.info.playedAngle
                angleError = nil
                // Server image subtitles for the new angle (schedule and images with ?winkel=)
                if let newTrack = makeServerTrack {
                    for (nr, old) in serverSubtitles {
                        old.stop()
                        serverSubtitles[nr] = configureServerTrack(newTrack(Self.withAngle(old.scheduleURL, angle)), number: nr)
                    }
                    subtitleImage = nil
                }
                restartReason = "Angle \(angle)"
            } catch {
                if Task.isCancelled { return }
                angleError = "\(error)"
            }
        }
        seek(to: fromPoint)
    }

    public func open(source: any ByteSource, audioOffset: Double = 0, subtitleOffset: Double = 0) {
        openAngle = nil
        companionAudioOffer = nil
        startPosition = nil
        resetJumps()
        startPreloading()
        scenes = SceneFrames { try await Demuxers.open(source) }
        open(description: source.description, remote: source.isRemote, display: nil, audioOffset: audioOffset, subtitleOffset: subtitleOffset) {
            try await Demuxers.open(source)
        }
    }

    /// Description of the most recently opened source (file name or URL), for `open`: another source clears the picture
    private var lastOpened: String?

    /// When opening also clear the displayed frame: only for a source different from the last one
    nonisolated static func removeFrameOnOpen(last: String?, new: String) -> Bool { last != nil && last != new }

    private func open(description: String, remote: Bool, display: (width: Int, height: Int)?, audioOffset audio: Double,
                      subtitleOffset ut: Double, _ make: @escaping @Sendable () async throws -> any MediaDemuxer) {
        startMeter.begin("open", target: startPosition ?? 0)
        startMeasurement()
        enqueue { [self] in
            hlsStop()
            displayHint = display
            isSourceOnNetwork = remote
            applyBufferingProfile()
            aspectRatioFromServer = false
            audioFlushes = 0
            audioOffset = Self.normalizedOffset(audio)
            subtitleOffset = Self.normalizedOffset(ut)
            await stopFeeder()
            audioBefore = (0, 0)
            reportMeasurement(converter)
            switcher = nil
            converter?.invalidate()
            converter = nil
            discardPrepared()
            telecinePath?.invalidate()
            telecinePath = nil
            deinterlacerPath?.invalidate()
            deinterlacerPath = nil
            vc1Path?.invalidate()
            vc1Path = nil
            setClock(0, time: .zero, "open")
            restoreAudio()
            stallTimes = []; firstStalls = []
            audioDeviceReselected = false; firstIOCycle = nil
            smoothingPowerSavingIdle = false
            smoothingComparisonOff = false
            // Another source: the displayed frame goes too (finding Apple TV 17: otherwise diagnostics and screenshot
            // named the size and picture of the previous title until the first new frame, "gezeigt 720x576" for tit-1170).
            // The same source again (reopen) keeps it so that no black picture stands in between.
            empty(removeFrame: Self.removeFrameOnOpen(last: lastOpened, new: description))
            lastOpened = description
            // Only once clock and flush are through does the new feeder read (otherwise a late flush would empty its audio)
            if !(await tick.run("open", {})) { logSmoothingEvent("Clock queue hangs while opening (\(tick.snapshot.running ?? "?"))") }
            state = .loading
            do {
                #if os(iOS) || os(tvOS)
                try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
                try? AVAudioSession.sharedInstance().setSupportsMultichannelContent(true)
                try? AVAudioSession.sharedInstance().setActive(true)
                #endif
                // Formats apply per file: track numbers (TS PID 4352, MKV 2) repeat between files
                audioFormats.reset()
                companionAudioProblem = nil
                companionAudioDisruption = nil
                companionAudioFailed = []
                let d = await withCompanionAudio(try await make())
                var mtracks = await d.tracks
                let info = await d.info
                demuxer = d
                readerName = await Demuxers.reader(d)
                // Film on an HD DVD: 24 frames/s behind the 29.97 of the container (display mode, times)
                let vc1 = mtracks.firstIndex { $0.kind == .video && $0.isEnabled && VideoDecoderSupport.codec(of: $0) == .vc1 }
                var vc1Finding: VC1Probe.Finding?
                if let vc1 { vc1Finding = await VC1Probe.examine(d, track: mtracks[vc1]) }
                if let vc1, vc1Finding == .film { mtracks[vc1].defaultDuration = VC1Probe.filmDuration }
                demuxTracks = mtracks
                angleCount = max(1, info.angle)
                angle = max(1, info.playedAngle)
                angleError = nil
                title = info.title ?? description
                duration = info.duration?.seconds ?? 0
                chapters = await d.chapters
                currentTime = 0
                stalls = 0
                hitchStart = nil; lastHitchMs = nil; hitchMsSum = 0
                restarts = 0
                restartReasons = []
                stallCount = 0
                isSmoothingLocked = false; setupFailed = nil
                network.new(); lastConverter = nil
                smoothingDecision = nil
                targetRatePlan = nil
                smoothingLog = []
                modeOverride = nil
                overBudgetSince = nil
                subtitles.reset()
                for s in serverSubtitles.values { s.stop() }
                serverSubtitles = [:]
                for s in serverTexts.values { s.stop() }
                serverTexts = [:]
                subtitleForcedOnly = false
                subtitleText = nil
                subtitleImage = nil
                // Without a choice show only forced subtitles (text or PGS), preferably in the language of the audio track
                selectedSubtitleTrack = Self.forcedSubtitle(mtracks)

                let video = mtracks.first { $0.kind == .video && $0.isEnabled }
                videoTrack = video?.number
                videoFormat = nil
                var videoError: String?
                if let video, let c = VideoDecoderSupport.codec(of: video), !(await VideoDecoderSupport.isAvailableOffMain(c)) {
                    // MPEG-2 on tvOS/iOS: VideoToolbox has no decoder (VideoDecoderSupport)
                    videoError = "no decoder on this device"
                } else if vc1Finding == .interlaced {
                    videoError = "interlaced VC-1 is not supported"
                } else if let video {
                    do {
                        var f = try VideoFormatFactory.make(for: video)
                        // Neither container nor VUI state an aspect ratio: the server's (display_width/display_height)
                        if let a = displayHint, let g = f.withDisplaySize(width: a.width, height: a.height) {
                            f = g
                            aspectRatioFromServer = true
                        }
                        let st = f.vc1Headers != nil ? noErr : DecoderProbe.sessionStatus(for: f.formatDescription)
                        if st == noErr {
                            videoFormat = f
                            // Choose right away with the format so that the display (match frame rate, tvOS criteria) switches
                            // once to the planned output rate and not first to the source rate and then to 59.94
                            let e = decision(f)
                            smoothingDecision = e
                            targetRatePlan = e.mode != .off && !pictureInPicture ? Self.scheduledTargetRate(f) : nil
                            updateTargetRate()
                            // Set up the converter in the background right now, alongside audio, subtitles and seeking
                            // (finding afd5091-5: first start with smoothing 327 ms just for the setup)
                            if e.mode != .off, !isSmoothingLocked, !pictureInPicture { prepareConverter(f, e.mode) }
                        } else {
                            videoError = "No decoder on this device (\(DecoderProbe.name(of: st)) \(st))"
                        }
                    } catch { videoError = "\(error)" }
                }
                videoProblem = videoError.map { "\(video.map(videoCodecName) ?? "Video"): \($0)" }
                tracks = mtracks.map { summary($0, videoError: $0.number == video?.number ? videoError : nil) }
                let choice = AudioTrackChoice.choose(mtracks)
                selectedAudioTrack = choice.track
                audioChoice = choice.reason
                // A movie without video is not playable even if the audio would work (MPEG-2 on tvOS/iOS)
                if let video, videoFormat == nil {
                    state = .failed("\(videoCodecName(video)): \(AudioTrackChoice.needsConverter) (\(videoError ?? "no decoder"))")
                    return
                }
                if videoFormat == nil && selectedAudioTrack == nil {
                    state = .failed(videoError ?? "No playable track")
                    return
                }
                state = .ready
                wantsPlay = false
                startMeter.ready()
                // Start position (continue watching): start right there instead of at 0 and seeking afterwards
                let fromPoint = Self.startPoint(fromPoint: startPosition, duration: duration)
                startPosition = nil
                if fromPoint > 0 { currentTime = fromPoint; restartReason = "Start" }
                await restart(at: Nanoseconds.from(seconds: fromPoint))
            } catch {
                // Cancelled (close): not an error, the next operation sets the state
                if !Task.isCancelled { state = .failed("\(error)") }
            }
        }
    }

    /// Where `open(fromPoint:)` starts. If the position lies past the end (progress of a longer version, demo progress on a short
    /// test medium) or in the last second, playback begins at 0, as formerly when seeking after opening
    /// (`p < duration - 1`): otherwise it would stop at the end, and the progress would report the title as watched.
    nonisolated static func startPoint(fromPoint: Double?, duration: Double) -> Double {
        guard let fromPoint, fromPoint > 0, fromPoint.isFinite else { return 0 }
        if duration > 0, fromPoint >= duration - 1 { return 0 }
        return fromPoint
    }

    // MARK: - Playback metrics

    /// One-second tick of the metrics; runs as long as the engine lives, measures only with an open file
    private func startMeasurement() {
        meter.reset()
        guard measurementLoop == nil else { return }
        measurementLoop = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                await self.measureSecond()
            }
        }
    }

    private func measureSecond() async {
        switch state {
        case .loading, .ready, .playing, .paused: break
        default:
            measuredValues = nil
            meter.reset()
            return
        }
        let now = clockTime().seconds
        var e = PlaybackMeter.Engine(position: now.isFinite ? now : currentTime, state: Self.shortState(state))
        if let s = feeder?.snapshot {
            e.frameQueue = s.videoQueued
            e.audioQueueDepth = s.audioQueued
            // Only from the first packet since opening/seeking: before that lastVideoPTS is 0, and after a jump to
            // 900 s that gave "-900 s lead" (measurement run Engine 53, Blu-ray on the A10X)
            if feeder?.hasVideo == true, s.videoEnqueued + s.videoQueued > 0 { e.frameLead = s.lastVideoPTS.seconds - e.position }
            if feeder?.hasAudio == true, s.audioEnqueued + s.audioQueued > 0 { e.audioLead = s.lastAudioEnd.seconds - e.position }
        }
        e.hitches = stalls
        e.hitchMs = hitchMsSum + (hitchStart.map { (ProcessInfo.processInfo.systemUptime - $0) * 1000 } ?? 0)
        e.lastHitchMs = lastHitchMs
        e.wasBuffering = isBuffering
        e.aheadBlocks = isSourceOnNetwork ? IOSettings.httpReadAheadBlocks : 0
        e.blockMB = isSourceOnNetwork ? 4 : 1
        e.discarded = await rendererFrameMetrics()?.dropped
        if let h = hls {
            // HLS: numbers from the system's access log (AVPlayer does network and demux; the broker counts the network)
            let p = h.proto()
            e.discarded = p.discarded
            e.frameLead = p.reserveS
            e.audioLead = p.reserveS
            e.state = "hls-" + e.state
            e.aheadBlocks = 0
        }
        guard let w = meter.measure(e) else { return }
        measuredValues = w
        if Self.metricsLog { PlaybackMetrics.log.notice("\(w.line, privacy: .public)") }
    }

    nonisolated static func shortState(_ s: State) -> String {
        switch s {
        case .idle: "empty"
        case .loading: "loading"
        case .ready: "ready"
        case .playing: "playing"
        case .paused: "pause"
        case .ended: "end"
        case .failed: "error"
        }
    }

    public func close() {
        // Cancel running and waiting operations (docs/engine-nebenlaeufigkeit.md, V3): an open or seek waiting on the
        // network (file in motion up to 5 min, reconnect up to 60 s, restart with notice) would otherwise hold up
        // closing and every subsequent open of the same engine that long
        operations?.cancel()
        resetJumps()
        scenes = nil
        enqueue { [self] in
            hlsStop()
            await stopFeeder()
            reportMeasurement(converter)
            switcher?.cancel(); switcher = nil
            converter?.invalidate()
            converter = nil
            discardPrepared()
            telecinePath?.invalidate()
            telecinePath = nil
            deinterlacerPath?.invalidate()
            deinterlacerPath = nil
            vc1Path?.invalidate()
            vc1Path = nil
            activeSmoothing = .off
            smoothingDecision = nil
            targetRatePlan = nil
            updateTargetRate()
            setClock(0, time: .zero, "close")
            empty(removeFrame: true)
            demuxer = nil
            subtitleText = nil
            subtitleImage = nil
            subtitles.reset()
            for s in serverSubtitles.values { s.stop() }
            serverSubtitles = [:]
            for s in serverTexts.values { s.stop() }
            serverTexts = [:]
            subtitleForcedOnly = false
            tracks = []
            chapters = []
            videoFormat = nil
            state = .idle
        }
    }

    // MARK: - Control

    public func play() {
        if hls != nil { hlsPlay(); return }
        guard demuxer != nil else { return }
        wantsPlay = true
        if state == .ended {
            seek(to: 0)
            return
        }
        guard !isSeeking else { return }
        isBuffering = false
        applyRate(playbackRate, "play")
        state = .playing
    }

    public func pause() {
        if hls != nil { hlsPause(); return }
        wantsPlay = false
        isBuffering = false
        applyRate(0, "pause")
        if state == .playing { state = .paused }
    }

    @ObservationIgnored private var isAway = false

    /// The app leaves the screen (tvOS always, iOS without Picture in Picture): pause and keep the position. The system
    /// suspends the app a moment later and closes its connections; that time does not count as "server gone".
    public func enterBackground() {
        guard !isAway else { return }
        isAway = true
        NetworkReconnect.shared.setAway(true)
        if wantsPlay || state == .playing { pause() }
    }

    /// Back on the screen: the film waits, paused, at the same position. Read and fill the renderers anew, because
    /// connections and prepared pictures may be gone after the suspension.
    public func enterForeground() {
        guard isAway else { return }
        isAway = false
        NetworkReconnect.shared.setAway(false)
        guard hls == nil, demuxer != nil, state == .paused, !isSeeking else { return }
        restartReason = "Back from the background"
        seek(to: currentTime)
    }

    /// Set the synchronizer's rate and count every actual change (spike AC-3)
    private func applyRate(_ r: Float, _ reason: String, forBuffering: Bool = false) {
        let old = clockRate
        clockRate = r
        if videoClock.isFree {
            endFreeRun(rate: r)
        } else {
            let s = NonSendableBox(synchronizer)
            if r > 0 { hasAudioStarted = true }
            tick.enqueue("rate \(r) \(reason)") { s.value.rate = r }
        }
        if old == 0, r > 0 {
            network.warmup(reason, now: ProcessInfo.processInfo.systemUptime)
            startMeter.clockRunning(time: clockTime().seconds)
        }
        if r == 0 { startMeter.clockStopped() }
        if old != r {
            audioRegulation.count(.rate, near: clockTime().seconds, "\(old)→\(r) \(reason)", forBuffering: forBuffering)
        }
    }

    /// Clock time directly from the timebase (without the synchronizer, see `clockRate`)
    private func clockTime() -> CMTime {
        if let h = hls { return h.attachPlayer.currentTime() }
        return videoClock.isFree ? videoClock.time : CMTimebaseGetTime(synchronizer.timebase)
    }

    /// Flush the renderers, on the clock queue after the previously set clock
    private func empty(removeFrame: Bool = false) {
        let v = NonSendableBox(videoRenderer), a = NonSendableBox(audioRenderer), withAudio = audioOff == nil
        tick.enqueue("flush") {
            if removeFrame { v.value.flush(removingDisplayedImage: true, completionHandler: nil) } else { v.value.flush() }
            // Without audio the renderer does not hang off the synchronizer; do not touch it (no AudioQueue)
            if withAudio { a.value.flush() }
        }
    }

    /// Check power saving (task Engine 24, item 2; power since Engine 21): idle without restart and without fallback,
    /// restart as soon as there is no reason anymore; if this file's choice was "off" because of power, choose again at
    /// the position.
    /// The display always applies (also with a fixed choice: nobody sees the picture), thermals and power only with
    /// automatic mode.
    private func checkPowerSaving() {
        var s = SmoothingPowerSaving(display: displayHidden, thermal: SmoothingPowerSaving.currentThermal())
        if let p = autoSmoothing?.platform {
            let stream = SmoothingPower.now()
            if stream != smoothingPower { smoothingPower = stream }
            s.stream = stream.reason(p)
            // Range instead of threshold: if the battery with smoothing does not last to the end, it idles (with the
            // consumption measured on this device; without a measurement only the rule above applies)
            var rangeAvailable = false
            if s.stream == nil, p == .iOS, duration > 0 {
                let rest = max(0, duration - currentTime) / 60
                s.stream = BatteryRange.reason(battery: stream.battery, onPower: stream.onPower, consumption: powerConsumption, remainingMinutes: rest,
                                                isIdle: smoothingPowerSavingIdle && smoothingRangeIdle)
                rangeAvailable = s.stream != nil
            }
            if rangeAvailable != smoothingRangeIdle { smoothingRangeIdle = rangeAvailable }
        } else {
            s.thermal = "nominal"
        }
        if s.stream != smoothingPowerReason { smoothingPowerReason = s.stream }
        if s != smoothingPowerSaving { smoothingPowerSaving = s }
        switch s.step(isIdle: smoothingPowerSavingIdle, converter: converter != nil,
                         offDueToPower: smoothingDecision?.dueToPower == true) {
        case .none:
            // Reason changed (e.g. power -> window hidden), idling stays: only update the text
            if smoothingPowerSavingIdle, let g = s.reason { smoothingProblem = Self.powerSavingText(s, g) }
        case .resting:
            smoothingPowerSavingIdle = true
            converter?.idle = true
            smoothingProblem = Self.powerSavingText(s, s.reason ?? "")
            updateTargetRate()
            logSmoothingEvent("Idle: \(s.reason ?? "")")
        case .warmRestart:
            smoothingPowerSavingIdle = false
            if network.snapshot.verdict != "idle" { converter?.idle = false }
            smoothingProblem = network.snapshot.verdict == "idle" ? network.snapshot.reason : nil
            network.warmup("power_saving", now: ProcessInfo.processInfo.systemUptime)
            updateTargetRate()
            logSmoothingEvent("Power saving over, restart")
        case .reselect:
            guard demuxer != nil, !isSeeking else { return }
            restartReason = "Power back to normal, smoothing"
            seek(to: currentTime)
        }
    }

    /// Text for `smoothingProblem` during power saving (power as before "save battery")
    nonisolated static func powerSavingText(_ s: SmoothingPowerSaving, _ g: String) -> String {
        let purpose = s.stream != nil ? "save battery" : SmoothingPowerSaving.isThermalTooHot(s.thermal) ? "cool device" : "not visible"
        return "\(g): smoothing idle (\(purpose))"
    }

    /// New audio renderer with the engine's settings (not read from the old one: it may hang)
    private func newAudioRenderer() -> AVSampleBufferAudioRenderer {
        let r = AVSampleBufferAudioRenderer()
        r.audioTimePitchAlgorithm = AudioRegulationCounter.algorithmFromEnvironment()
        r.volume = volume
        #if os(macOS)
        if let uid = audioDeviceUID { r.audioOutputDeviceUniqueID = uid }
        #endif
        return r
    }

    /// Finding 3: the audio output hangs (a call on the clock queue does not return) or the clock stood still twice
    /// in one minute. Smoothing off for this playback, wait until the hanging call is back (the system gives up
    /// after about 10 s; the main thread stays free), then insert a new audio renderer and restart at `target`.
    /// If the queue does not get free within 30 s, playback ends with a notice instead of in a loop.
    private func renewAudioPath(reason: String, target: Double, smoothingOff: Bool = true) {
        guard !audioPathInProgress else { return }
        audioPathInProgress = true
        audioPathRenewals += 1
        logSmoothingEvent("New audio path (\(reason))")
        // With an impaired audio device (reselection) smoothing stays: it is not the cause there
        if smoothingOff, !isSmoothingLocked, converter != nil || (smoothingDecision?.mode ?? .off) != .off {
            isSmoothingLocked = true
            lastConverter = converter?.statsSnapshot
            smoothingProblem = "\(reason): smoothing off until the end, new audio path"
            updateTargetRate()
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            var freeSpace = false
            for _ in 0..<6 where !freeSpace { freeSpace = await self.tick.run("wait for audio", limit: 5, {}) }
            guard freeSpace else {
                self.audioPathInProgress = false
                self.logSmoothingEvent("Clock queue blocked for 30 s")
                self.wantsPlay = false
                self.state = .failed("System audio output hangs (\(self.tick.snapshot.running ?? "?")). Please restart playback.")
                return
            }
            if self.audioOff == nil {
                let old = NonSendableBox(self.audioRenderer), new = NonSendableBox(self.newAudioRenderer()), s = NonSendableBox(self.synchronizer)
                _ = await self.tick.run("new audio") {
                    s.value.removeRenderer(old.value, at: CMTimebaseGetTime(s.value.timebase), completionHandler: nil)
                    s.value.addRenderer(new.value)
                }
                self.audioRenderer = new.value
                self.observeAudio()
            }
            self.audioPathInProgress = false
            self.restartReason = reason
            self.seek(to: target)
        }
    }

    /// Third stall within one minute: continue without audio (audio renderer removed, the video runs on the
    /// synchronizer's clock), with a notice in the diagnostics. The next file gets an audio path again.
    private func continueWithoutAudio(reason: String, target: Double, problem: AudioProblem = .notResponding) {
        guard audioOff == nil else { restartReason = reason; seek(to: target); return }
        audioOff = "\(reason): continuing without audio"
        audioProblem = problem
        measurementRunState()
        logSmoothingEvent("without audio (\(reason))")
        let a = NonSendableBox(audioRenderer), s = NonSendableBox(synchronizer)
        tick.enqueue("remove audio") { s.value.removeRenderer(a.value, at: CMTimebaseGetTime(s.value.timebase), completionHandler: nil) }
        restartReason = audioOff
        seek(to: target)
    }

    /// After this many seconds without an advancing clock (rate > 0, not buffering, with audio) the first IO cycle
    /// counts as missing. In normal flow the clock runs immediately after a restart (the preroll is done before);
    /// 1.5 s is far from that and a third of the watchdog (5 s). `ENGINE_AUDIO_IO_DEADLINE_S`, 0 = off.
    static let firstIOCycleS = ProcessInfo.processInfo.environment["ENGINE_AUDIO_IO_DEADLINE_S"].flatMap(Double.init) ?? 1.5

    /// Check the audio device and act on it (`AudioDeviceStep`): fine or not checkable -> `otherwise` (the watchdog's
    /// stage as before); impaired -> reselect the output device (default device again, new renderer) and check once
    /// more after the restart; still impaired afterwards -> continue without audio with a notice.
    private func checkAudioDevice(occasion: String, target: Double, otherwise: @escaping @MainActor () -> Void) {
        guard let checker = audioDeviceChecker, !isAudioDeviceCheckRunning else { otherwise(); return }
        isAudioDeviceCheckRunning = true
        Task { @MainActor [weak self] in
            let p = await checker.check(occasion: occasion)
            guard let self else { return }
            self.isAudioDeviceCheckRunning = false
            self.rememberAudioDeviceCheck(p)
            switch AudioDeviceStep.forValue(p.finding, alreadyReselected: self.audioDeviceReselected) {
            case .unchanged:
                otherwise()
            case .reselectDevice:
                self.audioDeviceReselected = true
                self.reselectOutputDevice(p)
                self.renewAudioPath(reason: "Audio output \(p.finding.rawValue) (\(p.device ?? "?")): output device reselected", target: target,
                                    smoothingOff: false)
                self.checkAfterReselect()
            case .withoutAudioWithNotice:
                self.continueWithoutAudio(reason: "Audio output not responding (\(p.finding.rawValue), \(p.device ?? "?"))", target: target)
            }
        }
    }

    /// After the reselection: is the clock running again? Otherwise check once more, impaired -> without audio with notice
    private func checkAfterReselect() {
        Task { @MainActor [weak self] in
            // Wait until the new audio path is set up (at most 30 s, like tonWegErneuern), then the deadline
            for _ in 0..<300 {
                guard let self, self.audioPathInProgress || self.isSeeking else { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            try? await Task.sleep(for: .seconds(Self.firstIOCycleS))
            guard let self, self.audioOff == nil, self.state == .playing, !self.isBuffering, self.clockRate > 0 else { return }
            let before = self.clockTime().seconds
            try? await Task.sleep(for: .milliseconds(300))
            guard self.clockTime().seconds - before < 0.05 else { return }   // Clock runs: the reselection helped
            self.checkAudioDevice(occasion: "after_reselection", target: self.clockTime().seconds) {}
        }
    }

    /// Reselect the output device: the default device again (UID from the check, otherwise the system default). The
    /// system setting itself stays untouched; the new renderer connects freshly to the device.
    private func reselectOutputDevice(_ p: AudioDeviceCheck) {
        #if os(macOS)
        audioDeviceUID = p.uid
        audioDevice = p.device ?? audioDevice
        #endif
        logSmoothingEvent("Output device reselected (\(p.device ?? "default"), \(p.finding.rawValue))")
    }

    private func rememberAudioDeviceCheck(_ p: AudioDeviceCheck) {
        audioDeviceChecks.append(p)
        if audioDeviceChecks.count > 6 { audioDeviceChecks.removeFirst() }
        logSmoothingEvent("Audio device \(p.occasion): \(p.finding.rawValue)\(p.samples.map { String(format: ", %.0f samples", $0) } ?? "")")
    }

    /// New file after "without audio": an audio path again
    private func restoreAudio() {
        guard audioOff != nil else { return }
        if audioOffTestMode {
            // Test mode: no audio path; a problem of the previous file no longer applies
            audioOff = Self.audioOffTestModeText
            audioProblem = nil
            return
        }
        audioOff = nil
        audioProblem = nil
        let new = NonSendableBox(newAudioRenderer()), s = NonSendableBox(synchronizer)
        tick.enqueue("insert audio") { s.value.addRenderer(new.value) }
        audioRenderer = new.value
        observeAudio()
    }

    /// The first four stalls with state for diagnostics (why did the clock stop first?)
    private func recordStall(_ level: StallLevel, _ s: Feeder.Snapshot, _ now: Double) {
        guard firstStalls.count < 4 else { return }
        let ws = converter?.statsSnapshot
        var t = String(format: "%.1f s %@: video %d in the queue, read up to +%.2f s; audio %d in the queue, %d enqueued, read up to +%.2f s",
                       now, level.rawValue, s.videoQueued, s.lastVideoPTS.seconds - now, s.audioQueued, s.audioEnqueued,
                       s.lastAudioEnd.seconds - now)
        let ts = tick.snapshot
        // Two separate watchdogs (finding 556e014-4 read "0 overdue" as the processor watchdog): the clock queue counts
        // synchronizer calls over its limit, smoothing counts processor calls over 500 ms (`overdue_calls`)
        t += "; clock queue \(ts.running.map { "hangs in \($0) since \(ts.runningSinceS ?? 0) s" } ?? "free"), clock calls overdue \(ts.overdue), max \(ts.durationMsMax) ms"
        if let ws {
            t += String(format: "; smoothing %@ output %d, processor calls overdue %d, emergency mode %d, idle %@", ws.outputFormat,
                        ws.emitted, ws.overdueCalls, ws.emergencyPairs, ws.idle ? "yes" : "no")
        }
        if let v = rendererDropped { t += "; renderer discarded \(v)" }
        firstStalls.append(t)
    }

    /// Set the clock (time and rate at once: opening, seeking, restarting) and count it
    private func setClock(_ r: Float, time: CMTime, _ reason: String) {
        clockRate = r
        if r > 0 { hasAudioStarted = true }
        let s = NonSendableBox(synchronizer), v = videoClock, wasFree = v.isFree
        tick.enqueue("takt \(r) \(reason)") {
            s.value.setRate(r, time: time)
            if wasFree { v.follow(s.value.timebase) }
        }
        if r > 0 { startMeter.clockRunning(time: time.seconds) } else { startMeter.clockStopped() }
        // First IO cycle: if the clock with audio is not running after `firstIOCycleS`, check the audio device (instead
        // of only after three watchdog stalls)
        firstIOCycle = r > 0 && audioOff == nil && audioDeviceChecker != nil
            ? (time.seconds, Date().addingTimeInterval(Self.firstIOCycleS)) : nil
        // New feeder (start, seek, restart): counters start at 0, the safety net with a startup
        network.warmup(reason, now: ProcessInfo.processInfo.systemUptime)
        audioRegulation.count(.tick, near: time.seconds, "\(r) \(reason)")
    }

    /// Measurement (run AL, residual jitter): advance the timebase by `seconds` without changing the rate. Shifts the
    /// phase of the frames against the display's clock; the audio jumps by the same time (only for measurement runs).
    public func shiftClock(_ seconds: Double) {
        guard state == .playing, clockRate != 0 else { return }
        setClock(clockRate, time: clockTime() + CMTime(seconds: seconds, preferredTimescale: 1_000_000), "phase")
    }

    public func togglePlayPause() {
        state == .playing ? pause() : play()
    }

    /// Seeking via the cues: jump to the keyframe before, then decode invisibly up to the target time.
    public func seek(to seconds: Double) {
        dropCollectedJump()
        if hls != nil { hlsSeek(seconds); return }
        let target = max(0, duration > 0 ? min(seconds, duration) : seconds)
        startMeter.seekRequested(target: target)
        currentTime = target
        // Otherwise a play() right after still takes the state for "ended" and seeks back to 0
        if state == .ended { state = .paused }
        seekNumber &+= 1
        let number = seekNumber
        enqueue { [self] in
            // A newer seek is already waiting: only the last target counts, the ones in between are never opened
            guard number == seekNumber else { return }
            await restart(at: Nanoseconds.from(seconds: target))
            if number == seekNumber { seekLanded = number }
        }
    }

    /// Jump relative to the current position. Several in quick succession are collected into one (`collectJump`).
    public func skip(by seconds: Double) { collectJump(by: seconds) }

    // MARK: Collected jumps

    /// Jumps being collected: where they started and where they lead. The film keeps running until `commitJump`.
    public struct PendingJump: Sendable, Equatable {
        public var origin: Double
        public var target: Double
        /// Waits for a confirmation (searching on the timeline) instead of jumping by itself
        public var waits: Bool
    }

    /// Diagnostics: duration of the last jump (HLS)
    public private(set) var lastJump: String?
    public private(set) var pendingJump: PendingJump?
    /// Target of the last jump by hand that was carried out (a canceled one does not count)
    @ObservationIgnored public private(set) var lastJumpTarget: Double?
    /// A seek is under way, or requested and not there yet
    public var isJumping: Bool { isSeeking || seekLanded != seekNumber }
    /// Position before the last far jump, for "Back to …"; disappears after `returnWindow` seconds
    public private(set) var returnPoint: Double?
    /// Jumps in a row: where the first one started and where the last one leads. Ends this long after the last press, once
    /// the film is there.
    public private(set) var jumpSeries: PendingJump?
    public nonisolated static let seriesWindow = 1.6
    /// From this distance on a jump can be undone
    public nonisolated static let farJump = 30.0
    public nonisolated static let returnWindow = 30.0
    /// After a jump that ran dry the clock waits for this reserve (seconds) instead of `BufferingProfile.next`
    nonisolated static let jumpReserve = 0.8
    /// This long after a jump the reserve may still be small
    nonisolated static let jumpGrace = 5.0
    /// A jump by hand lands on the nearest entry point within this distance: nothing has to be decoded in advance
    nonisolated static let jumpTolerance: Nanoseconds = 1_000_000_000

    /// Jumps the viewer may make next, most likely first; their data is fetched in advance (`preloadJumps`)
    public struct JumpHints: Sendable, Equatable {
        /// Seconds from the current position
        public var steps: [Double]
        /// Positions in the film (focused chapter or scene)
        public var positions: [Double]
        public init(steps: [Double] = [10, -10], positions: [Double] = []) { self.steps = steps; self.positions = positions }
        /// Once and twice `step` in both directions, forward first
        public static func around(_ step: Int) -> [Double] { [step, -step, 2 * step, -2 * step].map(Double.init) }
    }

    @ObservationIgnored public var jumpHints = JumpHints() {
        didSet {
            guard jumpHints != oldValue else { return }
            // The marked chapter comes before the pictures of the others
            if !jumpHints.positions.isEmpty, jumpHints.positions != oldValue.positions, hls == nil, preloadsJumps { scenes?.pause() }
            Task { [weak self] in await self?.preloadJumps() }
        }
    }
    @ObservationIgnored private var preloadTask: Task<Void, Never>?
    /// Until then (system time) the reserve after a jump may still be small
    @ObservationIgnored private var graceUntil = 0.0

    @ObservationIgnored private var seriesTask: Task<Void, Never>?
    /// Entry points whose data `preloadJumps` asked for last
    @ObservationIgnored private var loadedEntries: [Nanoseconds] = []
    /// Playback reads little ahead for the moment (`saveLineForSeries`)
    @ObservationIgnored private var isSavingLine = false
    @ObservationIgnored private var lineTask: Task<Void, Never>?
    /// Last step of the running series
    @ObservationIgnored private var seriesStep = 0.0
    @ObservationIgnored private var returnTask: Task<Void, Never>?
    /// Number of the last requested and of the last completed seek
    @ObservationIgnored private var seekNumber = 0
    @ObservationIgnored private var seekLanded = 0
    /// The next restart comes from a jump by hand
    @ObservationIgnored private var isQuickRestart = false

    /// Target of a further jump from `from`: inside the film, not on its very last seconds
    nonisolated static func jumpTarget(from: Double, by seconds: Double, duration: Double) -> Double {
        let t = max(0, from + seconds)
        guard duration > 0 else { return t }
        // Already closer to the end than 5 s: do not jump back
        return min(t, max(min(from, duration), duration - 5))
    }

    /// Jump by `seconds`, at once: every press of a series counts from the target of the previous one.
    /// `waits`: only move the target; `commitJump` carries it out (searching on the timeline).
    public func collectJump(by seconds: Double, waits: Bool = false) {
        guard seconds.isFinite, state != .idle, state != .loading else { return }
        if waits {
            let origin = pendingJump?.origin ?? currentTime
            let from = pendingJump?.target ?? currentTime
            pendingJump = PendingJump(origin: origin, target: Self.jumpTarget(from: from, by: seconds, duration: duration), waits: true)
            Task { [weak self] in await self?.preloadJumps() }
            return
        }
        let running = jumpSeries
        let from = running?.target ?? currentTime
        let target = Self.jumpTarget(from: from, by: seconds, duration: duration)
        jump(to: target, from: running?.origin)
        jumpSeries = PendingJump(origin: running?.origin ?? from, target: target, waits: false)
        seriesStep = seconds
        if running != nil { saveLineForSeries() }
        Task { [weak self] in await self?.preloadJumps() }
        seriesTask?.cancel()
        seriesTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.seriesWindow))
            while !Task.isCancelled, self?.isJumping == true { try? await Task.sleep(for: .milliseconds(50)) }
            guard !Task.isCancelled else { return }
            self?.jumpSeries = nil
        }
    }

    private func saveLineForSeries() {
        guard hls == nil, preloadsJumps else { return }
        isSavingLine = true
        IOSettings.httpReadAheadBlocks = 1
        feeder?.leadLimit = Self.seriesLead
        lineTask?.cancel()
        lineTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.seriesLeadTime))
            while !Task.isCancelled, self?.isJumping == true { try? await Task.sleep(for: .milliseconds(10)) }
            guard !Task.isCancelled else { return }
            self?.useWholeLine()
        }
    }

    private func useWholeLine() {
        lineTask?.cancel()
        guard isSavingLine else { return }
        isSavingLine = false
        feeder?.leadLimit = nil
        applyBufferingProfile()
    }

    public func commitJump() {
        guard let j = pendingJump else { return }
        jump(to: j.target, from: j.origin)
    }

    public func cancelJump() { dropCollectedJump() }

    /// Jump by hand (chapter, scene, collected jumps): remembers where it came from and starts with a short buffer
    public func jump(to seconds: Double, from origin: Double? = nil) {
        let origin = origin ?? currentTime
        isQuickRestart = true
        lastJumpTarget = seconds
        seek(to: seconds)
        if abs(seconds - origin) >= Self.farJump { remember(origin) }
    }

    /// "Back to …": to the position before the last far jump
    public func jumpBack() {
        guard let p = returnPoint else { return }
        returnTask?.cancel()
        returnPoint = nil
        isQuickRestart = true
        seek(to: p)
    }

    private func remember(_ p: Double) {
        returnPoint = p
        returnTask?.cancel()
        returnTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.returnWindow))
            guard !Task.isCancelled else { return }
            self?.returnPoint = nil
        }
    }

    private func dropCollectedJump() {
        if pendingJump != nil { pendingJump = nil }
        seriesTask?.cancel()
        if jumpSeries != nil { jumpSeries = nil }
    }

    private func startPreloading() {
        preloadTask?.cancel()
        preloadTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                await self?.preloadJumps()
            }
        }
    }

    /// Seconds a series fetches from each of its next targets: enough for the first pictures, the rest follows while they run
    nonisolated static let shortPreload = 0.3
    /// While presses follow each other the film reads only this far ahead, the line belongs to the next targets
    nonisolated static let seriesLead = 1.0
    /// That long after the last press
    nonisolated static let seriesLeadTime = 0.45

    /// Not from local files, they are fast enough
    private var preloadsJumps: Bool { bufferingProfile == .network || bufferingProfile == .networkUnderLoad }

    /// Positions to fetch in advance, most likely first, with the seconds of film to fetch from there. `saves`: the server is
    /// under load, so only the one step in each direction besides what the viewer points at.
    nonisolated static func preloadPlan(now: Double, duration: Double, hints: JumpHints, waiting: Double?, series: Double?, step: Double,
                                        saves: Bool = false)
        -> [(position: Double, length: Double)] {
        func to(_ from: Double, _ by: Double) -> Double { jumpTarget(from: from, by: by, duration: duration) }
        if let series {
            // Where the film goes right now stays, then further in the same direction, then one step back
            return [(series, shortPreload)] + [1, 2, 3, -1].map { (to(series, $0 * step), shortPreload) }
        }
        return (waiting.map { [($0, 2)] } ?? []) + hints.positions.map { ($0, 2) }
            + hints.steps.prefix(saves ? 2 : hints.steps.count).map { (to(now, $0), shortPreload) }
    }

    /// Fetch the beginnings of likely jump targets while playback itself has enough reserve. During a series at once: the next
    /// press follows within a few hundred milliseconds.
    private func preloadJumps() async {
        guard hls == nil, let demuxer, state == .playing || state == .paused, preloadsJumps else { return }
        let series = jumpSeries?.target
        let saves = bufferingProfile == .networkUnderLoad
        // While a series restarts playback there is no feeder for a moment
        guard series != nil || !isJumping && !isBuffering && (feeder?.isQueueFull == true || (lastAhead ?? 0) >= (saves ? 4 : 2)) else { return }
        let hints = jumpHints
        var targets: [PreloadTarget] = [], entries: [Nanoseconds] = []
        for p in Self.preloadPlan(now: currentTime, duration: duration, hints: hints, waiting: pendingJump?.target, series: series, step: seriesStep,
                                      saves: saves) {
            let time = Nanoseconds.from(seconds: p.position)
            let entry = await entryPoint(near: time, demuxer, prefersLoaded: series != nil)
            if let entry { entries.append(entry) }
            targets.append(PreloadTarget(entry ?? time, length: Nanoseconds.from(seconds: p.length)))
        }
        // Meanwhile another press or another chapter: its own call knows better
        guard jumpSeries?.target == series, series != nil || !isJumping, hints == jumpHints else { return }
        loadedEntries = entries
        let first = await demuxer.preload(targets, track: videoTrack)
        guard !hints.positions.isEmpty else { return }
        await first?.value
        if hints.positions == jumpHints.positions { scenes?.resume() }
    }

    /// Where a jump to `time` starts: the nearest entry point. `prefersLoaded`: rather one that is fetched already, because the
    /// position may have moved on to the next one since then.
    private func entryPoint(near time: Nanoseconds, _ demuxer: any MediaDemuxer, prefersLoaded: Bool) async -> Nanoseconds? {
        if prefersLoaded, let e = Self.nearest(loadedEntries, to: time) { return e }
        return await demuxer.entryPoint(near: time, within: Self.jumpTolerance, track: videoTrack)
    }

    nonisolated static func nearest(_ entries: [Nanoseconds], to time: Nanoseconds) -> Nanoseconds? {
        entries.filter { abs($0 - time) <= jumpTolerance }.min { abs($0 - time) < abs($1 - time) }
    }

    /// Waits until the film runs at the target of the last jump, at most `limit`
    public func jumpLanded(limit: Duration) async {
        let end = ContinuousClock.now + limit
        while isJumping, ContinuousClock.now < end, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(4)) }
    }

    private func resetJumps() {
        dropCollectedJump()
        useWholeLine()
        loadedEntries = []
        preloadTask?.cancel()
        jumpHints.positions = []
        graceUntil = 0
        returnTask?.cancel()
        returnPoint = nil
        lastJumpTarget = nil
        isQuickRestart = false
        seekLanded = seekNumber
    }

    /// Pictures of the opened film for chapters, scenes and jumps; nil without a source. Reads on its own.
    public private(set) var scenes: SceneFrames?

    /// Set the playback rate (limited to 0.75…2). If the engine is playing, it takes effect immediately.
    public func setPlaybackRate(_ r: Float) {
        guard r.isFinite else { return }
        playbackRate = min(max(r, Self.playbackRateRange.lowerBound), Self.playbackRateRange.upperBound)
        if let h = hls { if state == .playing { h.attachPlayer.rate = playbackRate }; return }
        if state == .playing, !isBuffering, !isSeeking { applyRate(playbackRate, "playback_rate") }
    }

    /// Set the audio offset (rounded to 10 ms, ±5 s). If a file is playing, the engine restarts at the current position.
    public func setAudioOffset(_ s: Double) {
        // HLS: no audio offset (the system plays video and audio together)
        if hls != nil { return }
        let v = Self.normalizedOffset(s)
        guard v != audioOffset else { return }
        audioRegulation.count(.offset, near: currentTime, String(format: "%.2f→%.2f s", audioOffset, v))
        audioOffset = v
        if demuxer != nil { seek(to: currentTime) }
    }

    /// Set the subtitle offset (rounded to 10 ms, ±5 s); the visible subtitle changes immediately.
    public func setSubtitleOffset(_ s: Double) {
        let v = Self.normalizedOffset(s)
        guard v != subtitleOffset else { return }
        subtitleOffset = v
        updateSubtitle(clockTime())
    }

    /// Image subtitle track that the server delivers as schedule and PNG (`format=images`), for tracks the engine does not
    /// decode itself (DVD/Blu-ray disc image and M2TS on the server, MKV with a zlib-compressed track, original of a
    /// converted DVD).
    public struct ServerSubtitleTrack: Sendable, Equatable {
        public var track: Int
        /// "pgs" or "vobsub" (protocol `SubtitleFormat`)
        public var format: String
        public var language: String
        public var forced: Bool
        public var isDefault: Bool
        /// URL of the schedule (`/files/{id}/subtitles/{track}?format=images`)
        public var schedule: URL
        /// Replace our own non-decodable track with this number (MKV: same number); otherwise a new number from 10000
        public var replaces: UInt64?

        public init(track: Int, format: String, language: String, forced: Bool = false, isDefault: Bool = false,
                    schedule: URL, replaces: UInt64? = nil) {
            self.track = track
            self.format = format
            self.language = language
            self.forced = forced
            self.isDefault = isDefault
            self.schedule = schedule
            self.replaces = replaces
        }
    }

    /// First number for server tracks without an own counterpart (above all TS PIDs and MKV track numbers)
    nonisolated public static let serverSubtitleBase: UInt64 = 10_000

    /// Add server image subtitles to the track list (after opening; valid until the next one). Loads nothing: the
    /// schedule is only fetched when the track is chosen. Returns the assigned track numbers.
    @discardableResult
    public func addServerSubtitles(_ list: [ServerSubtitleTrack], headers: [String: String] = [:], session: URLSession? = nil,
                                   fetch: ServerBitmapSubtitleTrack.Fetcher? = nil) -> [UInt64] {
        var assign: [UInt64] = []
        for t in list {
            var n: UInt64
            if let r = t.replaces, let i = tracks.firstIndex(where: { $0.number == r && $0.kind == "subtitle" && !$0.isPlayable }) {
                n = r
                tracks.remove(at: i)
            } else {
                n = Self.serverSubtitleBase + UInt64(max(t.track, 0))
                while tracks.contains(where: { $0.number == n }) || serverSubtitles[n] != nil || serverTexts[n] != nil { n += 1 }
            }
            let new: @MainActor (URL) -> ServerBitmapSubtitleTrack = { url in
                fetch.map { ServerBitmapSubtitleTrack(schedule: url, fetch: $0) } ?? ServerBitmapSubtitleTrack(schedule: url, header: headers, session: session)
            }
            makeServerTrack = new
            serverSubtitles[n] = configureServerTrack(new(Self.withAngle(t.schedule, angle)), number: n)
            let codec = t.format == "vobsub" ? "VobSub" : "PGS"
            tracks.append(TrackSummary(number: n, kind: "subtitle", codec: codec, language: t.language, name: nil,
                                       isDefault: t.isDefault, isPlayable: true,
                                       detail: "Image (\(codec), from server)" + (t.forced ? " · forced" : ""), note: nil,
                                       isServerImages: true))
            assign.append(n)
        }
        return assign
    }

    /// Server track with this number (tests, diagnostics)
    public func serverSubtitle(_ number: UInt64) -> ServerBitmapSubtitleTrack? { serverSubtitles[number] }

    /// Subtitle file next to the movie as a track (server from session 40, `GET /files/{id}/subtitles`, track from 10001).
    public struct ServerTextTrack: Sendable, Equatable {
        /// Server's track number (from 10001); the engine adopts it if free
        public var track: Int
        /// Format of the file ("srt", "ass", "webvtt"), only for display; `url` is what gets fetched
        public var format: String
        public var language: String
        public var forced: Bool
        public var sdh: Bool
        public var isDefault: Bool
        /// File name next to the movie ("Film (2001).de.srt")
        public var file: String?
        /// `/files/{id}/subtitles/{track}?format=webvtt` (or `format=raw` for SRT, path `file`)
        public var url: URL
        /// Recognized via text recognition (server: `recognize_subtitles`, name `….ocr.vtt`)
        public var recognized: Bool

        public init(track: Int, format: String, language: String, forced: Bool = false, sdh: Bool = false,
                    isDefault: Bool = false, file: String? = nil, url: URL, recognized: Bool = false) {
            self.recognized = recognized
            self.track = track
            self.format = format
            self.language = language
            self.forced = forced
            self.sdh = sdh
            self.isDefault = isDefault
            self.file = file
            self.url = url
        }
    }

    /// Add subtitle files to the track list (after opening, before the server image tracks; valid until the next one).
    /// Loads nothing: the file is only fetched when the track is chosen. Returns the assigned track numbers (the server's,
    /// if free).
    @discardableResult
    public func addServerTextSubtitles(_ list: [ServerTextTrack], headers: [String: String] = [:], session: URLSession? = nil,
                                       fetch: ServerBitmapSubtitleTrack.Fetcher? = nil) -> [UInt64] {
        var assign: [UInt64] = []
        for t in list {
            var n = UInt64(max(t.track, 0))
            if n == 0 { n = Self.serverSubtitleBase }
            while tracks.contains(where: { $0.number == n }) || serverSubtitles[n] != nil || serverTexts[n] != nil { n += 1 }
            let track = fetch.map { ServerTextSubtitleTrack(url: t.url, fetch: $0) } ?? ServerTextSubtitleTrack(url: t.url, header: headers, session: session)
            let number = n
            track.loaded = { [weak self] in
                Task { @MainActor in
                    guard let self, self.selectedSubtitleTrack == number else { return }
                    self.updateSubtitle(self.clockTime())
                }
            }
            serverTexts[n] = track
            let codec = t.format.uppercased()
            var detail = "File (\(codec), server)"
            if t.forced { detail += " · forced" }
            if t.sdh { detail += " · SDH" }
            if t.recognized { detail += " · recognized" }
            var summary = TrackSummary(number: n, kind: "subtitle", codec: codec, language: t.language, name: t.file,
                                       isDefault: t.isDefault, isPlayable: true, detail: detail, note: nil,
                                       isServerFile: true, isSDH: t.sdh)
            summary.isRecognized = t.recognized
            tracks.append(summary)
            assign.append(n)
        }
        return assign
    }

    /// Subtitle file with this number (tests, diagnostics)
    public func serverTextSubtitle(_ number: UInt64) -> ServerTextSubtitleTrack? { serverTexts[number] }

    public func selectAudioTrack(_ number: UInt64?) {
        guard number != selectedAudioTrack else { return }
        if let h = hls {
            guard let n = number else { return }
            selectedAudioTrack = n
            Task { await h.selectAudioOption(n) }
            return
        }
        selectedAudioTrack = number
        seek(to: currentTime)
    }

    /// Choose the subtitle track (nil = off). Text is read along anyway and appears immediately;
    /// PGS is only decoded for the chosen track, hence read in again from the current position.
    public func selectSubtitleTrack(_ number: UInt64?, forcedOnly: Bool = false) {
        guard number != selectedSubtitleTrack || forcedOnly != subtitleForcedOnly else { return }
        // Deselected server track: waiting for the server (503 subtitle_being_read) ends
        if let old = selectedSubtitleTrack, old != number { serverSubtitles[old]?.stop(); serverTexts[old]?.stop() }
        selectedSubtitleTrack = number
        subtitleForcedOnly = number != nil && forcedOnly && serverSubtitles[number!] != nil
        if let n = number, let s = serverSubtitles[n] {
            // Server images: no re-reading, fetch the schedule and preload from the current position
            s.start()
            updateSubtitle(clockTime())
        } else if let n = number, let s = serverTexts[n] {
            // Subtitle file: fetch once, then like embedded text
            s.start()
            updateSubtitle(clockTime())
        } else if let t = demuxTracks.first(where: { $0.number == number }), SubtitleText.isBitmap(t.codecID) {
            seek(to: currentTime)
        } else {
            updateSubtitle(clockTime())
        }
    }

    // MARK: - Internal

    static func forcedSubtitle(_ tracks: [MediaTrack]) -> UInt64? {
        let forced = tracks.filter { $0.kind == .subtitle && $0.isForced && (SubtitleText.isText($0.codecID) || SubtitleText.isBitmap($0.codecID)) }
        guard forced.count > 1 else { return forced.first?.number }
        let audio = AudioTrackChoice.choose(tracks)
        let lang = tracks.first { $0.number == audio.track }.flatMap(AudioTrackChoice.languageCode(of:))
        return (forced.first { AudioTrackChoice.languageCode(of: $0) == lang } ?? forced.first)?.number
    }

    private func updateSubtitle(_ t: CMTime) {
        guard t.isValid else { return }
        if let n = selectedSubtitleTrack, let s = serverSubtitles[n] {
            // Server images on the engine's timeline (seconds from the start of the file), offset as with text
            let sec = t.seconds - subtitleOffset
            s.preload(fromPoint: sec, onlyForced: subtitleForcedOnly)
            let img = s.image(at: sec, onlyForced: subtitleForcedOnly)
            if img != subtitleImage { subtitleImage = img }
            let w = s.beingRead
            if w != subtitleWaitingPercent { subtitleWaitingPercent = w }
            if subtitleText != nil { subtitleText = nil }
            return
        }
        if subtitleWaitingPercent != nil { subtitleWaitingPercent = nil }
        if let n = selectedSubtitleTrack, let s = serverTexts[n] {
            // Subtitle file: seconds from the start of the file, offset as with embedded text
            let text = s.text(at: t.seconds - subtitleOffset)
            if text != subtitleText { subtitleText = text }
            if subtitleImage != nil { subtitleImage = nil }
            return
        }
        var text: String?
        var set: PGSDisplaySet?
        if let n = selectedSubtitleTrack {
            // Offset: a subtitle with start time s appears at s + subtitleOffset
            let now = Nanoseconds.from(seconds: t.seconds - subtitleOffset)
            text = subtitles.text(at: now, track: n)
            set = subtitles.pgsDisplaySet(at: now, track: n)
        }
        if text != subtitleText { subtitleText = text }
        if let set {
            // Recompose the image only when the display set changes
            if set.time != subtitleImage?.time || (set.isClear && subtitleImage != nil) { subtitleImage = SubtitleImage(set) }
        } else if subtitleImage != nil {
            subtitleImage = nil
        }
    }

    /// Operations (open, seek, track change) run one after another. A cancellation (`close`) applies to the whole chain:
    /// it passes on to the previous operation, waiting ones do not start anymore, the running one ends at the next `await`.
    private func enqueue(_ op: @escaping @MainActor () async -> Void) {
        let previous = operations
        operations = Task { @MainActor in
            await withTaskCancellationHandler {
                await previous?.value
            } onCancel: {
                previous?.cancel()
            }
            if Task.isCancelled { return }
            await op()
        }
    }

    private func stopFeeder() async {
        if let f = feeder {
            let s = f.snapshot
            audioBefore.underrunCount += s.audioUnderruns
            audioBefore.late += s.audioLate
            feeder = nil
            // Finding 3: if the audio output hangs, the feeder can be stuck in `enqueue`; do not wait forever (it is
            // marked as stopped and no longer touches the renderers afterwards)
            if await !ClockControl.withTimeLimit(2, { await f.stop() }) {
                logSmoothingEvent("Feeder did not stop within 2 s")
            }
        }
    }

    private func restart(at requested: Nanoseconds) async {
        guard let demuxer else { return }
        var target = requested
        // A seek requested while this one is still running makes it obsolete: stop waiting for its frames
        let number = seekNumber
        let isQuick = isQuickRestart
        isQuickRestart = false
        restarts += 1
        restartReasons.append("\(restartReason ?? "Jump") \(String(format: "%.1f", target.seconds)) s")
        if restartReasons.count > 8 { restartReasons.removeFirst(restartReasons.count - 8) }
        startMeter.update(firstVisible: feeder?.snapshot.firstVisible, warmup: converter?.statsSnapshot.warmup)
        startMeter.resumes(restartReason ?? "Jump", target: target.seconds)
        restartReason = nil
        clockMark = nil
        isSeeking = true
        isBuffering = false
        defer { isSeeking = false }
        let read = feeder.map { (until: $0.snapshot.lastVideoPTS, tracks: $0.subtitleTracks) }
        await stopFeeder()
        startMeter.stopped()
        // Start right at an entry point: the way from there to the exact target costs decoding time and shows nothing
        if isQuick, let e = await entryPoint(near: target, demuxer, prefersLoaded: true) { target = e }
        let time = SampleBufferFactory.time(target)
        // Playing on after a jump by hand: the picture does not wait for the audio output (`VideoClock`)
        // Over the internet a start without reserve would stall right away: there the usual preroll applies
        let startsAtOnce = isQuick && bufferingProfile != .internet
        let pictureFirst = startsAtOnce && wantsPlay && audioOff == nil
            && demuxTracks.contains { $0.number == selectedAudioTrack }
        joinTask?.cancel()
        if pictureFirst {
            clockRate = 0
            startMeter.clockStopped()
            videoClock.run(from: time, rate: 0)
            videoRenderer.flush()
            await takeFreshAudio()
        } else {
            setClock(0, time: time, "resume")
            empty()
            let v = videoClock, s = NonSendableBox(synchronizer)
            tick.enqueue("picture follows") { v.follow(s.value.timebase) }
            hasAudioStarted = wantsPlay
        }
        // Wait until clock and flush are through (the main thread stays free); if the audio output hangs, do not
        // continue restarting but renew the audio path (finding 3)
        if !pictureFirst, await !tick.run("resume", {}) {
            logSmoothingEvent("Clock queue hangs while restarting (\(tick.snapshot.running ?? "?"))")
            renewAudioPath(reason: "Audio output hangs while restarting", target: target.seconds)
            return
        }
        startMeter.flushed()
        let readWait = PlaybackCounter.shared.readWaitNsNow
        // Audio later (positive offset): the audio for the target lies earlier in the file by the offset. Read from there;
        // the frames up to the target are decoded but not shown, the audio before it discarded. Otherwise the audio would
        // be missing after every jump for the duration of the offset.
        let readFile = max(0, target - max(0, Nanoseconds.from(seconds: audioOffset)))
        let seekStart = ProcessInfo.processInfo.systemUptime
        // Companion audio: only read the audio file when one of its tracks is chosen (network and memory)
        if let b = demuxer as? CompanionAudioDemuxer { await b.selectAudio(audioOff == nil ? selectedAudioTrack : nil) }
        do {
            _ = try await demuxer.seek(to: readFile, track: videoTrack)
            startMeter.scrubTo(ProcessInfo.processInfo.systemUptime - seekStart)
        } catch {
            if !Task.isCancelled { state = .failed("Seeking: \(error)") }
            return
        }
        let video = demuxTracks.first { $0.number == videoTrack }
        let audio = demuxTracks.first { $0.number == selectedAudioTrack }
        subtitles.jumped(to: target - Nanoseconds.from(seconds: subtitleOffset), readUntil: read?.until ?? 0, reading: read?.tracks ?? [])
        let subs = demuxTracks.filter {
            $0.kind == .subtitle && (SubtitleText.isText($0.codecID) || (SubtitleText.isBitmap($0.codecID) && $0.number == selectedSubtitleTrack))
        }
        let converterStart = ProcessInfo.processInfo.systemUptime
        // If the converter is still being set up (first source of a size: the processor compiles its model, on the Apple
        // TV 1.44 s), the feeder already reads and buffers; the converter hooks in as soon as it is done (`ConverterPromise`)
        var smoother: FrameRateConverter?
        var promise: (method: ConverterPromise, preparation: ConverterPreparation)?
        switch converterForPlayback() {
        case .normal: break
        case .done(let g): smoother = g
        case .pending(let v): promise = (ConverterPromise(), v)
        }
        if promise == nil {
            startMeter.converter(ProcessInfo.processInfo.systemUptime - converterStart,
                                method: smoother.map { "smoothing \($0.mode.rawValue)" } ?? "normal")
        }
        if smoother != nil || promise != nil { deinterlacerPath?.invalidate(); deinterlacerPath = nil }
        // Switcher around the converter (mode change without restart); a switch in progress ends with the seek, the new
        // mode already applies (`modeOverride`)
        switcher?.cancel()
        switcher = smoother.map(newSwitch)
        let w: (any SecondaryVideoPath)? = promise?.method ?? switcher ?? vc1ForPlayback() ?? telecineForPlayback() ?? deinterlacerForPlayback()
        let f = Feeder(.init(demuxer: demuxer, videoTrack: videoFormat == nil ? nil : video, videoFormat: videoFormat,
                             audioTrack: audioOff == nil ? audio : nil, formats: audioFormats, videoRenderer: videoRenderer,
                             audioRenderer: audioRenderer, start: target, subtitleTracks: subs, subtitles: subtitles, converter: w,
                             audioOffset: Nanoseconds.from(seconds: audioOffset), timebase: synchronizer.timebase,
                             burst: bufferingProfile.burst))
        feeder = f
        if isSavingLine { f.leadLimit = Self.seriesLead }
        f.start()
        // Preroll: wait for the first frames and audio, on the network for `prebuffer` seconds (up to 5 s plus prebuffer),
        // then the clock
        // After a jump by hand the film starts with its first picture; the reserve grows while it runs. Also while the server is
        // under load: if the reserve runs out, `isBuffering` waits for `jumpReserve`.
        let prebuffer = bufferingProfile.prebuffer
        var deadline = Date().addingTimeInterval(5 + prebuffer)
        // Cancelled (close): do not spin until the deadline, `Task.sleep` then returns immediately. While the converter
        // is being set up another one applies (`converterSetupLimit`); this one starts afterwards
        while !(startsAtOnce ? f.isReadyForQuickStart(audio: !pictureFirst) : f.isPrerolled(prebuffer: prebuffer)), Date() < deadline || promise?.method.pending == true,
              feeder === f, !Task.isCancelled, number == seekNumber {
            if let z = promise, z.method.pending, z.preparation.result == nil, z.preparation.age > converterSetupLimit {
                giveUp(z.preparation)
                z.method.fail()
                break
            }
            if let z = promise, z.method.pending, let r = z.preparation.result {
                if let g = acceptConverter(z.preparation, r) {
                    let x = newSwitch(g)
                    switcher = x
                    z.method.set(x)
                    startMeter.converter(ProcessInfo.processInfo.systemUptime - converterStart, method: "smoothing \(g.mode.rawValue)",
                                        setUp: z.preparation.duration, parallel: true)
                    deadline = Date().addingTimeInterval(5 + prebuffer)
                    continue
                }
                z.method.fail()
                break
            }
            try? await Task.sleep(for: .milliseconds(startsAtOnce ? 2 : 10))
        }
        guard feeder === f, !Task.isCancelled, number == seekNumber else { return }
        if let z = promise, z.method.failed {
            // Setup failed: restart without smoothing (the error is in smoothingProblem and applies to
            // this file and this mode, see `setupFailed`)
            restartReason = "Smoothing not set up"
            await restart(at: target)
            return
        }
        startMeter.burst()
        startMeter.waited(Double(PlaybackCounter.shared.readWaitNsNow &- readWait) / 1e6)
        if let a = f.snapshot.firstAudioUptime { startMeter.firstAudio(a) }
        if startsAtOnce { graceUntil = ProcessInfo.processInfo.systemUptime + Self.jumpGrace }
        if let failure = f.snapshot.failure, f.snapshot.videoEnqueued == 0 {
            state = .failed(failure)
            return
        }
        // From the first picture's own time: entry points in the index are rounded down, up to one frame
        let first = !isQuick ? target.seconds
            : f.snapshot.firstVisible.map { min(max($0.pts, target.seconds), target.seconds + 0.1) } ?? target.seconds
        let begin = isQuick ? CMTime(seconds: first, preferredTimescale: 1_000_000) : time
        if pictureFirst, wantsPlay {
            clockRate = playbackRate
            videoClock.run(from: begin, rate: Double(playbackRate))
            startMeter.clockRunning(time: first)
            network.warmup("jump", now: ProcessInfo.processInfo.systemUptime)
            joinAudio(f, number: number)
        } else {
            setClock(wantsPlay ? playbackRate : 0, time: begin, "resumed")
        }
        state = wantsPlay ? .playing : .paused
        currentTime = target.seconds
        updateSubtitle(time)
        if wantsPlay { watchClock(from: first, number: number, f) }
    }

    /// Audio renderer on a synchronizer of its own for the next run. Stopping the old audio output takes 60 ms; that
    /// happens beside the jump. A pair that has not started yet (jumps in quick succession) is only emptied.
    private func takeFreshAudio() async {
        guard hasAudioStarted else {
            let a = NonSendableBox(audioRenderer)
            // Waits: afterwards the next feeder fills the same renderer
            _ = await tick.run("flush") { a.value.flush() }
            return
        }
        hasAudioStarted = false
        let oldSync = NonSendableBox(synchronizer), old = NonSendableBox(audioRenderer)
        for o in [timeObserver, subtitleObserver] { if let o { synchronizer.removeTimeObserver(o) } }
        synchronizer = AVSampleBufferRenderSynchronizer()
        audioRenderer = newAudioRenderer()
        synchronizer.addRenderer(audioRenderer)
        observeTime()
        observeAudio()
        DispatchQueue.global(qos: .userInitiated).async {
            old.value.isMuted = true
            oldSync.value.rate = 0
            old.value.flush()
        }
    }

    /// The picture runs; start the sound so that it is heard exactly beside it, then let the picture follow the sound
    private func joinAudio(_ f: Feeder, number: Int) {
        joinTask = Task { [weak self] in
            // The first moment of sound lies in the file up to a second behind its pictures
            while f.snapshot.audioEnqueued < 1 || f.snapshot.lastAudioEnd.seconds < (self?.videoClock.time.seconds ?? 0) + Self.audioLead + 0.1 {
                try? await Task.sleep(for: .milliseconds(5))
                guard let self, !Task.isCancelled, self.feeder === f, self.videoClock.isFree else { return }
                self.pictureTick()
                if f.snapshot.endOfStream || f.isQueueFull { break }
            }
            guard let self, !Task.isCancelled, self.feeder === f, self.videoClock.isFree, self.clockRate > 0 else { return }
            let s = NonSendableBox(self.synchronizer), v = self.videoClock, rate = self.playbackRate
            self.hasAudioStarted = true
            self.tick.enqueue("audio joins") {
                let at = CMTimeAdd(CMClockGetTime(CMClockGetHostTimeClock()), CMTime(seconds: Self.audioLead, preferredTimescale: 1_000_000))
                let time = CMTimeAdd(v.time, CMTime(seconds: Self.audioLead * Double(rate), preferredTimescale: 1_000_000))
                s.value.delaysRateChangeUntilHasSufficientMediaData = false
                s.value.setRate(rate, time: time, atHostTime: at)
            }
            let began = ProcessInfo.processInfo.systemUptime
            var steady = 0, last: Double?, first: Double?
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(20))
                guard number == self.seekNumber, self.feeder === f, v.isFree, self.clockRate > 0, !Task.isCancelled else { return }
                self.pictureTick()
                let waited = ProcessInfo.processInfo.systemUptime - began
                let d = CMTimebaseGetTime(s.value.timebase).seconds - v.time.seconds
                // Runs beside the picture: the difference no longer changes (while the output starts, the clock stands or steps)
                steady = waited > Self.audioLead + 0.05 && last.map { abs($0 - d) < 0.006 } == true ? steady + 1 : 0
                last = d
                guard steady >= 8 else {
                    // The output does not get going: hand over to the usual watchdogs
                    if waited > 4 { break }
                    continue
                }
                if first == nil { first = d; self.startMeter.audioJoined(difference: d) }
                switch VideoClock.approach(d) {
                case .follow: self.followAudio(); return
                case .speed(let x): v.setRate(Double(rate) * x)
                }
            }
            if !Task.isCancelled { self.followAudio() }
        }
    }

    private func followAudio() {
        guard videoClock.isFree else { return }
        videoClock.follow(synchronizer.timebase)
        let s = NonSendableBox(synchronizer)
        tick.enqueue("audio joined") { s.value.delaysRateChangeUntilHasSufficientMediaData = true }
    }

    /// Position and subtitles while the synchronizer, whose observers do this otherwise, does not run yet
    private func pictureTick() {
        let t = videoClock.time
        updateSubtitle(t)
        if abs(t.seconds - currentTime) >= 0.25 { tick(t) }
    }

    /// Pause, speed or buffering while the picture still runs on its own: both clocks from the picture's position
    private func endFreeRun(rate r: Float) {
        joinTask?.cancel()
        let s = NonSendableBox(synchronizer), v = videoClock, time = v.time
        v.run(from: time, rate: 0)
        hasAudioStarted = hasAudioStarted || r > 0
        tick.enqueue("rate \(r) after a jump") {
            s.value.setRate(r, time: time)
            v.follow(s.value.timebase)
        }
    }

    /// Measurement: when does the clock really leave the target?
    private func watchClock(from start: Double, number: Int, _ f: Feeder) {
        Task { [weak self] in
            for _ in 0..<1000 {
                guard let self, number == self.seekNumber, self.feeder === f, self.clockRate > 0 else { return }
                let t = self.clockTime().seconds, now = ProcessInfo.processInfo.systemUptime
                if t > start + 0.001 {
                    self.startMeter.clockMoved(uptime: now - (t - start) / Double(self.clockRate), time: start, firstVisible: f.snapshot.firstVisible)
                    return
                }
                try? await Task.sleep(for: .milliseconds(2))
            }
        }
    }

    /// The app switched the display mode (refresh rate): the display is dark briefly, frames arrive too late.
    /// The smoothing safety net begins a new startup.
    public func displaySwitched() {
        network.warmup("display_mode", now: ProcessInfo.processInfo.systemUptime)
    }

    /// Converter set up in the background for the next playback (when opening, as soon as the format is known)
    @ObservationIgnored private var prepared: ConverterPreparation?
    /// Only for tests: sets up the converter instead of the frame processor (mock, artificial duration per size)
    @ObservationIgnored var makeConverter: (@Sendable (VideoFormat, Smoothing, ResolutionClass?) throws -> FrameRateConverter)?
    /// Setup failed for this file and this mode: do not retry on every seek (the next open and a new value in
    /// `smoothing` lift it, like the lock)
    @ObservationIgnored private var setupFailed: (mode: Smoothing, format: VideoFormat, failure: String)?

    /// A setup that takes longer than this (s) does not come back: the film starts without smoothing. The longest measured
    /// one took 1.44 s.
    @ObservationIgnored var converterSetupLimit: Double = 8
    /// Setup beyond the limit that still occupies the processor: no second one beside it, it would hang as well
    @ObservationIgnored private var hangingSetup: ConverterPreparation?

    /// The setup does not come to an end: as if it had failed. If it does finish later, its converter is released.
    private func giveUp(_ v: ConverterPreparation) {
        discardPrepared()
        let failure = Self.hangingText
        setupFailed = (v.mode, v.format, failure)
        activeSmoothing = .off
        smoothingProblem = failure
        targetRatePlan = nil
        updateTargetRate()
        logSmoothingEvent("Setup \(failure), given up after \(String(format: "%.1f", v.age)) s")
    }
    private static let hangingText = "Smoothing: setup not finished in time"

    private func prepareConverter(_ vf: VideoFormat, _ mode: Smoothing) {
        discardPrepared()
        if let h = hangingSetup {
            if h.result == nil { return }
            hangingSetup = nil
        }
        if let w = converter, w.mode == mode,
           CMFormatDescriptionEqual(w.format.formatDescription, otherFormatDescription: vf.formatDescription) { return }
        let work = workingSize(mode, vf)
        let factory = makeConverter
        prepared = ConverterPreparation(mode: mode, format: vf) {
            if let factory { return try factory(vf, mode, work) }
            return try FrameRateConverter(format: vf, mode: mode, workingSize: work)
        }
    }

    private func discardPrepared() {
        guard let v = prepared else { return }
        prepared = nil
        if v.result == nil, v.age > converterSetupLimit { hangingSetup = v }
        v.dismiss()
    }

    /// Smoothing path for a restart: none, a finished converter, or one still being set up
    private enum ConverterChoice {
        case normal
        case done(FrameRateConverter)
        case pending(ConverterPreparation)
    }

    private func newSwitch(_ g: FrameRateConverter) -> SmoothingSwitch {
        let x = SmoothingSwitch(g)
        x.onSwitch = { [weak self] new in Task { @MainActor in self?.switchFinished(new) } }
        return x
    }

    /// Take over a finished (or failed) converter; nil if the setup failed
    private func acceptConverter(_ v: ConverterPreparation, _ r: Result<FrameRateConverter, Error>) -> FrameRateConverter? {
        if prepared === v { prepared = nil }
        switch r {
        case .success(let w):
            w.tick = videoClock.timebase
            // If idle, it stays idle even after seeking (restart only after 2 calm minutes)
            w.idle = network.snapshot.verdict == "idle" || smoothingPowerSavingIdle
            w.comparisonOff = smoothingComparisonOff
            converter = w
            startNewMeasurementRun()
            activeSmoothing = v.mode
            smoothingProblem = nil
            // Already hidden or hot at creation (e.g. start in the background): idle right away, not only after 1 s
            checkPowerSaving()
            return w
        case .failure(let error):
            setupFailed = (v.mode, v.format, "\(error)")
            activeSmoothing = .off
            smoothingProblem = "\(error)"
            targetRatePlan = nil
            updateTargetRate()
            return nil
        }
    }

    /// Converter for the requested smoothing mode: reset the existing one, take the prepared one or have one set up
    /// (off the main thread; the first time per size that takes a while, the processor compiles its model).
    /// Does not wait: a converter still being set up comes as `pending`.
    private func converterForPlayback() -> ConverterChoice {
        var e = decision(videoFormat)
        if let u = modeOverride, e.mode != .off, u != e.mode {
            e.reason += "; switched to \(u.rawValue) without restart"
            e.mode = u
        }
        if e != smoothingDecision { smoothingDecision = e }
        guard e.mode != .off, !isSmoothingLocked, !pictureInPicture, let vf = videoFormat else {
            targetRatePlan = nil
            converter?.invalidate(); converter = nil
            discardPrepared()
            activeSmoothing = .off
            if !isSmoothingLocked { smoothingProblem = pictureInPicture && e.mode != .off ? "idle during picture in picture" : nil }
            return .normal
        }
        targetRatePlan = Self.scheduledTargetRate(vf)
        if let w = converter, w.mode == e.mode, CMFormatDescriptionEqual(w.format.formatDescription, otherFormatDescription: vf.formatDescription) {
            w.reset()
            w.tick = videoClock.timebase
            // If idle, it stays idle even after seeking (restart only after 2 calm minutes)
            w.idle = network.snapshot.verdict == "idle" || smoothingPowerSavingIdle
            w.comparisonOff = smoothingComparisonOff
            updateTargetRate()
            return .done(w)
        }
        reportMeasurement(converter)
        converter?.invalidate(); converter = nil
        let mode = e.mode
        if let g = setupFailed, g.mode == mode,
           CMFormatDescriptionEqual(g.format.formatDescription, otherFormatDescription: vf.formatDescription) {
            discardPrepared()
            activeSmoothing = .off
            smoothingProblem = g.failure
            targetRatePlan = nil
            updateTargetRate()
            return .normal
        }
        if prepared?.matches(mode, vf) != true { prepareConverter(vf, mode) }
        guard let v = prepared else {
            // An earlier setup still hangs
            activeSmoothing = .off
            smoothingProblem = Self.hangingText
            targetRatePlan = nil
            updateTargetRate()
            return .normal
        }
        if let r = v.result {
            return acceptConverter(v, r).map { .done($0) } ?? .normal
        }
        return .pending(v)
    }

    /// NTSC MPEG-2 at 29.97 frames/s (DVD without soft telecine) runs via `InverseTelecine`: hard telecine is detected
    /// there and output as 24p, interlaced video passes through unchanged. `ENGINE_TELECINE=0` turns it off.
    private func telecineForPlayback() -> InverseTelecine? {
        guard let vf = videoFormat, vf.codecType == kCMVideoCodecType_MPEG2Video, let fps = vf.frameRate,
              abs(fps - 30000.0 / 1001) < 0.01, ProcessInfo.processInfo.environment["ENGINE_TELECINE"] != "0" else {
            telecinePath?.invalidate(); telecinePath = nil
            return nil
        }
        if let t = telecinePath, CMFormatDescriptionEqual(t.format.formatDescription, otherFormatDescription: vf.formatDescription) {
            t.reset()
            return t
        }
        telecinePath?.invalidate()
        telecinePath = try? InverseTelecine(format: vf)
        return telecinePath
    }

    /// VC-1 always runs via `VC1VideoPath`: VideoToolbox has no decoder.
    private func vc1ForPlayback() -> VC1VideoPath? {
        guard let vf = videoFormat, vf.codecType == VideoDecoderSupport.vc1 else {
            vc1Path?.invalidate(); vc1Path = nil
            return nil
        }
        if let v = vc1Path, v.format.vc1Headers == vf.vc1Headers, v.format.frameRate == vf.frameRate,
           CMFormatDescriptionEqual(v.format.formatDescription, otherFormatDescription: vf.formatDescription) {
            v.reset()
            return v
        }
        vc1Path?.invalidate()
        vc1Path = try? VC1VideoPath(format: vf)
        return vc1Path
    }

    /// MPEG-2 at 25 frames/s (PAL DVD, mostly encoded interlaced) runs via `Deinterlacer`: own decoding to 4:2:0,
    /// film stays 25p, real 50i becomes 50p (docs/offen.md 0s (1)). Without this path the renderer showed 2vuy frames
    /// woven and on the Mac at 120 Hz discarded 5 of 25 frames per second.
    private func deinterlacerForPlayback() -> Deinterlacer? {
        guard let vf = videoFormat, vf.codecType == kCMVideoCodecType_MPEG2Video, let fps = vf.frameRate, abs(fps - 25) < 0.01,
              let procedure = deinterlaceMethod else {
            deinterlacerPath?.invalidate(); deinterlacerPath = nil
            return nil
        }
        if let z = deinterlacerPath, z.procedure == procedure,
           CMFormatDescriptionEqual(z.format.formatDescription, otherFormatDescription: vf.formatDescription) {
            z.reset()
            return z
        }
        deinterlacerPath?.invalidate()
        deinterlacerPath = try? Deinterlacer(format: vf, procedure: procedure)
        return deinterlacerPath
    }

    /// Output rate of the deinterlacing (50 in video mode, 25 for film) while the path runs
    public var deinterlaceOutputRate: Double? { deinterlacerPath?.statsSnapshot.outputRate }

    /// Buffering: if the read reserve is no longer enough, pause the clock instead of showing frames too late.
    /// The periodic time observer does not fire while the clock is paused, hence a separate loop.
    private func checkBuffer() {
        guard state == .playing, !isSeeking, let f = feeder else { lastAhead = nil; clockMark = nil; return }
        let s = f.snapshot
        let now = clockTime().seconds
        // If a call on the clock queue hangs (audio output, finding 3), renew the audio path instead of letting the
        // watchdog repeat the same blockage
        if tick.attached, !audioPathInProgress {
            clockMark = nil
            renewAudioPath(reason: "Audio output hangs (\(tick.snapshot.running ?? "?"))", target: now)
            return
        }
        // Watchdog: "playing", not buffering, rate > 0, but the clock stands still (e.g. audio output stopped after a
        // broken frame): after 5 s restart 1 s further on and count it in the diagnostics. If it repeats within
        // one minute: smoothing off and new audio path, the third time without audio (`StallLevel`)
        if let e = firstIOCycle {
            if now - e.spot > 0.05 || isBuffering || clockRate == 0 || !f.hasAudio || audioOff != nil {
                // Clock runs (or there is nothing to check): first IO cycle is there
                if now - e.spot > 0.05 || !f.hasAudio || audioOff != nil { firstIOCycle = nil }
            } else if Date() >= e.deadline, !audioPathInProgress, !isAudioDeviceCheckRunning {
                firstIOCycle = nil
                // Device fine: the clock stands still for another reason, the watchdog stays in charge
                checkAudioDevice(occasion: "first_io_cycle", target: now) {}
            }
        }
        if isBuffering || clockRate == 0 || s.endOfStream || audioPathInProgress || isAudioDeviceCheckRunning {
            clockMark = nil
        } else if let m = clockMark, now - m.spot < 0.05 {
            if Date().timeIntervalSince(m.time) >= Self.stallSeconds {
                stallCount += 1
                clockMark = nil
                let uptime = ProcessInfo.processInfo.systemUptime
                let level = StallLevel.forValue(now: uptime, earlier: stallTimes)
                stallTimes.append(uptime)
                if stallTimes.count > 10 { stallTimes.removeFirst() }
                recordStall(level, s, now)
                let target = min(now + 1, max(duration - 0.5, 0))
                switch level {
                case .rebuild:
                    restartReason = "Clock stood still \(Int(Self.stallSeconds)) s, 1 s further"
                    seek(to: target)
                case .smoothingOffNewAudio:
                    // Check the audio device first: without IO cycle reselect right away (task Engine 22, item 4)
                    checkAudioDevice(occasion: "forward_audio_new", target: target) { [weak self] in
                        self?.renewAudioPath(reason: "Clock stood still twice in one minute", target: target)
                    }
                case .withoutAudio:
                    checkAudioDevice(occasion: "forward_without_audio", target: target) { [weak self] in
                        self?.continueWithoutAudio(reason: "Clock stood still three times in one minute", target: target, problem: .stallsRepeatedly)
                    }
                }
                return
            }
        } else {
            clockMark = (now, Date())
        }
        var ahead = Double.infinity
        if f.hasVideo { ahead = min(ahead, s.lastVideoPTS.seconds - now) }
        // Until the sound has joined after a jump only the picture counts
        if f.hasAudio, !videoClock.isFree || hasAudioStarted { ahead = min(ahead, s.lastAudioEnd.seconds - now) }
        lastAhead = ahead.isFinite ? ahead : nil
        // Read error in the middle of the movie (network gone, file moved): keep playing until the reserve is almost
        // empty, then report it as an error, not as the end (the feeder also sets endOfStream after the error); the app
        // can then restart (other storage location, same position) instead of jumping to the next file
        if let failure = s.failure, ahead < Self.stallThreshold {
            applyRate(0, "read_errors")
            isBuffering = false
            wantsPlay = false
            state = .failed(failure)
            return
        }
        if s.endOfStream || s.failure != nil {
            if isBuffering { isBuffering = false; applyRate(playbackRate, "end of stream") }
            return
        }
        // On the network pause already at 0.5 s: the renderer needs lead, otherwise it plays gaps (clicks) instead of
        // waiting
        let isYoung = ProcessInfo.processInfo.systemUptime < graceUntil
        if !isBuffering, ahead < (isYoung ? Self.stallThreshold : max(Self.stallThreshold, bufferingProfile.pauseControl)) {
            isBuffering = true
            stalls += 1
            applyRate(0, "buffer", forBuffering: true)
        } else if isBuffering, ahead >= (isYoung ? Self.jumpReserve : max(Self.resumeThreshold, bufferingProfile.next))
                    || f.isQueueFull {
            isBuffering = false
            applyRate(playbackRate, "next", forBuffering: true)
        }
    }

    private func tick(_ t: CMTime) {
        guard !isSeeking, seekLanded == seekNumber, t.isValid else { return }
        let t = videoClock.isFree ? videoClock.time : t
        currentTime = t.seconds
        if videoRenderer.status == .failed {
            state = .failed("Video: \(videoRenderer.error.map { "\($0)" } ?? "unknown")")
            applyRate(0, "video_errors")
            return
        }
        if audioRenderer.status == .failed {
            // Audio broken: let the video keep running, only report the error
            print("[Engine] Audio renderer: \(audioRenderer.error.map { "\($0)" } ?? "unknown")")
        }
        guard state == .playing, let f = feeder else { return }
        let s = f.snapshot
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastHistoryTime >= 5 {
            // Energy: sample for the history (it records them every 30 s and on every change), also without smoothing
            lastHistoryTime = now
            let stream = SmoothingPower.now()
            powerHistory.remember(PowerSample(time: Date(), battery: stream.battery, onPower: stream.onPower, thermal: SmoothingPowerSaving.currentThermal(),
                                          smooth: converter != nil && !smoothingIdle && !isSmoothingLocked))
        }
        if f.hasConverter, converter != nil, !isSmoothingLocked, !isRendererQueryRunning, now - lastRendererQuery >= 0.5 {
            // Renderer counters (discarded frames) for the safety net, asynchronously every 0.5 s
            isRendererQueryRunning = true
            lastRendererQuery = now
            Task { [weak self] in
                let m = await self?.rendererFrameMetrics()
                self?.rendererDropped = m?.dropped
                self?.isRendererQueryRunning = false
            }
        }
        if f.hasConverter, converter != nil, now - loadLastAt >= 1 {
            // Device load (system, app, foreign load, thermals) for reason and restart, about every second
            loadLastAt = now
            let l = loadMeter.measure()
            network.last(l)
            measurementRun.second(loadCause: l?.cause)
            measurementRunState()
        }
        if !isSmoothingLocked, autoSmoothing != nil || converter != nil, now - lastPowerCheck >= 1 {
            // Power saving, about every second: display hidden, thermals serious/critical, power (low power mode or
            // battery below 20 % without power on iPhone/iPad); the app also reports the display right away (`displayHidden`)
            lastPowerCheck = now
            checkPowerSaving()
        }
        if smoothingPowerSavingIdle {
            // Idle for power saving: the safety net evaluates nothing (the idling is intended, no fallback)
        } else if f.hasConverter, let w = converter, !isSmoothingLocked, network.snapshot.verdict != "idle",
           w.statsSnapshot.overdueCalls > (overdueSeen?.converter == ObjectIdentifier(w) ? overdueSeen!.count : 0) {
            // Finding f657137-2 (testmac): one call took 6.6 s, the clock stood still, stall loop. Since the limit the
            // converter runs in emergency mode with source frames; here it idles (counts as a fallback) instead of pausing
            // the clock
            let st = w.statsSnapshot
            overdueSeen = (ObjectIdentifier(w), st.overdueCalls)
            network.resting(String(format: "Processor call over %.0f ms", FrameRateConverter.callLimitS * 1000), now: now,
                       discarded: rendererDropped)
            w.idle = true
            smoothingProblem = network.snapshot.reason
            if network.snapshot.verdict == "disabled" {
                isSmoothingLocked = true
                lastConverter = st
            }
            updateTargetRate()
            logSmoothingEvent("Call overdue")
        } else if f.hasConverter, let w = converter, !isSmoothingLocked, network.snapshot.verdict == "idle" {
            // Idle: after 2 minutes without discarded frames smoothing starts again, without restart
            if network.checkIdle(discarded: rendererDropped, now: now) {
                w.idle = false
                updateTargetRate()
                smoothingProblem = nil
                logSmoothingEvent("Restart")
            }
        } else if f.hasConverter, let w = converter, !isSmoothingLocked,
           network.check(.init(emitted: s.videoEnqueued, lateTotal: s.videoLate, lateSignificant: s.videoLateSignificant,
                             lateMsSum: s.videoLateMsSum, lateMsMax: s.videoLateMsMax,
                             leadMsSum: s.videoLeadMsSum, leadMsMin: s.videoLeadMsMin,
                             discarded: rendererDropped, skipped: w.statsSnapshot.skippedFrames),
                       now: now) {
            // Device cannot keep up (after the startup, in the moving window): fallback to the original rate without
            // restart (converter idles, display follows); after the third fallback until the end of this playback
            w.idle = true
            smoothingProblem = network.snapshot.reason
            if network.snapshot.verdict == "disabled" {
                isSmoothingLocked = true
                lastConverter = w.statsSnapshot
            }
            updateTargetRate()
            logSmoothingEvent("Fallback")
            // Owner: on a surge first switch to the faster mode instead of off. Until the switcher switches, the old one
            // idles.
            if network.snapshot.verdict == "idle" { _ = downgrade("surge", runningMs: w.statsSnapshot.processorMsEstimate) }
        } else if f.hasConverter, let w = converter, !isSmoothingLocked, autoSmoothing != nil, network.snapshot.verdict == "observed",
                  modeOverride == nil, let fps = videoFormat?.frameRate, fps > 0 {
            // Running measurement: if the moving processor time stays above the budget for `overBudgetS`, switch to a
            // faster mode before a surge topples smoothing (finding 68af257: 35 of 41.7 ms)
            let st = w.statsSnapshot
            let budget = 1000 / fps
            if st.processorCalls > 50, st.processorMsEstimate > budget * AutoSmoothing.reserveFraction {
                let since = overBudgetSince ?? now
                overBudgetSince = since
                if now - since >= Self.overBudgetS {
                    overBudgetSince = nil
                    _ = downgrade(String(format: "running %.1f ms per pair, above %.0f %% of %.1f ms", st.processorMsEstimate,
                                           AutoSmoothing.reserveFraction * 100, budget), runningMs: st.processorMsEstimate)
                }
            } else {
                overBudgetSince = nil
            }
        }
        if f.hasConverter, !isSmoothingLocked, let w = converter, w.statsSnapshot.processorErrors >= Self.maxProcessorErrors,
           w.statsSnapshot.processorErrors * 2 > w.statsSnapshot.processorCalls {
            // Processor fails on every call (e.g. VM without a matching driver, -19740): otherwise only the
            // passed-through frames arrive. Idle until the end (no more processor calls), without restart.
            let st = w.statsSnapshot
            isSmoothingLocked = true
            smoothingProblem = "Frame processor fails: \(st.processorErrors) of \(st.processorCalls) calls"
                + (st.lastError.map { " (\($0))" } ?? "") + ", original rate"
            network.disabled(smoothingProblem ?? "")
            w.idle = true
            updateTargetRate()
            lastConverter = st
            logSmoothingEvent("Processor fails")
        }
        if s.endOfStream, s.failure == nil, s.videoQueued == 0, s.audioQueued == 0 {
            let end = max(s.lastVideoPTS, s.lastAudioEnd).seconds
            if currentTime >= end - 0.05 {
                applyRate(0, "end")
                state = .ended
                wantsPlay = false
            }
        }
    }

    private func summary(_ t: MediaTrack, videoError: String?) -> TrackSummary {
        var playable = false
        var detail = ""
        switch t.kind {
        case .video:
            playable = videoError == nil && VideoDecoderSupport.codec(of: t).map(VideoDecoderSupport.isAvailable) == true
            if let v = t.video { detail = "\(v.pixelWidth)×\(v.pixelHeight)" }
            if let fps = t.frameRate { detail += String(format: " %.3f fps", fps) }
            if t.number == videoTrack, let f = videoFormat {
                if let dv = f.dolbyVision { detail += " \(dv.description)" } else if f.isHDR { detail += " HDR" }
            }
            if let videoError { detail += " – \(videoError)" }
        case .audio:
            playable = AudioTrackChoice.isPlayable(t)
            if let a = t.audio { detail = "\(a.channels) ch. \(Int(a.samplingFrequency)) Hz" }
            if t.playbackCodecID == "A_DTS" { detail += " · DTS core" }
            if let core = t.coreCodecID { detail += " · plays core \(codecName(core))" }
            if t.companionAudio { detail += " · Companion audio" }
        case .subtitle:
            playable = SubtitleText.isText(t.codecID) || SubtitleText.isBitmap(t.codecID)
            detail = SubtitleText.isText(t.codecID) ? "Text" : t.codecID == "S_VOBSUB" ? "Image (VobSub)" : playable ? "Image (PGS)" : "not supported"
            if t.isForced { detail += " · forced" }
        case .other:
            break
        }
        if let enc = t.unsupportedEncoding { playable = false; detail += " – \(enc) not supported" }
        let note = t.kind == .video ? (playable ? nil : AudioTrackChoice.needsConverter) : AudioTrackChoice.note(t)
        var s = TrackSummary(number: t.number, kind: "\(t.kind)", codec: t.kind == .video ? videoCodecName(t) : codecName(t.codecID),
                             language: t.languageBCP47 ?? t.language, name: t.name, isDefault: t.isDefault,
                             isPlayable: playable, detail: detail, note: note)
        s.isLimited = AudioTrackChoice.isLimited(t)
        s.isCompanion = t.companionAudio
        s.channels = t.kind == .audio ? t.audio?.channels : nil
        return s
    }

    private func videoCodecName(_ t: MediaTrack) -> String { VideoDecoderSupport.name(t) ?? codecName(t.codecID) }

    private func codecName(_ id: String) -> String {
        switch id {
        case "V_MPEGH/ISO/HEVC": "HEVC"
        case "V_MPEG4/ISO/AVC": "H.264"
        case "V_MPEG2": "MPEG-2"
        case "V_MS/VFW/FOURCC": "VfW"
        case "A_AC3": "AC-3"
        case "A_EAC3": "E-AC-3"
        case "A_DTS": "DTS"
        case "A_TRUEHD": "TrueHD"
        case "A_PCM/INT/LIT", "A_PCM/INT/BIG", "A_PCM/BLURAY": "LPCM"
        case "A_ADTS": "AAC (ADTS)"
        case "A_MPEG/L3": "MP3"
        case "A_MPEG/L2": "MPEG-1 Layer II"
        case "V_VC1": "VC-1"
        case "S_HDMV/PGS": "PGS"
        case "S_HDMV/IG": "Menu (IG)"
        case "S_VOBSUB": "VobSub"
        case "S_TEXT/UTF8": "SRT"
        case let a where a.hasPrefix("A_AAC"): "AAC"
        default: id
        }
    }

    // MARK: - Diagnostics

    // MARK: - Counting displayed frames (HUD)

    /// Time of the video renderer's timebase (synchronizer), in seconds
    public var videoTimebaseSeconds: Double {
        let t = CMTimebaseGetTime(videoRenderer.timebase)
        return t.isValid ? t.seconds : 0
    }

    /// Time of the video renderer's timebase at host time `host` (seconds like `CACurrentMediaTime`, e.g. the
    /// timestamp of a display tick). Independent of when the call runs: the display link calls on the
    /// main thread late, but the timebase at its timestamp is still exact.
    public func videoTimebaseSeconds(host: Double) -> Double? {
        let h = CMTime(seconds: host, preferredTimescale: 1_000_000_000)
        let t = CMSyncConvertTime(h, from: CMClockGetHostTimeClock(), to: videoRenderer.timebase)
        return t.isValid ? t.seconds : nil
    }

    /// PTS of visibly enqueued frames in (von, bis] of the timebase, ascending (empty without playback)
    public func videoFramePTS(after from: Double, upTo to: Double) -> [Double] {
        feeder?.shownFramePTS(after: from, upTo: to) ?? []
    }

    /// Distinct PTS of visibly enqueued frames in (von, bis] of the timebase (nil without playback)
    public func dueVideoFrames(after from: Double, upTo to: Double) -> Int? {
        feeder?.shownFrames(after: from, upTo: to)
    }

    /// Visibly enqueued since the start of this run and of those not yet due at the timebase
    public func shownVideoFrames(at time: Double) -> (enqueued: Int, pending: Int)? {
        feeder.map { let p = $0.pendingShownFrames(after: time); return (p.queued, p.pending) }
    }

    /// Video renderer counters (AVVideoPerformanceMetrics, tvOS/iOS 17.4, macOS 14.4): total frames (including
    /// discarded ones), discarded, corrupted, shown with optimized compositing, accumulated delay
    public struct RendererFrameMetrics: Sendable {
        public let total: Int
        public let dropped: Int
        public let corrupted: Int
        public let optimized: Int
        public let accumulatedDelay: Double
    }

    public func rendererFrameMetrics() async -> RendererFrameMetrics? {
        guard #available(macOS 14.4, iOS 17.4, tvOS 17.4, *) else { return nil }
        guard let m = await videoRenderer.videoPerformanceMetrics else { return nil }
        return RendererFrameMetrics(total: m.totalNumberOfFrames, dropped: m.numberOfDroppedFrames,
                                    corrupted: m.numberOfCorruptedFrames,
                                    optimized: m.numberOfFramesDisplayedUsingOptimizedCompositing,
                                    accumulatedDelay: m.totalAccumulatedFrameDelay)
    }

    /// Most recently displayed video frame as a CGImage with its geometry (finding Apple TV 13: the screenshot does not
    /// capture the display layer; the app places the image at the computed position). nil without a displayed frame.
    public func displayedVideoFrame() -> (image: CGImage, geometry: FrameGeometry)? {
        guard let p = displayedFrameBuffer(), let image = Self.videoFrame(off: p) else { return nil }
        return (image, p.geometry)
    }

    /// Most recently displayed video frame as a pixel buffer (only grab, compute nothing: for the main thread). Converting
    /// to a CGImage is done by `videobild(off:)` on any queue (task Engine 47: picture for the control API
    /// without stalling the main thread).
    public func displayedFrameBuffer() -> DisplayedFrameBuffer? {
        guard let pb = videoRenderer.displayedPixelBuffer() else { return nil }
        return DisplayedFrameBuffer(buffer: pb, geometry: FrameGeometry.off(wasShown: pb))
    }

    /// Convert a pixel buffer to a CGImage (VideoToolbox), cropped to the clean aperture. From any thread.
    public nonisolated static func videoFrame(off p: DisplayedFrameBuffer) -> CGImage? {
        let pb = p.buffer
        var cg: CGImage?
        guard VTCreateCGImageFromCVPixelBuffer(pb, options: nil, imageOut: &cg) == noErr, var image = cg else { return nil }
        // The renderer only shows the clean aperture (origin top left as with CGImage)
        let clean = CVImageBufferGetCleanRect(pb).integral
        if clean.width > 0, clean.height > 0, clean != CGRect(x: 0, y: 0, width: image.width, height: image.height),
           let k = image.cropping(to: clean) { image = k }
        return image
    }

    public func diagnostics() async -> PlaybackDiagnostics {
        var d = PlaybackDiagnostics(state: "\(state)", time: clockTime().seconds, rate: clockRate, duration: duration)
        d.hls = hls?.description ?? hlsFallback.map { "Fallback to the own engine: \($0)" }
        let ts = tick.snapshot
        var tk = ["calls": "\(ts.calls)", "overdue": "\(ts.overdue)", "duration_ms_max": "\(ts.durationMsMax)"]
        if let l = ts.running { tk["running"] = l; tk["running_since_s"] = ts.runningSinceS.map { "\($0)" } }
        if let l = ts.lastOverdue { tk["last_overdue"] = l }
        d.tick = tk
        if !firstStalls.isEmpty { d.firstStalls = firstStalls }
        d.audioOff = audioOff
        if audioOffTestMode { d.audioOffTestMode = true }
        d.audioPathRenewals = audioPathRenewals
        d.audioProblem = audioProblem?.rawValue
        if !audioDeviceChecks.isEmpty {
            d.audioDeviceChecks = audioDeviceChecks.map {
                var t = "\($0.occasion): \($0.finding.rawValue)"
                if let g = $0.device { t += " (\(g))" }
                if let n = $0.samples { t += String(format: ", %.0f samples", n) }
                return t + String(format: ", %.0f ms", $0.durationMs)
            }
        }
        d.smoothingPower = smoothingPower
        d.smoothingPowerReason = smoothingPowerReason
        d.smoothingPowerIdle = smoothingPowerIdle
        d.smoothingPowerSaving = smoothingPowerSaving
        d.smoothingPowerSavingReason = smoothingPowerSaving?.reason
        d.smoothingPowerSavingIdle = smoothingPowerSavingIdle
        if let s = feeder?.snapshot {
            d.videoEnqueued = s.videoEnqueued; d.videoHidden = s.videoHidden; d.videoLate = s.videoLate
            d.audioBroken = s.audioBroken; d.audioDuplicate = s.audioDuplicate
            d.audioEnqueued = s.audioEnqueued; d.audioDropped = s.audioDropped
            d.videoQueued = s.videoQueued; d.audioQueued = s.audioQueued
            d.endOfStream = s.endOfStream; d.feederFailure = s.failure; d.audioDecoder = s.audioDecoder
            if feeder?.hasVideo == true, s.videoEnqueued + s.videoQueued > 0 { d.videoReadUntil = s.lastVideoPTS.seconds }
            if feeder?.hasAudio == true, s.audioEnqueued + s.audioQueued > 0 { d.audioReadUntil = s.lastAudioEnd.seconds }
            d.audioStart = s.firstAudioPTS?.seconds
            if !s.geometry.isEmpty { d.frameGeometry = s.geometry }
        }
        d.videoRendererStatus = Self.name(videoRenderer.status)
        d.videoRendererError = videoRenderer.error.map { "\($0)" }
        d.audioRendererStatus = Self.name(audioRenderer.status)
        d.audioRendererError = audioRenderer.error.map { "\($0)" }
        d.readyForDisplay = displayLayer.isReadyForDisplay
        if let pb = videoRenderer.displayedPixelBuffer() {
            d.displayedPixelFormat = DecoderProbe.fourCC(CVPixelBufferGetPixelFormatType(pb))
            d.displayedSize = "\(CVPixelBufferGetWidth(pb))x\(CVPixelBufferGetHeight(pb))"
            // Only the attachment of the displayed frame proves how the layer scales; without it square, with a
            // hint when the format says something else
            var ph = 1.0, pv = 1.0
            if let par = CVBufferCopyAttachment(pb, kCVImageBufferPixelAspectRatioKey, nil) as? NSDictionary,
               let h = (par[kCVImageBufferPixelAspectRatioHorizontalSpacingKey] as? NSNumber)?.doubleValue,
               let v = (par[kCVImageBufferPixelAspectRatioVerticalSpacingKey] as? NSNumber)?.doubleValue, h > 0, v > 0 {
                ph = h; pv = v
            }
            d.displayedAspect = VideoFormat.aspectText(width: Double(CVPixelBufferGetWidth(pb)) * ph / pv,
                                                       height: Double(CVPixelBufferGetHeight(pb)))
            if ph == pv, let f = videoFormat, f.pixelAspect != nil {
                d.displayedAspect! += " (frame without PAR, format \(f.displayAspectText))"
            }
            d.displayedTransfer = CVBufferCopyAttachment(pb, kCVImageBufferTransferFunctionKey, nil) as? String
            d.displayedDolbyVision = CVBufferCopyAttachment(pb, "DolbyVisionRPUData" as CFString, nil) != nil
            d.displayedPrimaries = CVBufferCopyAttachment(pb, kCVImageBufferColorPrimariesKey, nil) as? String
            d.displayedGeometry = FrameGeometry.off(wasShown: pb)
        }
        d.reader = demuxer == nil ? nil : readerName
        if let f = videoFormat {
            d.pixelAspect = f.pixelAspect.map { "\($0.h):\($0.v)" + (aspectRatioFromServer ? " (Server)" : "") }
            if d.displayedAspect == nil { d.displayedAspect = f.displayAspectText }
            d.videoFormat = "\(DecoderProbe.fourCC(f.codecType)) \(f.dimensions.width)x\(f.dimensions.height) HDR=\(f.isHDR)"
            if let dv = f.dolbyVision {
                d.videoFormat! += " \(dv.description)"
                if let s = f.sampleRewriter?.statsSnapshot {
                    d.videoFormat! += " (RPU \(s.rpuConverted) converted, \(s.rpuDropped) discarded, EL \(s.extensionDiscarded) discarded)"
                }
            }
        }
        d.videoProblem = videoProblem
        if let n = selectedAudioTrack, let a = audioFormats.cached(n) {
            d.audioFormat = "\(a.codecName) \(Int(a.sampleRate)) Hz \(a.channels) ch"
        }
        if demuxer != nil {
            d.audioChoice = audioChoice
            d.audioNotPlayable = tracks.filter { $0.kind == "audio" && !$0.isPlayable }
                .map { "#\($0.number) \($0.codec) \($0.language): \($0.note ?? "not playable")" }
        }
        if let io = await demuxer?.ioStatistics { d.ioReads = io.reads; d.ioBytes = io.bytes }
        d.io = IOMeter.shared.snapshot
        d.ahead = lastAhead
        var fromPoint = AudioBufferStatus(autoFlushes: audioFlushes, bufferingStops: stalls, bufferingProfile: bufferingProfile.description)
        if let f = feeder, f.hasAudio {
            let s = f.snapshot, now = clockTime().seconds
            if s.audioEnqueued + s.audioQueued > 0 {
                fromPoint.seconds = max(0, s.lastAudioEnd.seconds - now)
                fromPoint.rendererSeconds = max(0, s.audioRendererEnd.seconds - now)
            }
            fromPoint.late = audioBefore.late + s.audioLate; fromPoint.underruns = audioBefore.underrunCount + s.audioUnderruns
            fromPoint.lateMaxMs = s.audioLateMaxMs
            fromPoint.retimed = s.audioRetimed; fromPoint.retimeMaxMs = s.audioRetimeMaxMs; fromPoint.discontinuities = s.audioDiscontinuities
        }
        d.audioBuffer = fromPoint
        d.audioRegulation = audioRegulation.snapshot
        d.buffering = isBuffering
        d.stalls = stalls
        d.restarts = restarts
        d.stallCount = stallCount
        d.angle = angle
        d.angleCount = angleCount
        d.angleError = angleError
        #if os(macOS)
        d.audioDevice = audioDevice
        d.audioDeviceChanges = audioDeviceChanges
        #endif
        d.restartReasons = restartReasons
        d.playbackRate = playbackRate
        d.volume = volume
        d.audioOffset = audioOffset
        d.subtitleOffset = subtitleOffset
        d.subtitleTrack = selectedSubtitleTrack
        d.subtitleText = subtitleText
        d.smoothing = autoSmoothing != nil ? "automatic" : smoothing.rawValue
        d.smoothingChoice = smoothingDecision
        d.smoothingIdle = smoothingIdle
        d.smoothingComparisonOff = converter == nil ? nil : smoothingComparisonOff
        d.smoothingLog = smoothingLog.isEmpty ? nil : smoothingLog
        d.activeSmoothing = activeSmoothing.rawValue
        d.smoothingProblem = smoothingProblem
        d.converter = converter?.statsSnapshot
        startMeter.update(firstVisible: feeder?.snapshot.firstVisible, warmup: d.converter?.warmup)
        d.playbackStarts = startMeter.all
        d.prewarmed = prewarmLog.isEmpty ? nil : prewarmLog
        d.lastConverter = converter == nil ? lastConverter : nil
        d.smoothingSafetyNet = (smoothingDecision?.mode ?? smoothing) != .off && (converter != nil || isSmoothingLocked) ? network.snapshot : nil
        d.telecine = telecinePath?.statsSnapshot
        d.interlaced = deinterlacerPath?.statsSnapshot
        d.vc1 = vc1Path?.statsSnapshot
        d.subtitles = subtitles.statistics
        if let n = selectedSubtitleTrack, let t = tracks.first(where: { $0.number == n }), t.detail.hasPrefix("Image") {
            d.subtitleSource = t.isServerImages ? "Server images" + (subtitleForcedOnly ? " (forced only)" : "") : "own decoder"
        }
        if let n = selectedSubtitleTrack, let s = serverSubtitles[n] { d.serverSubtitles = s.statsSnapshot }
        if let n = selectedSubtitleTrack, let s = serverTexts[n] {
            d.subtitleSource = "File from server"
            d.serverSubtitleFile = s.statsSnapshot
        }
        if let u = subtitleImage {
            d.subtitleImage = "\(Int(u.frame.minX)),\(Int(u.frame.minY)) \(Int(u.frame.width))×\(Int(u.frame.height)) / \(Int(u.canvas.width))×\(Int(u.canvas.height))"
        }
        if let n = selectedSubtitleTrack, let set = subtitles.pgsDisplaySet(at: Nanoseconds.from(seconds: d.time - subtitleOffset), track: n) {
            d.pgs = String(format: "%.3f ", set.time.seconds) + "\(set.videoWidth)×\(set.videoHeight) \(set.bitmaps.count) images "
                + set.bitmaps.map { "[\($0.x),\($0.y) \($0.width)×\($0.height)\($0.isForced ? " forced" : "")]" }.joined(separator: " ")
        }
        return d
    }

    private static func name(_ s: AVQueuedSampleBufferRenderingStatus) -> String {
        switch s {
        case .unknown: "unknown"
        case .rendering: "rendering"
        case .failed: "failed"
        @unknown default: "?"
        }
    }
}

/// For the clock queue: AVFoundation objects whose methods run there (the synchronizer and the renderers are meant
/// for calls from any thread, but are not marked `Sendable`)
struct NonSendableBox<T>: @unchecked Sendable {
    let value: T
    init(_ w: T) { value = w }
}

/// A displayed video frame for passing on to another queue. The renderer hands out the buffer read-only;
/// nobody writes into it anymore.
public struct DisplayedFrameBuffer: @unchecked Sendable {
    public let buffer: CVPixelBuffer
    public let geometry: FrameGeometry
}

// MARK: - HLS (task Engine 52, part 2)

extension PlaybackEngine {
    /// UHD disc image via AVPlayer/HLS from the server. The own engine idles; it reads chapters, duration and video
    /// format (for the display mode and HDR) from the disc image on the side. If HLS fails at start or midway, the
    /// own engine continues playing the disc image at the same position (`performHLSFallback`).
    func openHLS(_ z: HLSPath.Target, fromPoint: Double?) {
        openAngle = nil
        startPosition = nil
        startMeasurement()
        enqueue { [self] in
            hlsStop()
            await stopFeeder()
            reportMeasurement(converter)
            switcher?.cancel(); switcher = nil
            converter?.invalidate(); converter = nil
            discardPrepared()
            telecinePath?.invalidate(); telecinePath = nil
            deinterlacerPath?.invalidate(); deinterlacerPath = nil
            vc1Path?.invalidate(); vc1Path = nil
            activeSmoothing = .off
            smoothingDecision = nil
            targetRatePlan = nil
            updateTargetRate()
            setClock(0, time: .zero, "hls")
            empty(removeFrame: true)
            lastOpened = nil
            demuxer = nil
            subtitles.reset()
            for s in serverSubtitles.values { s.stop() }
            serverSubtitles = [:]
            for s in serverTexts.values { s.stop() }
            serverTexts = [:]
            subtitleForcedOnly = false
            subtitleText = nil
            subtitleImage = nil
            selectedSubtitleTrack = nil
            tracks = []
            chapters = []
            videoFormat = nil
            videoTrack = nil
            angleCount = 1; angle = 1
            duration = 0
            currentTime = fromPoint ?? 0
            stalls = 0
            hitchStart = nil; lastHitchMs = nil; hitchMsSum = 0
            audioOffset = 0
            subtitleOffset = Self.normalizedOffset(z.subtitleOffset)
            hlsFallback = nil
            title = z.hls.absoluteString
            state = .loading
            #if os(iOS) || os(tvOS)
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setSupportsMultichannelContent(true)
            try? AVAudioSession.sharedInstance().setActive(true)
            #endif
            do {
                let v = try HLSProxy(target: z.hls, header: z.header, session: z.session)
                try await v.start()
                let h = HLSPath(z, proxy: v)
                hls = h
                hlsPlayer = h.attachPlayer
                h.attachPlayer.volume = volume
                Task { [weak self] in await self?.hlsInfo(h) }
                try await h.ready()
                guard hls === h, !Task.isCancelled else { return }
                if let fromPoint, fromPoint > 0 {
                    _ = await h.attachPlayer.seek(to: CMTime(seconds: fromPoint, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                }
                await h.disableSubtitles()
                let hlsTracks = await h.audioTracks()
                await h.preferCompanionAudio(hlsTracks)
                tracks = hlsTracks + tracks
                selectedAudioTrack = h.selectedAudio() ?? tracks.first { $0.kind == "audio" }?.number
                audioChoice = "HLS (server's choice)"
                let d = h.item.duration.seconds
                if duration == 0, d.isFinite, d > 0 { duration = d }
                hlsObserve(h)
                wantsPlay = false
                state = .ready
                startMeter.ready()
                print("[Engine] HLS ready: \(h.description)")
            } catch {
                if Task.isCancelled { return }
                performHLSFallback("\(error)", fromPoint: fromPoint)
            }
        }
    }

    /// Chapters, duration and video format from the disc image (own demuxer, only header, playlist and probe)
    private func hlsInfo(_ h: HLSPath) async {
        let z = h.target
        guard let d = try? await MediaOpener.open(url: z.fallback, headers: z.header, session: z.session, playlist: z.playlist),
              hls === h else { return }
        h.info = d
        chapters = await d.chapters
        if let s = await d.info.duration?.seconds, s > 0 { duration = s }
        if let video = await d.tracks.first(where: { $0.kind == .video && $0.isEnabled }), var f = try? VideoFormatFactory.make(for: video) {
            if let a = z.display, let g = f.withDisplaySize(width: a.width, height: a.height) { f = g }
            videoFormat = f
            videoTrack = video.number
        }
    }

    private func hlsObserve(_ h: HLSPath) {
        h.periodicObserver = h.attachPlayer.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.hlsTick(t) }
        }
        let nc = NotificationCenter.default
        h.endObservers = [
            nc.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: h.item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.hls === h else { return }
                    self.wantsPlay = false
                    self.isBuffering = false
                    self.state = .ended
                }
            },
            nc.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: h.item, queue: .main) { [weak self] n in
                let f = (n.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error).map { "\($0)" } ?? "unknown"
                MainActor.assumeIsolated {
                    guard let self, self.hls === h else { return }
                    self.performHLSFallback("HLS aborted: \(f)", fromPoint: self.currentTime)
                }
            },
        ]
    }

    private func hlsTick(_ t: CMTime) {
        guard let h = hls else { return }
        if h.item.status == .failed {
            performHLSFallback("HLS: \(h.item.error.map { "\($0)" } ?? "item failed")", fromPoint: currentTime)
            return
        }
        if !isSeeking, t.isValid, t.seconds.isFinite { currentTime = t.seconds }
        updateSubtitle(t)
        // Hitch: the system is waiting for data although it should be playing
        let waiting = state == .playing && h.attachPlayer.timeControlStatus == .waitingToPlayAtSpecifiedRate
            && h.attachPlayer.reasonForWaitingToPlay == .toMinimizeStalls
        if waiting != isBuffering {
            isBuffering = waiting
            if waiting { stalls += 1 }
        }
    }

    func hlsPlay() {
        guard let h = hls else { return }
        wantsPlay = true
        if state == .ended { hlsSeek(0) }
        h.attachPlayer.rate = playbackRate
        state = .playing
    }

    func hlsPause() {
        guard let h = hls else { return }
        wantsPlay = false
        isBuffering = false
        h.attachPlayer.pause()
        if state == .playing { state = .paused }
    }

    func hlsSeek(_ seconds: Double) {
        guard let h = hls else { return }
        let target = max(0, duration > 0 ? min(seconds, duration) : seconds)
        currentTime = target
        if state == .ended { state = .paused }
        isSeeking = true
        // Jump by hand: the nearest entry point within a second is enough and shows a picture sooner
        let isJump = isQuickRestart
        let tolerance = isJump ? CMTime(value: 1, timescale: 1) : .zero
        isQuickRestart = false
        let began = ContinuousClock.now
        seekNumber &+= 1
        let number = seekNumber
        h.attachPlayer.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] _ in
            Task { @MainActor in
                // Superseded by a newer seek: that one is still running
                guard let self, self.hls === h, number == self.seekNumber else { return }
                self.seekLanded = number
                self.isSeeking = false
                self.updateSubtitle(h.attachPlayer.currentTime())
                guard isJump, self.wantsPlay else { return }
                // The picture is there: play what has been loaded instead of waiting until AVPlayer trusts its buffer.
                // If the network does not keep up, it stops and waits as usual.
                let landed = began.duration(to: .now)
                h.attachPlayer.playImmediately(atRate: self.playbackRate)
                await self.measureJump(h, number: number, began: began, landed: landed)
            }
        }
    }

    /// Diagnostics: how long the last jump took until the picture was there and until the film was running again
    private func measureJump(_ h: HLSPath, number: Int, began: ContinuousClock.Instant, landed: Duration) async {
        let from = h.attachPlayer.currentTime()
        while began.duration(to: .now) < .seconds(15) {
            guard hls === h, number == seekNumber, wantsPlay else { return }
            if h.attachPlayer.timeControlStatus == .playing, h.attachPlayer.currentTime() > from {
                lastJump = "picture after \(landed / .milliseconds(1)) ms, running after \(began.duration(to: .now) / .milliseconds(1)) ms"
                return
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        lastJump = "not running after 15 s"
    }

    func hlsStop() {
        guard let h = hls else { return }
        h.stop()
        hls = nil
        hlsPlayer = nil
        isBuffering = false
        isSeeking = false
    }

    /// HLS failed: the same disc image with the own engine, at the same position
    private func performHLSFallback(_ reason: String, fromPoint: Double?) {
        guard let z = hls?.target else { return }
        print("[Engine] HLS fallback to the own engine: \(reason)")
        PlaybackMetrics.log.notice("hls_rueckfall grund=\(reason, privacy: .public)")
        let onPlay = wantsPlay
        hlsStop()
        open(url: z.fallback, headers: z.header, session: z.session, playlist: z.playlist, audioOffset: z.audioOffset,
             subtitleOffset: z.subtitleOffset, display: z.display, fromPoint: fromPoint, companionAudio: z.companionAudio)
        hlsFallback = reason
        if onPlay {
            enqueue { [self] in if state == .ready || state == .paused { play() } }
        }
    }
}

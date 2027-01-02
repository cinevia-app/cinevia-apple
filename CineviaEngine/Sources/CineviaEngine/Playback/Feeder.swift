import AVFoundation
import CoreMedia
import DTSCore
import Foundation

/// Feeds the video and audio renderers from a starting point. Every seek creates a new feeder, so late packets of an
/// old run can never get into the renderers.
///
/// Flow: a Task reads packets from the demuxer, builds CMSampleBuffers and puts them into two queues.
/// The renderers fetch on `queue` as soon as they are ready (`requestMediaDataWhenReady`); after every
/// new packet there is an additional nudge so that a queue that ran empty does not get stuck.
final class Feeder: @unchecked Sendable {
    struct Config: @unchecked Sendable {
        var demuxer: any MediaDemuxer
        var videoTrack: MediaTrack?
        var videoFormat: VideoFormat?
        var audioTrack: MediaTrack?
        var formats: AudioFormatCache
        var videoRenderer: AVSampleBufferVideoRenderer
        var audioRenderer: AVSampleBufferAudioRenderer
        /// Target time: video frames before it are decoded but not shown; audio before it is discarded.
        var start: Nanoseconds
        /// Subtitle tracks whose packets are collected (text always all, PGS only the chosen one)
        var subtitleTracks: [MediaTrack] = []
        var subtitles: SubtitleStore?
        /// Second video path (spike 7): compressed frames go into the converter, its uncompressed output into the renderer
        var converter: (any SecondaryVideoPath)?
        /// Audio offset: added to the timestamps of every audio packet (positive = audio later). No resampling.
        var audioOffset: Nanoseconds = 0
        /// Synchronizer clock: detect late audio packets (renderer ran empty)
        var timebase: CMTimebase?
        /// Reserve ahead of the renderers in seconds (audio by time, video by time assuming 60 frames/s); network
        /// and load need more than a local file (`PlaybackEngine.Pufferung`)
        var burst: Double = 2
    }

    /// Upper limits of the queues ahead of the renderers
    static let maxVideoQueued = 48
    /// Audio limited by time: Blu-ray LPCM comes in 5 ms packets, 192 packets would be only 1 s of reserve
    static let maxAudioQueuedTime: Nanoseconds = 2_000_000_000
    static let maxAudioQueued = 4096

    private let config: Config
    /// Limits of this run: with an offset, audio and video are up to 5 s apart in the file. Audio later means more
    /// audio in the reserve (it comes out of the file earlier), audio earlier means more frames (assuming at most 60
    /// frames/s).
    private let maxVideoQueued: Int
    private let maxAudioQueuedTime: Nanoseconds
    private let queue = DispatchQueue(label: "engine.feeder", qos: .userInteractive)
    private let lock = NSLock()
    private var videoQueue: [CMSampleBuffer] = []
    private var audioQueue: [CMSampleBuffer] = []
    /// only used in the reading Task
    private var audioDecoder: (any AudioPacketDecoder)?
    private(set) var audioDecoderStatus: String?
    private var endOfStream = false
    private var stopped = false
    private var converterFinished = false
    /// The second path waited for its setup during startup (see `isPrerolled`)
    private var pathHasWaited = false
    private var task: Task<Void, Never>?

    // Counters for diagnostics and preroll (under lock)
    private(set) var videoEnqueued = 0
    /// Geometry per frame kind (under lock; `noteShown`)
    private var geometry: [String: FrameGeometry] = [:]
    private(set) var audioEnqueued = 0
    private(set) var videoHidden = 0
    /// Converter output frames that only reached the renderer after their PTS (shown late or not at all)
    private(set) var videoLate = 0
    /// How far (finding 20c9adf: "90 of 90 too late", but nothing discarded): converter output frames that arrived more
    /// than one frame duration after their PTS (clearly too late, `videoLate` counts every one), sum and maximum of the
    /// lateness, sum and smallest lead of the punctual ones (ms, against the renderer's clock)
    private(set) var videoLateSignificant = 0
    private(set) var videoLateMsSum = 0.0
    private(set) var videoLateMsMax = 0.0
    private(set) var videoLeadMsSum = 0.0
    private(set) var videoLeadMsMin = Double.infinity
    private(set) var audioDropped = 0
    /// Audio packets that only reached the renderer after their time (it played silence until then), and how often
    /// that started after punctual packets (underruns); longest lateness in ms
    private(set) var audioLate = 0
    private(set) var audioUnderruns = 0
    private(set) var audioLateMaxMs = 0.0
    private var audioWasLate = false
    /// End of the audio packet most recently given to the renderer (reserve in the renderer)
    private(set) var audioRendererEnd: Nanoseconds = 0
    /// only in the reading Task: carry audio timestamps forward from the frame count (`AudioContinuity`); counters
    /// under lock
    private var connector = AudioContinuity()
    private(set) var audioRetimed = 0
    private(set) var audioDiscontinuities = 0
    private(set) var audioRetimeMaxMs = 0.0
    /// ENGINE_AUDIO_CHECK=0 turns off the check of AC-3 frames (to reproduce the loop brake)
    static let audioCheck = ProcessInfo.processInfo.environment["ENGINE_AUDIO_CHECK"] != "0"
    /// Discarded audio frames: broken (AC-3 truncated, without sync) or timestamp not after the previous one (duplicate)
    private(set) var audioBroken = 0
    private(set) var audioDuplicate = 0
    /// only in the reading Task: start of the most recently accepted audio packet
    private var lastAudioStart: Nanoseconds?
    private(set) var lastVideoPTS: Nanoseconds = 0
    private(set) var lastAudioEnd: Nanoseconds = 0
    /// First audio packet of this run (with offset): after a jump it should lie at the target, not behind it
    private(set) var firstAudioPTS: Nanoseconds?
    private(set) var failure: String?
    /// PTS (seconds) of the most recently visibly enqueued frames, for counting due frames at the timebase
    private var shownPTS: [Double] = []
    private var firstVisible: (uptime: Double, pts: Double)?
    private var firstAudioUptime: Double?
    /// Visibly enqueued frames since the start of this run
    private(set) var shownCount = 0

    init(_ config: Config) {
        self.config = config
        let before = max(0, -config.audioOffset), after = max(0, config.audioOffset)
        // Frames: 48 were enough for 2 s at 24 frames/s; more reserve means more frames (assuming at most 60/s;
        // at 24/s, 6 s of reserve are 288 frames = 12 s, limited by the audio)
        let extra = max(0, config.burst - 2)
        maxVideoQueued = Self.maxVideoQueued + Int(((before.seconds + extra) * 60).rounded(.up))
        maxAudioQueuedTime = Nanoseconds.from(seconds: max(2, config.burst)) + after
    }

    var hasVideo: Bool { config.videoTrack != nil && config.videoFormat != nil }
    var hasConverter: Bool { config.converter != nil }
    var hasAudio: Bool { config.audioTrack != nil }
    /// Numbers of the subtitle tracks this feeder collects
    var subtitleTracks: Set<UInt64> { Set(config.subtitleTracks.map(\.number)) }

    func start() {
        let video = config.videoRenderer
        let audio = config.audioRenderer
        if hasVideo {
            let q = queue
            config.converter?.onOutput = { [weak self] in
                guard let self else { return }
                q.async { self.drain() }
            }
            video.requestMediaDataWhenReady(on: queue) { [weak self] in self?.drain() }
        }
        if hasAudio {
            audio.requestMediaDataWhenReady(on: queue) { [weak self] in self?.drain() }
        }
        task = Task.detached(priority: .userInitiated) { [weak self] in
            await self?.demuxLoop()
        }
    }

    /// Ends reading and fetching. After that this feeder no longer touches the renderers.
    func stop() async {
        lock.withLock { stopped = true }
        task?.cancel()
        _ = await task?.value
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            queue.async {
                self.config.converter?.onOutput = nil
                if self.hasVideo { self.config.videoRenderer.stopRequestingMediaData() }
                if self.hasAudio { self.config.audioRenderer.stopRequestingMediaData() }
                self.lock.withLock {
                    self.videoQueue.removeAll()
                    self.audioQueue.removeAll()
                }
                c.resume()
            }
        }
    }

    struct Snapshot: Sendable {
        var videoEnqueued, audioEnqueued, videoQueued, audioQueued, videoHidden, audioDropped: Int
        var audioBroken = 0, audioDuplicate = 0
        var audioLate = 0, audioUnderruns = 0, audioLateMaxMs = 0.0
        var audioRendererEnd: Nanoseconds = 0
        var audioRetimed = 0, audioDiscontinuities = 0, audioRetimeMaxMs = 0.0
        var videoLate = 0
        var videoLateSignificant = 0, videoLateMsSum = 0.0, videoLateMsMax = 0.0
        var videoLeadMsSum = 0.0, videoLeadMsMin: Double?
        var endOfStream: Bool
        var lastVideoPTS: Nanoseconds
        var lastAudioEnd: Nanoseconds
        var firstAudioPTS: Nanoseconds?
        var failure: String?
        var audioDecoder: String?
        /// First visibly enqueued frame (start measurement): system time (`systemUptime`) and PTS in seconds
        var firstVisible: (uptime: Double, pts: Double)?
        /// First sound packet at the renderer (system time)
        var firstAudioUptime: Double?
        /// Geometry per frame kind of the enqueued frames (finding Apple TV 13, bar on the left)
        var geometry: [FrameGeometry] = []
    }

    /// Call under lock
    private var audioFull: Bool {
        guard let first = audioQueue.first else { return false }
        if audioQueue.count >= Self.maxAudioQueued { return true }
        let start = CMSampleBufferGetPresentationTimeStamp(first)
        guard start.isValid else { return audioQueue.count >= 192 }
        return lastAudioEnd - Nanoseconds.from(seconds: start.seconds) >= maxAudioQueuedTime
    }

    /// Under lock: remember the PTS of an enqueued frame if it is to be shown (not DoNotDisplay)
    private func noteShown(_ sb: CMSampleBuffer) {
        if let a = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]],
           a.first?[kCMSampleAttachmentKey_DoNotDisplay] as? Bool == true { return }
        let t = sb.presentationTimeStamp
        guard t.isValid else { return }
        if firstVisible == nil { firstVisible = (ProcessInfo.processInfo.systemUptime, t.seconds) }
        if let g = FrameGeometry.off(sb) { FrameGeometry.count(g, in: &geometry) }
        shownPTS.append(t.seconds)
        shownCount += 1
        if shownPTS.count > 720 { shownPTS.removeFirst(shownPTS.count - 600) }
    }

    /// Distinct PTS of visibly enqueued frames in (von, bis]: that many frames were due at the timebase
    func shownFrames(after from: Double, upTo to: Double) -> Int {
        lock.withLock { Set(shownPTS.filter { $0 > from && $0 <= to }).count }
    }

    /// PTS of visibly enqueued frames in (von, bis], ascending and without duplicates (target cadence of the HUD)
    func shownFramePTS(after from: Double, upTo to: Double) -> [Double] {
        lock.withLock { Array(Set(shownPTS.filter { $0 > from && $0 <= to })).sorted() }
    }

    /// Visibly enqueued frames that are not yet due at timebase `time` (still sitting in the renderer)
    func pendingShownFrames(after time: Double) -> (queued: Int, pending: Int) {
        lock.withLock { (shownCount, shownPTS.filter { $0 > time }.count) }
    }

    /// Queue ahead of a renderer is full (buffering can then no longer expect more lead)
    var isQueueFull: Bool { lock.withLock { videoQueue.count >= maxVideoQueued || audioFull } }

    var snapshot: Snapshot {
        lock.withLock {
            Snapshot(videoEnqueued: videoEnqueued, audioEnqueued: audioEnqueued, videoQueued: videoQueue.count,
                     audioQueued: audioQueue.count, videoHidden: videoHidden, audioDropped: audioDropped,
                     audioBroken: audioBroken, audioDuplicate: audioDuplicate, audioLate: audioLate,
                     audioUnderruns: audioUnderruns, audioLateMaxMs: audioLateMaxMs, audioRendererEnd: audioRendererEnd,
                     audioRetimed: audioRetimed, audioDiscontinuities: audioDiscontinuities, audioRetimeMaxMs: audioRetimeMaxMs,
                     videoLate: videoLate,
                     videoLateSignificant: videoLateSignificant, videoLateMsSum: videoLateMsSum, videoLateMsMax: videoLateMsMax,
                     videoLeadMsSum: videoLeadMsSum,
                     videoLeadMsMin: videoLeadMsMin.isFinite ? videoLeadMsMin : nil,
                     endOfStream: endOfStream, lastVideoPTS: lastVideoPTS, lastAudioEnd: lastAudioEnd,
                     firstAudioPTS: firstAudioPTS, failure: failure,
                     audioDecoder: audioDecoderStatus, firstVisible: firstVisible, firstAudioUptime: firstAudioUptime,
                     geometry: geometry.values.sorted { $0.kind < $1.kind })
        }
    }

    /// Enough data for a clean start: first visible frame and some audio, or end/error.
    /// `prebuffer` > 0: in addition, that many seconds of video and audio read past the start (or the queues full).
    func isPrerolled(prebuffer: Double = 0) -> Bool {
        lock.withLock {
            if endOfStream || failure != nil { return true }
            // Converter is still being set up (`ConverterPromise`): keep reading but do not start. After that a full queue no
            // longer counts as reserve until the converter has output 4 frames (it filled up while waiting)
            if config.converter?.isAwaitingSetup == true { pathHasWaited = true; return false }
            // With a converter, videoEnqueued only counts visible output frames (hidden ones are swallowed there)
            let visibleVideo = config.converter != nil ? videoEnqueued : videoEnqueued - videoHidden
            let videoFull = videoQueue.count >= maxVideoQueued && !pathHasWaited
            let videoOK = !hasVideo || visibleVideo >= 4 || videoFull
            // Large audio packets (MakeMKV: 96 ms of E-AC-3 each): the renderer is satisfied before 16 of them, and with
            // a full video queue nothing more is read. Waiting would only end with the deadline.
            // Likewise if all sound so far was unusable
            let nothingMoreComes = videoQueue.count >= maxVideoQueued
                && (audioEnqueued > 0 && !audioQueue.isEmpty || audioEnqueued == 0 && audioQueue.isEmpty && audioBroken > 0)
            let audioOK = !hasAudio || audioEnqueued >= 16 || audioFull || nothingMoreComes
            guard videoOK && audioOK else { return false }
            guard prebuffer > 0 else { return true }
            if videoFull || audioFull { return true }
            let target = config.start.seconds + prebuffer
            return (!hasVideo || lastVideoPTS.seconds >= target) && (!hasAudio || lastAudioEnd.seconds >= target)
        }
    }

    /// After a jump by hand: the first picture and the first moment of sound are at the renderers. The reserve grows while
    /// the film already runs.
    static let quickReserve = 0.2
    func isReadyForQuickStart(audio: Bool = true) -> Bool {
        lock.withLock {
            if endOfStream || failure != nil { return true }
            if config.converter?.isAwaitingSetup == true { pathHasWaited = true; return false }
            let target = config.start.seconds + Self.quickReserve
            let visible = config.converter != nil ? videoEnqueued : videoEnqueued - videoHidden
            // Full queues: nothing more is read, waiting would not help
            let full = videoQueue.count >= maxVideoQueued && !pathHasWaited || audioFull
            return (!hasVideo || visible >= 1 && (full || lastVideoPTS.seconds >= target))
                && (!hasAudio || !audio || full && audioEnqueued == 0 && audioBroken > 0 || audioEnqueued >= 1 && (full || lastAudioEnd.seconds >= target))
        }
    }

    /// Read at most this many seconds ahead of the picture; nil: until the queues are full
    var leadLimit: Double? {
        get { lock.withLock { _leadLimit } }
        set { lock.withLock { _leadLimit = newValue } }
    }
    private var _leadLimit: Double?

    /// Under lock
    private var isAtLeadLimit: Bool {
        guard let l = _leadLimit, hasVideo else { return false }
        return lastVideoPTS.seconds - CMTimebaseGetTime(config.videoRenderer.timebase).seconds >= l
    }

    // MARK: - Reading

    private func demuxLoop() async {
        let c = config
        let videoNumber = hasVideo ? c.videoTrack?.number : nil
        let audioNumber = c.audioTrack?.number
        let subtitleTracks = Dictionary(c.subtitleTracks.map { ($0.number, $0) }, uniquingKeysWith: { a, _ in a })
        let counter = PlaybackCounter.shared
        do {
            while !Task.isCancelled {
                let full = lock.withLock { videoQueue.count >= maxVideoQueued || audioFull || isAtLeadLimit }
                if full {
                    let s0 = DispatchTime.now().uptimeNanoseconds
                    try await Task.sleep(for: .milliseconds(10))
                    counter.full(DispatchTime.now().uptimeNanoseconds - s0)
                    continue
                }
                // Metrics: time in the demuxer, of which waiting for the network, payload, then the preparation
                // (`PlaybackCounter`)
                let t0 = DispatchTime.now().uptimeNanoseconds, w0 = counter.readWaitNsNow
                guard var p = try await c.demuxer.nextPacket() else { break }
                let t1 = DispatchTime.now().uptimeNanoseconds, w1 = counter.readWaitNsNow
                defer {
                    counter.demux(ns: t1 - t0, waitNs: w1 >= w0 ? w1 - w0 : 0, bytes: p.frames.reduce(0) { $0 + $1.count },
                                  prepareNs: DispatchTime.now().uptimeNanoseconds - t1)
                }
                // CoreMedia accepts no sample without data (damaged file)
                p.frames.removeAll(where: \.isEmpty)
                if p.frames.isEmpty { continue }
                if p.track == videoNumber, let vf = c.videoFormat {
                    let hide = p.timestamp < c.start || p.isInvisible
                    if let rw = vf.sampleRewriter { p.frames = p.frames.map(rw.rewrite) }
                    let sb = try SampleBufferFactory.video(p, format: vf.formatDescription,
                                                           frameDuration: c.videoTrack?.defaultDuration, doNotDisplay: hide)
                    lock.withLock {
                        videoQueue.append(sb)
                        if hide { videoHidden += 1 }
                        lastVideoPTS = max(lastVideoPTS, p.timestamp)
                    }
                } else if p.track == audioNumber, let track = c.audioTrack {
                    // Offset via the timestamps: the packet sounds shifted by audioOffset
                    p.timestamp += c.audioOffset
                    let end = p.timestamp + (p.duration ?? 0)
                    if end <= c.start {
                        lock.withLock { audioDropped += 1 }
                        continue
                    }
                    // Broken seam (converter segments): truncated AC-3 frame, remainder without sync, then the same
                    // timestamp once more. Discard such frames; the audio output bridges the gap with silence.
                    if Self.audioCheck, track.playbackCodecID == "A_AC3" || track.playbackCodecID == "A_EAC3",
                       !p.frames.allSatisfy(AC3Header.isComplete) {
                        lock.withLock { audioBroken += 1 }
                        continue
                    }
                    // The format comes from the first DTS core. A damaged packet or one with only the HD extension has none:
                    // the sound begins with the next one that does
                    if track.playbackCodecID == "A_DTS", c.formats.cached(track.number) == nil,
                       p.frames.first.flatMap({ DTSFrameHeader.findCore(in: $0) })?.primaryChannels == nil {
                        lock.withLock { audioBroken += 1; audioDecoderStatus = "DTS: no packet with a core so far" }
                        continue
                    }
                    if let last = lastAudioStart, p.timestamp <= last {
                        lock.withLock { audioDuplicate += 1 }
                        continue
                    }
                    lastAudioStart = p.timestamp
                    let format = try c.formats.format(for: track, firstFrame: p.frames.first)
                    var packet = p
                    if let make = format.makeDecoder {
                        // Software decoder (DTS core): packet -> LPCM; skip empty results (extension only)
                        if audioDecoder == nil { audioDecoder = make() }
                        let pcm = audioDecoder!.decode(p.frames)
                        let status = audioDecoder!.status
                        lock.withLock { audioDecoderStatus = status }
                        if pcm.isEmpty { continue }
                        packet.frames = [pcm]
                    }
                    // Join to the exact end of the previous buffer if the container only rounded
                    let pts = connector.pts(forValue: SampleBufferFactory.time(p.timestamp))
                    let sb = try SampleBufferFactory.audio(packet, format: format, pts: pts)
                    connector.built(sb)
                    let a = connector
                    lock.withLock {
                        audioRetimed = a.retimed; audioDiscontinuities = a.jumps; audioRetimeMaxMs = a.largestCorrectionMs
                    }
                    lock.withLock {
                        audioQueue.append(sb)
                        if firstAudioPTS == nil { firstAudioPTS = p.timestamp }
                        lastAudioEnd = max(lastAudioEnd, end)
                    }
                } else {
                    if let t = subtitleTracks[p.track] { c.subtitles?.add(p, track: t) }
                    continue
                }
                queue.async { [weak self] in self?.drain() }
            }
        } catch is CancellationError {
        } catch {
            lock.withLock { failure = "\(error)" }
        }
        lock.withLock { endOfStream = true }
        queue.async { [weak self] in self?.drain() }
    }

    // MARK: - Fetching (on `queue`)

    /// Lead of the second video path's output at the renderer (seconds); `SMOOTHING_PREROLL_MS`, 0 = no limit.
    /// 400 ms: above the 320-377 ms with which 68af257 ran 14 minutes without a discarded frame; the limit only prevents
    /// unbounded growth. 200 ms (206b016) saved no memory and let spikes of the processor through.
    static let converterPrerollS: Double = (ProcessInfo.processInfo.environment["SMOOTHING_PREROLL_MS"].flatMap(Double.init) ?? 400) / 1000
    private var fetchScheduled = false
    /// On `queue`: the video queue was empty at the last fetch although the renderer wanted more (metrics)
    private var videoEmpty = false

    /// On `queue`: drain after `s` seconds (lead limit), scheduled at most once
    private func fetchLater(_ s: Double) {
        guard !fetchScheduled else { return }
        fetchScheduled = true
        queue.asyncAfter(deadline: .now() + max(0.005, min(s, 0.1))) { [weak self] in
            self?.fetchScheduled = false
            self?.drain()
        }
    }

    private func drain() {
        let c = config
        if lock.withLock({ stopped }) { return }
        if hasVideo {
            if let w = c.converter {
                // Finished output frames into the renderer, then push compressed ones as long as the converter has room
                // Lead limit (Owner's finding: 370 ms lead, 20 RGhA frames in the renderer, 1.2 GB): while the clock runs,
                // the renderer only gets frames up to `converterPrerollS` ahead of the clock; the rest waits in the converter.
                while c.videoRenderer.isReadyForMoreMediaData {
                    // Lead per converter (memory budget by frame size, task Engine 33: tighter for 4K)
                    let prerollS = w.prerollS
                    if prerollS > 0, CMTimebaseGetRate(c.videoRenderer.timebase) > 0, let pts = w.nextPTS {
                        let before = CMTimeSubtract(pts, CMTimebaseGetTime(c.videoRenderer.timebase)).seconds
                        if before > prerollS {
                            fetchLater(before - prerollS)
                            break
                        }
                    }
                    guard let sb = w.dequeue() else { break }
                    // Distance of the PTS to the renderer's clock (the renderer hangs off the synchronizer): positive = lead
                    let running = CMTimebaseGetRate(c.videoRenderer.timebase) > 0
                    let intervalMs = CMTimeSubtract(sb.presentationTimeStamp, CMTimebaseGetTime(c.videoRenderer.timebase)).seconds * 1000
                    let durationMs = sb.duration.isValid && sb.duration.seconds > 0 ? sb.duration.seconds * 1000 : 1000 / 60
                    c.videoRenderer.enqueue(sb)
                    lock.withLock {
                        videoEnqueued += 1
                        if running, intervalMs.isFinite {
                            if intervalMs < 0 {
                                videoLate += 1
                                videoLateMsSum -= intervalMs
                                videoLateMsMax = max(videoLateMsMax, -intervalMs)
                                if -intervalMs > durationMs { videoLateSignificant += 1 }
                            } else {
                                videoLeadMsSum += intervalMs
                                videoLeadMsMin = min(videoLeadMsMin, intervalMs)
                            }
                        }
                        noteShown(sb)
                    }
                }
                while w.isReadyForMoreMediaData, let sb = pop(video: true) { w.submit(sb) }
                let finish = lock.withLock { () -> Bool in
                    guard endOfStream, videoQueue.isEmpty, !converterFinished else { return false }
                    converterFinished = true
                    return true
                }
                if finish { w.finish() }
            } else {
                while c.videoRenderer.isReadyForMoreMediaData, let sb = pop(video: true) {
                    c.videoRenderer.enqueue(sb)
                    lock.withLock { videoEnqueued += 1; noteShown(sb) }
                }
                // Renderer wants more, the queue is empty, the clock runs: the feeder cannot keep up (metrics; every
                // running empty is counted, not every call)
                let empty = c.videoRenderer.isReadyForMoreMediaData && !lock.withLock({ endOfStream })
                    && CMTimebaseGetRate(c.videoRenderer.timebase) > 0
                if empty, !videoEmpty { PlaybackCounter.shared.starvation() }
                videoEmpty = empty
            }
        }
        if hasAudio {
            while c.audioRenderer.isReadyForMoreMediaData, let sb = pop(video: false) {
                // If a packet only arrives after its time, the renderer played nothing until then (underrun)
                var lateMs: Double?
                if let tb = c.timebase, CMTimebaseGetRate(tb) > 0 {
                    let now = CMTimebaseGetTime(tb).seconds, pts = sb.presentationTimeStamp.seconds
                    if pts.isFinite, now.isFinite, pts < now - 0.005 { lateMs = (now - pts) * 1000 }
                }
                let end = sb.presentationTimeStamp + sb.duration
                c.audioRenderer.enqueue(sb)
                lock.withLock {
                    audioEnqueued += 1
                    if firstAudioUptime == nil { firstAudioUptime = ProcessInfo.processInfo.systemUptime }
                    if end.isValid { audioRendererEnd = max(audioRendererEnd, Nanoseconds.from(seconds: end.seconds)) }
                    if let ms = lateMs {
                        audioLate += 1
                        audioLateMaxMs = max(audioLateMaxMs, ms)
                        if !audioWasLate { audioUnderruns += 1 }
                        audioWasLate = true
                    } else {
                        audioWasLate = false
                    }
                }
            }
        }
        let (eos, vEmpty, aEmpty) = lock.withLock { (endOfStream, videoQueue.isEmpty, audioQueue.isEmpty) }
        if eos {
            if hasVideo && vEmpty && (c.converter?.isDrained ?? true) { c.videoRenderer.stopRequestingMediaData() }
            if hasAudio && aEmpty { c.audioRenderer.stopRequestingMediaData() }
        }
    }

    private func pop(video: Bool) -> CMSampleBuffer? {
        lock.withLock {
            if video { return videoQueue.isEmpty ? nil : videoQueue.removeFirst() }
            return audioQueue.isEmpty ? nil : audioQueue.removeFirst()
        }
    }
}

/// Audio formats per track; AC-3/E-AC-3 need the first frame for that, hence only at the first packet.
final class AudioFormatCache: @unchecked Sendable {
    private let lock = NSLock()
    private var formats: [UInt64: AudioFormat] = [:]

    func format(for track: MediaTrack, firstFrame: Data?) throws -> AudioFormat {
        if let f = lock.withLock({ formats[track.number] }) { return f }
        let f = try AudioFormatFactory.make(for: track, firstFrame: firstFrame)
        lock.withLock { formats[track.number] = f }
        return f
    }

    func cached(_ number: UInt64) -> AudioFormat? { lock.withLock { formats[number] } }

    func reset() { lock.withLock { formats.removeAll() } }
}

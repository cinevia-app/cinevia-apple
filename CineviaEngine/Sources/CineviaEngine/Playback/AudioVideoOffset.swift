import Accelerate
import Foundation

/// Measure the audio-video offset of the companion audio (task Engine 54, item 5).
///
/// The disc's original track (DTS) lies in the same transport stream as the video and carries the same clock: its
/// timestamps are lip-synchronous by definition. The companion audio is converted from it. At the measuring point the
/// engine decodes both (DTS via its own core decoder, E-AC-3 via AudioToolbox), places the samples on a timeline by their
/// timestamps the way the engine hands them to the renderer (encoder delay subtracted), and searches for the offset by
/// cross-correlation. Positive means: the companion audio sounds later than the video.
///
/// The estimated predictor of the DTS core (6 dB error margin) does not disturb the correlation: the peak stands far
/// above the rest (`fitQuality`, normalized correlation 0 to 1).
public struct AudioVideoOffsetMeasurement: Sendable, Codable, Equatable {
    /// Position of the measurement (seconds of the playlist)
    public var position: Double
    /// Offset in ms (positive = audio later than video); nil if not measurable
    public var offsetMs: Double?
    /// Normalized correlation at the peak (0 to 1); below 0.3 the measurement counts as uncertain
    public var fitQuality: Double?
    /// `companion_audio_versus_original`, `without_reference` (no original track), `error` (see `failure`)
    public var method: String
    public var failure: String?

    public init(position: Double, offsetMs: Double? = nil, fitQuality: Double? = nil, method: String, failure: String? = nil) {
        self.position = position; self.offsetMs = offsetMs; self.fitQuality = fitQuality; self.method = method; self.failure = failure
    }

    /// Goal of the task: at most 20 ms
    public static let limitMs = 20.0
    public static let minimumQuality = 0.3

    /// Measurement is usable and within the limit (nil: not applicable, for example audio from the same file)
    public var inTarget: Bool? {
        guard method == "companion_audio_versus_original" else { return method == "error" ? false : nil }
        guard let v = offsetMs, let g = fitQuality, g >= Self.minimumQuality else { return false }
        return abs(v) <= Self.limitMs
    }
}

enum AudioVideoOffset {
    /// Offset of `b` against `o` (both mono, same rate, same start): lag in samples by which `b` is later, with
    /// normalized correlation. First coarse at 1/6 of the rate (mean of 6), then fine at the peak.
    static func offset(companionAudio b: [Float], original o: [Float], rate: Double, maxMs: Double = 250,
                        window: Range<Int>? = nil) -> (lag: Double, fitQuality: Double)? {
        let n = min(b.count, o.count)
        let maxLag = Int(rate * maxMs / 1000)
        // Window in the original; with a margin for the lags in both directions
        let f = window ?? (maxLag..<(n - maxLag))
        guard f.lowerBound >= maxLag, f.upperBound <= n - maxLag, f.count > Int(rate / 4) else { return nil }
        let divisor = 6
        func coarse(_ x: [Float]) -> [Float] {
            var y = [Float](repeating: 0, count: x.count / divisor)
            for i in y.indices { var s: Float = 0; for k in 0..<divisor { s += x[i * divisor + k] }; y[i] = s / Float(divisor) }
            return y
        }
        let og = coarse(o), bg = coarse(b)
        let fg = (f.lowerBound / divisor)..<(f.upperBound / divisor)
        let lg = maxLag / divisor
        func correlation(_ a: [Float], _ c: [Float], _ win: Range<Int>, _ lag: Int) -> Double {
            var dot: Float = 0, ea: Float = 0, ec: Float = 0
            a.withUnsafeBufferPointer { pa in
                c.withUnsafeBufferPointer { pc in
                    let pA = pa.baseAddress! + win.lowerBound, pC = pc.baseAddress! + win.lowerBound + lag
                    vDSP_dotpr(pA, 1, pC, 1, &dot, vDSP_Length(win.count))
                    vDSP_svesq(pA, 1, &ea, vDSP_Length(win.count))
                    vDSP_svesq(pC, 1, &ec, vDSP_Length(win.count))
                }
            }
            let denominator = sqrt(Double(ea) * Double(ec))
            return denominator > 0 ? Double(dot) / denominator : 0
        }
        var values: [(lag: Int, k: Double)] = []
        for lag in -lg...lg { values.append((lag, correlation(og, bg, fg, lag))) }
        guard let highest = values.map(\.k).max(), highest > 0 else { return nil }
        // Periodic audio (test signals made of sine tones) has several equally high peaks: take the one closest to 0
        let best = values.filter { $0.k >= highest * 0.98 }.min { abs($0.lag) < abs($1.lag) }!
        // Fine: full rate around the coarse peak, then a parabola through the three best
        let middle = best.lag * divisor
        var fine: [(Int, Double)] = []
        for lag in max(-maxLag, middle - divisor - 1)...min(maxLag, middle + divisor + 1) {
            fine.append((lag, correlation(o, b, f, lag)))
        }
        guard let i = fine.indices.max(by: { fine[$0].1 < fine[$1].1 }) else { return nil }
        var lag = Double(fine[i].0)
        if i > 0, i < fine.count - 1 {
            let (y0, y1, y2) = (fine[i - 1].1, fine[i].1, fine[i + 1].1)
            let d = y0 - 2 * y1 + y2
            if d < 0 { lag += 0.5 * (y0 - y2) / d }
        }
        return (lag, fine[i].1)
    }

    /// Decode the packets of a track and place them as mono on a timeline from `t0` by their timestamps
    final class SignalTrack {
        let track: MediaTrack
        let rate: Double
        let t0: Nanoseconds
        var mono: [Float]
        private var decoder: (any AudioPacketDecoder)?
        private var channels = 0
        private(set) var packets = 0
        private var next: Int?

        init(track: MediaTrack, rate: Double, t0: Nanoseconds, duration: Double) {
            self.track = track
            self.rate = rate
            self.t0 = t0
            mono = [Float](repeating: 0, count: Int(rate * duration))
        }

        func take(_ p: MediaPacket) throws {
            if decoder == nil {
                let f = try AudioFormatFactory.make(for: track, firstFrame: p.frames.first, ac3DecodeOurselves: true)
                guard let make = f.makeDecoder else { throw CompanionAudioFailure(reason: "\(track.codecID) not decodable") }
                decoder = make()
                channels = max(1, f.channels)
            }
            let pcm = decoder!.decode(p.frames)
            guard !pcm.isEmpty else { return }
            packets += 1
            var start = Int((Double(p.timestamp - t0) / 1e9 * rate).rounded())
            // Like `AudioContinuity` in playback: Matroska rounds to 1 ms (DTS frame 10.67 ms); join up to 2 ms to the end
            // of the previous packet, otherwise the timeline would jitter and the correlation would smear
            if let n = next, abs(start - n) <= Int(rate * 0.002) { start = n }
            let frameNumber = pcm.count / 4 / channels
            next = start + frameNumber
            pcm.withUnsafeBytes { raw in
                let w = raw.bindMemory(to: Float.self)
                let frame = w.count / channels
                for i in 0..<frame {
                    let z = start + i
                    guard z >= 0, z < mono.count else { continue }
                    var s: Float = 0
                    for k in 0..<channels { s += w[i * channels + k] }
                    mono[z] = s
                }
            }
        }
    }

    /// Measures at `fromPoint` (seconds): reads `duration` seconds of the video stream including original track and companion audio
    /// from `d` (its own demuxer, not the playback one), decodes both and correlates in the middle (start: decoders settle).
    static func measure(_ d: CompanionAudioDemuxer, companionAudio: MediaTrack, original: MediaTrack, fromPoint: Double,
                       duration: Double = 4) async throws -> AudioVideoOffsetMeasurement {
        let rate = original.audio?.samplingFrequency ?? 48000
        await d.selectAudio(companionAudio.number)
        let target = Nanoseconds.from(seconds: max(0, fromPoint))
        let landed = try await d.seek(to: target, track: nil)
        // Timeline from the landing point (the original is missing before it), margin of 1 s for settling and lags
        let t0 = landed
        let b = SignalTrack(track: companionAudio, rate: rate, t0: t0, duration: duration + 1)
        let o = SignalTrack(track: original, rate: rate, t0: t0, duration: duration + 1)
        let end = t0 + Nanoseconds.from(seconds: duration + 1)
        var videoEnded = false, audioEnded = false
        while !(videoEnded && audioEnded) {
            guard let p = try await d.nextPacket() else { break }
            if p.track == companionAudio.number {
                if p.timestamp >= end { audioEnded = true; continue }
                try b.take(p)
            } else if p.track == original.number {
                if p.timestamp >= end { videoEnded = true; continue }
                try o.take(p)
            } else if p.timestamp >= end + 2_000_000_000 {
                break
            }
            if let a = await d.outage { throw a }
        }
        let pos = landed.seconds
        guard b.packets > 10, o.packets > 10 else {
            return AudioVideoOffsetMeasurement(position: pos, method: "error",
                                         failure: "too little audio (companion audio \(b.packets), original \(o.packets) packets)")
        }
        let rand = Int(rate * 0.75)
        let window = rand..<(Int(rate * (duration + 1)) - Int(rate * 0.25))
        guard let r = offset(companionAudio: b.mono, original: o.mono, rate: rate, maxMs: 250, window: window) else {
            return AudioVideoOffsetMeasurement(position: pos, method: "error", failure: "no correlation")
        }
        return AudioVideoOffsetMeasurement(position: pos, offsetMs: (r.lag / rate * 1000 * 100).rounded() / 100,
                                     fitQuality: (r.fitQuality * 1000).rounded() / 1000, method: "companion_audio_versus_original")
    }
}

extension PlaybackEngine {
    /// Measure the audio-video offset at position `near` (seconds, otherwise the current one) without disturbing playback:
    /// its own demuxer for disc image and audio file (reads about 4 s of video stream; only for measurement runs). On the
    /// HLS path it measures the audio file from which the server packages the renditions against the original in the image.
    public func measureAudioVideoOffset(near: Double? = nil) async -> AudioVideoOffsetMeasurement {
        let pos = near ?? currentTime
        let method = audioPath
        guard method == .companionAudioOwn || method == .companionAudioHLS else {
            return AudioVideoOffsetMeasurement(position: pos, method: method == .without ? "without_audio" : "own_power")
        }
        // Chosen companion audio track and its source: own engine from the tracks, HLS by the language of the rendition
        let openFile: @Sendable () async throws -> any MediaDemuxer
        let tracks: [CompanionAudioTrack], header: [String: String], session: URLSession?
        var language: String?
        if let h = hls {
            let z = h.target
            tracks = z.companionAudio; header = z.header; session = z.session
            openFile = { try await MediaOpener.open(url: z.fallback, headers: z.header, session: z.session, playlist: z.playlist) }
            language = self.tracks.first { $0.number == selectedAudioTrack }?.language
        } else {
            guard let a = companionAudioOffer, let new = openAngle else {
                return AudioVideoOffsetMeasurement(position: pos, method: "error", failure: "no companion audio offer")
            }
            tracks = a.tracks; header = a.header; session = a.session
            let w = angle
            openFile = { try await new(w) }
        }
        let selected = selectedAudioTrack
        do {
            let d = try await CompanionAudioDemuxer.open(main: try await openFile(), tracks: tracks, headers: header, session: session)
            let all = await d.tracks
            let b: MediaTrack? = if let language {
                all.first { $0.companionAudio && AudioTrackChoice.languageCode(of: $0) == AudioTrackChoice.languageCode(language) }
            } else {
                all.first { $0.number == selected && $0.companionAudio }
            }
            guard let b else { return AudioVideoOffsetMeasurement(position: pos, method: "error", failure: "companion audio track not found") }
            guard let q = b.derivedFrom, let o = all.first(where: { $0.number == q }), AudioTrackChoice.isPlayable(o) else {
                return AudioVideoOffsetMeasurement(position: pos, method: "without_reference")
            }
            return try await AudioVideoOffset.measure(d, companionAudio: b, original: o, fromPoint: pos)
        } catch {
            return AudioVideoOffsetMeasurement(position: pos, method: "error", failure: "\(error)")
        }
    }

    /// Gap between the first audio packet and the first visible frame after the last restart (ms, positive = audio starts
    /// later); timestamps as the engine hands them to the renderers (with the audio offset of the version)
    public var audioStartGapMs: Double? {
        guard let s = feeder?.snapshot, let a = s.firstAudioPTS, let b = s.firstVisible else { return nil }
        return ((a.seconds - b.pts) * 1000 * 10).rounded() / 10
    }

    /// Boundaries of the clips of a Blu-ray playlist (seconds, without 0): the stream changes there, the measurement run
    /// measures the offset there too
    public var clipBoundaries: [Double] {
        get async {
            let d: (any MediaDemuxer)? = if let b = demuxer as? CompanionAudioDemuxer { b.main } else { demuxer }
            guard let p = d as? BlurayPlaylistDemuxer else { return [] }
            var sum: Nanoseconds = 0, out: [Double] = []
            for i in p.playlist.items.dropLast() { sum += i.duration; out.append(sum.seconds) }
            return out
        }
    }
}

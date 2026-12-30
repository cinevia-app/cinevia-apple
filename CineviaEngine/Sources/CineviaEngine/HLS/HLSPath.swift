import AVFoundation
import Foundation

/// Second playback path via AVPlayer/HLS (task Engine 52, part 2): UHD from Blu-ray images that the server
/// repackages as fMP4 HLS (`hls_disc_image`). The device then only has to decode; the system does demuxing and buffering.
/// Owned by the `PlaybackEngine` (where it is wired to state, clock, tracks and fallback to our own engine).
@MainActor
final class HLSPath {
    /// From where and to where: HLS address at the server, fallback (image for our own engine) with everything `open` needs
    struct Target {
        var hls: URL
        var fallback: URL
        var header: [String: String]
        var session: URLSession?
        var playlist: String?
        var audioOffset: Double
        var subtitleOffset: Double
        var display: (width: Int, height: Int)?
        /// Companion audio (task Engine 54): audio files for the fallback to our own engine; their languages arrive in
        /// HLS as renditions from the audio file (the server adds them in `hls_disc_image`/`hls_remux`)
        var companionAudio: [CompanionAudioTrack] = []
        /// Languages (three letters like the tracks, "ger") with companion audio
        var companionAudioLanguages: Set<String> {
            Set(companionAudio.compactMap { $0.language.map(LanguageCodeTable.threeLetter) })
        }
    }

    let target: Target
    let proxy: HLSProxy
    let attachPlayer: AVPlayer
    let item: AVPlayerItem
    /// Track numbers of this path's audio tracks (fixed from `audioBase`, order of the HLS renditions)
    static let audioBase: UInt64 = 0x4801
    private(set) var audioOptions: [UInt64: AVMediaSelectionOption] = [:]
    /// Renditions in a language with companion audio (HLS knows no DTS: there the audio only comes from the audio file)
    private(set) var companionAudioOptions: Set<UInt64> = []
    /// Selected rendition is companion audio (audio path `companion_audio_hls`)
    var audioIsCompanion: Bool { selectedAudio().map(companionAudioOptions.contains) ?? false }
    var periodicObserver: Any?
    var endObservers: [NSObjectProtocol] = []
    /// The image's own demuxer only for chapters, duration and video format (display mode), not for playback
    var info: (any MediaDemuxer)?
    /// First play position (resume), applies at the first `ready`
    var fromPoint: Double?
    /// System hitches (`timeControlStatus` waits while playing) for the metrics
    var waitingSince: Double?

    init(_ target: Target, proxy: HLSProxy) {
        self.target = target
        self.proxy = proxy
        let asset = AVURLAsset(url: proxy.local(target.hls))
        item = AVPlayerItem(asset: asset)
        // Forward buffer: the system decides; 0 = automatic. UHD segments are large, a 30 s buffer is enough
        item.preferredForwardBufferDuration = 30
        attachPlayer = AVPlayer(playerItem: item)
        attachPlayer.automaticallyWaitsToMinimizeStalling = true
        #if os(iOS) || os(tvOS)
        attachPlayer.allowsExternalPlayback = false
        #endif
    }

    func stop() {
        if let z = periodicObserver { attachPlayer.removeTimeObserver(z) }
        periodicObserver = nil
        for b in endObservers { NotificationCenter.default.removeObserver(b) }
        endObservers = []
        attachPlayer.pause()
        attachPlayer.replaceCurrentItem(with: nil)
        proxy.stop()
    }

    /// Waits until the item is ready to play; an error or timeout throws (then fallback)
    func ready(limit: Double = 20) async throws {
        let beginning = ProcessInfo.processInfo.systemUptime
        while true {
            switch item.status {
            case .readyToPlay: return
            case .failed: throw HLSError.item((item.error.map { "\($0)" } ?? "unknown") + (await details()))
            default: break
            }
            if ProcessInfo.processInfo.systemUptime - beginning > limit { throw HLSError.timeLimit(limit) }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// What the system's error leaves out: its error log and what the server answered
    private func details() async -> String {
        // Never on the main thread: the first query waits in VideoToolbox
        let hdr = await Task.detached { AVPlayer.eligibleForHDRPlayback }.value
        let log = (item.errorLog()?.events ?? []).suffix(4).map { e in
            "\(e.errorDomain) \(e.errorStatusCode) \(e.errorComment ?? "") \(e.uri?.split(separator: "?").first?.split(separator: "/").last ?? "")"
        }
        return "; hdr \(hdr ? "possible" : "not possible"); log: [\(log.joined(separator: "; "))]; requests: [\(proxy.trail)]"
    }

    /// Audio tracks from the system's selection group as engine tracks
    func audioTracks() async -> [TrackSummary] {
        guard let g = try? await item.asset.loadMediaSelectionGroup(for: .audible) else { return [] }
        var out: [TrackSummary] = []
        audioOptions = [:]
        companionAudioOptions = []
        let languages = g.options.map { LanguageCodeTable.threeLetter($0.extendedLanguageTag ?? $0.locale?.identifier ?? "und") }
        let companions = HLSAudioChoice.companions(zip(languages, g.options.map(\.displayName)).map { ($0, $1) },
                                                   companionLanguages: target.companionAudioLanguages)
        for (i, o) in g.options.enumerated() {
            let n = Self.audioBase + UInt64(i)
            audioOptions[n] = o
            let language = languages[i]
            let companionAudio = companions.contains(i)
            out.append(TrackSummary(number: n, kind: "audio", codec: companionAudio ? "E-AC-3" : "HLS", language: language,
                                    name: o.displayName, isDefault: g.defaultOption == o, isPlayable: true,
                                    detail: o.displayName + (companionAudio ? " (HLS) · Companion audio" : " (HLS)")))
            if companionAudio { companionAudioOptions.insert(n); out[out.count - 1].isCompanion = true }
        }
        return out
    }

    /// After loading: if the system chose another track of a language that has companion audio, switch to the companion
    /// audio (the other one is not equivalent, otherwise the server would not have made companion audio)
    func preferCompanionAudio(_ tracks: [TrackSummary]) async {
        guard let n = selectedAudio(), !companionAudioOptions.contains(n), let now = tracks.first(where: { $0.number == n }),
              let better = tracks.first(where: { companionAudioOptions.contains($0.number) && $0.language == now.language }) else { return }
        await selectAudioOption(better.number)
    }

    func selectAudioOption(_ n: UInt64) async {
        guard let o = audioOptions[n], let g = try? await item.asset.loadMediaSelectionGroup(for: .audible) else { return }
        item.select(o, in: g)
    }

    /// Turn off the HLS subtitles: the app shows the server's own (bitmaps and files, as with our own engine)
    func disableSubtitles() async {
        if let g = try? await item.asset.loadMediaSelectionGroup(for: .legible) { item.select(nil, in: g) }
    }

    func selectedAudio() -> UInt64? {
        guard let g = item.asset.mediaSelectionGroup(forMediaCharacteristic: .audible),
              let o = item.currentMediaSelection.selectedMediaOption(in: g) else { return nil }
        return audioOptions.first { $0.value == o }?.key
    }

    /// The system's access log (last entry): bitrate, hitches, dropped frames; buffer from the loaded time ranges
    struct WireProtocol {
        var observedMbit: Double?
        var displayedMbit: Double?
        var hitches = 0
        var discarded = 0
        var bytes: Int64 = 0
        var reserveS: Double?
        var segments = 0
    }

    func proto() -> WireProtocol {
        var p = WireProtocol()
        if let e = item.accessLog()?.events {
            p.hitches = e.reduce(0) { $0 + max(0, $1.numberOfStalls) }
            p.discarded = e.reduce(0) { $0 + max(0, $1.numberOfDroppedVideoFrames) }
            p.bytes = e.reduce(0) { $0 + max(0, $1.numberOfBytesTransferred) }
            p.segments = e.reduce(0) { $0 + max(0, $1.numberOfMediaRequests) }
            if let l = e.last {
                if l.observedBitrate > 0 { p.observedMbit = l.observedBitrate / 1e6 }
                if l.indicatedBitrate > 0 { p.displayedMbit = l.indicatedBitrate / 1e6 }
            }
        }
        let now = item.currentTime().seconds
        if now.isFinite, let r = item.loadedTimeRanges.map(\.timeRangeValue).first(where: { $0.containsTime(item.currentTime()) }) {
            p.reserveS = r.end.seconds - now
        }
        return p
    }

    var description: String {
        let p = proto()
        var t = "HLS via 127.0.0.1:\(proxy.port) -> \(target.hls.host ?? "?")"
        if let b = p.displayedMbit { t += String(format: ", Rendition %.1f Mbit/s", b) }
        if let b = p.observedMbit { t += String(format: ", network %.1f Mbit/s", b) }
        t += ", hitches \(p.hitches), dropped \(p.discarded), requests \(proxy.requests) (errors \(proxy.failure))"
        return t
    }
}

enum HLSError: Error, CustomStringConvertible {
    case item(String)
    case timeLimit(Double)
    var description: String {
        switch self {
        case .item(let t): "HLS: \(t)"
        case .timeLimit(let s): String(format: "HLS: not ready to play after %.0f s", s)
        }
    }
}

/// The system's language tag ("de", "de-DE", "deu") as a three-letter code like the engine's tracks ("ger")
/// Which HLS renditions are companion audio. The system only shows language and name; the server's name carries the
/// codec, "de (eac3)", and companion audio is always E-AC-3.
enum HLSAudioChoice {
    static func companions(_ options: [(language: String, name: String)], companionLanguages: Set<String>) -> Set<Int> {
        var r = Set<Int>()
        for l in companionLanguages {
            let same = options.indices.filter { options[$0].language == l }
            let named = same.filter { options[$0].name.lowercased().contains("eac3") }
            if same.count == 1 { r.insert(same[0]) } else if let first = named.first { r.insert(first) }
        }
        return r
    }
}

enum LanguageCodeTable {
    static func threeLetter(_ s: String) -> String {
        let base = s.split(separator: "-").first.map(String.init)?.lowercased() ?? s
        if base.count == 3 { return base == "deu" ? "ger" : base == "fra" ? "fre" : base }
        let table = ["de": "ger", "en": "eng", "fr": "fre", "es": "spa", "it": "ita", "ja": "jpn", "nl": "dut", "pt": "por",
                       "ru": "rus", "pl": "pol", "cs": "cze", "da": "dan", "sv": "swe", "no": "nor", "nb": "nor", "fi": "fin",
                       "tr": "tur", "zh": "chi", "ko": "kor", "hu": "hun", "el": "gre", "he": "heb", "ar": "ara"]
        return table[base] ?? base
    }
}

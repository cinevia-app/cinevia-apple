import Foundation

/// Choice of the audio track when opening: first playable track in the system language (order of the
/// preferred languages), otherwise the playable one marked as default, otherwise the first playable one.
public enum AudioTrackChoice {
    public static let needsConverter = "not playable, needs the converter"

    public struct Result: Sendable, Equatable {
        public var track: UInt64?
        /// How the choice was made, for diagnostics: "System language de", "Default track", "first playable", "none"
        public var reason: String
    }

    /// Playable means: Apple decoder (AC-3, E-AC-3, AAC, LPCM), TrueHD with AC-3 core or DTS with core.
    public static func isPlayable(_ t: MediaTrack) -> Bool {
        t.kind == .audio && t.unsupportedEncoding == nil && AudioFormatFactory.isSupported(t)
    }

    /// Note for audio tracks the engine does not play (TrueHD without core, DTS without core, unknown)
    public static func note(_ t: MediaTrack) -> String? {
        guard t.kind == .audio, !isPlayable(t) else { return nil }
        return needsConverter
    }

    /// Note for DTS that the engine plays with its own core decoder: audibly worse (tables D.10.1/D.10.2 are missing
    /// from the standard, the predictor is estimated; measured 6.4 dB error margin below 2 kHz, task Engine 54).
    /// The UI shows "Limited audio" (String Catalog), never silently worse.
    public static let limited = "Limited audio"

    /// Playable but limited: DTS via our own core decoder (also the core of DTS-HD)
    public static func isLimited(_ t: MediaTrack) -> Bool {
        t.kind == .audio && !t.companionAudio && t.playbackCodecID == "A_DTS" && isPlayable(t)
    }

    /// By its name not the sound of the movie: commentary or audio description. Discs do not name their tracks.
    static func isSupplementary(_ name: String?) -> Bool {
        guard let n = name?.lowercased() else { return false }
        return ["comment", "kommentar", "description", "descriptive", "impaired", "audiodeskription", "h\u{F6}rfilm"].contains { n.contains($0) }
    }

    /// The best of tracks with the same language: companion audio first (the server only offers it where the original in
    /// this language is not fully playable), then non-limited ones (AC-3 ...) before DTS core, otherwise in order.
    /// A non-limited track only replaces a DTS track with at least as many channels (up to 5.1, the server's rule for
    /// companion audio too): next to DTS 5.1, a stereo track in the same language is often the audio description, and the
    /// disc does not say so (Tenet UHD). DTS core then plays with the notice "Limited audio" instead of silently the wrong audio.
    static func best(_ all: [MediaTrack]) -> MediaTrack? {
        best(all) { Traits(name: $0.name, isCompanion: $0.companionAudio, isLimited: isLimited($0), channels: $0.audio?.channels) }
    }

    /// The same rule for the app, which picks by the language from its settings: playable tracks of one language
    public static func best(_ all: [TrackSummary]) -> TrackSummary? {
        best(all) { Traits(name: $0.name, isCompanion: $0.isCompanion, isLimited: $0.isLimited, channels: $0.channels) }
    }

    private struct Traits {
        var name: String?
        var isCompanion: Bool, isLimited: Bool
        var channels: Int?
        var upTo51: Int { min(channels ?? 2, 6) }
    }

    private static func best<T>(_ all: [T], _ traits: (T) -> Traits) -> T? {
        let pairs = all.map { ($0, traits($0)) }
        let main = pairs.filter { !isSupplementary($0.1.name) }
        let list = main.isEmpty ? pairs : main
        if let c = list.first(where: { $0.1.isCompanion }) { return c.0 }
        let needed = list.filter { $0.1.isLimited }.map { $0.1.upTo51 }.max() ?? 0
        return (list.first { !$0.1.isLimited && $0.1.upTo51 >= needed } ?? list.first { $0.1.isLimited } ?? list.first)?.0
    }

    public static func choose(_ tracks: [MediaTrack], preferredLanguages: [String] = Locale.preferredLanguages) -> Result {
        let playable = tracks.filter(isPlayable)
        func reason(_ t: MediaTrack, _ r: String) -> Result {
            Result(track: t.number, reason: r + (t.companionAudio ? ", companion audio" : isLimited(t) ? ", \(limited)" : ""))
        }
        for pref in preferredLanguages {
            let want = languageCode(pref)
            guard want != nil, want != "und" else { continue }
            if let t = best(playable.filter { languageCode(of: $0) == want }) {
                return reason(t, "System language \(want!)")
            }
        }
        // Default track; if it is limited, the best one of the same language (companion audio of the default track)
        if let d = playable.first(where: \.isDefault) {
            let lang = languageCode(of: d)
            let t = isLimited(d) ? best(playable.filter { languageCode(of: $0) == lang }) ?? d : d
            return reason(t, "Default track")
        }
        if let f = playable.first {
            let lang = languageCode(of: f)
            return reason(best(playable.filter { languageCode(of: $0) == lang }) ?? f, "first playable")
        }
        return Result(track: nil, reason: "none")
    }

    /// Language of a track as ISO 639-1 where one exists (BCP 47 before the Matroska/Blu-ray code)
    static func languageCode(of t: MediaTrack) -> String? {
        if let b = t.languageBCP47, let c = languageCode(b) { return c }
        return languageCode(t.language)
    }

    /// "de-DE", "deu", "ger" -> "de"; unknown values stay as they are (lowercased)
    static func languageCode(_ s: String) -> String? {
        let base = s.split(separator: "-").first.map { String($0).lowercased() } ?? ""
        guard !base.isEmpty else { return nil }
        let terminology = bibliographic[base] ?? base
        return Locale.LanguageCode(terminology).identifier(.alpha2) ?? terminology
    }

    /// ISO 639-2: bibliographic codes (Matroska allows both forms) to the terminological ones
    static let bibliographic = [
        "alb": "sqi", "arm": "hye", "baq": "eus", "bur": "mya", "chi": "zho", "cze": "ces", "dut": "nld", "fre": "fra",
        "geo": "kat", "ger": "deu", "gre": "ell", "ice": "isl", "mac": "mkd", "mao": "mri", "may": "msa", "per": "fas",
        "rum": "ron", "slo": "slk", "tib": "bod", "wel": "cym",
    ]
}

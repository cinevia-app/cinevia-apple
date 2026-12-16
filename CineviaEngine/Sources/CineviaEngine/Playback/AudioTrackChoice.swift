import Foundation

/// Wahl der Tonspur beim Oeffnen: erste spielbare Spur in der Sprache des Systems (Reihenfolge der
/// bevorzugten Sprachen), sonst die als Standard markierte spielbare, sonst die erste spielbare.
public enum AudioTrackChoice {
    public static let needsConverter = "nicht spielbar, Umwandler noetig"

    public struct Result: Sendable, Equatable {
        public var track: UInt64?
        /// Wie gewaehlt wurde, fuer die Diagnose: "Systemsprache de", "Standardspur", "erste spielbare", "keine"
        public var reason: String
    }

    /// Spielbar heisst: Apple-Decoder (AC-3, E-AC-3, AAC, LPCM), TrueHD mit AC-3-Kern oder DTS mit Core.
    public static func isPlayable(_ t: MediaTrack) -> Bool {
        t.kind == .audio && t.unsupportedEncoding == nil && AudioFormatFactory.isSupported(t)
    }

    /// Hinweis fuer Tonspuren, die die Engine nicht abspielt (TrueHD ohne Kern, DTS ohne Core, Unbekanntes)
    public static func note(_ t: MediaTrack) -> String? {
        guard t.kind == .audio, !isPlayable(t) else { return nil }
        return needsConverter
    }

    /// Hinweis fuer DTS, das die Engine mit dem eigenen Kern-Decoder spielt: hoerbar schlechter (Tabellen D.10.1/D.10.2
    /// fehlen in der Norm, der Praediktor ist geschaetzt; gemessen 6,4 dB Fehlerabstand unter 2 kHz, Auftrag Engine 54).
    /// Die Oberflaeche zeigt "Ton eingeschraenkt" (String Catalog), nie still schlechter.
    public static let limited = "Ton eingeschraenkt"

    /// Spielbar, aber eingeschraenkt: DTS ueber den eigenen Kern-Decoder (auch der Kern von DTS-HD)
    public static func isLimited(_ t: MediaTrack) -> Bool {
        t.kind == .audio && !t.begleitton && t.playbackCodecID == "A_DTS" && isPlayable(t)
    }

    /// Die beste aus Spuren gleicher Sprache: Begleitton zuerst (der Server bietet ihn nur, wo das Original in dieser
    /// Sprache nicht voll spielbar ist), dann nicht eingeschraenkte (AC-3 ...) vor DTS-Kern, sonst in der Reihenfolge
    static func best(_ list: [MediaTrack]) -> MediaTrack? {
        list.first(where: \.begleitton) ?? list.first { !isLimited($0) } ?? list.first
    }

    public static func choose(_ tracks: [MediaTrack], preferredLanguages: [String] = Locale.preferredLanguages) -> Result {
        let playable = tracks.filter(isPlayable)
        func grund(_ t: MediaTrack, _ r: String) -> Result {
            Result(track: t.number, reason: r + (t.begleitton ? ", Begleitton" : isLimited(t) ? ", \(limited)" : ""))
        }
        for pref in preferredLanguages {
            let want = languageCode(pref)
            guard want != nil, want != "und" else { continue }
            if let t = best(playable.filter { languageCode(of: $0) == want }) {
                return grund(t, "Systemsprache \(want!)")
            }
        }
        // Standardspur; ist sie eingeschraenkt, die beste derselben Sprache (Begleitton der Standardspur)
        if let d = playable.first(where: \.isDefault) {
            let lang = languageCode(of: d)
            let t = isLimited(d) ? best(playable.filter { languageCode(of: $0) == lang }) ?? d : d
            return grund(t, "Standardspur")
        }
        if let f = playable.first {
            let lang = languageCode(of: f)
            return grund(best(playable.filter { languageCode(of: $0) == lang }) ?? f, "erste spielbare")
        }
        return Result(track: nil, reason: "keine")
    }

    /// Sprache einer Spur als ISO 639-1, wo es eine gibt (BCP 47 vor dem Matroska-/Blu-ray-Code)
    static func languageCode(of t: MediaTrack) -> String? {
        if let b = t.languageBCP47, let c = languageCode(b) { return c }
        return languageCode(t.language)
    }

    /// "de-DE", "deu", "ger" -> "de"; Unbekanntes bleibt wie es ist (klein)
    static func languageCode(_ s: String) -> String? {
        let base = s.split(separator: "-").first.map { String($0).lowercased() } ?? ""
        guard !base.isEmpty else { return nil }
        let terminology = bibliographic[base] ?? base
        return Locale.LanguageCode(terminology).identifier(.alpha2) ?? terminology
    }

    /// ISO 639-2: bibliographische Codes (Matroska erlaubt beide Formen) auf die terminologischen
    static let bibliographic = [
        "alb": "sqi", "arm": "hye", "baq": "eus", "bur": "mya", "chi": "zho", "cze": "ces", "dut": "nld", "fre": "fra",
        "geo": "kat", "ger": "deu", "gre": "ell", "ice": "isl", "mac": "mkd", "mao": "mri", "may": "msa", "per": "fas",
        "rum": "ron", "slo": "slk", "tib": "bod", "wel": "cym",
    ]
}

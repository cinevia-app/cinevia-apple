import CineviaProtocol

/// Does another track replace one that plays only with limitations? Same rule as the server for companion audio and the
/// engine for its choice: same language, at least as many channels (up to 5.1), not commentary or audio description.
public enum AudioSubstitute {
    /// Tracks in a `limited` codec without an equivalent track in the same language: for these the app offers companion audio.
    public static func missing(_ audio: [AudioTrack], limited: [AudioCodec]) -> [AudioTrack] {
        audio.filter { a in
            limited.contains(a.codec) && !audio.contains { o in
                guard o.track != a.track, !limited.contains(o.codec), LanguageCode.equal(o.language ?? "und", a.language ?? "und") else { return false }
                return isCompanion(o) || (channels(o) >= channels(a) && !isSupplementary(o.label))
            }
        }
    }

    static func isCompanion(_ t: AudioTrack) -> Bool { t.fileId != nil || t.track >= AudioTrack.firstCompanionTrack }

    static func isSupplementary(_ label: String?) -> Bool {
        guard let l = label?.lowercased() else { return false }
        return ["comment", "kommentar", "description", "descriptive", "impaired", "audiodeskription", "h\u{F6}rfilm"].contains { l.contains($0) }
    }

    /// Up to 5.1; unknown counts as 5.1 for the formats of the main audio, otherwise as stereo
    static func channels(_ t: AudioTrack) -> Int {
        min(t.channels ?? ([.dts, .dtshd, .truehd].contains(t.codec) ? 6 : 2), 6)
    }
}

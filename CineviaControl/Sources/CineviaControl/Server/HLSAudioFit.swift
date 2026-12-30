import CineviaProtocol

/// Does the HLS remux of a disc image carry the audio the viewer wants? HLS knows no DTS, so a language can be missing
/// there or be left with only a lesser track: Tenet UHD has German as DTS-HD 5.1 and as AC-3 stereo, and the stereo track
/// is the audio description. In both cases the app's own engine plays the disc image: with the right audio, and it says so
/// if that is limited.
public enum HLSAudioFit {
    /// `languages`: preferred languages in order; without a match the disc's default track counts.
    public static func fits(_ offer: Offer, tech: Tech, languages: [String]) -> Bool {
        let own = tech.audio.filter { $0.fileId == nil && $0.track < AudioTrack.firstCompanionTrack }
        guard !own.isEmpty else { return true }
        let wanted = languages.compactMap(LanguageCode.normalize).first { l in own.contains { language($0.language) == l } }
            ?? language((own.first { $0.standard == true } ?? own[0]).language)
        let needed = own.filter { language($0.language) == wanted }.map(AudioSubstitute.channels).max() ?? 0
        return (offer.audio ?? []).contains { a in
            guard language(a.language) == wanted else { return false }
            if a.track >= AudioTrack.firstCompanionTrack || (a.fileId.map { $0 != offer.fileId } ?? false) { return true }
            guard let t = own.first(where: { $0.track == a.track }) else { return false }
            return AudioSubstitute.channels(t) >= needed
        }
    }

    private static func language(_ s: String?) -> String? { s.map { LanguageCode.normalize($0) ?? $0 } }
}

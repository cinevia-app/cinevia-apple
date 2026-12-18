import Testing
@testable import CineviaEngine

@Suite("Audio track selection")
struct AudioTrackSelectionTests {
    func track(_ n: UInt64, _ codec: String, _ lang: String, standard: Bool = false, core: String? = nil) -> MediaTrack {
        var t = MediaTrack()
        t.number = n; t.kind = .audio; t.codecID = codec; t.language = lang; t.isDefault = standard; t.coreCodecID = core
        t.audio = AudioSettings()
        return t
    }

    /// Dune: TrueHD before AC-3 -> AC-3 in system language, TrueHD flagged
    @Test func firstPlayableInSystemLanguage() {
        let s = [track(1, "A_TRUEHD", "ger", standard: true), track(2, "A_AC3", "eng"), track(3, "A_AC3", "ger"), track(4, "A_DTS", "deu")]
        #expect(AudioTrackChoice.choose(s, preferredLanguages: ["de-DE", "en-DE"]) == .init(track: 3, reason: "System language de"))
        #expect(AudioTrackChoice.choose(s, preferredLanguages: ["en-US"]).track == 2)
        #expect(AudioTrackChoice.note(s[0]) == AudioTrackChoice.needsConverter)
        #expect(AudioTrackChoice.note(s[1]) == nil)
    }

    /// Mad Max: only TrueHD -> no track; Blade Runner: DTS-HD MA (core) -> playable
    @Test func onlyTrueHDAndOnlyDTS() {
        #expect(AudioTrackChoice.choose([track(1, "A_TRUEHD", "eng")], preferredLanguages: ["de"]) == .init(track: nil, reason: "none"))
        let br = [track(1, "A_DTS", "eng", standard: true), track(2, "A_DTS", "fre"), track(3, "A_DTS", "ger")]
        #expect(AudioTrackChoice.choose(br, preferredLanguages: ["de-DE"]).track == 3)
        #expect(AudioTrackChoice.choose(br, preferredLanguages: ["ja"]) == .init(track: 1, reason: "Default track, Limited audio"))
        #expect(AudioTrackChoice.choose(br, preferredLanguages: ["fr-CH"]).track == 2)
    }

    @Test func coreAndUnknown() {
        // TrueHD with AC-3 core (Blu-ray TS) plays the core
        #expect(AudioTrackChoice.isPlayable(track(1, "A_TRUEHD", "eng", core: "A_AC3")))
        #expect(!AudioTrackChoice.isPlayable(track(2, "A_OPUS", "eng")))
        // MP3 via AudioToolbox since task Engine 37; MPEG-1 Layer II (DVD) still not
        #expect(AudioTrackChoice.isPlayable(track(3, "A_MPEG/L3", "eng")) && AudioTrackChoice.note(track(3, "A_MPEG/L3", "eng")) == nil)
        #expect(!AudioTrackChoice.isPlayable(track(4, "A_MPEG/L2", "eng")))
        #expect(AudioTrackChoice.note(track(2, "A_MLP", "und")) == AudioTrackChoice.needsConverter)
        #expect(AudioTrackChoice.choose([track(1, "A_OPUS", "deu"), track(2, "A_AAC", "eng")], preferredLanguages: ["de"])
                == .init(track: 2, reason: "first playable"))
    }

    func companionAudio(_ n: UInt64, _ lang: String, from: UInt64?) -> MediaTrack {
        var t = track(CompanionAudioNumber.number(source: 0, track: n), "A_EAC3", lang)
        t.companionAudio = true; t.derivedFrom = from
        return t
    }

    /// The Odyssey UHD with audio file: DTS-HD MA eng (default), DTS fre/ger/ita, plus E-AC-3 companion audio per language.
    /// Companion audio before DTS of the same language, the language preference stays (task Engine 54, item 1)
    @Test func companionAudioBeforeDTSOfSameLanguage() {
        let disc = [track(4352, "A_DTS", "eng", standard: true), track(4353, "A_DTS", "fre"), track(4354, "A_DTS", "ger"),
                    track(4355, "A_DTS", "ita")]
        let audio = [companionAudio(1, "eng", from: 4352), companionAudio(2, "fre", from: 4353), companionAudio(3, "ger", from: 4354)]
        let all = disc + audio
        #expect(AudioTrackChoice.choose(all, preferredLanguages: ["de-DE"])
                == .init(track: audio[2].number, reason: "System language de, companion audio"))
        #expect(AudioTrackChoice.choose(all, preferredLanguages: ["fr-CH", "de"]).track == audio[1].number)
        // Language before companion audio: Italian has none, then DTS core (limited)
        #expect(AudioTrackChoice.choose(all, preferredLanguages: ["it", "de"])
                == .init(track: 4355, reason: "System language it, Limited audio"))
        // No matching language: default track is DTS eng -> companion audio eng
        #expect(AudioTrackChoice.choose(all, preferredLanguages: ["ja"])
                == .init(track: audio[0].number, reason: "Default track, companion audio"))
        // Without audio file DTS stays, flagged as limited; companion audio never
        #expect(AudioTrackChoice.isLimited(disc[0]) && !AudioTrackChoice.isLimited(audio[0]))
        #expect(AudioTrackChoice.choose(disc, preferredLanguages: ["de"]).reason == "System language de, Limited audio")
        // AC-3 of the same language likewise comes before DTS core
        #expect(AudioTrackChoice.choose([track(1, "A_DTS", "ger"), track(2, "A_AC3", "ger")], preferredLanguages: ["de"]).track == 2)
    }

    @Test func languageCodes() {
        #expect(AudioTrackChoice.languageCode("ger") == "de" && AudioTrackChoice.languageCode("deu") == "de")
        #expect(AudioTrackChoice.languageCode("de-AT") == "de" && AudioTrackChoice.languageCode("fre") == "fr")
        #expect(AudioTrackChoice.languageCode("chi") == "zh" && AudioTrackChoice.languageCode("und") == "und")
    }
}

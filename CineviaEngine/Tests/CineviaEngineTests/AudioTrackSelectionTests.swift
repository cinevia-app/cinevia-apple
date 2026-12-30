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

    /// Tenet UHD: German DTS-HD 5.1 and AC-3 stereo (audio description, unlabeled): DTS with notice, never silently stereo
    @Test func stereoDoesNotReplaceDTSSurround() {
        func t(_ n: UInt64, _ codec: String, _ lang: String, _ channels: Int, name: String? = nil) -> MediaTrack {
            var t = track(n, codec, lang); t.audio?.channels = channels; t.name = name
            return t
        }
        let disc = [t(4352, "A_DTS", "eng", 6), t(4353, "A_AC3", "eng", 6), t(4356, "A_DTS", "ger", 6), t(4357, "A_AC3", "ger", 2)]
        #expect(AudioTrackChoice.choose(disc, preferredLanguages: ["de-DE"]) == .init(track: 4356, reason: "System language de, Limited audio"))
        #expect(AudioTrackChoice.choose(disc, preferredLanguages: ["en-US"]).track == 4353)   // equivalent: AC-3 before DTS core
        let companion = companionAudio(1, "ger", from: 4356)
        #expect(AudioTrackChoice.choose(disc + [companion], preferredLanguages: ["de"]).track == companion.number)
        // 7.1 DTS: AC-3 5.1 is enough; stereo DTS: AC-3 stereo is enough
        #expect(AudioTrackChoice.choose([t(1, "A_DTS", "ger", 8), t(2, "A_AC3", "ger", 6)], preferredLanguages: ["de"]).track == 2)
        #expect(AudioTrackChoice.choose([t(1, "A_DTS", "ger", 2), t(2, "A_AC3", "ger", 2)], preferredLanguages: ["de"]).track == 2)
        // stereo first, 5.1 behind it, DTS 5.1: the 5.1 track
        #expect(AudioTrackChoice.choose([t(1, "A_AC3", "ger", 2), t(2, "A_AC3", "ger", 6), t(3, "A_DTS", "ger", 6)], preferredLanguages: ["de"]).track == 2)
        // named commentary or audio description never as long as there is something else; alone it plays
        let named = [t(1, "A_AC3", "ger", 6, name: "Audio Description"), t(2, "A_AC3", "ger", 6)]
        #expect(AudioTrackChoice.choose(named, preferredLanguages: ["de"]).track == 2)
        #expect(AudioTrackChoice.choose([named[0]], preferredLanguages: ["de"]).track == 1)
    }

    /// The app picks by the language from its settings from the summaries, with the same result
    @Test func sameRuleForSummaries() {
        func s(_ n: UInt64, _ channels: Int?, limited: Bool = false, companion: Bool = false, name: String? = nil) -> TrackSummary {
            var t = TrackSummary(number: n, kind: "audio", codec: "", language: "deu", name: name, isDefault: false, isPlayable: true, detail: "")
            t.channels = channels; t.isLimited = limited; t.isCompanion = companion
            return t
        }
        let disc = [s(4356, 6, limited: true), s(4357, 2)]
        #expect(AudioTrackChoice.best(disc)?.number == 4356)
        #expect(AudioTrackChoice.best(disc + [s(9, nil, companion: true)])?.number == 9)
        #expect(AudioTrackChoice.best([s(1, 8, limited: true), s(2, 6)])?.number == 2)
        #expect(AudioTrackChoice.best([s(1, 6, name: "Commentary"), s(2, 2)])?.number == 2)
        #expect(AudioTrackChoice.best([s(1, nil), s(2, nil)])?.number == 1)   // HLS: channels unknown, order counts
        #expect(AudioTrackChoice.best([TrackSummary]()) == nil)
    }

    @Test func companionRenditionsInHLS() {
        let o = [("ger", "de (eac3)"), ("eng", "en (ac3)"), ("ger", "de (ac3)")]
        #expect(HLSAudioChoice.companions(o, companionLanguages: ["ger"]) == [0])
        #expect(HLSAudioChoice.companions(o, companionLanguages: ["eng"]) == [1])   // only rendition of the language
        #expect(HLSAudioChoice.companions([("ger", "Deutsch"), ("ger", "German")], companionLanguages: ["ger"]) == [])
        #expect(HLSAudioChoice.companions(o, companionLanguages: []) == [])
    }

    @Test func languageCodes() {
        #expect(AudioTrackChoice.languageCode("ger") == "de" && AudioTrackChoice.languageCode("deu") == "de")
        #expect(AudioTrackChoice.languageCode("de-AT") == "de" && AudioTrackChoice.languageCode("fre") == "fr")
        #expect(AudioTrackChoice.languageCode("chi") == "zh" && AudioTrackChoice.languageCode("und") == "und")
    }
}

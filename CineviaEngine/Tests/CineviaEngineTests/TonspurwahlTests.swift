import Testing
@testable import CineviaEngine

@Suite("Tonspurwahl")
struct TonspurwahlTests {
    func spur(_ n: UInt64, _ codec: String, _ lang: String, standard: Bool = false, kern: String? = nil) -> MediaTrack {
        var t = MediaTrack()
        t.number = n; t.kind = .audio; t.codecID = codec; t.language = lang; t.isDefault = standard; t.coreCodecID = kern
        t.audio = AudioSettings()
        return t
    }

    /// Dune: TrueHD vor AC-3 -> AC-3 in Systemsprache, TrueHD markiert
    @Test func erstSpielbareInSystemsprache() {
        let s = [spur(1, "A_TRUEHD", "ger", standard: true), spur(2, "A_AC3", "eng"), spur(3, "A_AC3", "ger"), spur(4, "A_DTS", "deu")]
        #expect(AudioTrackChoice.choose(s, preferredLanguages: ["de-DE", "en-DE"]) == .init(track: 3, reason: "Systemsprache de"))
        #expect(AudioTrackChoice.choose(s, preferredLanguages: ["en-US"]).track == 2)
        #expect(AudioTrackChoice.note(s[0]) == AudioTrackChoice.needsConverter)
        #expect(AudioTrackChoice.note(s[1]) == nil)
    }

    /// Mad Max: nur TrueHD -> keine Spur; Blade Runner: DTS-HD MA (Core) -> spielbar
    @Test func nurTrueHDUndNurDTS() {
        #expect(AudioTrackChoice.choose([spur(1, "A_TRUEHD", "eng")], preferredLanguages: ["de"]) == .init(track: nil, reason: "keine"))
        let br = [spur(1, "A_DTS", "eng", standard: true), spur(2, "A_DTS", "fre"), spur(3, "A_DTS", "ger")]
        #expect(AudioTrackChoice.choose(br, preferredLanguages: ["de-DE"]).track == 3)
        #expect(AudioTrackChoice.choose(br, preferredLanguages: ["ja"]) == .init(track: 1, reason: "Standardspur, Ton eingeschraenkt"))
        #expect(AudioTrackChoice.choose(br, preferredLanguages: ["fr-CH"]).track == 2)
    }

    @Test func kernUndUnbekannt() {
        // TrueHD mit AC-3-Kern (Blu-ray-TS) spielt den Kern
        #expect(AudioTrackChoice.isPlayable(spur(1, "A_TRUEHD", "eng", kern: "A_AC3")))
        #expect(!AudioTrackChoice.isPlayable(spur(2, "A_OPUS", "eng")))
        // MP3 seit Auftrag Engine 37 ueber AudioToolbox; MPEG-1 Layer II (DVD) weiter nicht
        #expect(AudioTrackChoice.isPlayable(spur(3, "A_MPEG/L3", "eng")) && AudioTrackChoice.note(spur(3, "A_MPEG/L3", "eng")) == nil)
        #expect(!AudioTrackChoice.isPlayable(spur(4, "A_MPEG/L2", "eng")))
        #expect(AudioTrackChoice.note(spur(2, "A_MLP", "und")) == AudioTrackChoice.needsConverter)
        #expect(AudioTrackChoice.choose([spur(1, "A_OPUS", "deu"), spur(2, "A_AAC", "eng")], preferredLanguages: ["de"])
                == .init(track: 2, reason: "erste spielbare"))
    }

    func begleitton(_ n: UInt64, _ lang: String, von: UInt64?) -> MediaTrack {
        var t = spur(BegleittonNummer.nummer(quelle: 0, spur: n), "A_EAC3", lang)
        t.begleitton = true; t.abgeleitetVon = von
        return t
    }

    /// The Odyssey UHD mit Tondatei: DTS-HD MA eng (Standard), DTS fre/ger/ita, dazu E-AC-3-Begleitton je Sprache.
    /// Begleitton vor DTS derselben Sprache, die Sprachvorliebe bleibt (Auftrag Engine 54, Punkt 1)
    @Test func begleittonVorDTSDerselbenSprache() {
        let disc = [spur(4352, "A_DTS", "eng", standard: true), spur(4353, "A_DTS", "fre"), spur(4354, "A_DTS", "ger"),
                    spur(4355, "A_DTS", "ita")]
        let ton = [begleitton(1, "eng", von: 4352), begleitton(2, "fre", von: 4353), begleitton(3, "ger", von: 4354)]
        let alle = disc + ton
        #expect(AudioTrackChoice.choose(alle, preferredLanguages: ["de-DE"])
                == .init(track: ton[2].number, reason: "Systemsprache de, Begleitton"))
        #expect(AudioTrackChoice.choose(alle, preferredLanguages: ["fr-CH", "de"]).track == ton[1].number)
        // Sprache vor Begleitton: Italienisch hat keinen, dann DTS-Kern (eingeschraenkt)
        #expect(AudioTrackChoice.choose(alle, preferredLanguages: ["it", "de"])
                == .init(track: 4355, reason: "Systemsprache it, Ton eingeschraenkt"))
        // Keine passende Sprache: Standardspur ist DTS eng -> Begleitton eng
        #expect(AudioTrackChoice.choose(alle, preferredLanguages: ["ja"])
                == .init(track: ton[0].number, reason: "Standardspur, Begleitton"))
        // Ohne Tondatei bleibt DTS, eingeschraenkt gekennzeichnet; Begleitton nie
        #expect(AudioTrackChoice.isLimited(disc[0]) && !AudioTrackChoice.isLimited(ton[0]))
        #expect(AudioTrackChoice.choose(disc, preferredLanguages: ["de"]).reason == "Systemsprache de, Ton eingeschraenkt")
        // AC-3 derselben Sprache steht ebenso vor DTS-Kern
        #expect(AudioTrackChoice.choose([spur(1, "A_DTS", "ger"), spur(2, "A_AC3", "ger")], preferredLanguages: ["de"]).track == 2)
    }

    @Test func sprachcodes() {
        #expect(AudioTrackChoice.languageCode("ger") == "de" && AudioTrackChoice.languageCode("deu") == "de")
        #expect(AudioTrackChoice.languageCode("de-AT") == "de" && AudioTrackChoice.languageCode("fre") == "fr")
        #expect(AudioTrackChoice.languageCode("chi") == "zh" && AudioTrackChoice.languageCode("und") == "und")
    }
}

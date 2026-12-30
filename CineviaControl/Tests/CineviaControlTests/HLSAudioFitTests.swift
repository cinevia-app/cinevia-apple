import CineviaProtocol
import Testing
@testable import CineviaControl

@Suite("HLS remux carries the wanted audio")
struct HLSAudioFitTests {
    func offer(_ audio: [Offer.Audio]) -> Offer {
        Offer(rank: 1, kind: .remux, fileId: "dat-1", url: "/x", proto: .hls, audio: audio, suitability: .limited)
    }
    func tech(_ audio: [AudioTrack]) -> Tech { Tech(container: .img, audio: audio) }

    /// Tenet UHD: HLS has German only as stereo AC-3 (audio description), English as AC-3 5.1
    @Test func tenet() {
        let t = tech([AudioTrack(track: 4352, codec: .dtshd, core: .dts, channels: 6, language: "eng"), AudioTrack(track: 4353, codec: .ac3, channels: 6, language: "eng"),
                      AudioTrack(track: 4356, codec: .dtshd, core: .dts, channels: 6, language: "ger"), AudioTrack(track: 4357, codec: .ac3, channels: 2, language: "ger")])
        var a: [Offer.Audio] = [.init(track: 4353, codec: .ac3, language: "eng"), .init(track: 4357, codec: .ac3, language: "ger")]
        #expect(!HLSAudioFit.fits(offer(a), tech: t, languages: ["ger"]))
        #expect(!HLSAudioFit.fits(offer(a), tech: t, languages: ["deu", "eng"]))
        #expect(HLSAudioFit.fits(offer(a), tech: t, languages: ["eng", "ger"]))
        #expect(HLSAudioFit.fits(offer(a), tech: t, languages: ["jpn"]))   // not on the disc: default track English
        a.append(.init(track: 20001, codec: .eac3, language: "ger"))       // companion audio is there
        #expect(HLSAudioFit.fits(offer(a), tech: t, languages: ["ger"]))
    }

    /// Dune UHD: TrueHD plays via its AC-3 core
    @Test func dune() {
        let t = tech([AudioTrack(track: 4352, codec: .truehd, core: .ac3, channels: 8, language: "eng"), AudioTrack(track: 4357, codec: .truehd, core: .ac3, channels: 8, language: "ger"),
                      AudioTrack(track: 4359, codec: .ac3, channels: 2, language: "ger")])
        let a: [Offer.Audio] = [.init(track: 4352, codec: .ac3, language: "eng", viaCore: true), .init(track: 4357, codec: .ac3, language: "ger", viaCore: true)]
        #expect(HLSAudioFit.fits(offer(a), tech: t, languages: ["ger"]))
    }

    /// The language is on the disc only as DTS and missing in HLS: previously a foreign language played
    @Test func languageMissing() {
        let t = tech([AudioTrack(track: 1, codec: .truehd, core: .ac3, language: "eng"), AudioTrack(track: 2, codec: .dts, language: "ger")])
        let a: [Offer.Audio] = [.init(track: 1, codec: .ac3, language: "eng", viaCore: true)]
        #expect(!HLSAudioFit.fits(offer(a), tech: t, languages: ["ger"]))
        #expect(HLSAudioFit.fits(offer(a), tech: t, languages: ["eng"]))
        #expect(HLSAudioFit.fits(offer([]), tech: tech([]), languages: ["ger"]))
    }
}

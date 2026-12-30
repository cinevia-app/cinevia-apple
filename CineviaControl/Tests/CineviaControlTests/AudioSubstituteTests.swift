import CineviaProtocol
import Testing
@testable import CineviaControl

@Suite("Which DTS tracks need companion audio")
struct AudioSubstituteTests {
    func missing(_ a: [AudioTrack]) -> [Int] { AudioSubstitute.missing(a, limited: [.dts, .dtshd]).map { Int($0.track) } }

    /// Tenet UHD: the German stereo track does not replace DTS 5.1, so the app offers the Dolby track; English has AC-3 5.1
    @Test func tenet() {
        var a = [AudioTrack(track: 4352, codec: .dtshd, core: .dts, channels: 6, language: "eng"), AudioTrack(track: 4353, codec: .ac3, channels: 6, language: "eng"),
                 AudioTrack(track: 4356, codec: .dtshd, core: .dts, channels: 6, language: "ger"), AudioTrack(track: 4357, codec: .ac3, channels: 2, language: "ger")]
        #expect(missing(a) == [4356])
        a.append(AudioTrack(track: 20001, codec: .eac3, language: "ger"))   // companion audio, channels unknown
        #expect(missing(a) == [])
    }

    @Test func equivalentOrNot() {
        #expect(missing([AudioTrack(track: 1, codec: .dtshd, channels: 8, language: "ger"), AudioTrack(track: 2, codec: .ac3, channels: 6, language: "ger")]) == [])
        #expect(missing([AudioTrack(track: 1, codec: .dts, channels: 2, language: "ger"), AudioTrack(track: 2, codec: .ac3, channels: 2, language: "ger")]) == [])
        #expect(missing([AudioTrack(track: 1, codec: .dts, channels: 6, language: "ger"), AudioTrack(track: 2, codec: .ac3, channels: 6, language: "eng")]) == [1])
        #expect(missing([AudioTrack(track: 1, codec: .dts, channels: 2, language: "ger"),
                         AudioTrack(track: 2, codec: .ac3, channels: 2, language: "ger", label: "Audio Description")]) == [1])
    }
}

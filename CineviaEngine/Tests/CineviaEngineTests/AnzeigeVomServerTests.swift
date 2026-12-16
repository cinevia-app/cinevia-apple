import Foundation
import Testing
@testable import CineviaEngine

/// Seitenverhaeltnis des Servers als Rueckfall (technik.video.anzeige_breite/anzeige_hoehe, Liste 17 Punkt 5)
@Suite("Anzeige vom Server")
struct AnzeigeVomServerTests {
    /// DVD-Fassung ohne Angabe in Container (5:4 = quadratisch) und VUI (SAR 1:1): erst der Server macht 16:9 daraus
    @Test func dvdOhneAngabe() async throws {
        let url = Testdaten.url("dvd_ohne_seitenverhaeltnis.mkv")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let d = try await Demuxers.open(ByteSources.make(for: url))
        let t = try #require(await d.tracks.first { $0.kind == .video })
        let f = try VideoFormatFactory.make(for: t)
        #expect(f.pixelAspect == nil && f.displayAspectText == "5:4")
        let g = try #require(f.mitAnzeige(breite: 1024, hoehe: 576))
        #expect(g.pixelAspect?.h == 64 && g.pixelAspect?.v == 45 && g.displayAspectText == "16:9")
        #expect(DecoderProbe.sessionStatus(for: g.formatDescription) == noErr)
    }

    /// Nennt der Container schon eines, gilt das (der Server liest es ohnehin von dort)
    @Test func containerGehtVor() async throws {
        let url = Testdaten.url("dvd_umgewandelt_169.mkv")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let d = try await Demuxers.open(ByteSources.make(for: url))
        let t = try #require(await d.tracks.first { $0.kind == .video })
        let f = try VideoFormatFactory.make(for: t)
        #expect(f.mitAnzeige(breite: 768, hoehe: 576) == nil)
    }
}

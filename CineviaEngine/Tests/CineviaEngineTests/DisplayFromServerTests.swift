import Foundation
import Testing
@testable import CineviaEngine

/// Aspect ratio from the server as a fallback (tech.video.display_width/display_height, list 17 item 5)
@Suite("Display from the server")
struct DisplayFromServerTests {
    /// DVD version without a specification in the container (5:4 = square) and VUI (SAR 1:1): only the server turns it into 16:9
    @Test(.enabled(if: FileManager.default.fileExists(atPath: TestData.url("dvd_without_aspect_ratio.mkv").path)))
    func dvdWithoutSpecification() async throws {
        let url = TestData.url("dvd_without_aspect_ratio.mkv")
        let d = try await Demuxers.open(ByteSources.make(for: url))
        let t = try #require(await d.tracks.first { $0.kind == .video })
        let f = try VideoFormatFactory.make(for: t)
        #expect(f.pixelAspect == nil && f.displayAspectText == "5:4")
        let g = try #require(f.withDisplaySize(width: 1024, height: 576))
        #expect(g.pixelAspect?.h == 64 && g.pixelAspect?.v == 45 && g.displayAspectText == "16:9")
        #expect(DecoderProbe.sessionStatus(for: g.formatDescription) == noErr)
    }

    /// If the container already specifies one, that one applies (the server reads it from there anyway)
    @Test(.enabled(if: FileManager.default.fileExists(atPath: TestData.url("dvd_transcoded_169.mkv").path)))
    func containerTakesPrecedence() async throws {
        let url = TestData.url("dvd_transcoded_169.mkv")
        let d = try await Demuxers.open(ByteSources.make(for: url))
        let t = try #require(await d.tracks.first { $0.kind == .video })
        let f = try VideoFormatFactory.make(for: t)
        #expect(f.withDisplaySize(width: 768, height: 576) == nil)
    }
}

import Foundation
import Testing
@testable import CineviaEngine

/// Disc images in ExternalTestData.folder (not in the repo, copies of own discs). Without them the tests are skipped.
enum DiscImages {
    static let folder = ExternalTestData.folder
    static let bluray = folder.appendingPathComponent("the-loved-ones.img")
    static let dvd = folder.appendingPathComponent("gattaca.img")
    static func present(_ u: URL) -> Bool { FileManager.default.fileExists(atPath: u.path) }
}

@Suite("UDF image Blu-ray", .enabled(if: DiscImages.present(DiscImages.bluray)))
struct BlurayDiscImageTests {
    @Test func treeAndFiles() async throws {
        let p = try await DiscImageFileProvider.open(try FileByteSource(url: DiscImages.bluray))
        #expect(try await p.list("").contains("BDMV"))
        let playlists = try await p.list("BDMV/PLAYLIST")
        #expect(playlists.count == 11 && playlists.contains("00002.mpls"))
        // Case-insensitive, embedded small file
        let mpls = try #require(try await p.contents(of: "bdmv/playlist/00002.MPLS"))
        #expect(mpls.count == 514 && mpls.prefix(4) == Data("MPLS".utf8))
        #expect(try await p.contents(of: "BDMV/PLAYLIST/99999.mpls") == nil)
        // Main movie: large file with extents, TS packets with sync byte at position 4
        let src = try await p.fileSource("BDMV/STREAM/00006.m2ts")
        #expect(try await src.length() == 105_270_176 * 192)
        let middle = try await src.read(at: 192 * 50_000_000, count: 192 * 4)
        #expect((0..<4).allSatisfy { middle[middle.startIndex + $0 * 192 + 4] == 0x47 })
    }

    @Test func mainPlaylistTracksChapters() async throws {
        let d = try await MediaOpener.open(url: DiscImages.bluray)
        let b = try #require(d as? BlurayPlaylistDemuxer)
        #expect(b.playlist.name == "00002.mpls")
        #expect(abs(b.playlist.duration.seconds - 5045.874) < 0.01)
        #expect(await d.chapters.count == 17)
        let codecs = await d.tracks.map(\.codecID)
        #expect(codecs.first == "V_MPEG4/ISO/AVC" && codecs.filter { $0 == "A_DTS" }.count == 2)
        // Seeking via the EP_map: lands at most one GOP before the target
        let target = Nanoseconds.from(seconds: 2700)
        let landed = try await d.seek(to: target, track: nil)
        #expect(landed <= target && target - landed < Nanoseconds.from(seconds: 3))
        let p = try #require(try await d.nextPacket())
        #expect(p.timestamp >= landed - Nanoseconds.from(seconds: 1))
    }

    @Test func namedPlaylist() async throws {
        let d = try await MediaOpener.open(url: DiscImages.bluray, playlist: "00005.mpls")
        #expect((d as? BlurayPlaylistDemuxer)?.playlist.name == "00005.mpls")
    }
}

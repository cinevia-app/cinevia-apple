import Foundation
import Testing
@testable import CineviaEngine

/// Disc-Abbilder in ~/Testdaten (nicht im Repo, Kopien eigener Discs). Ohne sie werden die Tests uebersprungen.
enum Abbilder {
    static let ordner = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Testdaten")
    static let bluray = ordner.appendingPathComponent("the-loved-ones.img")
    static let dvd = ordner.appendingPathComponent("gattaca.img")
    static func da(_ u: URL) -> Bool { FileManager.default.fileExists(atPath: u.path) }
}

@Suite("UDF-Abbild Blu-ray", .enabled(if: Abbilder.da(Abbilder.bluray)))
struct BlurayAbbildTests {
    @Test func baumUndDateien() async throws {
        let p = try await AbbildFileProvider.open(try FileByteSource(url: Abbilder.bluray))
        #expect(try await p.list("").contains("BDMV"))
        let playlists = try await p.list("BDMV/PLAYLIST")
        #expect(playlists.count == 11 && playlists.contains("00002.mpls"))
        // Gross-/Kleinschreibung egal, eingebettete Kleindatei
        let mpls = try #require(try await p.contents(of: "bdmv/playlist/00002.MPLS"))
        #expect(mpls.count == 514 && mpls.prefix(4) == Data("MPLS".utf8))
        #expect(try await p.contents(of: "BDMV/PLAYLIST/99999.mpls") == nil)
        // Hauptfilm: grosse Datei mit Extents, TS-Pakete mit Sync-Byte an Stelle 4
        let src = try await p.fileSource("BDMV/STREAM/00006.m2ts")
        #expect(try await src.length() == 105_270_176 * 192)
        let mitte = try await src.read(at: 192 * 50_000_000, count: 192 * 4)
        #expect((0..<4).allSatisfy { mitte[mitte.startIndex + $0 * 192 + 4] == 0x47 })
    }

    @Test func hauptplaylistSpurenKapitel() async throws {
        let d = try await MediaOpener.open(url: Abbilder.bluray)
        let b = try #require(d as? BlurayPlaylistDemuxer)
        #expect(b.playlist.name == "00002.mpls")
        #expect(abs(b.playlist.duration.seconds - 5045.874) < 0.01)
        #expect(await d.chapters.count == 17)
        let codecs = await d.tracks.map(\.codecID)
        #expect(codecs.first == "V_MPEG4/ISO/AVC" && codecs.filter { $0 == "A_DTS" }.count == 2)
        // Spulen ueber die EP_map: landet hoechstens eine GOP vor dem Ziel
        let ziel = Nanoseconds.from(seconds: 2700)
        let gelandet = try await d.seek(to: ziel, track: nil)
        #expect(gelandet <= ziel && ziel - gelandet < Nanoseconds.from(seconds: 3))
        let p = try #require(try await d.nextPacket())
        #expect(p.timestamp >= gelandet - Nanoseconds.from(seconds: 1))
    }

    @Test func genanntePlaylist() async throws {
        let d = try await MediaOpener.open(url: Abbilder.bluray, playlist: "00005.mpls")
        #expect((d as? BlurayPlaylistDemuxer)?.playlist.name == "00005.mpls")
    }
}

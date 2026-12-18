import CryptoKit
import Foundation
import CineviaCore
import Testing
@testable import CineviaEngine

/// Angles (task Engine session 16) with the server's test media (`check/testMedia`, generated in the server repo with
/// `check/scripts/dvd_winkel.py` and `bdmv_winkel.py`), copied to TestData/angle/:
/// - dvd-pal-angle: 250 frames, from frame 150 (6 s) an angle block with two angles, one ILVU per two VOBUs,
///   the angles' ILVUs alternating in the VOB
/// - bdmv-angle: two PlayItems, the second with two angles (clips 00001 and 00002), 240 frames
enum AngleMedia {
    static let folder = TestData.folder.appendingPathComponent("angle")
    static var present: Bool { FileManager.default.fileExists(atPath: folder.appendingPathComponent("dvd-pal-angle/VIDEO_TS/VTS_01_1.VOB").path) }

    /// Video packets: count, checksum of the packets from `fromPoint` seconds on, last time
    static func video(_ d: any MediaDemuxer, fromPoint: Double) async throws -> (count: Int, sum: String, end: Double) {
        let v = try #require(await d.tracks.first { $0.kind == .video }).number
        var n = 0, h = SHA256(), end = 0.0
        while let p = try await d.nextPacket() {
            guard p.track == v else { continue }
            n += 1
            end = max(end, p.timestamp.seconds)
            if p.timestamp.seconds >= fromPoint { for f in p.frames { h.update(data: f) } }
        }
        return (n, h.finalize().map { String(format: "%02x", $0) }.joined(), end)
    }
}

@Suite("Angles", .enabled(if: AngleMedia.present, "TestData/angle missing (copy the server's test media)"))
struct AngleTests {
    @Test func dvdTwoAngles() async throws {
        let p = LocalFileProvider(root: AngleMedia.folder.appendingPathComponent("dvd-pal-angle"))
        let w1 = try await MediaOpener.openFolder(p, angle: 1)
        #expect(await w1.info.angle == 2)
        #expect(await w1.info.playedAngle == 1)
        let a = try await AngleMedia.video(w1, fromPoint: 6.2)
        // Previously the engine read the whole cell including the ILVUs of angle 2 (350 frames)
        #expect(a.count == 250)
        #expect(abs(a.end - 9.96) < 0.1)
        let w2 = try await MediaOpener.openFolder(p, angle: 2)
        #expect(await w2.info.playedAngle == 2)
        let b = try await AngleMedia.video(w2, fromPoint: 6.2)
        #expect(b.count == 250)
        #expect(abs(b.end - 9.96) < 0.1)
        #expect(a.sum != b.sum, "angle 2 shows different frames")
        // Out of range: the last angle
        #expect(await (try MediaOpener.openFolder(p, angle: 7)).info.playedAngle == 2)
    }

    @Test func dvdSeekIntoAngleBlock() async throws {
        let p = LocalFileProvider(root: AngleMedia.folder.appendingPathComponent("dvd-pal-angle"))
        let d = try await MediaOpener.openFolder(p, angle: 2)
        // Without a time map: bisection to target − 1 s, landing at the start of an ILVU before it (the engine decodes
        // invisibly up to the target time); the time must come from angle 2 (previously: timeline shifted by the other angle)
        let landed = try await d.seek(to: Nanoseconds.from(seconds: 8), track: nil)
        #expect(landed.seconds >= 6 && landed.seconds <= 8, "landed at \(landed.seconds)")
        let v = try #require(await d.tracks.first { $0.kind == .video }).number
        var first: Double?
        while let pk = try await d.nextPacket() { if pk.track == v { first = pk.timestamp.seconds; break } }
        #expect(abs((first ?? 0) - landed.seconds) < 0.5)
    }

    @Test func blurayTwoAngles() async throws {
        let p = LocalFileProvider(root: AngleMedia.folder.appendingPathComponent("bdmv-angle"))
        let w1 = try await MediaOpener.openDisc(p, angle: 1)
        #expect(await w1.info.angle == 2)
        let a = try await AngleMedia.video(w1, fromPoint: 6.1)
        #expect(a.count == 240)
        let w2 = try await MediaOpener.openDisc(p, angle: 2)
        #expect(w2.angle == 2)
        let b = try await AngleMedia.video(w2, fromPoint: 6.1)
        #expect(b.count == 240)
        #expect(a.sum != b.sum, "angle 2 plays clip 00002")
    }

    @Test func cellsPerAngle() {
        func z(_ block: Int, _ w: Bool) -> DVDAngle.Situation {
            DVDAngle.Situation(angleBlock: w, block: DVDCell.Block(rawValue: block)!)
        }
        let cells = [z(0, false), z(1, true), z(2, true), z(3, true), z(0, false)]
        #expect(DVDAngle.count(cells) == 3)
        #expect(DVDAngle.played(cells, angle: 1) == [0, 1, 4])
        #expect(DVDAngle.played(cells, angle: 3) == [0, 3, 4])
        #expect(DVDAngle.played(cells, angle: 9) == [0, 3, 4])
    }
}

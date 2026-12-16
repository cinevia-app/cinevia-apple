import Foundation
import Testing
@testable import CineviaEngine

/// Synthetische Dateien fuer Faelle, die ffmpeg nicht schreibt.
@Suite("Demuxer synthetisch")
struct DemuxerSynthetischTests {
    let f1: [UInt8] = [1, 2, 3]
    let f2: [UInt8] = [4, 5]
    let f3: [UInt8] = [6, 7, 8, 9]

    /// Segment und Cluster mit unbekannter Groesse, ohne SeekHead und Cues, mit Lacing und BlockGroup.
    func liveDatei() -> Data {
        let info = W.el(MKV.info, [W.uint(MKV.timestampScale, 1_000_000), W.str(MKV.title, "Synthetisch")])
        let cluster1 = W.id(MKV.cluster) + W.unknown + W.uint(MKV.timestamp, 0)
            + W.el(MKV.simpleBlock, W.block(track: 1, time: 0, flags: 0x80, frames: [f1]))
            + W.el(MKV.simpleBlock, W.block(track: 2, time: 0, flags: 0x82, lacing: [2, 3, 2], frames: [f1, f2, f3]))
            + W.el(MKV.blockGroup, [W.el(MKV.block, W.block(track: 1, time: 40, flags: 0, frames: [f2])),
                                    W.uint(MKV.referenceBlock, 0xFF), W.uint(MKV.blockDuration, 40)])
        let cluster2 = W.id(MKV.cluster) + W.unknown + W.uint(MKV.timestamp, 2000)
            + W.el(MKV.simpleBlock, W.block(track: 1, time: 0, flags: 0x80, frames: [f3]))
            + W.el(MKV.blockGroup, [W.el(MKV.block, W.block(track: 1, time: 40, flags: 0, frames: [f1])),
                                    W.el(MKV.blockAdditions, [W.el(MKV.blockMore, [W.uint(MKV.blockAddID, 4), W.el(MKV.blockAdditional, f2)])])])
        let segment = W.id(MKV.segment) + W.unknown + info + W.tracks() + cluster1 + cluster2
        return Data(W.ebmlHeader() + segment)
    }

    @Test func liveOhneCues() async throws {
        let d = try await MatroskaDemuxer.open(MemoryByteSource(data: liveDatei()))
        #expect(await d.info.title == "Synthetisch")
        let tracks = await d.tracks
        #expect(tracks.map(\.number) == [1, 2])
        #expect(tracks[1].language == "deu" && tracks[1].audio?.channels == 2)
        #expect(await d.cues.isEmpty)

        var packets: [MediaPacket] = []
        while let p = try await d.nextPacket() { packets.append(p) }
        #expect(packets.count == 5)
        #expect(packets[0].track == 1 && packets[0].isKeyframe && packets[0].frames == [Data(f1)])
        // Lacing: drei Rahmen in einem Paket
        #expect(packets[1].frames == [Data(f1), Data(f2), Data(f3)])
        #expect(packets[1].isDiscardable == false && packets[1].isKeyframe)
        // BlockGroup mit ReferenceBlock -> kein Keyframe, BlockDuration -> 40 ms
        #expect(packets[2].fromBlockGroup && !packets[2].isKeyframe)
        #expect(packets[2].timestamp == 40_000_000 && packets[2].duration == 40_000_000)
        // zweiter Cluster
        #expect(packets[3].timestamp == 2_000_000_000)
        // BlockGroup ohne ReferenceBlock -> Keyframe; BlockAdditions
        #expect(packets[4].isKeyframe && packets[4].additions.count == 1 && packets[4].additions[0].id == 4)
        #expect(packets[4].additions[0].data == Data(f2))
        // DefaultDuration 40 ms ohne BlockDuration
        #expect(packets[3].duration == 40_000_000)
    }

    @Test func spulenOhneCues() async throws {
        let d = try await MatroskaDemuxer.open(MemoryByteSource(data: liveDatei()))
        // ohne Cues und bei unbekannter Clustergroesse bleibt nur der erste Cluster als sicherer Punkt
        let t = try await d.seek(to: 2_500_000_000)
        #expect(t == 0)
        #expect(try await d.nextPacket()?.timestamp == 0)
    }

    /// Bekannte Groessen, SeekHead vorne, Cues und Kapitel hinter den Clustern.
    func dateiMitCues() -> Data {
        let info = W.el(MKV.info, [W.uint(MKV.timestampScale, 1_000_000), W.float(MKV.duration, 4000)])
        let c1 = W.el(MKV.cluster, [W.uint(MKV.timestamp, 0), W.el(MKV.simpleBlock, W.block(track: 1, time: 0, flags: 0x80, frames: [f1]))])
        let c2 = W.el(MKV.cluster, [W.uint(MKV.timestamp, 2000), W.el(MKV.simpleBlock, W.block(track: 1, time: 0, flags: 0x80, frames: [f2]))])
        let tracks = W.tracks()
        // SeekHead hat feste Laenge, Positionen relativ zum Segmentanfang
        func seekHead(cuesPos: Int, chaptersPos: Int) -> [UInt8] {
            func entry(_ id: UInt32, _ pos: Int) -> [UInt8] {
                W.el(MKV.seek, [W.el(MKV.seekID, W.id(id)), W.el(MKV.seekPosition, (0..<4).reversed().map { UInt8((pos >> ($0 * 8)) & 0xFF) })])
            }
            return W.el(MKV.seekHead, [entry(MKV.cues, cuesPos), entry(MKV.chapters, chaptersPos)])
        }
        let shLen = seekHead(cuesPos: 0, chaptersPos: 0).count
        let c1Pos = shLen + info.count + tracks.count
        let c2Pos = c1Pos + c1.count
        let cuesPos = c2Pos + c2.count
        func cue(_ t: UInt64, _ pos: Int) -> [UInt8] {
            W.el(MKV.cuePoint, [W.uint(MKV.cueTime, t), W.el(MKV.cueTrackPositions, [W.uint(MKV.cueTrack, 1), W.uint(MKV.cueClusterPosition, UInt64(pos))])])
        }
        let cues = W.el(MKV.cues, [cue(0, c1Pos), cue(2000, c2Pos)])
        let chaptersPos = cuesPos + cues.count
        let chapters = W.el(MKV.chapters, [W.el(MKV.editionEntry, [
            W.uint(MKV.editionFlagDefault, 1),
            W.el(MKV.chapterAtom, [W.uint(MKV.chapterUID, 7), W.uint(MKV.chapterTimeStart, 0),
                                   W.el(MKV.chapterDisplay, [W.str(MKV.chapString, "Eins"), W.str(MKV.chapLanguage, "ger")])]),
            W.el(MKV.chapterAtom, [W.uint(MKV.chapterUID, 8), W.uint(MKV.chapterTimeStart, 2_000_000_000),
                                   W.el(MKV.chapterDisplay, [W.str(MKV.chapString, "Zwei")]),
                                   W.el(MKV.chapterAtom, [W.uint(MKV.chapterUID, 9), W.uint(MKV.chapterTimeStart, 3_000_000_000)])]),
            W.el(MKV.chapterAtom, [W.uint(MKV.chapterUID, 10), W.uint(MKV.chapterFlagHidden, 1)]),
        ])])
        let body = seekHead(cuesPos: cuesPos, chaptersPos: chaptersPos) + info + tracks + c1 + c2 + cues + chapters
        return Data(W.ebmlHeader() + W.el(MKV.segment, body))
    }

    @Test func seekHeadCuesKapitel() async throws {
        let d = try await MatroskaDemuxer.open(MemoryByteSource(data: dateiMitCues()))
        #expect(await d.info.duration == 4_000_000_000)
        let cues = await d.cues
        #expect(cues.map(\.time) == [0, 2_000_000_000])
        let chapters = await d.chapters
        #expect(chapters.map(\.uid) == [7, 8, 9]) // versteckt (10) faellt weg, verschachtelt (9) flach
        #expect(chapters[0].title == "Eins" && chapters[0].language == "ger")
        #expect(try await d.seek(to: 2_500_000_000, track: 1) == 2_000_000_000)
        let p = try await d.nextPacket()
        #expect(p?.frames == [Data(f2)] && p?.timestamp == 2_000_000_000)
        #expect(try await d.nextPacket() == nil)
        #expect(try await d.seek(to: 100) == 0)
        #expect(try await d.nextPacket()?.frames == [Data(f1)])
    }

    @Test func keinMatroska() async {
        await #expect(throws: EBMLError.self) {
            _ = try await MatroskaDemuxer.open(MemoryByteSource(data: Data(W.ebmlHeader("schrott") + W.el(MKV.segment, [UInt8]()))))
        }
        await #expect(throws: EBMLError.self) {
            _ = try await MatroskaDemuxer.open(MemoryByteSource(data: Data([0x00, 0x01, 0x02, 0x03, 0x04])))
        }
    }

    @Test func headerStripping() async throws {
        let tracks = W.el(MKV.tracks, [W.el(MKV.trackEntry, [
            W.uint(MKV.trackNumber, 1), W.uint(MKV.trackType, 2), W.str(MKV.codecID, "A_AC3"),
            W.el(MKV.contentEncodings, [W.el(MKV.contentEncoding, [
                W.el(MKV.contentCompression, [W.uint(MKV.contentCompAlgo, 3), W.el(MKV.contentCompSettings, [0x0B, 0x77])]),
            ])]),
        ])])
        let cluster = W.el(MKV.cluster, [W.uint(MKV.timestamp, 0), W.el(MKV.simpleBlock, W.block(track: 1, time: 0, flags: 0x80, frames: [f1]))])
        let d = try await MatroskaDemuxer.open(MemoryByteSource(data: Data(W.ebmlHeader() + W.el(MKV.segment, tracks + cluster))))
        #expect(await d.tracks[0].strippedHeader == Data([0x0B, 0x77]))
        #expect(try await d.nextPacket()?.frames == [Data([0x0B, 0x77] + f1)])
    }
}

import Foundation
import Testing
@testable import CineviaEngine

@Suite("Damaged Matroska files")
struct DamagedMatroskaTests {
    static let frame: [UInt8] = [1, 2, 3, 4]
    static let info = W.el(MKV.info, [W.uint(MKV.timestampScale, 1_000_000)])
    /// 8-byte size, about 2^56
    static let huge: [UInt8] = [0x01, 0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xF0]

    static func file(info: [UInt8] = info, tracks: [UInt8] = W.tracks(), more: [UInt8] = [], clusters: [UInt8]) -> MemoryByteSource {
        MemoryByteSource(data: Data(W.ebmlHeader() + W.id(MKV.segment) + W.unknown + info + tracks + more + clusters))
    }
    static func cluster(_ time: [UInt8], _ children: [UInt8]...) -> [UInt8] {
        W.id(MKV.cluster) + W.unknown + time + children.flatMap { $0 }
    }
    static func block(_ time: Int16 = 0) -> [UInt8] { W.el(MKV.simpleBlock, W.block(track: 1, time: time, flags: 0x80, frames: [frame])) }

    @Test("DIS-002: a size of 2^56 in the cluster is an error, not an allocation", arguments: [MKV.simpleBlock, MKV.blockGroup, MKV.timestamp])
    func oversizedClusterChild(id: UInt32) async throws {
        let good = Self.cluster(W.uint(MKV.timestamp, 0), Self.block())
        let bad = W.id(MKV.cluster) + W.unknown + (id == MKV.timestamp ? [] : W.uint(MKV.timestamp, 0)) + W.id(id) + Self.huge + [0x81, 0, 0, 0x80, 1, 2, 3]
        let d = try await MatroskaDemuxer.open(Self.file(clusters: good + bad))
        #expect(try await d.nextPacket()?.frames == [Data(Self.frame)])
        await #expect(throws: EBMLError.self) { _ = try await d.nextPacket() }
        // Without cues seeking looks at the timestamp of the clusters
        let only = try await MatroskaDemuxer.open(Self.file(clusters: bad))
        _ = try? await only.seek(to: 1_000_000_000)
    }

    @Test("DIS-002: a block that is larger than the rest of the file delivers only what is there")
    func blockLongerThanFile() async throws {
        let bad = Self.cluster(W.uint(MKV.timestamp, 0)) + W.id(MKV.simpleBlock) + [0x01, 0, 0, 0, 0x02, 0, 0, 0] + [0x81, 0, 0, 0x80, 1, 2, 3]
        let d = try await MatroskaDemuxer.open(Self.file(clusters: bad))
        #expect(try await d.nextPacket()?.frames == [Data([1, 2, 3])])
        #expect(try await d.nextPacket() == nil)
    }

    static let numbers = ["TimestampScale", "Timestamp", "BlockDuration", "CueTime", "CueClusterPosition", "DefaultDuration", "CodecDelay",
                          "ChapterTimeStart", "SeekPosition", "PixelWidth", "Channels", "Duration 1e300", "Duration NaN", "SamplingFrequency"]
    @Test("DIS-003: numbers from 2^63 on are limited or refused", arguments: numbers)
    func hugeNumbersDoNotCrash(field: String) async throws {
        let top = UInt64.max
        func value(_ name: String, _ normal: UInt64) -> UInt64 { field == name ? top : normal }
        var info = [W.uint(MKV.timestampScale, value("TimestampScale", 1_000_000))]
        if field == "Duration 1e300" { info.append(W.float(MKV.duration, 1e300)) }
        if field == "Duration NaN" { info.append(W.float(MKV.duration, .nan)) }
        let tracks = W.el(MKV.tracks, [
            W.el(MKV.trackEntry, [W.uint(MKV.trackNumber, 1), W.uint(MKV.trackType, 1), W.str(MKV.codecID, "V_MPEG2"),
                                  W.uint(MKV.defaultDuration, value("DefaultDuration", 40_000_000)),
                                  W.uint(MKV.codecDelay, value("CodecDelay", 0)), W.uint(MKV.seekPreRoll, value("CodecDelay", 0)),
                                  W.el(MKV.video, [W.uint(MKV.pixelWidth, value("PixelWidth", 64)), W.uint(MKV.pixelHeight, 36),
                                                   W.uint(MKV.displayWidth, value("PixelWidth", 64)), W.uint(MKV.displayHeight, value("PixelWidth", 36))])]),
            W.el(MKV.trackEntry, [W.uint(MKV.trackNumber, 2), W.uint(MKV.trackType, 2), W.str(MKV.codecID, "A_PCM/INT/BIG"),
                                  W.el(MKV.audio, [W.float(MKV.samplingFrequency, field == "SamplingFrequency" ? .infinity : 48000),
                                                   W.uint(MKV.channels, value("Channels", 2)), W.uint(MKV.bitDepth, value("Channels", 16))])]),
        ])
        var more: [UInt8] = []
        if field.hasPrefix("Cue") {
            more += W.el(MKV.cues, [W.el(MKV.cuePoint, [W.uint(MKV.cueTime, value("CueTime", 0)), W.el(MKV.cueTrackPositions, [
                W.uint(MKV.cueTrack, 1), W.uint(MKV.cueClusterPosition, value("CueClusterPosition", 0))])])])
        }
        if field == "ChapterTimeStart" {
            more += W.el(MKV.chapters, [W.el(MKV.editionEntry, [W.el(MKV.chapterAtom, [W.uint(MKV.chapterUID, 1), W.uint(MKV.chapterTimeStart, top),
                                                                                      W.uint(MKV.chapterTimeEnd, top)])])])
        }
        if field == "SeekPosition" {
            more += W.el(MKV.seekHead, [W.el(MKV.seek, [W.el(MKV.seekID, W.id(MKV.cues)), W.uint(MKV.seekPosition, top)])])
        }
        let clusters = Self.cluster(W.uint(MKV.timestamp, value("Timestamp", 0)), Self.block(),
                                    W.el(MKV.blockGroup, [W.el(MKV.block, W.block(track: 1, time: 40, flags: 0, frames: [Self.frame])),
                                                          W.uint(MKV.blockDuration, value("BlockDuration", 40))]))
            + Self.cluster(W.uint(MKV.timestamp, 80), Self.block())
        let d = try await MatroskaDemuxer.open(Self.file(info: W.el(MKV.info, info), tracks: tracks, more: more, clusters: clusters))
        let r = await Damaged.readAll(d)
        // Everything except the packets whose own time is unusable plays
        #expect(r.error == nil && r.packets.count == (field == "Timestamp" ? 1 : 3), "\(r.packets.count) packets, \(String(describing: r.error))")
        #expect(r.packets.last?.timestamp == 80_000_000)
        _ = try? await d.seek(to: 1_000_000_000)
        _ = await Damaged.readAll(d)
        _ = await d.chapters
        for t in await d.tracks {
            _ = t.frameRate
            if t.kind == .video { _ = try? VideoFormatFactory.make(for: t) }
            if t.kind == .audio { _ = try? AudioFormatFactory.make(for: t, firstFrame: Data([0, 0, 0, 0])) }
        }
        if field.hasPrefix("Duration") { #expect(await d.info.duration == nil) }
    }

    @Test("DIS-003: a size field cut off by its parent ends the list")
    func elementHeaderAcrossTheParentsEnd() throws {
        // Child of 3 bytes whose content is an ID with a size field of 8 bytes: that size lies in the following bytes
        let buf = EBMLBuffer([0xAE, 0x82, 0xD7, 0x01, 0, 0, 0, 0, 0, 0, 1, 0])
        let outer = try buf.children()
        #expect(try buf.children(in: outer[0].payload).isEmpty)
    }

    @Test("DIS-003: sizes of EBML lacing that add up beyond Int are an error")
    func lacingSumOverflows() {
        let size: [UInt8] = [0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFE]
        let more: [UInt8] = [0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]
        let b = W.block(track: 1, time: 0, flags: 0x86, lacing: [255] + size + (0..<254).flatMap { _ in more }, frames: [Self.frame])
        #expect(throws: EBMLError.self) { try MatroskaBlock.parse(b) }
    }

    @Test("EBML lacing with a single frame carries no size")
    func ebmlLacingWithOneFrame() throws {
        let b = W.block(track: 1, time: 0, flags: 0x86, lacing: [0], frames: [Self.frame])
        #expect(try MatroskaBlock.parse(b).frameRanges.map { Array(b[$0]) } == [Self.frame])
    }

    @Test("DIS-003: chapters nested without end do not use up the stack")
    func deeplyNestedChapters() async throws {
        var atom = W.el(MKV.chapterAtom, [W.uint(MKV.chapterUID, 1)])
        for _ in 0..<60_000 { atom = W.id(MKV.chapterAtom) + W.size(atom.count) + atom }
        let d = try await MatroskaDemuxer.open(Self.file(more: W.el(MKV.chapters, [W.el(MKV.editionEntry, atom)]), clusters: Self.cluster(W.uint(MKV.timestamp, 0), Self.block())))
        #expect(await Damaged.readAll(d).packets.count == 1)
    }
}

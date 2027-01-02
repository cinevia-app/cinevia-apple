import Foundation
import Testing
@testable import CineviaEngine

@Suite("Damaged MP4 files")
struct DamagedMP4Tests {
    static func box(_ t: String, _ c: [UInt8]) -> [UInt8] { MP4SyntheticTests.box(t, c) }
    static func u32(_ x: UInt32) -> [UInt8] { MP4SyntheticTests.u32(x) }
    static func box64(_ t: String, _ size: UInt64, _ c: [UInt8] = []) -> [UInt8] { u32(1) + Array(t.utf8) + Damaged.be64(size) + c }

    @Test("DIS-004: detection survives a box size near 2^63", arguments: [UInt64.max, UInt64(Int64.max), UInt64(Int64.max) - 7])
    func detectWithHugeSize(size: UInt64) {
        #expect(!MP4Boxes.detect(Self.box("free", []) + Self.box64("mdat", size, [UInt8](repeating: 0, count: 32))))
        #expect(!MP4Boxes.detect(Self.box64("free", size)))
    }

    @Test("DIS-004: a child box of nearly 2^63 bytes is an error")
    func childWithHugeSize() {
        let b = Self.box("free", []) + Self.box64("mdat", UInt64(Int64.max), [UInt8](repeating: 0, count: 32))
        #expect(throws: MP4Boxes.Problem.self) { try MP4Boxes.children(b[...]) }
    }

    @Test("DIS-004: a file whose mdat claims 2^64 bytes is an error on opening")
    func openWithHugeBox() async {
        let b = Self.box("ftyp", Array("isom".utf8) + [0, 0, 2, 0]) + Self.box64("mdat", .max, [1, 2, 3, 4])
        await #expect(throws: MP4Boxes.Problem.self) { _ = try await MP4Demuxer.open(MemoryByteSource(data: Data(b))) }
    }

    @Test("DIS-004: a box longer than the file is refused before reading it")
    func moovLongerThanFile() async {
        let b = Self.box("ftyp", Array("isom".utf8) + [0, 0, 2, 0]) + Self.u32(200 << 20) + Array("moov".utf8) + [1, 2, 3, 4]
        await #expect(throws: MP4Boxes.Problem.self) { _ = try await MP4Demuxer.open(MemoryByteSource(data: Data(b))) }
    }

    static func table(samples: UInt32 = 5, stts: [UInt8]? = nil, ctts: [UInt8]? = nil, stsc: [UInt8]? = nil, fixed: UInt32 = 10) -> [UInt8] {
        let full: [UInt8] = [0, 0, 0, 0]
        return box("stsz", full + u32(fixed) + u32(samples)) + box("stco", full + u32(1) + u32(1000))
            + box("stsc", stsc ?? full + u32(1) + u32(1) + u32(.max) + u32(1))
            + box("stts", stts ?? full + u32(1) + u32(.max) + u32(100)) + (ctts.map { box("ctts", $0) } ?? [])
    }

    @Test("DIS-004: counters of 2^32 - 1 in the sample table end quickly")
    func hugeCountersInSampleTable() throws {
        let full: [UInt8] = [0, 0, 0, 0]
        let begin = Date()
        // 40 entries, each claiming 2^32 - 1 samples, for a single sample
        let many = full + Self.u32(40) + (0..<40).flatMap { _ in Self.u32(.max) + Self.u32(1) }
        let r = try MP4Tracks.sampleTable(Self.table(stts: many, ctts: many)[...])
        #expect(r.count == 5 && r.map(\.dts) == [0, 1, 2, 3, 4])
        let short = full + Self.u32(.max) + [1, 2, 3, 4]
        #expect(try MP4Tracks.sampleTable(Self.table(stts: short, ctts: short)[...]).count == 5)
        #expect(Date().timeIntervalSince(begin) < 1)
    }

    /// moov with one MPEG-1 layer III track (no codec data needed), timescale 48000
    static func moov(scale: UInt32 = 48_000, stbl: [UInt8], edits: [UInt8] = [], more: [UInt8] = [], mvhd: [UInt8]? = nil) -> [UInt8] {
        let full: [UInt8] = [0, 0, 0, 0]
        let entry: [UInt8] = [UInt8](repeating: 0, count: 16) + [0, 2, 0, 16, 0, 0, 0, 0] + u32(48_000 << 16)
        let stsd = box("stsd", full + u32(1) + box(".mp3", entry))
        let mdia = box("mdhd", full + u32(0) + u32(0) + u32(scale) + u32(0) + [0, 0, 0, 0]) + box("hdlr", full + u32(0) + Array("soun".utf8))
            + box("minf", box("stbl", stsd + stbl))
        let trak = box("tkhd", [0, 0, 0, 1] + u32(0) + u32(0) + u32(1)) + edits + box("mdia", mdia)
        return box("moov", box("mvhd", mvhd ?? full + u32(0) + u32(0) + u32(1000) + u32(0)) + box("trak", trak) + more)
    }
    static let ftyp = box("ftyp", Array("isom".utf8) + [0, 0, 2, 0])

    @Test("DIS-004: 50 million samples of a fixed size in a file of a few bytes")
    func fixedSampleSizeIsBoundByTheFile() async throws {
        let b = Self.ftyp + Self.box("mdat", [UInt8](repeating: 7, count: 100)) + Self.moov(stbl: Self.table(samples: 50_000_000))
        let begin = Date()
        let d = try await MP4Demuxer.open(MemoryByteSource(data: Data(b)))
        _ = await Damaged.readAll(d)
        #expect(Date().timeIntervalSince(begin) < 1)
    }

    @Test("DIS-004: times and edit lists at the limits of 64 bits", arguments: [UInt64.max, UInt64(Int64.max), UInt64(1) << 63])
    func hugeTimes(value: UInt64) async throws {
        let v1: [UInt8] = [1, 0, 0, 0]
        let elst = v1 + Self.u32(3) + Damaged.be64(value) + Damaged.be64(.max) + Self.u32(65536)
            + Damaged.be64(value) + Damaged.be64(.max) + Self.u32(65536) + Damaged.be64(1) + Damaged.be64(value) + Self.u32(65536)
        let b = Self.ftyp + Self.box("mdat", [UInt8](repeating: 7, count: 100))
            + Self.moov(scale: 1, stbl: Self.table(), edits: Self.box("edts", Self.box("elst", elst)),
                        mvhd: v1 + Damaged.be64(0) + Damaged.be64(0) + Self.u32(1) + Damaged.be64(value))
        let d = try await MP4Demuxer.open(MemoryByteSource(data: Data(b)))
        _ = await Damaged.readAll(d)
        _ = try? await d.seek(to: .max, track: nil)
        _ = try? await d.seek(to: 0, track: nil)
        _ = await d.entryPoint(near: 0, within: 1, track: nil)
    }

    @Test("DIS-004: fragments with positions and times at the limits of 64 bits", arguments: [UInt64.max, UInt64(Int64.max)])
    func hugeFragments(value: UInt64) async throws {
        let full: [UInt8] = [0, 0, 0, 0], v1: [UInt8] = [1, 0, 0, 0]
        let empty = Self.box("stsz", full + Self.u32(0) + Self.u32(0)) + Self.box("stco", full + Self.u32(0)) + Self.box("stsc", full + Self.u32(0)) + Self.box("stts", full + Self.u32(0))
        let mvex = Self.box("mvex", Self.box("trex", full + Self.u32(1) + Self.u32(1) + Self.u32(1152) + Self.u32(10) + Self.u32(0)))
        let sidx = Self.box("sidx", v1 + Self.u32(1) + Self.u32(1) + Damaged.be64(value) + Damaged.be64(value) + [0, 0, 0, 2]
            + (0..<2).flatMap { _ in Self.u32(0x7FFF_FFFF) + Self.u32(.max) + Self.u32(0) })
        // base_data_offset and tfdt at the limit, data_offset on top, no per-sample fields
        let traf = Self.box("tfhd", [0, 0, 0, 1] + Self.u32(1) + Damaged.be64(value)) + Self.box("tfdt", v1 + Damaged.be64(value))
            + Self.box("trun", [0, 0, 0, 1] + Self.u32(9_000_000) + Self.u32(0x7FFF_FFFF))
        let tfra = Self.box("tfra", v1 + Self.u32(1) + Self.u32(0) + Self.u32(1) + Damaged.be64(value) + Damaged.be64(value) + [1, 1, 1])
        let mfra = Self.box("mfra", tfra + Self.box("mfro", full + Self.u32(UInt32(8 + tfra.count + 16))))
        let front = Self.ftyp + Self.moov(stbl: empty, more: mvex)
        let moof = Self.box("moof", Self.box("traf", traf))
        for b in [front + sidx + moof + Self.box("mdat", [1, 2, 3]), front + moof + Self.box("mdat", [1, 2, 3]) + mfra,
                  front + moof + Self.box64("mdat", value, [1, 2, 3])] {
            let begin = Date()
            let d = try await MP4Demuxer.open(MemoryByteSource(data: Data(b)))
            _ = await Damaged.readAll(d)
            _ = try? await d.seek(to: 1_000_000_000, track: nil)
            _ = await Damaged.readAll(d)
            #expect(Date().timeIntervalSince(begin) < 2)
        }
    }

    @Test("DIS-004: 'wave' boxes nested without end do not use up the stack")
    func deeplyNestedWave() {
        var w = Self.box("wave", [])
        for _ in 0..<60_000 { w = Self.u32(UInt32(w.count + 8)) + Array("wave".utf8) + w }
        var info = MP4TrackInfo(id: 1, track: MediaTrack(), timeScale: 1)
        MP4Tracks.audio("mp4a", ([UInt8](repeating: 0, count: 28) + w)[...], &info)
        #expect(info.track.codecID == "A_AAC")
    }
}

import Foundation
import Testing
@testable import CineviaEngine

/// Mutation tests of the demuxers, like the server's `FuzzTests`: random byte errors, absurd length fields, truncated files.
/// Allowed is an error or a film with holes. Not allowed: a crash (the test process would end), an endless loop (time and
/// number of reads per case are limited) and reading or keeping more than the file has. Fixed seed; `CINEVIA_FUZZ=1` runs
/// long (20000 cases per format), `CINEVIA_FUZZ_SEED=<number>` picks another seed, `CINEVIA_FUZZ_CASE=<number>` runs one case
/// and prints its mutation. All files are built in memory.
@Suite("Mutation tests of the demuxers", .serialized, .timeLimit(.minutes(60)))
struct DemuxerFuzzTests {
    static let environment = ProcessInfo.processInfo.environment
    static let cases = environment["CINEVIA_FUZZ"] == "1" ? 20000 : 300
    static let seed = environment["CINEVIA_FUZZ_SEED"].flatMap(UInt64.init) ?? 0x5EED_F11E
    static let onlyCase = environment["CINEVIA_FUZZ_CASE"].flatMap(Int.init)

    /// SplitMix64: small, fast, reproducible.
    struct Random: RandomNumberGenerator {
        var s: UInt64
        mutating func next() -> UInt64 {
            s &+= 0x9E37_79B9_7F4A_7C15
            var z = s
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// Counts reads across all sources of a case; beyond the limits every read fails, so that the case ends
    final class Meter: @unchecked Sendable {
        struct Exceeded: Error {}
        static let mostReads = 20_000, mostBytes = 256 << 20
        private let lock = NSLock()
        private var reads = 0, bytes = 0
        func note(_ n: Int) throws {
            try lock.withLock {
                reads += 1; bytes += n
                if reads > Self.mostReads || bytes > Self.mostBytes { throw Exceeded() }
            }
        }
        var finding: String? { lock.withLock { reads > Self.mostReads || bytes > Self.mostBytes ? "\(reads) reads, \(bytes) bytes" : nil } }
    }

    struct Source: ByteSource {
        let data: Data
        let meter: Meter
        var description: String { "Memory, damaged" }
        func length() async throws -> Int64? { Int64(data.count) }
        func read(at offset: Int64, count: Int) async throws -> Data {
            guard offset >= 0, count > 0, offset < data.count else { try meter.note(0); return Data() }
            let end = Int(offset) + min(count, data.count - Int(offset))
            try meter.note(end - Int(offset))
            return data.subdata(in: Int(offset)..<end)
        }
    }

    /// A damaged copy: at most 32 places, possibly shorter
    static func mutated(_ data: Data, _ z: inout Random) -> (data: Data, text: String) {
        var d = data, text: [String] = []
        func set(_ p: Int, _ v: UInt8) { if p < d.count { d[p] = v; text.append(String(format: "%d=%02X", p, v)) } }
        func spot() -> Int { Int.random(in: 0..<data.count, using: &z) }
        func shorten() { let n = spot(); d = d.prefix(n); text.append("size \(n)") }
        switch Int.random(in: 0..<7, using: &z) {
        case 0: for _ in 0..<Int.random(in: 1...8, using: &z) { set(spot(), UInt8.random(in: 0...255, using: &z)) }
        case 1: let p = spot(); for i in 0..<Int.random(in: 1...8, using: &z) { set(p + i, 0xFF) }   // absurd length fields
        case 2: let p = spot(); for i in 0..<Int.random(in: 1...8, using: &z) { set(p + i, 0) }
        case 3: set(spot(), [0x7F, 0x80, 0x01, 0xFE].randomElement(using: &z)!)
        case 4: shorten()
        case 5:   // largest positive number in 8 bytes
            let p = spot(); set(p, 0x7F); for i in 1..<8 { set(p + i, 0xFF) }
        default:
            for _ in 0..<Int.random(in: 2...32, using: &z) { set(spot(), UInt8.random(in: 0...255, using: &z)) }
            if Bool.random(using: &z) { shorten() }
        }
        return (d, text.joined(separator: " "))
    }

    /// What the player does with a file: formats of all tracks, sample buffers and subtitles from the packets, jumps
    static func use(_ d: any MediaDemuxer) async throws -> Int {
        let tracks = await d.tracks
        let video = Dictionary(tracks.compactMap { t in (try? VideoFormatFactory.make(for: t)).map { (t.number, $0) } }, uniquingKeysWith: { a, _ in a })
        let formats = AudioFormatCache(), subtitles = SubtitleStore()
        var count = 0
        func read(_ most: Int) async throws {
            var n = 0
            while n < most, let p = try await d.nextPacket() {
                n += 1; count += 1
                guard let t = tracks.first(where: { $0.number == p.track }) else { continue }
                if let f = video[t.number] {
                    _ = try? SampleBufferFactory.video(p, format: f.formatDescription, frameDuration: t.defaultDuration)
                } else if t.kind == .audio, let f = try? formats.format(for: t, firstFrame: p.frames.first) {
                    _ = try? SampleBufferFactory.audio(p, format: f)
                } else if t.kind == .subtitle { subtitles.add(p, track: t) }
            }
        }
        // A file of a few KB cannot hold more packets than this
        try await read(20_000)
        let duration = await d.info.duration ?? 2_000_000_000
        for t in [duration / 2, 0, duration, FileNumbers.maxTime] {
            _ = try await d.seek(to: t, track: nil)
            _ = await d.entryPoint(near: t, within: 1_000_000_000, track: nil)
            try await read(20)
        }
        return count
    }

    static func check(_ name: String, _ file: Data, packets: Int, _ open: (Data, Meter) async throws -> any MediaDemuxer) async throws {
        // Undamaged everything is readable; otherwise the cases below would test nothing
        let clean = try await use(try await open(file, Meter()))
        #expect(clean >= packets, "\(name): only \(clean) packets undamaged")
        var z = Random(s: seed ^ name.utf8.reduce(0) { $0 &* 31 &+ UInt64($1) })
        var findings: [String] = [], results: [String: Int] = [:]
        for n in 0..<cases {
            let (d, text) = mutated(file, &z)
            if let only = onlyCase {
                guard n == only else { continue }
                print("Case \(n) \(name): \(text)")
            }
            let meter = Meter(), begin = Date()
            do {
                let count = try await use(try await open(d, meter))
                results["read", default: 0] += 1
                if count >= 20_000 { findings.append("\(name) case \(n): packets without end") }
            } catch { results["\(type(of: error))", default: 0] += 1 }
            if let f = meter.finding { findings.append("\(name) case \(n): \(f)") }
            let duration = Date().timeIntervalSince(begin)
            if duration > 5 { findings.append("\(name) case \(n): \(String(format: "%.1f", duration)) s") }
        }
        print("Fuzz \(name): \(cases) cases, seed \(seed), \(results.sorted { $0.key < $1.key })")
        #expect(findings.isEmpty, "\(findings.count) findings:\n\(findings.prefix(20).joined(separator: "\n"))")
    }

    // MARK: Files

    static let sps: [UInt8] = [0x67, 0x64, 0x00, 0x28, 0xAC, 0xD9, 0x40, 0x78, 0x02, 0x27, 0xE5, 0x84, 0, 0, 3, 0, 4, 0, 0, 3, 0, 0xCA, 0x3C, 0x60, 0xC6, 0x58]
    static let pps: [UInt8] = [0x68, 0xEB, 0xE3, 0xCB, 0x22, 0xC0]
    static let avcC = [UInt8](DecoderConfigurationRecord.avcC(parameterSets: [(7, Data(sps)), (8, Data(pps))]) ?? Data())
    static let ac3: [UInt8] = [0x0B, 0x77, 0, 0, 0x00, 0x40, 0x43, 0xE1] + [UInt8](repeating: 0x55, count: 120)
    static func nal(_ n: Int) -> [UInt8] { [0, 0, 0, 24, 0x65] + [UInt8](repeating: UInt8(n & 0xFF), count: 23) }

    /// H.264, AC-3, text, PGS and VobSub with cues, chapters, lacing and block groups
    static func matroska() -> Data {
        func track(_ n: UInt64, _ type: UInt64, _ codec: String, _ more: [[UInt8]]) -> [UInt8] {
            W.el(MKV.trackEntry, [W.uint(MKV.trackNumber, n), W.uint(MKV.trackUID, n * 11), W.uint(MKV.trackType, type), W.str(MKV.codecID, codec)] + more)
        }
        let tracks = W.el(MKV.tracks, [
            track(1, 1, "V_MPEG4/ISO/AVC", [W.uint(MKV.defaultDuration, 40_000_000), W.el(MKV.codecPrivate, avcC),
                                            W.el(MKV.video, [W.uint(MKV.pixelWidth, 1920), W.uint(MKV.pixelHeight, 1080)])]),
            track(2, 2, "A_AC3", [W.uint(MKV.codecDelay, 1000), W.uint(MKV.seekPreRoll, 1000),
                                  W.el(MKV.audio, [W.float(MKV.samplingFrequency, 48000), W.uint(MKV.channels, 2)])]),
            track(3, 17, "S_TEXT/UTF8", []), track(4, 17, "S_HDMV/PGS", []),
            track(5, 17, "S_VOBSUB", [W.str(MKV.codecPrivate, "size: 720x576\npalette: 000000, ff0000, 808080, 101010, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0\n")])])
        let info = W.el(MKV.info, [W.uint(MKV.timestampScale, 1_000_000), W.float(MKV.duration, 2000), W.str(MKV.title, "Film")])
        let chapters = W.el(MKV.chapters, [W.el(MKV.editionEntry, [W.el(MKV.chapterAtom, [
            W.uint(MKV.chapterUID, 7), W.uint(MKV.chapterTimeStart, 0), W.uint(MKV.chapterTimeEnd, 1_000_000_000),
            W.el(MKV.chapterDisplay, [W.str(MKV.chapString, "One"), W.str(MKV.chapLanguage, "eng")])])])])
        let pgs = SubtitleTests().displaySet(rle: SubtitleTests().rle)
        var clusters: [UInt8] = [], positions: [(UInt64, Int)] = []
        for c in 0..<4 {
            positions.append((UInt64(c * 500), clusters.count))
            var e: [[UInt8]] = [W.uint(MKV.timestamp, UInt64(c * 500))]
            for n in 0..<4 { e.append(W.el(MKV.simpleBlock, W.block(track: 1, time: Int16(n * 40), flags: n == 0 ? 0x80 : 0, frames: [nal(n)]))) }
            // EBML lacing (128, then +0) and Xiph lacing
            e.append(W.el(MKV.simpleBlock, W.block(track: 2, time: 0, flags: 0x86, lacing: [2, 0x40, 0x80, 0xBF], frames: [ac3, ac3, ac3])))
            e.append(W.el(MKV.simpleBlock, W.block(track: 2, time: 96, flags: 0x82, lacing: [1, 128], frames: [ac3, ac3])))
            e.append(W.el(MKV.blockGroup, [W.el(MKV.block, W.block(track: 3, time: 10, flags: 0, frames: [Array("Hello".utf8)])), W.uint(MKV.blockDuration, 200)]))
            e.append(W.el(MKV.simpleBlock, W.block(track: 4, time: 20, flags: 0x80, frames: [pgs])))
            e.append(W.el(MKV.simpleBlock, W.block(track: 5, time: 30, flags: 0x80, frames: [[UInt8](VobSubTests.simpleSPU)])))
            clusters += W.el(MKV.cluster, e)
        }
        func seekHead(_ cues: Int) -> [UInt8] {
            W.el(MKV.seekHead, [W.el(MKV.seek, [W.el(MKV.seekID, W.id(MKV.cues)), W.el(MKV.seekPosition, Damaged.be64(UInt64(cues)))])])
        }
        let front = seekHead(0).count + info.count + tracks.count + chapters.count
        let cues = W.el(MKV.cues, positions.map { time, pos in
            W.el(MKV.cuePoint, [W.uint(MKV.cueTime, time), W.el(MKV.cueTrackPositions, [W.uint(MKV.cueTrack, 1), W.uint(MKV.cueClusterPosition, UInt64(front + pos))])])
        })
        return Data(W.ebmlHeader() + W.el(MKV.segment, seekHead(front + clusters.count) + info + tracks + chapters + clusters + cues))
    }

    static let full: [UInt8] = [0, 0, 0, 0]
    static func u32(_ v: Int) -> [UInt8] { MP4SyntheticTests.u32(UInt32(v)) }
    static func box(_ t: String, _ c: [UInt8]) -> [UInt8] { MP4SyntheticTests.box(t, c) }

    /// H.264 with edit list and composition offsets, and MP3; `fragments`: samples in moof boxes with sidx and mfra
    static func mp4(fragments: Bool) -> Data {
        let ftyp = box("ftyp", Array("isom".utf8) + u32(512))
        let count = 20, vSize = 28, aSize = 100
        func trak(_ id: Int, _ handler: String, scale: Int, entry: [UInt8], size: Int, delta: Int, offset: Int) -> [UInt8] {
            let n = fragments ? 0 : count
            func list(_ rows: [[Int]]) -> [UInt8] { full + u32(rows.count) + rows.flatMap { $0.flatMap(u32) } }
            var stbl = box("stsd", full + u32(1) + entry)
            stbl += box("stsz", full + u32(0) + u32(n) + (0..<n).flatMap { _ in u32(size) })
            stbl += box("stco", list(n == 0 ? [] : [[offset], [offset + size * 10]])) + box("stsc", list(n == 0 ? [] : [[1, 10, 1]]))
            stbl += box("stts", list(n == 0 ? [] : [[n, delta]])) + box("ctts", list(n == 0 ? [] : [[10, delta], [10, 2 * delta]]))
            if handler == "vide" { stbl += box("stss", list(n == 0 ? [] : [[1], [11]])) }
            let mdhd = box("mdhd", full + u32(0) + u32(0) + u32(scale) + u32(n * delta) + [0x55, 0xC4, 0, 0])
            let mdia = mdhd + box("hdlr", full + u32(0) + Array(handler.utf8))
                + box("minf", box("stbl", stbl))
            let edts = box("edts", box("elst", full + u32(1) + u32(800) + u32(0) + u32(65536)))
            return box("trak", box("tkhd", [0, 0, 0, 1] + u32(0) + u32(0) + u32(id)) + edts + box("mdia", mdia))
        }
        let avc1 = box("avc1", [0, 0, 0, 0, 0, 0, 0, 1] + [UInt8](repeating: 0, count: 16) + [0x07, 0x80, 0x04, 0x38] + [UInt8](repeating: 0, count: 50) + box("avcC", avcC))
        let mp3 = box(".mp3", [0, 0, 0, 0, 0, 0, 0, 1] + [UInt8](repeating: 0, count: 8) + [0, 2, 0, 16, 0, 0, 0, 0] + u32(48_000 << 16))
        let mp3Frame: [UInt8] = [0xFF, 0xFB, 0x54, 0x00] + [UInt8](repeating: 0, count: aSize - 4)
        let samples: [UInt8] = (0..<count).flatMap { nal($0) } + Array(repeating: mp3Frame, count: count).joined()
        func moov(_ start: Int) -> [UInt8] {
            let trex = box("mvex", [1, 2].flatMap { (id: Int) -> [UInt8] in
                box("trex", full + u32(id) + u32(1) + u32(id == 1 ? 40 : 1152) + u32(id == 1 ? vSize : aSize) + u32(0))
            })
            return box("moov", box("mvhd", full + u32(0) + u32(0) + u32(1000) + u32(800))
                + trak(1, "vide", scale: 1000, entry: avc1, size: vSize, delta: 40, offset: start)
                + trak(2, "soun", scale: 48_000, entry: mp3, size: aSize, delta: 1152, offset: start + count * vSize) + (fragments ? trex : []))
        }
        guard fragments else { return Data(ftyp + box("mdat", samples) + moov(ftyp.count + 8)) }
        var out: [UInt8] = [], starts: [Int] = []
        let head = ftyp + moov(0)
        var sizes: [Int] = []
        for k in 0..<3 {
            func moof(_ dataOffset: Int) -> [UInt8] {
                func traf(_ id: Int, time: Int, size: Int, at: Int) -> [UInt8] {
                    let rows = (0..<count).flatMap { (i: Int) -> [UInt8] in u32(id == 1 ? 40 : 1152) + u32(size) + u32(i == 0 ? 0 : 0x10000) + u32(0) }
                    return box("traf", box("tfhd", [0, 2, 0, 0] + u32(id)) + box("tfdt", [1, 0, 0, 0] + Damaged.be64(UInt64(time)))
                        + box("trun", [0, 0, 0x0F, 0x01] + u32(count) + u32(dataOffset + at) + rows))
                }
                return box("moof", box("mfhd", full + u32(k + 1)) + traf(1, time: k * count * 40, size: vSize, at: 0)
                    + traf(2, time: k * count * 1152, size: aSize, at: count * vSize))
            }
            starts.append(out.count)
            let m = moof(0)
            out += moof(m.count + 8) + box("mdat", samples)
            sizes.append(out.count - starts[k])
        }
        let references = sizes.flatMap { (n: Int) -> [UInt8] in u32(n) + u32(800) + u32(0x9000_0000) }
        let sidx = box("sidx", full + u32(1) + u32(1000) + u32(0) + u32(0) + [0, 0, 0, 3] + references)
        let base = head.count + sidx.count
        let entries = starts.enumerated().flatMap { (n: Int, at: Int) -> [UInt8] in Damaged.be64(UInt64(n * 800)) + Damaged.be64(UInt64(base + at)) + [1, 1, 1] }
        let tfra = box("tfra", [1, 0, 0, 0] + u32(1) + u32(0) + u32(3) + entries)
        return Data(head + sidx + out + box("mfra", tfra + box("mfro", full + u32(8 + tfra.count + 16))))
    }

    /// H.264, AC-3 and PGS; 192 bytes per packet, or 188 without the time stamp in front
    static func transportStream(m2ts: Bool) -> Data {
        var w = DolbyVisionTSTests.TSWriter()
        w.section(0, [0x00, 0xB0, 13, 0, 1, 0xC1, 0, 0, 0, 1, 0xE1, 0x00])
        let it: [UInt8] = [0x1B, 0xF0, 0x11, 0xF0, 0x00, 0x81, 0xF1, 0x00, 0xF0, 0x06, 0x0A, 4] + Array("eng".utf8) + [0, 0x90, 0xF2, 0x00, 0xF0, 0x00]
        w.section(0x100, [0x02, 0xB0, UInt8(9 + it.count + 4), 0, 1, 0xC1, 0, 0, 0xF0, 0x11, 0xF0, 0x00] + it)
        let pgs = SubtitleTests().displaySet(rle: SubtitleTests().rle), start: [UInt8] = [0, 0, 0, 1]
        for n in 0..<60 {
            let t = 90_000 + Int64(n) * 3600
            w.pes(0x1011, (n % 10 == 0 ? start + sps + start + pps + start + [0x65] : start + [0x41]) + [UInt8](repeating: UInt8(n), count: 200), pts: t, dts: t)
            w.pes(0x1100, ac3, pts: t, dts: t)
            if n % 20 == 5 { w.pes(0x1200, pgs, pts: t, dts: t) }
        }
        if m2ts { return Data(w.out) }
        return Data(stride(from: 0, to: w.out.count, by: 192).flatMap { (i: Int) -> ArraySlice<UInt8> in w.out[(i + 4)..<(i + 192)] })
    }

    /// NTSC film and video with AC-3, LPCM and a subpicture stream
    static func programStream() -> Data {
        let s = ProgramStreamSynthTests()
        var b = s.ntsc([[3, 2, 3, 2, 3, 2], [2, 2, 2, 2, 2, 2], [3, 2, 2, 2, 3, 2], [3, 2, 3, 2, 3, 2], [3, 2, 3, 2, 3, 2]], bytes: 40).data
        for n in 0..<6 {
            b += s.pes(0xBD, [0x80, 1, 0, 1] + ac3, pts: 90_000 + Int64(n) * 2880)
            b += s.pes(0xBD, [0xA0, 1, 0, 1, 0, 0x01, 0x80] + [UInt8](repeating: 1, count: 80), pts: 90_000 + Int64(n) * 2880)
            b += s.pes(0xBD, [0x20] + [UInt8](VobSubTests.simpleSPU), pts: 90_000 + Int64(n) * 9000)
        }
        return Data(b + s.ntsc([[3, 2, 3, 2, 3, 2], [2, 2, 2, 2, 2, 2]], bytes: 40).data)
    }

    // MARK: Tests

    @Test func matroskaFile() async throws {
        try await Self.check("Matroska", Self.matroska(), packets: 36) { try await MatroskaDemuxer.open(Source(data: $0, meter: $1)) }
        try await Self.check("Matroska without index", DemuxerSyntheticTests().liveFile(), packets: 5) { try await MatroskaDemuxer.open(Source(data: $0, meter: $1)) }
    }

    @Test func mp4File() async throws {
        try await Self.check("MP4", Self.mp4(fragments: false), packets: 40) { try await MP4Demuxer.open(Source(data: $0, meter: $1)) }
        try await Self.check("MP4 with fragments", Self.mp4(fragments: true), packets: 120) { try await MP4Demuxer.open(Source(data: $0, meter: $1)) }
    }

    @Test func transportStreamFile() async throws {
        try await Self.check("M2TS", Self.transportStream(m2ts: true), packets: 120) { try await TransportStreamDemuxer.open(Source(data: $0, meter: $1), packetSize: 192) }
        try await Self.check("TS", Self.transportStream(m2ts: false), packets: 120) { try await TransportStreamDemuxer.open(Source(data: $0, meter: $1)) }
    }

    @Test func programStreamFile() async throws {
        try await Self.check("Program stream", Self.programStream(), packets: 40) { try await ProgramStreamDemuxer.open(Source(data: $0, meter: $1)) }
    }

    /// Playlist, clip information and clip are damaged together
    @Test func blurayFolder() async throws {
        let clip = Self.transportStream(m2ts: true)
        let stn = BD.stn(video: [BD.video(0x1011)], audio: [BD.audio(0x1100, 0x81, "deu")], pg: [BD.pg(0x1200, "eng")])
        let mpls = BD.mpls(items: (0..<2).map { _ in BD.playItem(clip: "00001", inTime: 45_000 + 22_500, outTime: 45_000 + 90_000, stn: stn) }, marks: [(1, 0, 67_500)])
        let clpi = BD.clpi(packets: clip.count / 192, start: 45_000, end: 45_000 + 108_000,
                           streams: [(0x1011, 0x1B, [0x61]), (0x1100, 0x81, [0x61] + BD.ascii("deu"))], videoPID: 0x1011,
                           entries: [(90_000, 2), (126_000, 2 + 10 * 3)])
        let a = mpls.count, b = a + clpi.count
        try await Self.check("Blu-ray folder", Data(mpls + clpi) + clip, packets: 60) { d, meter in
            func part(_ r: Range<Int>) -> Data { let r = r.clamped(to: 0..<d.count); return d.subdata(in: r) }
            return try await MediaOpener.openDisc(Folder(files: [
                "BDMV/index.bdmv": Data("INDX0200".utf8), "BDMV/PLAYLIST/00001.mpls": part(0..<a),
                "BDMV/CLIPINF/00001.clpi": part(a..<b), "BDMV/STREAM/00001.m2ts": part(b..<max(b, d.count))], meter: meter))
        }
    }

    struct Folder: FileProvider {
        let files: [String: Data]
        let meter: Meter
        var description: String { "Memory, damaged" }
        func source(_ path: String) throws -> any ByteSource {
            guard let d = files[path] else { throw FileProviderError.notFound(path) }
            return Source(data: d, meter: meter)
        }
        func list(_ directory: String) async throws -> [String] { try await MemoryFileProvider(files: files).list(directory) }
        func contents(of path: String) async throws -> Data? { files[path] }
    }
}

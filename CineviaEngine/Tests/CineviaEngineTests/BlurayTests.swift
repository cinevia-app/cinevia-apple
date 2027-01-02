import Foundation
import Testing
@testable import CineviaEngine

/// Builds MPLS and CLPI files field by field following the BD-ROM layout (as libbluray reads it),
/// independently of the engine's parser.
enum BD {
    static func u8(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF)] }
    static func u16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    static func u32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    static func ascii(_ s: String) -> [UInt8] { Array(s.utf8) }

    struct Stream { var pid: Int; var coding: Int; var attr: [UInt8] }
    static func video(_ pid: Int, _ coding: Int = 0x1B) -> Stream { Stream(pid: pid, coding: coding, attr: [0x61]) } // 1080p, 23.976
    static func audio(_ pid: Int, _ coding: Int, _ lang: String) -> Stream { Stream(pid: pid, coding: coding, attr: [0x61] + ascii(lang)) }
    static func pg(_ pid: Int, _ lang: String) -> Stream { Stream(pid: pid, coding: 0x90, attr: ascii(lang)) }

    static func stn(video: [Stream], audio: [Stream], pg: [Stream]) -> [UInt8] {
        var body: [UInt8] = [0, 0]                               // reserved
        body += u8(video.count) + u8(audio.count) + u8(pg.count) + u8(0) // IG
        body += [0, 0, 0] + [0, 0, 0, 0, 0]                       // sec. audio, sec. video, PiP PG, reserved 5
        for s in video + audio + pg {
            body += u8(9) + u8(1) + u16(s.pid) + [UInt8](repeating: 0, count: 6) // stream_entry type 1
            let attr = u8(s.coding) + s.attr
            body += u8(attr.count + 1) + attr + [0]               // stream_attributes (with padding byte)
        }
        return u16(body.count) + body
    }

    static func playItem(clip: String, inTime: Int, outTime: Int, stn: [UInt8], angles: [String] = [], connection: Int = 1) -> [UInt8] {
        var b = ascii(clip) + ascii("M2TS")
        b += u16((angles.isEmpty ? 0 : 0x10) | connection)        // is_multi_angle, connection_condition
        b += u8(0) + u32(inTime) + u32(outTime)                   // ref_to_STC_id, IN, OUT
        b += [UInt8](repeating: 0, count: 8) + [0, 0] + [0, 0]    // UO_mask, random_access, still_mode, still_time
        if !angles.isEmpty {
            b += u8(angles.count + 1) + [0]
            for a in angles { b += ascii(a) + ascii("M2TS") + [0] }
        }
        b += stn
        return u16(b.count) + b
    }

    static func mpls(items: [[UInt8]], marks: [(type: Int, item: Int, time: Int)]) -> Data {
        var playList: [UInt8] = [0, 0] + u16(items.count) + u16(0)
        for i in items { playList += i }
        playList = u32(playList.count) + playList
        var markList: [UInt8] = u16(marks.count)
        for m in marks { markList += [0] + u8(m.type) + u16(m.item) + u32(m.time) + u16(0xFFFF) + u32(0) }
        markList = u32(markList.count) + markList
        let appInfo: [UInt8] = u32(14) + [UInt8](repeating: 0, count: 14)
        let playListStart = 40 + appInfo.count
        let markStart = playListStart + playList.count
        let head = ascii("MPLS") + ascii("0200") + u32(playListStart) + u32(markStart) + u32(0) + [UInt8](repeating: 0, count: 20)
        return Data(head + appInfo + playList + markList)
    }

    /// An entry point per BD-ROM: PTS 33 bits (90 kHz), SPN 32 bits
    static func clpi(packets: Int, start: Int, end: Int, streams: [(pid: Int, coding: Int, attr: [UInt8])],
                     videoPID: Int, entries: [(pts: Int64, spn: Int64)]) -> Data {
        let clipInfo: [UInt8] = { var b: [UInt8] = [0, 0, 1, 1] + u32(0) + u32(0) + u32(packets); return u32(b.count) + b }()
        let seq: [UInt8] = {
            var b: [UInt8] = [0, 1] + u32(0) + u8(1) + u8(0)              // 1 ATC: SPN_ATC_start, 1 STC, offset
            b += u16(0x1001) + u32(0) + u32(start) + u32(end)             // PCR_PID, SPN_STC_start, start, end
            return u32(b.count) + b
        }()
        let prog: [UInt8] = {
            var b: [UInt8] = [0, 1] + u32(0) + u16(0x100) + u8(streams.count) + [0]
            for s in streams {
                let info = u8(s.coding) + s.attr
                b += u16(s.pid) + u8(info.count) + info
            }
            return u32(b.count) + b
        }()
        // EP_map: coarse entry whenever the upper PTS bits or SPN bits change
        var coarse: [(fine: Int, pts: Int, spn: Int)] = []
        var fine: [UInt8] = []
        for (k, e) in entries.enumerated() {
            let ptsCoarse = Int(e.pts >> 19) & 0x3FFF
            if coarse.last.map({ $0.pts != ptsCoarse || ($0.spn & ~0x1FFFF) != (Int(e.spn) & ~0x1FFFF) }) ?? true {
                coarse.append((k, ptsCoarse, Int(e.spn)))
            }
            let ptsFine = Int(e.pts >> 9) & 0x7FF
            fine += u32(ptsFine << 17 | Int(e.spn) & 0x1FFFF)
        }
        var one: [UInt8] = u32(4 + coarse.count * 8)                       // EP_fine_table_start_address
        for c in coarse { one += u32(c.fine << 14 | c.pts) + u32(c.spn) }
        one += fine
        let epHead: [UInt8] = [0, 1]                                       // reserved, 1 PID
        let entryLen = 12
        let oneStart = epHead.count + entryLen
        let bits = UInt64(1) << 34 | UInt64(coarse.count) << 18 | UInt64(entries.count) // EP_stream_type 1
        let entry = u16(videoPID) + u16(Int(bits >> 32)) + u32(Int(bits & 0xFFFF_FFFF)) + u32(oneStart)
        let cpiBody: [UInt8] = u16(1) + epHead + entry + one             // CPI_type 1 = EP_map
        let cpi = u32(cpiBody.count) + cpiBody

        let seqStart = 40 + clipInfo.count
        let progStart = seqStart + seq.count
        let cpiStart = progStart + prog.count
        let head = ascii("HDMV") + ascii("0200") + u32(seqStart) + u32(progStart) + u32(cpiStart) + u32(0) + u32(0)
            + [UInt8](repeating: 0, count: 12)
        return Data(head + clipInfo + seq + prog + cpi)
    }
}

@Suite("Blu-ray structures")
struct BlurayStructureTests {
    @Test func playlistWithSTNAndChapters() throws {
        let stn = BD.stn(video: [BD.video(0x1011)],
                         audio: [BD.audio(0x1100, 0x86, "deu"), BD.audio(0x1101, 0x81, "eng")],
                         pg: [BD.pg(0x1200, "deu")])
        let items = [BD.playItem(clip: "00042", inTime: 27_000_000, outTime: 27_000_000 + 45_000 * 600, stn: stn),
                     BD.playItem(clip: "00043", inTime: 900_000, outTime: 900_000 + 45_000 * 60, stn: stn, angles: ["00044"])]
        let data = BD.mpls(items: items, marks: [(1, 0, 27_000_000), (1, 0, 27_000_000 + 45_000 * 300),
                                                 (2, 0, 27_000_000 + 45_000), (1, 1, 900_000 + 45_000 * 30)])
        let pl = try BlurayPlaylist.parse(data, name: "00800.mpls")
        #expect(pl.version == "0200")
        #expect(pl.items.map(\.clip) == ["00042", "00043"])
        #expect(pl.items.map(\.angles) == [1, 2])
        #expect(pl.items[0].connectionCondition == 1)
        #expect(pl.duration == .from(seconds: 660))
        // second item with an angle: STN follows the angle block and must be read the same way
        for item in pl.items {
            #expect(item.streams.map(\.pid) == [0x1011, 0x1100, 0x1101, 0x1200])
            #expect(item.streams.map(\.kind) == [.video, .audio, .audio, .pg])
            #expect(item.streams.map(\.language) == [nil, "deu", "eng", "deu"])
            #expect(item.streams[0].videoFormat == 6 && item.streams[0].frameRate == 1)
            #expect(item.streams[1].audioPresentation == 6 && item.streams[1].samplingFrequency == 1)
        }
        // chapters only from entry marks (type 1), on the playlist timeline
        #expect(pl.chapters.map(\.start) == [0, .from(seconds: 300), .from(seconds: 630)])
    }

    @Test func clipInfoWithEPMap() throws {
        // entry points every 2 s from PTS 54000000 (600 s), SPN growing beyond the 17-bit limit
        let entries: [(pts: Int64, spn: Int64)] = (0..<300).map { k in (54_000_000 + Int64(k) * 180_000, 4 + Int64(k) * 1_500) }
        let data = BD.clpi(packets: 500_000, start: 27_000_000, end: 27_000_000 + 45_000 * 600,
                           streams: [(0x1011, 0x1B, [0x61]), (0x1100, 0x81, [0x61] + BD.ascii("deu")), (0x1200, 0x90, BD.ascii("eng"))],
                           videoPID: 0x1011, entries: entries)
        let ci = try BlurayClipInfo.parse(data)
        #expect(ci.sourcePacketCount == 500_000)
        #expect(ci.presentationStart == 27_000_000 && ci.presentationEnd == 27_000_000 + 45_000 * 600)
        #expect(ci.streams.map(\.pid) == [0x1011, 0x1100, 0x1200])
        #expect(ci.streams.map(\.language) == [nil, "deu", "eng"])
        let eps = try #require(ci.entryPoints[0x1011])
        #expect(eps.count == 300)
        for (e, want) in zip(eps, entries) {
            // fine resolution of the PTS: 512 ticks
            #expect(abs(e.pts - want.pts) < 512)
            #expect(e.spn == want.spn)
        }
    }

    @Test func wrongIdentifier() {
        #expect(throws: BlurayError.self) { try BlurayPlaylist.parse(Data("HDMV0200".utf8 + [UInt8](repeating: 0, count: 40))) }
        #expect(throws: BlurayError.self) { try BlurayClipInfo.parse(Data([0x4D, 0x50])) }
    }
}

/// In-memory FileProvider: disc layout without real files.
struct MemoryFileProvider: FileProvider {
    var files: [String: Data]
    var description: String { "Memory" }
    func source(_ path: String) throws -> any ByteSource {
        guard let d = files[path] else { throw FileProviderError.notFound(path) }
        return MemoryByteSource(data: d)
    }
    func list(_ directory: String) async throws -> [String] {
        files.keys.filter { $0.hasPrefix(directory + "/") }.map { String($0.dropFirst(directory.count + 1)) }.sorted()
    }
    func contents(of path: String) async throws -> Data? { files[path] }
}

@Suite("Blu-ray folder")
struct BlurayDiscTests {
    func playlist(seconds: [Int], chapters: Int = 1) -> Data {
        let stn = BD.stn(video: [BD.video(0x1011)], audio: [], pg: [])
        let items = seconds.enumerated().map { k, s in
            BD.playItem(clip: String(format: "%05d", k), inTime: 0, outTime: s * 45_000, stn: stn)
        }
        return BD.mpls(items: items, marks: (0..<chapters).map { (1, 0, $0 * 45_000) })
    }

    @Test func mainPlaylist() async throws {
        var files: [String: Data] = ["BDMV/index.bdmv": Data("INDX0200".utf8)]
        files["BDMV/PLAYLIST/00000.mpls"] = playlist(seconds: [30])            // warning notice
        files["BDMV/PLAYLIST/00001.mpls"] = playlist(seconds: [5400], chapters: 12)
        files["BDMV/PLAYLIST/00002.mpls"] = playlist(seconds: [5400], chapters: 24) // same length, more chapters
        files["BDMV/PLAYLIST/00003.mpls"] = playlist(seconds: [2700, 2700], chapters: 24) // fragmented
        files["BDMV/PLAYLIST/00004.mpls"] = Data("broken".utf8)
        let disc = try await BlurayDisc.open(MemoryFileProvider(files: files))
        #expect(disc.playlists.map(\.name) == ["00000.mpls", "00001.mpls", "00002.mpls", "00003.mpls"])
        #expect(disc.mainPlaylist?.name == "00002.mpls")
    }

    // cases as in the core tests (CineviaCoreTests/BlurayTests.swift, ab3be72)

    /// Playlist from pieces (clip, from, to in seconds, connection_condition) with `audio` audio tracks.
    func playlist(_ pieces: [(String, Int, Int, Int)], audio: Int = 2, chapters: Int = 1) -> Data {
        let stn = BD.stn(video: [BD.video(0x1011)], audio: (0..<audio).map { BD.audio(0x1100 + $0, 0x81, "eng") }, pg: [])
        let items = pieces.map { BD.playItem(clip: $0.0, inTime: $0.1 * 45_000, outTime: $0.2 * 45_000, stn: stn, connection: $0.3) }
        return BD.mpls(items: items, marks: (0..<chapters).map { (1, 0, $0 * 45_000) })
    }

    func mainMovie(_ playlists: [String: Data]) async throws -> String? {
        var files: [String: Data] = ["BDMV/index.bdmv": Data("INDX0200".utf8)]
        for (n, d) in playlists { files["BDMV/PLAYLIST/\(n).mpls"] = d }
        return try await BlurayDisc.open(MemoryFileProvider(files: files)).mainPlaylist?.name
    }

    /// Lionsgate (Arbitrage): 00071 appends 00072 200 times and at 3:37 is longer than the movie.
    @Test func loopLosesToMovie() async throws {
        let loop = [("00071", 0, 67, 1)] + Array(repeating: ("00072", 0, 65, 1), count: 200)
        let p = try BlurayPlaylist.parse(playlist(loop), name: "00071.mpls")
        #expect(p.duration / 1_000_000_000 > 13_000)
        #expect(p.uniqueDuration / 1_000_000_000 == 132)
        #expect(try await mainMovie(["00071": playlist(loop, chapters: 201), "00021": playlist([("00021", 0, 6404, 1)], chapters: 11),
                                     "00600": playlist([("00071", 0, 67, 1)])]) == "00021.mpls")
        // overlapping ranges count once
        let q = try BlurayPlaylist.parse(playlist([("00001", 0, 600, 1), ("00001", 300, 900, 1), ("00002", 0, 100, 1)]))
        #expect(q.uniqueDuration / 1_000_000_000 == 1000 && q.duration / 1_000_000_000 == 1300)
    }

    /// HBO (Game of Thrones): every piece three times, plus many different clips.
    @Test func tripledPiecesAreLoop() async throws {
        let wirr = (0..<40).flatMap { k in Array(repeating: (String(format: "%05d", 400 + k), 0, 300, 1), count: 3) }
        #expect(try await mainMovie(["00955": playlist(wirr, audio: 1), "00809": playlist([("00002", 0, 3807, 1)], audio: 5)]) == "00809.mpls")
    }

    /// Gravity: "play all" across nine documentaries (1:46) is longer than the movie (1:30).
    @Test func collectionLosesToMovie() async throws {
        var p: [String: Data] = ["00100": playlist([("00098", 0, 5458, 1)], audio: 6)]
        let parts = (0..<9).map { (String(format: "%05d", 121 + $0), 0, 700, 1) }
        p["00201"] = playlist(parts, audio: 6)
        for (k, t) in parts.enumerated() { p[String(format: "%05d", 202 + k)] = playlist([t], audio: 6) }
        #expect(try await mainMovie(p) == "00100.mpls")
    }

    /// Disney (Rogue One): the movie made of 20 seamlessly connected reels, each also as a playlist of its own.
    @Test func seamlessAnglesAreNoCollection() async throws {
        let scroll = (0..<20).map { (String(format: "%05d", 800 + $0), 0, 400, $0 == 0 ? 1 : 5) }
        var p: [String: Data] = ["00800": playlist(scroll, chapters: 50)]
        for (k, r) in scroll.enumerated() { p[String(format: "%05d", 810 + k)] = playlist([(r.0, r.1, r.2, 1)]) }
        p["00830"] = playlist([("00820", 0, 3012, 1)])
        #expect(try await mainMovie(p) == "00800.mpls")
    }

    /// The Dark Knight Rises: movie plus 13 minutes of short clips; Monsieur Claude: movie plus one black frame.
    @Test func appendedBonus() async throws {
        let movie = ("00004", 0, 9872, 1)
        let attachment = (0..<26).map { (String(format: "%05d", 108 + $0), 0, 30, 1) }
        #expect(try await mainMovie(["00091": playlist([movie] + attachment, chapters: 45), "00100": playlist([movie], chapters: 18)]) == "00100.mpls")
        let claude = ("00003", 0, 5806, 1)
        #expect(try await mainMovie(["01003": playlist([claude, ("00010", 0, 1, 1)], chapters: 11), "00003": playlist([claude])]) == "01003.mpls")
    }

    /// Inception: Extraction Mode (3:10, one audio track) vs. the movie (2:28, four audio tracks).
    @Test func moreTracksBeatLongerBonusCut() async throws {
        let movie = (0..<10).map { (String(format: "%05d", 1 + $0), 0, 888, 5) }
        let extraction = zip(movie, (0..<10).map { (String(format: "%05d", 38 + $0), 0, 250, 1) }).flatMap { [$1, $0] }
        #expect(try await mainMovie(["00100": playlist(movie, audio: 4), "00101": playlist(extraction, audio: 1)]) == "00100.mpls")
    }

    /// Folder listing from GET /files/{id}/content/<folder>/ (response as on the Pi, dat-296) and the older form as an array
    @Test func contentFolderList() throws {
        let new = Data(#"{"items":[{"name":"PLAYLIST","directory":true},{"name":"index.bdmv","directory":false,"size":280},{"name":"CLIPINF","directory":true}],"path":"BDMV/"}"#.utf8)
        #expect(try ContentFileProvider.names(new) == ["CLIPINF", "PLAYLIST", "index.bdmv"])
        #expect(try ContentFileProvider.names(Data(#"["b","a"]"#.utf8)) == ["a", "b"])
        #expect(throws: (any Error).self) { try ContentFileProvider.names(Data("{}".utf8)) }
    }

    @Test func withoutBDMV() async {
        await #expect(throws: BlurayError.self) { try await BlurayDisc.open(MemoryFileProvider(files: [:])) }
    }

    /// Hands out counting sources; the source of each clip opened last
    final class CountingFileProvider: FileProvider, @unchecked Sendable {
        let files: MemoryFileProvider
        private let lock = NSLock()
        private var opened: [String: CountingByteSource] = [:]
        init(_ files: [String: Data]) { self.files = MemoryFileProvider(files: files) }
        var description: String { "Memory, counted" }
        subscript(_ path: String) -> CountingByteSource? { lock.withLock { opened[path] } }
        func source(_ path: String) throws -> any ByteSource {
            guard let d = files.files[path] else { throw FileProviderError.notFound(path) }
            let s = CountingByteSource(data: d)
            lock.withLock { opened[path] = s }
            return s
        }
        func list(_ directory: String) async throws -> [String] { try await files.list(directory) }
        func contents(of path: String) async throws -> Data? { files.files[path] }
    }

    /// Clip of 10 s: H.264 at 25 frames/s (key frame every second, 40 KB per frame) and AC-3; first PTS 900,000 (90 kHz)
    static let tenSeconds: (data: Data, clpi: Data) = {
        var w = DolbyVisionTSTests.TSWriter()
        w.section(0, [0x00, 0xB0, 13, 0, 1, 0xC1, 0, 0, 0, 1, 0xE1, 0x00])
        let it: [UInt8] = [0x1B, 0xF0, 0x11, 0xF0, 0x00, 0x81, 0xF1, 0x00, 0xF0, 0x00]
        w.section(0x100, [0x02, 0xB0, UInt8(9 + it.count + 4), 0, 1, 0xC1, 0, 0, 0xF0, 0x11, 0xF0, 0x00] + it)
        let sps: [UInt8] = [0, 0, 0, 1, 0x67, 0x64, 0x00, 0x28, 0xAC, 0xD9, 0x40, 0x78, 0x02, 0x27, 0xE5, 0x84, 0, 0, 3, 0, 4, 0, 0, 3, 0, 0xCA, 0x3C, 0x60, 0xC6, 0x58,
                            0, 0, 0, 1, 0x68, 0xEB, 0xE3, 0xCB, 0x22, 0xC0]
        let sound: [UInt8] = [0x0B, 0x77, 0, 0, 0x14, 0x40, 0x43, 0xE1] + [UInt8](repeating: 0x55, count: 760)
        var entries: [(pts: Int64, spn: Int64)] = [], audio = 0
        for n in 0..<250 {
            let t = 900_000 + Int64(n) * 3600
            if n % 25 == 0 { entries.append((t, Int64(w.out.count / 192))) }
            w.pes(0x1011, (n % 25 == 0 ? sps + [0, 0, 0, 1, 0x65] : [0, 0, 0, 1, 0x41]) + [UInt8](repeating: 0x55, count: 40_000), pts: t, dts: t)
            while audio * 2880 < (n + 1) * 3600 { w.pes(0x1100, sound, pts: 900_000 + Int64(audio) * 2880, dts: 900_000 + Int64(audio) * 2880); audio += 1 }
        }
        let clpi = BD.clpi(packets: w.out.count / 192, start: 450_000, end: 450_000 + 450_000,
                           streams: [(0x1011, 0x1B, [0x61]), (0x1100, 0x81, [0x61] + BD.ascii("deu"))], videoPID: 0x1011, entries: entries)
        return (Data(w.out), clpi)
    }()

    @Test("DIS-016: a clip begins at IN_time and ends at OUT_time", arguments: [2.0, 2.5])
    func clipStartsAtInTimeAndStopsAtOutTime(inTime: Double) async throws {
        let clip = Self.tenSeconds
        let stn = BD.stn(video: [BD.video(0x1011)], audio: [BD.audio(0x1100, 0x81, "deu")], pg: [])
        let duration = 5 - inTime
        let items = ["00001", "00002"].map { BD.playItem(clip: $0, inTime: 450_000 + Int(inTime * 45_000), outTime: 450_000 + 5 * 45_000, stn: stn) }
        let provider = CountingFileProvider(["BDMV/index.bdmv": Data("INDX0200".utf8), "BDMV/PLAYLIST/00001.mpls": BD.mpls(items: items, marks: [(1, 0, 450_000)]),
                                             "BDMV/STREAM/00001.m2ts": clip.data, "BDMV/STREAM/00002.m2ts": clip.data,
                                             "BDMV/CLIPINF/00001.clpi": clip.clpi, "BDMV/CLIPINF/00002.clpi": clip.clpi])
        let d = try await MediaOpener.openDisc(provider)
        #expect(await d.info.duration == .from(seconds: 2 * duration))
        let r = await Damaged.readAll(d)
        #expect(r.error == nil)
        let picture = r.packets.filter { $0.track == 0x1011 }, sound = r.packets.filter { $0.track == 0x1100 }
        let shown = picture.filter { !$0.isInvisible }.map(\.timestamp)
        // Every picture of both items once, evenly across the boundary, nothing from before IN_time or after OUT_time
        #expect(shown.first.map { $0 >= 0 && $0 < 40_000_000 } == true, "first picture at \(shown.first?.seconds ?? -1) s")
        #expect(zip(shown, shown.dropFirst()).allSatisfy { $0 < $1 && $1 - $0 <= 60_000_000 })
        #expect(shown.count == Int((2 * duration * 25).rounded(.up)) || shown.count == Int(2 * (duration * 25).rounded(.up)) || shown.count == 2 * Int(duration * 25), "\(shown.count) pictures")
        #expect(shown.last.map { $0 < .from(seconds: 2 * duration) } == true)
        #expect(sound.first.map { $0.timestamp > -32_000_000 } == true && zip(sound, sound.dropFirst()).allSatisfy { $1.timestamp > $0.timestamp - 32_000_000 },
                "first sound at \(sound.first?.timestamp.seconds ?? -1) s")
        #expect(picture.first?.isKeyframe == true)
        // After OUT_time the rest of the file stays unread: at most two blocks of 1 MiB
        let first = try #require(provider["BDMV/STREAM/00001.m2ts"])
        #expect(first.furthest <= Int64(clip.data.count) / 2 + (2 << 20), "read up to \(first.furthest) of \(clip.data.count)")
        // Jumps land in the right clip
        let landed = try await d.seek(to: .from(seconds: duration + 1.2), track: nil)
        #expect(landed <= .from(seconds: duration + 1.2) && landed >= .from(seconds: duration))
        #expect(await Damaged.readAll(d).packets.last.map { $0.timestamp < .from(seconds: 2 * duration) } == true)
    }
}

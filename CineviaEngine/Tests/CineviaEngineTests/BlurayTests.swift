import Foundation
import Testing
@testable import CineviaEngine

/// Baut MPLS- und CLPI-Dateien Feld fuer Feld nach dem BD-ROM-Aufbau (wie libbluray ihn liest),
/// unabhaengig vom Parser der Engine.
enum BD {
    static func u8(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF)] }
    static func u16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    static func u32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    static func ascii(_ s: String) -> [UInt8] { Array(s.utf8) }

    struct Stream { var pid: Int; var coding: Int; var attr: [UInt8] }
    static func video(_ pid: Int, _ coding: Int = 0x1B) -> Stream { Stream(pid: pid, coding: coding, attr: [0x61]) } // 1080p, 23,976
    static func audio(_ pid: Int, _ coding: Int, _ lang: String) -> Stream { Stream(pid: pid, coding: coding, attr: [0x61] + ascii(lang)) }
    static func pg(_ pid: Int, _ lang: String) -> Stream { Stream(pid: pid, coding: 0x90, attr: ascii(lang)) }

    static func stn(video: [Stream], audio: [Stream], pg: [Stream]) -> [UInt8] {
        var body: [UInt8] = [0, 0]                               // reserved
        body += u8(video.count) + u8(audio.count) + u8(pg.count) + u8(0) // IG
        body += [0, 0, 0] + [0, 0, 0, 0, 0]                       // sek. Audio, sek. Video, PiP-PG, reserved 5
        for s in video + audio + pg {
            body += u8(9) + u8(1) + u16(s.pid) + [UInt8](repeating: 0, count: 6) // stream_entry Typ 1
            let attr = u8(s.coding) + s.attr
            body += u8(attr.count + 1) + attr + [0]               // stream_attributes (mit Fuellbyte)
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

    /// Ein Einstiegspunkt laut BD-ROM: PTS 33 Bit (90 kHz), SPN 32 Bit
    static func clpi(packets: Int, start: Int, end: Int, streams: [(pid: Int, coding: Int, attr: [UInt8])],
                     videoPID: Int, entries: [(pts: Int64, spn: Int64)]) -> Data {
        let clipInfo: [UInt8] = { var b: [UInt8] = [0, 0, 1, 1] + u32(0) + u32(0) + u32(packets); return u32(b.count) + b }()
        let seq: [UInt8] = {
            var b: [UInt8] = [0, 1] + u32(0) + u8(1) + u8(0)              // 1 ATC: SPN_ATC_start, 1 STC, offset
            b += u16(0x1001) + u32(0) + u32(start) + u32(end)             // PCR_PID, SPN_STC_start, Start, Ende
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
        // EP_map: Grobeintrag, sobald sich die oberen PTS-Bits oder SPN-Bits aendern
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

@Suite("Blu-ray-Strukturen")
struct BlurayStrukturTests {
    @Test func playlistMitSTNUndKapiteln() throws {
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
        // Zweites Item mit Winkel: STN steht hinter dem Winkelblock und muss gleich gelesen werden
        for item in pl.items {
            #expect(item.streams.map(\.pid) == [0x1011, 0x1100, 0x1101, 0x1200])
            #expect(item.streams.map(\.kind) == [.video, .audio, .audio, .pg])
            #expect(item.streams.map(\.language) == [nil, "deu", "eng", "deu"])
            #expect(item.streams[0].videoFormat == 6 && item.streams[0].frameRate == 1)
            #expect(item.streams[1].audioPresentation == 6 && item.streams[1].samplingFrequency == 1)
        }
        // Kapitel nur aus entry marks (Typ 1), auf der Zeitachse der Playlist
        #expect(pl.chapters.map(\.start) == [0, .from(seconds: 300), .from(seconds: 630)])
    }

    @Test func clipInfoMitEPMap() throws {
        // Einstiegspunkte alle 2 s ab PTS 54000000 (600 s), SPN wachsend ueber die 17-Bit-Grenze hinaus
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
            // Feinauflösung der PTS: 512 Ticks
            #expect(abs(e.pts - want.pts) < 512)
            #expect(e.spn == want.spn)
        }
    }

    @Test func falscheKennung() {
        #expect(throws: BlurayError.self) { try BlurayPlaylist.parse(Data("HDMV0200".utf8 + [UInt8](repeating: 0, count: 40))) }
        #expect(throws: BlurayError.self) { try BlurayClipInfo.parse(Data([0x4D, 0x50])) }
    }
}

/// FileProvider im Speicher: Disc-Aufbau ohne echte Dateien.
struct MemoryFileProvider: FileProvider {
    var files: [String: Data]
    var description: String { "Speicher" }
    func source(_ path: String) throws -> any ByteSource {
        guard let d = files[path] else { throw FileProviderError.notFound(path) }
        return MemoryByteSource(data: d)
    }
    func list(_ directory: String) async throws -> [String] {
        files.keys.filter { $0.hasPrefix(directory + "/") }.map { String($0.dropFirst(directory.count + 1)) }.sorted()
    }
    func contents(of path: String) async throws -> Data? { files[path] }
}

@Suite("Blu-ray-Ordner")
struct BlurayDiscTests {
    func playlist(seconds: [Int], chapters: Int = 1) -> Data {
        let stn = BD.stn(video: [BD.video(0x1011)], audio: [], pg: [])
        let items = seconds.enumerated().map { k, s in
            BD.playItem(clip: String(format: "%05d", k), inTime: 0, outTime: s * 45_000, stn: stn)
        }
        return BD.mpls(items: items, marks: (0..<chapters).map { (1, 0, $0 * 45_000) })
    }

    @Test func hauptplaylist() async throws {
        var files: [String: Data] = ["BDMV/index.bdmv": Data("INDX0200".utf8)]
        files["BDMV/PLAYLIST/00000.mpls"] = playlist(seconds: [30])            // Warnhinweis
        files["BDMV/PLAYLIST/00001.mpls"] = playlist(seconds: [5400], chapters: 12)
        files["BDMV/PLAYLIST/00002.mpls"] = playlist(seconds: [5400], chapters: 24) // gleich lang, mehr Kapitel
        files["BDMV/PLAYLIST/00003.mpls"] = playlist(seconds: [2700, 2700], chapters: 24) // zerstueckelt
        files["BDMV/PLAYLIST/00004.mpls"] = Data("kaputt".utf8)
        let disc = try await BlurayDisc.open(MemoryFileProvider(files: files))
        #expect(disc.playlists.map(\.name) == ["00000.mpls", "00001.mpls", "00002.mpls", "00003.mpls"])
        #expect(disc.mainPlaylist?.name == "00002.mpls")
    }

    // Faelle wie in den Kern-Tests (FilmhortKernTests/BlurayTests.swift, ab3be72)

    /// Playlist aus Stuecken (Clip, von, bis in Sekunden, connection_condition) mit `ton` Tonspuren.
    func playlist(_ stuecke: [(String, Int, Int, Int)], ton: Int = 2, kapitel: Int = 1) -> Data {
        let stn = BD.stn(video: [BD.video(0x1011)], audio: (0..<ton).map { BD.audio(0x1100 + $0, 0x81, "eng") }, pg: [])
        let items = stuecke.map { BD.playItem(clip: $0.0, inTime: $0.1 * 45_000, outTime: $0.2 * 45_000, stn: stn, connection: $0.3) }
        return BD.mpls(items: items, marks: (0..<kapitel).map { (1, 0, $0 * 45_000) })
    }

    func hauptfilm(_ playlists: [String: Data]) async throws -> String? {
        var files: [String: Data] = ["BDMV/index.bdmv": Data("INDX0200".utf8)]
        for (n, d) in playlists { files["BDMV/PLAYLIST/\(n).mpls"] = d }
        return try await BlurayDisc.open(MemoryFileProvider(files: files)).mainPlaylist?.name
    }

    /// Lionsgate (Arbitrage): 00071 haengt 00072 200-mal an und ist mit 3:37 laenger als der Film.
    @Test func schleifeVerliertGegenFilm() async throws {
        let schleife = [("00071", 0, 67, 1)] + Array(repeating: ("00072", 0, 65, 1), count: 200)
        let p = try BlurayPlaylist.parse(playlist(schleife), name: "00071.mpls")
        #expect(p.duration / 1_000_000_000 > 13_000)
        #expect(p.uniqueDuration / 1_000_000_000 == 132)
        #expect(try await hauptfilm(["00071": playlist(schleife, kapitel: 201), "00021": playlist([("00021", 0, 6404, 1)], kapitel: 11),
                                     "00600": playlist([("00071", 0, 67, 1)])]) == "00021.mpls")
        // Ueberlappende Bereiche zaehlen einmal
        let q = try BlurayPlaylist.parse(playlist([("00001", 0, 600, 1), ("00001", 300, 900, 1), ("00002", 0, 100, 1)]))
        #expect(q.uniqueDuration / 1_000_000_000 == 1000 && q.duration / 1_000_000_000 == 1300)
    }

    /// HBO (Game of Thrones): jedes Stueck dreifach, dazu viele verschiedene Clips.
    @Test func dreifacheStueckeSindSchleife() async throws {
        let wirr = (0..<40).flatMap { k in Array(repeating: (String(format: "%05d", 400 + k), 0, 300, 1), count: 3) }
        #expect(try await hauptfilm(["00955": playlist(wirr, ton: 1), "00809": playlist([("00002", 0, 3807, 1)], ton: 5)]) == "00809.mpls")
    }

    /// Gravity: "alle abspielen" ueber neun Dokumentationen (1:46) ist laenger als der Film (1:30).
    @Test func sammlungVerliertGegenFilm() async throws {
        var p: [String: Data] = ["00100": playlist([("00098", 0, 5458, 1)], ton: 6)]
        let teile = (0..<9).map { (String(format: "%05d", 121 + $0), 0, 700, 1) }
        p["00201"] = playlist(teile, ton: 6)
        for (k, t) in teile.enumerated() { p[String(format: "%05d", 202 + k)] = playlist([t], ton: 6) }
        #expect(try await hauptfilm(p) == "00100.mpls")
    }

    /// Disney (Rogue One): der Film aus 20 nahtlos verbundenen Rollen, jede auch als eigene Playlist.
    @Test func nahtloseRollenSindKeineSammlung() async throws {
        let rollen = (0..<20).map { (String(format: "%05d", 800 + $0), 0, 400, $0 == 0 ? 1 : 5) }
        var p: [String: Data] = ["00800": playlist(rollen, kapitel: 50)]
        for (k, r) in rollen.enumerated() { p[String(format: "%05d", 810 + k)] = playlist([(r.0, r.1, r.2, 1)]) }
        p["00830"] = playlist([("00820", 0, 3012, 1)])
        #expect(try await hauptfilm(p) == "00800.mpls")
    }

    /// The Dark Knight Rises: Film plus 13 Minuten Kurzclips; Monsieur Claude: Film plus ein Bild schwarz.
    @Test func angehaengterBonus() async throws {
        let film = ("00004", 0, 9872, 1)
        let anhang = (0..<26).map { (String(format: "%05d", 108 + $0), 0, 30, 1) }
        #expect(try await hauptfilm(["00091": playlist([film] + anhang, kapitel: 45), "00100": playlist([film], kapitel: 18)]) == "00100.mpls")
        let claude = ("00003", 0, 5806, 1)
        #expect(try await hauptfilm(["01003": playlist([claude, ("00010", 0, 1, 1)], kapitel: 11), "00003": playlist([claude])]) == "01003.mpls")
    }

    /// Inception: Extraction Mode (3:10, eine Tonspur) gegen den Film (2:28, vier Tonspuren).
    @Test func mehrSpurenVorLaengererBonusfassung() async throws {
        let film = (0..<10).map { (String(format: "%05d", 1 + $0), 0, 888, 5) }
        let extraction = zip(film, (0..<10).map { (String(format: "%05d", 38 + $0), 0, 250, 1) }).flatMap { [$1, $0] }
        #expect(try await hauptfilm(["00100": playlist(film, ton: 4), "00101": playlist(extraction, ton: 1)]) == "00100.mpls")
    }

    /// Ordnerliste von GET /dateien/{id}/inhalt/<ordner>/ (Antwort wie am Pi, dat-296) und die aeltere Form als Array
    @Test func inhaltOrdnerliste() throws {
        let neu = Data(#"{"eintraege":[{"name":"PLAYLIST","verzeichnis":true},{"name":"index.bdmv","verzeichnis":false,"groesse":280},{"name":"CLIPINF","verzeichnis":true}],"pfad":"BDMV/"}"#.utf8)
        #expect(try InhaltFileProvider.namen(neu) == ["CLIPINF", "PLAYLIST", "index.bdmv"])
        #expect(try InhaltFileProvider.namen(Data(#"["b","a"]"#.utf8)) == ["a", "b"])
        #expect(throws: (any Error).self) { try InhaltFileProvider.namen(Data("{}".utf8)) }
    }

    @Test func ohneBDMV() async {
        await #expect(throws: BlurayError.self) { try await BlurayDisc.open(MemoryFileProvider(files: [:])) }
    }
}

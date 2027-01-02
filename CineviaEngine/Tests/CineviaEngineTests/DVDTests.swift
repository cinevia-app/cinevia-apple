import Foundation
import Testing
@testable import CineviaEngine

/// Program stream assembled from bytes: times from temporal_reference, frames across PES boundaries.
@Suite("MPEG-PS synthetic")
struct ProgramStreamSynthTests {
    struct Bytes: ByteSource {
        let data: Data
        func length() async throws -> Int64? { Int64(data.count) }
        func read(at offset: Int64, count: Int) async throws -> Data {
            guard offset < Int64(data.count) else { return Data() }
            return data.subdata(in: Int(offset)..<min(data.count, Int(offset) + count))
        }
        var description: String { "Bytes" }
    }

    func pts(_ v: Int64) -> [UInt8] {
        [0x21 | UInt8((v >> 29) & 0x0E), UInt8((v >> 22) & 0xFF), UInt8(((v >> 14) & 0xFE) | 1), UInt8((v >> 7) & 0xFF),
         UInt8(((v << 1) & 0xFE) | 1)]
    }

    let pack: [UInt8] = [0, 0, 1, 0xBA, 0x44, 0, 4, 0, 4, 1, 1, 0x89, 0xC3, 0xF8]

    func pes(_ id: UInt8, _ payload: [UInt8], pts p: Int64?) -> [UInt8] {
        let header: [UInt8] = p.map { [0x81, 0x80, 5] + pts($0) } ?? [0x81, 0x00, 0]
        let len = header.count + payload.count
        return pack + [0, 0, 1, id, UInt8(len >> 8), UInt8(len & 0xFF)] + header + payload
    }

    func picture(tr: Int, type: Int) -> [UInt8] {
        [0, 0, 1, 0, UInt8(tr >> 2), UInt8((tr & 3) << 6 | type << 3), 0xFF, 0xF8] + [0, 0, 1, 1] + [UInt8](repeating: 0x11, count: 40)
    }

    // 720×576, 16:9, 25 frames/s
    let sequence: [UInt8] = [0, 0, 1, 0xB3, 0x2D, 0x02, 0x40, 0x33, 0xFF, 0xFF, 0xE0, 0x18]
    let gopHeader: [UInt8] = [0, 0, 1, 0xB8, 0, 8, 0, 0]

    @Test func gopTimesAndAC3AcrossPESBoundaries() async throws {
        let t0: Int64 = 90_000
        // GOP 1: I2 B0 B1 P5 B3 B4, only the I-frame with PTS; GOP 2 likewise, I2 six frames later
        var s: [UInt8] = []
        s += pes(0xE0, sequence + gopHeader + picture(tr: 2, type: 1), pts: t0)
        for (tr, ty) in [(0, 3), (1, 3), (5, 2), (3, 3), (4, 3)] { s += pes(0xE0, picture(tr: tr, type: ty), pts: nil) }
        s += pes(0xE0, gopHeader + picture(tr: 2, type: 1), pts: t0 + 6 * 3600)
        for (tr, ty) in [(0, 3), (1, 3), (5, 2)] { s += pes(0xE0, picture(tr: tr, type: ty), pts: nil) }

        // AC-3 48 kHz 64 kbit/s, stereo: three frames, the second spans two PES
        var frame: [UInt8] = [0x0B, 0x77, 0, 0, 0x08, 0x40, 0x40, 0]
        let size = try #require(AC3Header.parse(Data(frame + [UInt8](repeating: 0, count: 8)))).frameSize
        frame += [UInt8](repeating: 0x55, count: size - frame.count)
        let ac3 = frame + frame + frame
        let cut = size + 100
        s += pes(0xBD, [0x80, 1, 0, 1] + Array(ac3[0..<cut]), pts: t0)
        s += pes(0xBD, [0x80, 1, 0, 1] + Array(ac3[cut...]), pts: t0 + 2 * 2880)   // first frame that starts here: no. 3

        let d = try await ProgramStreamDemuxer.open(Bytes(data: Data(s)))
        let tracks = await d.tracks
        #expect(tracks.map(\.codecID) == ["V_MPEG2", "A_AC3"])
        #expect(tracks[0].video?.pixelWidth == 720 && tracks[0].video?.displayWidth == 1024 && tracks[0].defaultDuration == 40_000_000)

        var video: [(Nanoseconds, Bool)] = [], audio: [Nanoseconds] = []
        while let p = try await d.nextPacket() {
            if p.track == 0xE0 { video.append((p.timestamp, p.isKeyframe)) } else { audio.append(p.timestamp) }
        }
        let ms = 1_000_000 as Nanoseconds
        // leading B-frames of the first GOP (referencing a previous GOP) are dropped
        #expect(video.map(\.0) == [0, 120 * ms, 40 * ms, 80 * ms, 240 * ms, 160 * ms, 200 * ms, 360 * ms])
        #expect(video.map(\.1) == [true, false, false, false, true, false, false, false])
        #expect(audio == [0, 32 * ms, 64 * ms])
    }

    @Test func pesHeaderMPEG1() {
        // MPEG-1: two stuffing bytes, STD buffer, PTS
        let b: ArraySlice<UInt8> = ArraySlice([0xFF, 0xFF, 0x40, 0x10] + pts(123_456) + [9, 9])
        let h = ProgramStreamDemuxer.pesHeader(b)
        #expect(h?.headerLength == 9 && h?.pts == 123_456)
    }

    /// Picture with a picture coding extension (progressive_frame, repeat_first_field)
    func picture(tr: Int, type: Int, repeats: Bool, progressive: Bool, bytes: Int) -> [UInt8] {
        [0, 0, 1, 0, UInt8(tr >> 2), UInt8((tr & 3) << 6 | type << 3), 0xFF, 0xF8]
            + [0, 0, 1, 0xB5, 0x8F, 0xFF, 0xF3, repeats ? 0x82 : 0x80, progressive ? 0x80 : 0x00]
            + [0, 0, 1, 1] + [UInt8](repeating: 0x11, count: bytes)
    }

    /// NTSC stream from GOPs (I2 B0 B1 P5 B3 B4 ...); PTS only on the I pictures, as on a DVD. Per GOP the fields of each picture
    /// in display order. Returns the PTS of the I pictures (ns, relative to the first one) as well.
    func ntsc(_ gops: [[Int]], bytes: Int = 1500) -> (data: [UInt8], anchors: [Nanoseconds]) {
        let sequence: [UInt8] = [0, 0, 1, 0xB3, 0x2D, 0x01, 0xE0, 0x34, 0xFF, 0xFF, 0xE0, 0x18]
        var s: [UInt8] = [], anchors: [Nanoseconds] = [], fields = 0
        for g in gops {
            // 90 kHz, one field = 1501.5
            let ticks = (Double(fields + g[0] + g[1]) * 1501.5).rounded()
            anchors.append(Nanoseconds(ticks) * 100_000 / 9)
            var order: [(tr: Int, type: Int)] = [(2, 1), (0, 3), (1, 3)]
            for k in stride(from: 5, to: g.count, by: 3) { order += [(k, 2), (k - 2, 3), (k - 1, 3)] }
            for (i, p) in order.enumerated() {
                let film = g.contains(3)
                let data = picture(tr: p.tr, type: p.type, repeats: g[p.tr] == 3, progressive: film, bytes: bytes)
                s += pes(0xE0, (i == 0 ? sequence + gopHeader : []) + data, pts: i == 0 ? 90_000 + Int64(ticks) : nil)
            }
            fields += g.reduce(0, +)
        }
        return (s, anchors.map { $0 - anchors[0] })
    }

    @Test("VID-066: a title that changes from 3:2 film to 29.97 video keeps the right picture times")
    func telecineThenVideo() async throws {
        let film = Array(repeating: [3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2], count: 20), video = Array(repeating: Array(repeating: 2, count: 15), count: 20)
        for order in [film + video, film + video + film] {
            let (data, anchors) = ntsc(order)
            let d = try await ProgramStreamDemuxer.open(Bytes(data: Data(data)))
            #expect(await d.softTelecine)
            var all: [MediaPacket] = []
            while let p = try await d.nextPacket() { all.append(p) }
            let keys = all.filter(\.isKeyframe).map(\.timestamp)
            #expect(keys.count == anchors.count)
            let off = zip(keys, anchors).map { abs($0 - $1) }
            #expect((off.max() ?? 0) <= 17_000_000, "I picture up to \(Double(off.max() ?? 0) / 1e6) ms beside its PTS")
            let sorted = all.map(\.timestamp).sorted()
            #expect(zip(sorted, sorted.dropFirst()).allSatisfy { $0 < $1 }, "two pictures at the same time")
            // In the middle of each part the distance is that of its own rate
            func distances(_ from: Double, _ to: Double) -> Set<Nanoseconds> {
                let t = sorted.filter { $0.seconds > from && $0.seconds < to }
                return Set(zip(t, t.dropFirst()).map { $1 - $0 })
            }
            #expect(distances(2, 8).allSatisfy { abs($0 - 41_708_333) < 2 }, "\(distances(2, 8))")
            #expect(distances(12, 18).allSatisfy { abs($0 - 33_366_667) < 2000 }, "\(distances(12, 18))")
        }
    }

    @Test("DIS-005: a zeroed spot in a program stream is skipped, also for jumps and the duration")
    func deadRegionIsSkipped() async throws {
        let (data, anchors) = ntsc(Array(repeating: Array(repeating: 2, count: 15), count: 40))
        let half = try #require((data.count / 2..<data.count).first { data[$0..<($0 + 4)].elementsEqual([0, 0, 1, 0xBA]) })
        let source = CountingByteSource(data: Data(data[..<half] + [UInt8](repeating: 0, count: 60 << 20) + data[half...]))
        let d = try await ProgramStreamDemuxer.open(source)
        let before = source.bytes
        let p = await Damaged.readAll(d).packets
        #expect(p.count >= 598 && p.filter(\.isKeyframe).last?.timestamp == anchors.last, "\(p.count) of 600 pictures")
        #expect(source.bytes - before < 30 << 20, "\((source.bytes - before) >> 20) MiB read")
        #expect(try #require(await d.info.duration) == anchors.last)
        let landed = try await d.seek(to: .from(seconds: 19), track: nil)
        #expect(landed <= .from(seconds: 19) && landed > .from(seconds: 9), "landed at \(landed.seconds) s")
        #expect(try await d.nextPacket()?.isKeyframe == true)
    }

    @Test("20-bit LPCM code 3 (reserved) in a damaged packet does not divide by zero")
    func reservedSampleSizeOfLPCM() async throws {
        var s = pes(0xE0, sequence + gopHeader + picture(tr: 0, type: 1), pts: 90_000)
        s += pes(0xBD, [0xA0, 1, 0, 1, 0, 0xC1, 0x80] + [UInt8](repeating: 1, count: 400), pts: 90_000)
        for k in 1..<40 { s += pes(0xE0, gopHeader + picture(tr: 0, type: 1), pts: 90_000 + Int64(k) * 3600) }
        let d = try await ProgramStreamDemuxer.open(Bytes(data: Data(s)))
        #expect(await Damaged.readAll(d).packets.filter { $0.track == 0xE0 }.count == 40)
    }
}

@Suite("DVD image", .enabled(if: DiscImages.present(DiscImages.dvd)))
struct DVDImageTests {
    @Test func ifo() async throws {
        let p = try await DiscImageFileProvider.open(try FileByteSource(url: DiscImages.dvd))
        let disc = try await DVDDisc.open(p)
        #expect(disc.titles.count == 1)
        let t = try #require(disc.mainTitle)
        #expect(t.chapters == 28 && abs(t.duration - 6130) < 0.001 && t.chains.count == 1)
        let record = try #require(disc.core.titleRecords[t.titleRecord])
        let k = try #require(record.chains[t.chains[0]])
        #expect(k.cells.count == 28 && DVDAngle.played(k.cells, angle: 1).count == 28)
        // Cells without gaps, sum of the cell times = PGC time
        #expect(zip(k.cells, k.cells.dropFirst()).allSatisfy { $0.lastSector + 1 == $1.firstSector })
        #expect(abs(k.cells.reduce(0) { $0 + $1.duration } - t.duration) < 0.001)
        #expect(t.video.norm == .pal && t.video.aspectRatio == "16:9" && t.video.width == 720)
        #expect(t.audio.map(\.format) == [.ac3, .ac3, .ac3] && t.audio.map(\.channels) == [2, 6, 6])
        #expect(t.audio.compactMap(\.language) == ["en", "en", "de"])
        #expect(t.audio.map(\.identifier) == [0x80, 0x81, 0x82])
        #expect(t.subtitles.count == 14 && k.colorTable.count == 16)
        #expect(record.timeMaps[t.chains[0]]?.unit == 3 && record.vobuAddresses.first == 0)
    }

    @Test func titleTracksChaptersAndSeeking() async throws {
        let d = try await MediaOpener.open(url: DiscImages.dvd)
        let ps = try #require(d as? ProgramStreamDemuxer)
        let tracks = await ps.tracks
        #expect(tracks.first?.codecID == "V_MPEG2" && tracks.first?.video?.pixelHeight == 576)
        #expect(tracks.filter { $0.kind == .audio }.map(\.language) == ["eng", "eng", "ger"])
        #expect(tracks.filter { $0.kind == .subtitle }.count == 14)
        #expect(tracks.first { $0.kind == .subtitle }?.codecPrivate.map { String(decoding: $0, as: UTF8.self) }?.hasPrefix("size: 720x576") == true)
        let chapters = await ps.chapters
        #expect(chapters.count == 28 && abs(chapters[1].start.seconds - 236.64) < 0.001)
        #expect(await ps.info.duration == 6130 * 1_000_000_000)

        // Start: video and audio at 0, frame interval 40 ms in display order
        var v: [Nanoseconds] = [], a: [Nanoseconds] = []
        while v.count < 250, let p = try await ps.nextPacket() {
            if p.track == 0xE0 { v.append(p.timestamp) } else if p.track == 0xBD80 { a.append(p.timestamp) }
        }
        // some of the last frames are still missing (decode order instead of display order)
        let sorted = Array(v.sorted().dropLast(4))
        #expect(sorted.first == 0 && a.first.map { abs($0) < 50_000_000 } == true)
        let gaps = Set(zip(sorted, sorted.dropFirst()).map { $1 - $0 })
        #expect(gaps == [40_000_000])

        // Seeking via the time map: at most one VOBU before the target, first frame an I-frame
        let landed = try await ps.seek(to: .from(seconds: 2700), track: nil)
        #expect(landed <= .from(seconds: 2700) && landed > .from(seconds: 2699))
        var first: MediaPacket?
        while first == nil, let p = try await ps.nextPacket() { if p.track == 0xE0 { first = p } }
        // vobu_s_ptm is the first displayed frame of the VOBU, with an open GOP a B-frame before the I-frame (which is dropped)
        let firstPTS = first?.timestamp ?? 0
        #expect(first?.isKeyframe == true && firstPTS >= landed && firstPTS - landed <= 120_000_000,
                "landed \(landed.seconds), first frame \((first?.timestamp ?? 0).seconds)")
    }
}

@Suite("VobSub")
struct VobSubTests {
    @Test func spuWithStartStopColorsAndFields() throws {
        // 4×2 pixels: top field 4 × color 1 (pattern), bottom field "rest of the line" in color 2
        let pixels: [UInt8] = [0x11, 0x00, 0x02]
        var b: [UInt8] = [0, 0, 0, 0] + pixels
        let first = b.count
        let second = first + 4 + 3 + 3 + 7 + 5 + 1 + 1
        b += [0, 0, UInt8(second >> 8), UInt8(second & 0xFF)]
        b += [0x03, 0x32, 0x10]                          // Colors: e2=3 e1=2 pattern=1 background=0
        b += [0x04, 0xFF, 0xF0]                          // Opacity: background transparent
        b += [0x05, 0x00, 0xA0, 0x0D, 0x01, 0x40, 0x15] // x 10-13, y 20-21
        b += [0x06, 0x00, 0x04, 0x00, 0x05]              // Fields from byte 4 and 5
        b += [0x01, 0xFF]                                // display
        #expect(b.count == second)
        b += [0, 100, UInt8(second >> 8), UInt8(second & 0xFF), 0x02, 0xFF]   // hide after 100 × 1024/90000 s
        b[0] = UInt8(b.count >> 8); b[1] = UInt8(b.count & 0xFF); b[2] = UInt8(first >> 8); b[3] = UInt8(first & 0xFF)

        var setup = VobSub.Setup()
        setup.palette[0] = 0x123456; setup.palette[1] = 0xFFFFFF; setup.palette[2] = 0x000000
        let sets = try VobSub.decode(Data(b), time: 1_000_000_000, setup: setup)
        #expect(sets.count == 2 && sets[1].isClear && sets[1].time == 1_000_000_000 + 100 * 1024 * 1_000_000_000 / 90_000)
        let bm = try #require(sets[0].bitmaps.first)
        #expect(sets[0].time == 1_000_000_000 && bm.x == 10 && bm.y == 20 && bm.width == 4 && bm.height == 2 && bm.rleBadLines == 0)
        let px = [UInt8](bm.rgba)
        #expect(Array(px[0..<4]) == [255, 255, 255, 255])        // Line 0: pattern white, opaque
        #expect(Array(px[16..<20]) == [0, 0, 0, 255])            // Line 1: emphasis 1 black
    }

    /// Color change (command 07) as in karaoke: the same 4×2 image, after 50 units a second control sequence recolors
    /// the pattern from column 12 (lines 20-21), after 100 units off. Expected: three display sets, in the second white on
    /// the left, black on the right; a 07 already in the first sequence does not produce a separate display set.
    @Test func colorChangeKaraoke() throws {
        func spu(_ secondCommand: [UInt8], delay: UInt8 = 50, inFirst: [UInt8] = []) -> [UInt8] {
            let pixels: [UInt8] = [0x11, 0x00, 0x02]
            var b: [UInt8] = [0, 0, 0, 0] + pixels
            let first = b.count
            let body: [UInt8] = [0x03, 0x32, 0x10, 0x04, 0xFF, 0xF0, 0x05, 0x00, 0xA0, 0x0D, 0x01, 0x40, 0x15,
                                    0x06, 0x00, 0x04, 0x00, 0x05] + inFirst + [0x01, 0xFF]
            let second = first + 4 + body.count
            let third = second + 4 + secondCommand.count + 1
            b += [0, 0, UInt8(second >> 8), UInt8(second & 0xFF)] + body
            b += [0, delay, UInt8(third >> 8), UInt8(third & 0xFF)] + secondCommand + [0xFF]
            b += [0, 100, UInt8(third >> 8), UInt8(third & 0xFF), 0x02, 0xFF]
            b[0] = UInt8(b.count >> 8); b[1] = UInt8(b.count & 0xFF); b[2] = UInt8(first >> 8); b[3] = UInt8(first & 0xFF)
            return b
        }
        // 07: length 16; lines 20-21 with one column change; from column 12 pattern = color 2; end 0F FF FF FF
        let change: [UInt8] = [0x07, 0x00, 0x10, 0x00, 0x14, 0x10, 0x15, 0x00, 0x0C, 0x32, 0x20, 0xFF, 0xF0, 0x0F, 0xFF, 0xFF, 0xFF]
        var setup = VobSub.Setup()
        setup.palette[1] = 0xFFFFFF; setup.palette[2] = 0x000000
        let t0: Nanoseconds = 1_000_000_000
        func units(_ n: Nanoseconds) -> Nanoseconds { n * 1024 * 1_000_000_000 / 90_000 }
        let sets = try VobSub.decode(Data(spu(change)), time: t0, setup: setup)
        #expect(sets.count == 3)
        #expect(sets.map(\.time) == [t0, t0 + units(50), t0 + units(100)] && sets[2].isClear)
        let before = [UInt8](try #require(sets[0].bitmaps.first).rgba), after = [UInt8](try #require(sets[1].bitmaps.first).rgba)
        #expect(Array(before[8..<12]) == [255, 255, 255, 255])        // Line 0, column 12: white before
        #expect(Array(after[0..<4]) == [255, 255, 255, 255])        // Column 10 stays white
        #expect(Array(after[4..<8]) == [255, 255, 255, 255])        // Column 11 too
        #expect(Array(after[8..<12]) == [0, 0, 0, 255])             // from column 12 black
        #expect(Array(after[12..<16]) == [0, 0, 0, 255])
        // Control sequence without change (only FF): no separate display set
        #expect(try VobSub.decode(Data(spu([])), time: t0, setup: setup).count == 2)
        // 07 already when displaying: one display set with the change, none after
        let equal = try VobSub.decode(Data(spu([], inFirst: change)), time: t0, setup: setup)
        let firstPTS = [UInt8](try #require(equal.first?.bitmaps.first).rgba)
        #expect(equal.count == 2 && Array(firstPTS[8..<12]) == [0, 0, 0, 255])
        // Broken length (runs past the packet): sequence ends, no crash
        var broken = change; broken[1] = 0x7F
        #expect(try VobSub.decode(Data(spu(broken)), time: t0, setup: setup).count == 2)
    }

    @Test func idxHeader() {
        let s = VobSub.setup(Data("size: 720x480\npalette: 000000, ffffff, 808080, 101010, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0\n".utf8))
        #expect(s.width == 720 && s.height == 480 && s.palette[1] == 0xFFFFFF)
    }

    @Test(.enabled(if: DiscImages.present(DiscImages.dvd))) func gattacaGerman() async throws {
        let d = try await MediaOpener.open(url: DiscImages.dvd)
        let t = try #require(await d.tracks.first { $0.number == 0xBD21 })
        #expect(t.language == "ger")
        let setup = VobSub.setup(t.codecPrivate)
        var sets: [PGSDisplaySet] = []
        while sets.count < 2, let p = try await d.nextPacket() {
            if p.track == t.number { sets += try VobSub.decode(p.frames[0], time: p.timestamp, setup: setup) }
        }
        // first subtitle: quote at the bottom edge, about 24.6 s to 27.5 s
        let b = try #require(sets.first?.bitmaps.first)
        #expect(abs(sets[0].time.seconds - 24.6) < 0.1 && sets[1].isClear && abs(sets[1].time.seconds - 27.48) < 0.1)
        #expect(b.y > 400 && b.rleBadLines == 0 && b.width > 300)
    }

    /// 4x2 pixels, top field in color 1, bottom field in color 2, no end
    static let simpleSPU: Data = {
        var b: [UInt8] = [0, 0, 0, 0, 0x11, 0x00, 0x02]
        let first = b.count
        b += [0, 0, UInt8(first >> 8), UInt8(first & 0xFF), 0x03, 0x32, 0x10, 0x04, 0xFF, 0xF0, 0x05, 0x00, 0xA0, 0x0D, 0x01, 0x40, 0x15,
              0x06, 0x00, 0x04, 0x00, 0x05, 0x01, 0xFF]
        b[0] = UInt8(b.count >> 8); b[1] = UInt8(b.count & 0xFF); b[2] = UInt8(first >> 8); b[3] = UInt8(first & 0xFF)
        return Data(b)
    }()

    @Test("UTI-005: a second film uses its own color table, not that of the first one with the same track number")
    func paletteIsForgottenAfterReset() throws {
        func track(_ color: String) -> MediaTrack {
            var t = MediaTrack(); t.number = 3; t.kind = .subtitle; t.codecID = "S_VOBSUB"
            t.codecPrivate = Data("size: 720x576\npalette: 000000, \(color), 808080, 101010\(String(repeating: ", 0", count: 12))\n".utf8)
            return t
        }
        let store = SubtitleStore()
        func pixel(_ t: MediaTrack) throws -> [UInt8] {
            store.add(SubtitleTests.packet(Self.simpleSPU, 3, seconds: 1), track: t)
            let b = try #require(store.pgsDisplaySet(at: 2_000_000_000, track: 3)?.bitmaps.first)
            return Array([UInt8](b.rgba)[0..<4])
        }
        #expect(try pixel(track("ff0000")) == [255, 0, 0, 255])
        store.reset()
        #expect(try pixel(track("0000ff")) == [0, 0, 255, 255])
    }
}

/// NTSC DVD: film with soft telecine (header 29.97, 23.976 progressive frames, repeat_first_field in 3:2 cadence) plays
/// as 24p; real 29.97 video stays 29.97. Files from scripts/test-files-ntsc.sh.
@Suite("NTSC pulldown", .enabled(if: FileManager.default.fileExists(atPath: TestData.url("ntsc_pulldown.vob").path)))
struct NTSCPulldownTests {
    func frameTimes(_ name: String) async throws -> (ProgramStreamDemuxer, MediaTrack, [Nanoseconds]) {
        let d = try await ProgramStreamDemuxer.open(try FileByteSource(url: TestData.url(name)))
        let v = try #require(await d.tracks.first { $0.kind == .video })
        var times: [Nanoseconds] = []
        while let p = try await d.nextPacket() { if p.track == v.number { times.append(p.timestamp) } }
        return (d, v, times.sorted())
    }

    func distances(_ z: [Nanoseconds]) -> [Nanoseconds] { zip(z.dropFirst(), z).map { $0 - $1 } }

    @Test func filmAs24p() async throws {
        let (d, v, z) = try await frameTimes("ntsc_pulldown.vob")
        #expect(await d.softTelecine)
        #expect(v.defaultDuration == 41_708_333)
        #expect(z.count == 480)
        let a = distances(z)
        #expect(a.allSatisfy { abs($0 - 41_708_333) < 1_000_000 }, "Intervals \(Set(a.map { $0 / 1_000_000 }))")
        #expect(abs((z.last! - z.first!).seconds - 479 * 1001 / 24000) < 0.05)
    }

    @Test func real2997Stays() async throws {
        let (d, v, z) = try await frameTimes("ntsc_2997.vob")
        #expect(await !d.softTelecine)
        #expect(v.defaultDuration == 33_366_667)
        let a = distances(z)
        #expect(z.count > 500 && a.allSatisfy { abs($0 - 33_366_667) < 1_000_000 }, "Intervals \(Set(a.map { $0 / 1_000_000 }))")
    }
}

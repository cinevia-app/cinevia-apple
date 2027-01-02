import Foundation
import Testing
@testable import CineviaEngine

@Suite("Subtitles")
struct SubtitleTests {
    func seg(_ type: UInt8, _ body: [UInt8]) -> [UInt8] { [type, UInt8(body.count >> 8), UInt8(body.count & 0xFF)] + body }

    /// Display set with a 4×3 object at (100, 900), palette: 1 = opaque white, 2 = half-transparent black
    func displaySet(rle: [UInt8], width: Int = 4, height: Int = 3, crop: [UInt8]? = nil) -> [UInt8] {
        let flags: UInt8 = (crop != nil ? 0x80 : 0) | 0x40 // cropped?, forced
        let pcs: [UInt8] = [0x07, 0x80, 0x04, 0x38, 0x10, 0x00, 0x01, 0x80, 0x00, 0x00, 0x01]
            + [0x00, 0x00, 0x00, flags, 0x00, 0x64, 0x03, 0x84] + (crop ?? [])
        let wds: [UInt8] = [0x01, 0x00, 0x00, 0x64, 0x03, 0x84, 0x00, 0x04, 0x00, 0x03]
        let pds: [UInt8] = [0x00, 0x00] + [1, 235, 128, 128, 255] + [2, 16, 128, 128, 128]
        let len = rle.count + 4
        let ods: [UInt8] = [0x00, 0x00, 0x00, 0xC0, UInt8(len >> 16), UInt8(len >> 8 & 0xFF), UInt8(len & 0xFF),
                            0x00, UInt8(width), 0x00, UInt8(height)] + rle
        return seg(0x16, pcs) + seg(0x17, wds) + seg(0x14, pds) + seg(0x15, ods) + seg(0x80, [])
    }

    // Line 0: 1 1 2 2 (single pixels and short run), line 1: 4× color 0 (short run),
    // line 2: 4× color 1 (long run with 14-bit length)
    let rle: [UInt8] = [0x01, 0x01, 0x00, 0x82, 0x02, 0x00, 0x00,
                        0x00, 0x04, 0x00, 0x00,
                        0x00, 0xC0, 0x04, 0x01, 0x00, 0x00]

    @Test func rleDecode() throws {
        let r = try PGSDecoder.decodeRLEChecked(rle, width: 4, height: 3)
        #expect(r.indices == [1, 1, 2, 2, 0, 0, 0, 0, 1, 1, 1, 1])
        #expect(r.badLines == 0 && r.lines == 3)
        // A line that is too long is cut off and counted; long run with color 0 (0b01)
        let r2 = try PGSDecoder.decodeRLEChecked([0x00, 0x86, 0x03, 0x00, 0x00, 0x00, 0x40, 0x04, 0x00, 0x00], width: 4, height: 2)
        #expect(r2.indices == [3, 3, 3, 3, 0, 0, 0, 0])
        #expect(r2.badLines == 1)
        #expect(throws: PGSError.self) { try PGSDecoder.decodeRLE([0x00, 0xC0, 0x04], width: 4, height: 1) }
    }

    @Test func imageSetWithPaletteAndPosition() throws {
        var dec = PGSDecoder()
        let sets = try dec.feed(Data(displaySet(rle: rle)), time: 5_000_000_000)
        let s = try #require(sets.first)
        #expect(sets.count == 1)
        #expect(s.time == 5_000_000_000 && s.videoWidth == 1920 && s.videoHeight == 1080 && s.compositionState == 0x80)
        let b = try #require(s.bitmaps.first)
        #expect(b.x == 100 && b.y == 900 && b.width == 4 && b.height == 3 && b.isForced)
        let px = [UInt8](b.rgba)
        #expect(Array(px[0..<4]) == [255, 255, 255, 255])  // Y 235 = white
        #expect(Array(px[8..<12]) == [0, 0, 0, 128])        // Y 16 = black, alpha 128 (premultiplied: 0)
        #expect(Array(px[16..<20]) == [0, 0, 0, 0])         // color 0 without palette = transparent
    }

    @Test func segmentsAcrossPacketBoundariesAndClear() throws {
        var dec = PGSDecoder()
        let all = displaySet(rle: rle)
        // Split into three pieces in the middle of segments
        var sets: [PGSDisplaySet] = []
        sets += try dec.feed(Data(all[0..<7]), time: 1_000)
        sets += try dec.feed(Data(all[7..<40]), time: 2_000)
        sets += try dec.feed(Data(all[40...]), time: 3_000)
        #expect(sets.count == 1 && sets[0].time == 1_000 && sets[0].bitmaps.count == 1)
        // Clear: PCS without objects + END
        let clear = seg(0x16, [0x07, 0x80, 0x04, 0x38, 0x10, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00]) + seg(0x80, [])
        let c = try dec.feed(Data(clear), time: 9_000)
        #expect(c.count == 1 && c[0].isClear)
    }

    @Test func cropTo() throws {
        var dec = PGSDecoder()
        // Crop x=2, y=0, 2×1: only the two pixels of color 2
        let s = try #require(try dec.feed(Data(displaySet(rle: rle, crop: [0, 2, 0, 0, 0, 2, 0, 1])), time: 0).first)
        let b = try #require(s.bitmaps.first)
        #expect(b.width == 2 && b.height == 1)
        #expect([UInt8](b.rgba) == [0, 0, 0, 128, 0, 0, 0, 128])
    }

    @Test func supHeaderIsSkipped() throws {
        var dec = PGSDecoder()
        var sup: [UInt8] = []
        // .sup: "PG" + PTS + DTS before each segment
        var i = 0
        let all = displaySet(rle: rle)
        while i < all.count {
            let len = Int(all[i + 1]) << 8 | Int(all[i + 2])
            sup += [0x50, 0x47, 0, 0, 0, 0, 0, 0, 0, 0] + all[i..<(i + 3 + len)]
            i += 3 + len
        }
        #expect(try dec.feed(Data(sup), time: 0).first?.bitmaps.count == 1)
    }

    @Test func textCuesAndTimeWindow() {
        let store = SubtitleStore()
        var t = MediaTrack()
        t.number = 5; t.kind = .subtitle; t.codecID = "S_TEXT/UTF8"
        func p(_ s: Double, _ d: Double?, _ text: String) -> MediaPacket {
            MediaPacket(track: 5, timestamp: .from(seconds: s), duration: d.map { .from(seconds: $0) }, isKeyframe: true,
                        isInvisible: false, isDiscardable: false, frames: [Data(text.utf8)], offset: 0, fromBlockGroup: true)
        }
        store.add(p(12, 3, "Second"), track: t)
        store.add(p(1, 3, "<i>First</i>\r\nline"), track: t)
        store.add(p(1, 3, "<i>First</i>\r\nline"), track: t) // duplicate after rewinding
        store.add(p(13, nil, "{\\an8}Top"), track: t)
        #expect(store.statistics.textCues == 3)
        #expect(store.text(at: .from(seconds: 0.99), track: 5) == nil)
        #expect(store.text(at: .from(seconds: 1), track: 5) == "First\nline")
        #expect(store.text(at: .from(seconds: 4), track: 5) == nil)  // end exclusive
        #expect(store.text(at: .from(seconds: 13.5), track: 5) == "Second\nTop")
        #expect(store.text(at: .from(seconds: 17.9), track: 5) == "Top") // without duration 5 s
        #expect(store.text(at: .from(seconds: 2), track: 6) == nil)
    }

    static let pgsTrack: MediaTrack = {
        var t = MediaTrack(); t.number = 5; t.kind = .subtitle; t.codecID = "S_HDMV/PGS"
        return t
    }()
    static let vobSubTrack: MediaTrack = {
        var t = MediaTrack(); t.number = 6; t.kind = .subtitle; t.codecID = "S_VOBSUB"
        t.codecPrivate = Data("size: 720x576\npalette: 000000, ff0000, 808080, 101010, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0\n".utf8)
        return t
    }()
    static func packet(_ data: Data, _ track: UInt64, seconds: Int64) -> MediaPacket {
        MediaPacket(track: track, timestamp: seconds * 1_000_000_000, decodeTimestamp: nil, duration: nil, isKeyframe: true, isInvisible: false,
                    isDiscardable: false, frames: [data], offset: 0, fromBlockGroup: false)
    }

    @Test("UTI-004: after a jump back by more than 30 s the bitmap subtitles there are kept", arguments: [pgsTrack, vobSubTrack])
    func bitmapSubtitlesSurviveJumpBack(track: MediaTrack) throws {
        let data = track.codecID == "S_VOBSUB" ? VobSubTests.simpleSPU : Data(displaySet(rle: rle))
        let store = SubtitleStore()
        store.add(Self.packet(data, track.number, seconds: 3600), track: track)
        store.jumped(to: 3000 * 1_000_000_000, readUntil: 3602 * 1_000_000_000, reading: [track.number])
        store.add(Self.packet(data, track.number, seconds: 3000), track: track)
        let s = try #require(store.pgsDisplaySet(at: 3001 * 1_000_000_000, track: track.number))
        #expect(s.time == 3000 * 1_000_000_000 && !s.isClear)
        // Reading on from there up to the old place: nothing twice, nothing missing
        store.add(Self.packet(data, track.number, seconds: 3010), track: track)
        let later = try #require(store.pgsDisplaySet(at: 3011 * 1_000_000_000, track: track.number))
        #expect(later.time == 3010 * 1_000_000_000)
    }

    @Test("UTI-015: a bitmap subtitle from before a jump forward does not stay on screen")
    func oldBitmapGoneAfterJumpForward() {
        let store = SubtitleStore()
        store.add(Self.packet(Data(displaySet(rle: rle)), 5, seconds: 600), track: Self.pgsTrack)
        #expect(store.pgsDisplaySet(at: 601 * 1_000_000_000, track: 5) != nil)
        store.jumped(to: 2400 * 1_000_000_000, readUntil: 603 * 1_000_000_000, reading: [5])
        #expect(store.pgsDisplaySet(at: 2400 * 1_000_000_000, track: 5) == nil)
    }

    @Test("Going on in the stretch already read (audio change, a few seconds back) keeps the bitmap on screen")
    func bitmapStaysWithoutJump() {
        let store = SubtitleStore(), s: Int64 = 1_000_000_000
        store.add(Self.packet(Data(displaySet(rle: rle)), 5, seconds: 600), track: Self.pgsTrack)
        store.jumped(to: 602 * s, readUntil: 604 * s, reading: [5])
        #expect(store.pgsDisplaySet(at: 602 * s, track: 5)?.time == 600 * s)
        // Not read any more since then: nobody knows whether it is still valid
        store.jumped(to: 603 * s, readUntil: 604 * s, reading: [])
        #expect(store.pgsDisplaySet(at: 603 * s, track: 5) == nil)
    }
}

@Suite("PGS image")
struct PGSImageTests {
    func bitmap(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ px: [UInt8]) -> PGSBitmap {
        PGSBitmap(objectID: 0, x: x, y: y, width: w, height: h, isForced: false,
                  rgba: Data((0..<(w * h)).flatMap { _ in px }))
    }

    @Test func twoObjectsInOneFrame() throws {
        let set = PGSDisplaySet(time: 5_000_000_000, videoWidth: 1920, videoHeight: 1080, compositionNumber: 1, compositionState: 0x80,
                                bitmaps: [bitmap(100, 900, 4, 2, [255, 255, 255, 255]), bitmap(110, 950, 2, 3, [0, 0, 0, 128])])
        let u = try #require(SubtitleImage(set))
        #expect(u.frame == CGRect(x: 100, y: 900, width: 12, height: 53))
        #expect(u.canvas == CGSize(width: 1920, height: 1080) && u.time == 5_000_000_000)
        #expect(u.image.width == 12 && u.image.height == 53)
        let px = try #require(u.image.dataProvider?.data as Data?)
        #expect(Array(px[0..<4]) == [255, 255, 255, 255])                 // top left: white
        let i = ((950 - 900) * 12 + 10) * 4
        #expect(Array(px[i..<i + 4]) == [0, 0, 0, 128])                    // second object
        #expect(px[(5 * 12 + 5) * 4 + 3] == 0)                             // transparent in between
        #expect(SubtitleImage(PGSDisplaySet(time: 0, videoWidth: 1920, videoHeight: 1080, compositionNumber: 2,
                                            compositionState: 0, bitmaps: [])) == nil)
    }
}

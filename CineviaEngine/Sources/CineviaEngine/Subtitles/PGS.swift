import Foundation

/// A decoded image of a PGS display set, positioned in the video frame.
public struct PGSBitmap: Sendable, Equatable {
    public var objectID: Int
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int
    public var isForced: Bool
    /// RGBA, 8 bits per channel, alpha premultiplied, row by row without padding (width × 4 bytes per row)
    public var rgba: Data
    /// RLE rows whose length did not match the object width, and rows read (check; 0 and the object height expected)
    public var rleBadLines = 0
    public var rleLines = 0
}

/// A display set: from `time` on this presentation applies; without bitmaps it clears.
public struct PGSDisplaySet: Sendable, Equatable {
    public var time: Nanoseconds
    public var videoWidth: Int
    public var videoHeight: Int
    public var compositionNumber: Int
    /// 0x00 normal, 0x40 acquisition point, 0x80 epoch start
    public var compositionState: Int
    public var bitmaps: [PGSBitmap]
    public var isClear: Bool { bitmaps.isEmpty }
}

public enum PGSError: Error, CustomStringConvertible, Sendable {
    case truncated(segment: UInt8)
    case rle(String)
    public var description: String {
        switch self {
        case let .truncated(t): "PGS segment 0x\(String(t, radix: 16)) truncated"
        case let .rle(m): "PGS-RLE: \(m)"
        }
    }
}

/// Reads PGS segments (Blu-ray Presentation Graphics, also S_HDMV/PGS in Matroska):
/// PCS 0x16, WDS 0x17, PDS 0x14, ODS 0x15, END 0x80. The state (palettes, objects) applies per epoch
/// and is kept across packets; each END delivers a display set.
/// The presentation over the video is not built yet (see docs/offen.md).
public struct PGSDecoder: Sendable {
    struct Composition {
        var time: Nanoseconds
        var width: Int, height: Int, number: Int, state: Int
        var paletteOnly: Bool
        var paletteID: Int
        var objects: [(id: Int, window: Int, forced: Bool, x: Int, y: Int, crop: (x: Int, y: Int, w: Int, h: Int)?)]
    }

    struct Object {
        var width = 0, height = 0
        var expected = 0
        var rle: [UInt8] = []
        var complete = false
    }

    private var palettes: [Int: [UInt32]] = [:]
    private var objects: [Int: Object] = [:]
    private var composition: Composition?
    /// Remainder of a segment that extends past the end of the packet
    private var carry: [UInt8] = []
    private var carryTime: Nanoseconds = 0

    public init() {}

    public mutating func feed(_ data: Data, time: Nanoseconds) throws -> [PGSDisplaySet] {
        let b = carry + [UInt8](data)
        let t = carry.isEmpty ? time : carryTime
        carry = []
        // A .sup file has "PG" + PTS + DTS before each segment; in a container that is missing
        var out: [PGSDisplaySet] = []
        var i = 0
        while i < b.count {
            if b.count - i >= 13, b[i] == 0x50, b[i + 1] == 0x47 { i += 10 }
            guard b.count - i >= 3 else { carry = Array(b[i...]); carryTime = t; break }
            let type = b[i]
            let len = Int(b[i + 1]) << 8 | Int(b[i + 2])
            guard b.count - i - 3 >= len else { carry = Array(b[i...]); carryTime = t; break }
            let seg = Array(b[(i + 3)..<(i + 3 + len)])
            i += 3 + len
            switch type {
            case 0x16: try parsePCS(seg, time: t)
            case 0x17: break // WDS: windows; the positions of the objects are in the PCS
            case 0x14: try parsePDS(seg)
            case 0x15: try parseODS(seg)
            case 0x80: if let s = try finish() { out.append(s) }
            default: break
            }
        }
        return out
    }

    private mutating func parsePCS(_ s: [UInt8], time: Nanoseconds) throws {
        guard s.count >= 11 else { throw PGSError.truncated(segment: 0x16) }
        let state = Int(s[7])
        if state & 0x80 != 0 { objects = [:]; palettes = [:] } // Epoch start
        var c = Composition(time: time, width: u16(s, 0), height: u16(s, 2), number: u16(s, 5), state: state,
                            paletteOnly: s[8] & 0x80 != 0, paletteID: Int(s[9]), objects: [])
        var p = 11
        for _ in 0..<Int(s[10]) {
            guard p + 8 <= s.count else { throw PGSError.truncated(segment: 0x16) }
            let flags = s[p + 3]
            var crop: (Int, Int, Int, Int)?
            if flags & 0x80 != 0 {
                guard p + 16 <= s.count else { throw PGSError.truncated(segment: 0x16) }
                crop = (u16(s, p + 8), u16(s, p + 10), u16(s, p + 12), u16(s, p + 14))
            }
            c.objects.append((u16(s, p), Int(s[p + 2]), flags & 0x40 != 0, u16(s, p + 4), u16(s, p + 6), crop))
            p += crop == nil ? 8 : 16
        }
        composition = c
    }

    private mutating func parsePDS(_ s: [UInt8]) throws {
        guard s.count >= 2 else { throw PGSError.truncated(segment: 0x14) }
        let id = Int(s[0])
        var pal = palettes[id] ?? [UInt32](repeating: 0, count: 256)
        var p = 2
        while p + 5 <= s.count {
            pal[Int(s[p])] = Self.rgba(y: s[p + 1], cr: s[p + 2], cb: s[p + 3], a: s[p + 4])
            p += 5
        }
        palettes[id] = pal
    }

    private mutating func parseODS(_ s: [UInt8]) throws {
        guard s.count >= 4 else { throw PGSError.truncated(segment: 0x15) }
        let id = u16(s, 0)
        let seq = s[3]
        if seq & 0x80 != 0 { // first piece
            guard s.count >= 11 else { throw PGSError.truncated(segment: 0x15) }
            let length = Int(s[4]) << 16 | Int(s[5]) << 8 | Int(s[6])
            var o = Object()
            o.width = u16(s, 7); o.height = u16(s, 9)
            o.expected = max(0, length - 4)
            o.rle = Array(s[11...])
            objects[id] = o
        } else {
            objects[id]?.rle += s[4...]
        }
        if seq & 0x40 != 0 { objects[id]?.complete = true } // last piece
    }

    /// Most pixels of a display set. Real ones cover at most the picture (1920x1080); a damaged size field can claim 2^32,
    /// and any number of objects.
    static let maxPixels = 4096 * 2304

    private mutating func finish() throws -> PGSDisplaySet? {
        guard let c = composition else { return nil }
        composition = nil
        let pal = palettes[c.paletteID] ?? [UInt32](repeating: 0, count: 256)
        var bitmaps: [PGSBitmap] = [], pixels = 0
        for ref in c.objects {
            guard let o = objects[ref.id], o.complete, o.width > 0, o.height > 0, o.width * o.height <= Self.maxPixels - pixels else { continue }
            pixels += o.width * o.height
            let (idx, badLines, lines) = try Self.decodeRLEChecked(o.rle, width: o.width, height: o.height)
            var x0 = 0, y0 = 0, w = o.width, h = o.height
            if let cr = ref.crop {
                x0 = min(cr.x, o.width); y0 = min(cr.y, o.height)
                w = min(cr.w, o.width - x0); h = min(cr.h, o.height - y0)
            }
            var rgba = Data(count: w * h * 4)
            rgba.withUnsafeMutableBytes { raw in
                let px = raw.bindMemory(to: UInt32.self)
                for y in 0..<h {
                    let src = (y0 + y) * o.width + x0
                    for x in 0..<w { px[y * w + x] = pal[Int(idx[src + x])].bigEndian }
                }
            }
            bitmaps.append(PGSBitmap(objectID: ref.id, x: ref.x, y: ref.y, width: w, height: h, isForced: ref.forced, rgba: rgba,
                                     rleBadLines: badLines, rleLines: lines))
        }
        return PGSDisplaySet(time: c.time, videoWidth: c.width, videoHeight: c.height, compositionNumber: c.number,
                             compositionState: c.state, bitmaps: bitmaps)
    }

    /// RLE of Blu-ray graphics: a byte != 0 is a pixel of that color; 0x00 introduces:
    /// 0x00 end of line, 0b00LLLLLL L× color 0, 0b01LLLLLL LLLLLLLL (14 bits) × color 0,
    /// 0b10LLLLLL CC L× color C, 0b11LLLLLL LLLLLLLL CC (14 bits) × color C.
    /// Result: width × height palette indices; rows that are too short stay 0, rows that are too long are cut off.
    public static func decodeRLE(_ d: [UInt8], width: Int, height: Int) throws -> [UInt8] {
        try decodeRLEChecked(d, width: width, height: height).indices
    }

    /// Like decodeRLE, additionally counts rows whose length does not match the width (check).
    public static func decodeRLEChecked(_ d: [UInt8], width: Int, height: Int) throws -> (indices: [UInt8], badLines: Int, lines: Int) {
        var out = [UInt8](repeating: 0, count: width * height)
        var x = 0, y = 0, i = 0, bad = 0, raw = 0
        func put(_ color: UInt8, _ n: Int) {
            raw += n
            guard y < height else { return }
            let run = min(n, width - x)
            if run > 0, color != 0 {
                let base = y * width + x
                for k in 0..<run { out[base + k] = color }
            }
            x += max(run, 0)
        }
        while i < d.count, y < height {
            let b = d[i]; i += 1
            if b != 0 { put(b, 1); continue }
            guard i < d.count else { throw PGSError.rle("data ends after 0x00") }
            let f = d[i]; i += 1
            if f == 0 { if raw != width { bad += 1 }; raw = 0; x = 0; y += 1; continue }
            switch f & 0xC0 {
            case 0x00: put(0, Int(f & 0x3F))
            case 0x40:
                guard i < d.count else { throw PGSError.rle("length truncated") }
                put(0, Int(f & 0x3F) << 8 | Int(d[i])); i += 1
            case 0x80:
                guard i < d.count else { throw PGSError.rle("color truncated") }
                put(d[i], Int(f & 0x3F)); i += 1
            default:
                guard i + 1 < d.count else { throw PGSError.rle("length/color truncated") }
                put(d[i + 1], Int(f & 0x3F) << 8 | Int(d[i])); i += 2
            }
        }
        return (out, bad, y)
    }

    /// YCbCr (BT.709, limited range, as with Blu-ray HD graphics) to RGBA, alpha premultiplied.
    /// Result as 0xRRGGBBAA.
    static func rgba(y: UInt8, cr: UInt8, cb: UInt8, a: UInt8) -> UInt32 {
        let Y = 1.164383 * (Double(y) - 16), Cb = Double(cb) - 128, Cr = Double(cr) - 128
        func c(_ v: Double) -> UInt32 {
            let pm = max(0, min(255, v)) * Double(a) / 255
            return UInt32(pm.rounded())
        }
        let r = c(Y + 1.792741 * Cr)
        let g = c(Y - 0.213249 * Cb - 0.532909 * Cr)
        let b = c(Y + 2.112402 * Cb)
        return r << 24 | g << 16 | b << 8 | UInt32(a)
    }

    private func u16(_ s: [UInt8], _ i: Int) -> Int { Int(s[i]) << 8 | Int(s[i + 1]) }
}

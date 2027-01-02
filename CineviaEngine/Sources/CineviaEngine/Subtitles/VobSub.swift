import Foundation

/// DVD subtitles (subpicture, "VobSub"): one SPU packet per subtitle, from the VOB (private stream 1, 0x20-0x3F) or
/// from Matroska (`S_VOBSUB`, CodecPrivate like the .idx file).
///
/// Structure of an SPU (DVD-Video, subpicture unit): 2 bytes size, 2 bytes position of the first control sequence, in between the
/// pixels as RLE with 2 bits per pixel, top and bottom field separate. Control sequences: 2 bytes delay
/// (units of 1024/90000 s), 2 bytes position of the next one, then commands:
/// 00 forced display, 01 display, 02 hide, 03 colors (4 × 4-bit index into the palette), 04 opacity
/// (4 × 4 bits), 05 area (x1, x2, y1, y2 at 12 bits each), 06 position of the fields, 07 color change (CHG_COLCON), FF end.
///
/// 07 (color change, e.g. karaoke or a highlighted line): 2 bytes length (including itself), then line groups
/// of 4 bytes (4 bits unused, 12 bits first line, 4 bits number of column changes, 12 bits last line), per group the
/// column changes of 6 bytes (2 bytes first column, 2 bytes colors, 2 bytes opacity like 03/04); end 0F FF FF FF. A
/// column change applies until the next one or until the end of the line; outside the groups 03/04 apply. Lines and
/// columns are screen coordinates as with 05.
///
/// The result is the same display sets as with PGS: one on display, another one for each later control sequence
/// that changes colors, opacity or color change (karaoke runs across several sequences this way), an empty one on hide. Display,
/// cache and scaling (canvas = picture size of the DVD, anamorphic like the video) are thus shared.
public enum VobSub {
    public struct Setup: Sendable, Equatable {
        public var width = 720
        public var height = 576
        /// 16 colors as RGB
        public var palette: [UInt32] = (0..<16).map { UInt32($0 * 0x111111 & 0xFFFFFF) }
    }

    public enum Problem: Error, CustomStringConvertible, Sendable {
        case short, controlSequence
        public var description: String {
            switch self {
            case .short: "VobSub: packet too short"
            case .controlSequence: "VobSub: control sequence outside the packet"
            }
        }
    }

    /// CodecPrivate in .idx format: "size: 720x576", "palette: rrggbb, …"
    public static func setup(_ codecPrivate: Data?) -> Setup {
        var s = Setup()
        guard let cp = codecPrivate, let text = String(data: cp, encoding: .utf8) else { return s }
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            switch parts[0].lowercased() {
            case "size":
                let wh = parts[1].split(separator: "x").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                if wh.count == 2, wh[0] > 0, wh[1] > 0 { s.width = wh[0]; s.height = wh[1] }
            case "palette":
                let colours = parts[1].split(separator: ",").compactMap { UInt32($0.trimmingCharacters(in: .whitespaces), radix: 16) }
                if colours.count == 16 { s.palette = colours }
            default: break
            }
        }
        return s
    }

    /// Colors and opacity for a part of the image (4 values each for the pixel values 0-3)
    struct Coloring: Equatable, Sendable {
        var colours: [Int]
        var alphas: [Int]
    }

    /// A line group from command 07
    struct ColorChange: Equatable, Sendable {
        var y1: Int, y2: Int
        /// from column x (ascending)
        var columns: [(x: Int, coloring: Coloring)]

        static func == (a: Self, b: Self) -> Bool {
            a.y1 == b.y1 && a.y2 == b.y2 && a.columns.map(\.x) == b.columns.map(\.x) && a.columns.map(\.coloring) == b.columns.map(\.coloring)
        }
    }

    /// Nibbles in the order emphasis 2, emphasis 1, pattern, background -> values for the pixels 3, 2, 1, 0
    static func nibbles(_ hi: UInt8, _ lo: UInt8) -> [Int] { [Int(lo & 0x0F), Int(lo >> 4), Int(hi & 0x0F), Int(hi >> 4)] }

    /// Command 07 from `start` (where the length is); nil if it does not fit into the packet
    static func colorChanges(_ b: [UInt8], fromPoint start: Int, end size: Int) -> (groups: [ColorChange], length: Int)? {
        guard start + 2 <= size else { return nil }
        let length = Int(b[start]) << 8 | Int(b[start + 1])
        guard length >= 2, start + length <= size else { return nil }
        let end = start + length
        var p = start + 2
        var groups: [ColorChange] = []
        while p + 4 <= end {
            let w = UInt32(b[p]) << 24 | UInt32(b[p + 1]) << 16 | UInt32(b[p + 2]) << 8 | UInt32(b[p + 3])
            p += 4
            if w == 0x0FFF_FFFF { break }
            let y1 = Int(w >> 16) & 0x0FFF, n = Int(w >> 12) & 0x0F, y2 = Int(w) & 0x0FFF
            var columns: [(x: Int, coloring: Coloring)] = []
            for _ in 0..<n where p + 6 <= end {
                columns.append(((Int(b[p]) << 8 | Int(b[p + 1])) & 0x0FFF,
                                Coloring(colours: nibbles(b[p + 2], b[p + 3]), alphas: nibbles(b[p + 4], b[p + 5]))))
                p += 6
            }
            groups.append(ColorChange(y1: y1, y2: y2, columns: columns.sorted { $0.x < $1.x }))
        }
        return (groups, length)
    }

    public static func decode(_ data: Data, time: Nanoseconds, setup: Setup) throws -> [PGSDisplaySet] {
        let b = [UInt8](data)
        guard b.count >= 4 else { throw Problem.short }
        let size = min(b.count, Int(b[0]) << 8 | Int(b[1]))
        var ctrl = Int(b[2]) << 8 | Int(b[3])
        guard ctrl + 4 <= size else { throw Problem.controlSequence }

        var coloring = Coloring(colours: [0, 1, 2, 3], alphas: [0, 15, 15, 15])
        var change: [ColorChange] = []
        var area: (x1: Int, x2: Int, y1: Int, y2: Int)?
        var fields: (top: Int, bottom: Int)?
        var start: Nanoseconds?, stop: Nanoseconds?
        var forced = false
        var seen = Set<Int>()
        /// States for drawing: on display and after every later change of the colors
        var states: [(time: Nanoseconds, coloring: Coloring, change: [ColorChange])] = []
        while ctrl + 4 <= size, seen.insert(ctrl).inserted {
            let delay = Nanoseconds(Int(b[ctrl]) << 8 | Int(b[ctrl + 1])) * 1024 * 1_000_000_000 / 90_000
            let next = Int(b[ctrl + 2]) << 8 | Int(b[ctrl + 3])
            var i = ctrl + 4
            var wasShown = false
            let before = (coloring, change)
            commands: while i < size {
                let cmd = b[i]
                i += 1
                switch cmd {
                case 0x00: forced = true; if start == nil { start = time + delay; wasShown = true }
                case 0x01: if start == nil { start = time + delay; wasShown = true }
                case 0x02: stop = time + delay
                case 0x03:
                    guard i + 2 <= size else { break commands }
                    coloring.colours = nibbles(b[i], b[i + 1])
                    i += 2
                case 0x04:
                    guard i + 2 <= size else { break commands }
                    coloring.alphas = nibbles(b[i], b[i + 1])
                    i += 2
                case 0x05:
                    guard i + 6 <= size else { break commands }
                    area = (Int(b[i]) << 4 | Int(b[i + 1]) >> 4, (Int(b[i + 1]) & 0x0F) << 8 | Int(b[i + 2]),
                            Int(b[i + 3]) << 4 | Int(b[i + 4]) >> 4, (Int(b[i + 4]) & 0x0F) << 8 | Int(b[i + 5]))
                    i += 6
                case 0x06:
                    guard i + 4 <= size else { break commands }
                    fields = (Int(b[i]) << 8 | Int(b[i + 1]), Int(b[i + 2]) << 8 | Int(b[i + 3]))
                    i += 4
                case 0x07:
                    guard let f = colorChanges(b, fromPoint: i, end: size) else { break commands }
                    change = f.groups
                    i += f.length
                default:
                    break commands   // 0xFF end of the sequence (or unknown)
                }
            }
            if wasShown {
                states.append((start!, coloring, change))
            } else if start != nil, stop == nil, (coloring, change) != before {
                states.append((time + delay, coloring, change))
            }
            if next == ctrl { break }
            ctrl = next
        }

        var sets: [PGSDisplaySet] = []
        if start != nil, let area, let fields, area.x2 >= area.x1, area.y2 >= area.y1,
           // A DVD has at most 720x576; without the limit a damaged area of 4096x4096 would be drawn for every change of the colors
           area.x2 < 1920, area.y2 < 1088 {
            let w = area.x2 - area.x1 + 1, h = area.y2 - area.y1 + 1
            var indices = [UInt8](repeating: 0, count: w * h)
            var bad = 0
            bad += decodeField(b, from: fields.top, end: size, width: w, rows: stride(from: 0, to: h, by: 2), into: &indices)
            bad += decodeField(b, from: fields.bottom, end: size, width: w, rows: stride(from: 1, to: h, by: 2), into: &indices)
            for z in states {
                let rgba = draw(indices, width: w, height: h, x0: area.x1, y0: area.y1, coloring: z.coloring, change: z.change,
                                   palette: setup.palette)
                let bitmap = PGSBitmap(objectID: 0, x: area.x1, y: area.y1, width: w, height: h, isForced: forced, rgba: Data(rgba),
                                       rleBadLines: bad, rleLines: h)
                sets.append(PGSDisplaySet(time: z.time, videoWidth: setup.width, videoHeight: setup.height, compositionNumber: 0,
                                          compositionState: forced ? 0x80 : 0, bitmaps: [bitmap]))
            }
        }
        if let stop, stop > (start ?? Nanoseconds.min) {
            sets.append(PGSDisplaySet(time: stop, videoWidth: setup.width, videoHeight: setup.height, compositionNumber: 0,
                                      compositionState: 0, bitmaps: []))
        }
        return sets
    }

    /// Pixel values -> RGBA (premultiplied), per line and column with the coloring from 07, otherwise 03/04
    static func draw(_ indices: [UInt8], width w: Int, height h: Int, x0: Int, y0: Int, coloring: Coloring,
                        change: [ColorChange], palette: [UInt32]) -> [UInt8] {
        func lut(_ f: Coloring) -> [[UInt8]] {
            (0..<4).map { k in
                let rgb = palette[f.colours[k] & 15], a = f.alphas[k] * 17
                return [UInt8(Int((rgb >> 16) & 0xFF) * a / 255), UInt8(Int((rgb >> 8) & 0xFF) * a / 255),
                        UInt8(Int(rgb & 0xFF) * a / 255), UInt8(a)]
            }
        }
        let reason = lut(coloring)
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        for row in 0..<h {
            let y = y0 + row
            // Column changes of this line as (from column in the image, LUT)
            var pieces: [(fromPoint: Int, lut: [[UInt8]])] = [(0, reason)]
            if let g = change.first(where: { $0.y1 <= y && y <= $0.y2 }) {
                for s in g.columns { pieces.append((max(0, s.x - x0), lut(s.coloring))) }
            }
            var k = 0
            for col in 0..<w {
                while k + 1 < pieces.count, pieces[k + 1].fromPoint <= col { k += 1 }
                let n = row * w + col
                let c = pieces[k].lut[Int(indices[n])]
                guard c[3] > 0 else { continue }
                rgba[n * 4] = c[0]; rgba[n * 4 + 1] = c[1]; rgba[n * 4 + 2] = c[2]; rgba[n * 4 + 3] = c[3]
            }
        }
        return rgba
    }

    /// RLE of a field: length/color codes of 1-4 nibbles, end of line on a byte boundary; run length 0 = rest of the line.
    /// Returns the number of lines that did not come out even.
    static func decodeField(_ b: [UInt8], from start: Int, end: Int, width: Int, rows: StrideTo<Int>,
                            into out: inout [UInt8]) -> Int {
        var nib = start * 2
        let nibEnd = end * 2
        func next() -> Int {
            guard nib < nibEnd else { return 0 }
            let v = nib & 1 == 0 ? b[nib >> 1] >> 4 : b[nib >> 1] & 0x0F
            nib += 1
            return Int(v)
        }
        var bad = 0
        for row in rows {
            var x = 0
            while x < width {
                guard nib < nibEnd else { return bad + 1 }
                var v = next()
                if v < 0x4 {
                    v = v << 4 | next()
                    if v < 0x10 {
                        v = v << 4 | next()
                        if v < 0x40 { v = v << 4 | next() }
                    }
                }
                let colour = UInt8(v & 3)
                var run = v >> 2
                if run == 0 { run = width - x }
                if x + run > width { bad += 1; run = width - x }
                if colour != 0 {
                    let base = row * width + x
                    for k in 0..<run { out[base + k] = colour }
                }
                x += run
            }
            if nib & 1 == 1 { nib += 1 }
        }
        return bad
    }
}

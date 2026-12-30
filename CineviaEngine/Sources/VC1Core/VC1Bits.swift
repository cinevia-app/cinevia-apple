/// Bit reader over a buffer that carries at least `VC1Bits.padding` readable zero bytes behind its end.
/// Reading past the end yields zero bits; callers check `isOverrun` once per block.
struct VC1Bits {
    /// More than the longest block can occupy (64 coefficients of at most 64 bits), so that checking per block is enough.
    static let padding = 1024

    let base: UnsafePointer<UInt8>
    let bitCount: Int
    var position = 0

    init(base: UnsafePointer<UInt8>, byteCount: Int) {
        self.base = base
        bitCount = byteCount * 8
    }

    var isOverrun: Bool { position > bitCount }

    /// The next 32 bits, left-aligned
    @inline(__always) var peek32: UInt32 {
        let word = UnsafeRawPointer(base + position >> 3).loadUnaligned(as: UInt64.self).bigEndian
        return UInt32(truncatingIfNeeded: (word << UInt64(position & 7)) >> 32)
    }

    @inline(__always) mutating func skip(_ count: Int) { position &+= count }

    /// 0...25 bits, most significant bit first
    @inline(__always) mutating func bits(_ count: Int) -> Int {
        let value = Int(UInt64(peek32) >> UInt64(32 &- count))
        position &+= count
        return value
    }

    @inline(__always) mutating func bit() -> Bool {
        let byte = base[position >> 3]
        let value = byte >> UInt8(7 &- (position & 7)) & 1
        position &+= 1
        return value != 0
    }

    /// Counts zero bits up to `limit`; the terminating one bit is consumed, too.
    @inline(__always) mutating func zeros(limit: Int) -> Int {
        var count = 0
        while count < limit, !bit() { count += 1 }
        return count
    }
}

/// Two-level lookup table of a variable length code. The memory lives as long as the process (see `VC1Codes.shared`).
struct VC1VLC: @unchecked Sendable {
    private let table: UnsafeMutablePointer<UInt32>
    private let firstBits: Int
    private let shift: UInt32

    /// `codes`: (codeword, length, symbol); symbols below 2^23.
    init(_ codes: [(code: UInt32, length: Int, symbol: UInt32)], firstBits wanted: Int) {
        let longest = codes.map(\.length).max() ?? 1
        let first = min(wanted, longest)
        var entries = [UInt32](repeating: 0, count: 1 << first)
        var groups: [Int: [(code: UInt32, length: Int, symbol: UInt32)]] = [:]
        for c in codes {
            if c.length <= first {
                let start = Int(c.code) << (first - c.length)
                for i in start..<(start + 1 << (first - c.length)) { entries[i] = c.symbol << 8 | UInt32(c.length) }
            } else {
                groups[Int(c.code >> UInt32(c.length - first)), default: []].append(c)
            }
        }
        for (prefix, group) in groups {
            let sub = group.map(\.length).max()! - first
            entries[prefix] = 1 << 31 | UInt32(entries.count) << 8 | UInt32(sub)
            var second = [UInt32](repeating: 0, count: 1 << sub)
            for c in group {
                let rest = c.length - first
                let start = (Int(c.code) & (1 << rest - 1)) << (sub - rest)
                for i in start..<(start + 1 << (sub - rest)) { second[i] = c.symbol << 8 | UInt32(c.length) }
            }
            entries += second
        }
        table = .allocate(capacity: entries.count)
        table.initialize(from: entries, count: entries.count)
        firstBits = first
        shift = UInt32(32 - first)
    }

    /// Codes in the form of `VC1Tables`: (codeword << 5) | length, the symbol is the index
    init(packed: [UInt32], firstBits: Int, symbol: (Int) -> UInt32 = { UInt32($0) }) {
        self.init(packed.enumerated().map { ($1 >> 5, Int($1 & 31), symbol($0)) }, firstBits: firstBits)
    }

    /// Codes written as binary strings
    init(_ codes: [(String, UInt32)], firstBits: Int = 9) {
        self.init(codes.map { (UInt32($0.0, radix: 2)!, $0.0.count, $0.1) }, firstBits: firstBits)
    }

    /// An invalid code (possible only in incomplete tables) consumes nothing and returns `UInt32.max >> 8`.
    @inline(__always) func decode(_ bits: inout VC1Bits) -> UInt32 {
        let window = bits.peek32
        var entry = table[Int(window >> shift)]
        if entry & 1 << 31 != 0 {
            let sub = entry & 0xFF
            entry = table[Int(entry >> 8 & 0x7F_FFFF) &+ Int((window << UInt32(truncatingIfNeeded: firstBits)) >> (32 &- sub))]
        }
        if entry == 0 { return UInt32.max >> 8 }
        bits.skip(Int(entry & 0xFF))
        return entry >> 8
    }
}

/// One of the eight AC coding sets (8.1.3.4). Symbol: bit 0 last, bits 1...8 level, bits 9...15 run; `escape` otherwise.
struct VC1ACSet: @unchecked Sendable {
    static let escape: UInt32 = 1 << 16

    let vlc: VC1VLC
    /// Largest level per run and largest run per level, index 64 * last + value (0...63)
    let deltaLevel: UnsafeMutablePointer<UInt8>
    let deltaRun: UnsafeMutablePointer<UInt8>

    init(codes: [UInt32], runLevel: [UInt16], startOfLast: Int) {
        deltaLevel = .allocate(capacity: 128)
        deltaRun = .allocate(capacity: 128)
        deltaLevel.initialize(repeating: 0, count: 128)
        deltaRun.initialize(repeating: 0, count: 128)
        for (i, pair) in runLevel.enumerated() {
            let last = i >= startOfLast ? 64 : 0, run = Int(pair >> 8), level = Int(pair & 0xFF)
            deltaLevel[last + run] = max(deltaLevel[last + run], UInt8(level))
            deltaRun[last + level] = max(deltaRun[last + level], UInt8(run))
        }
        vlc = VC1VLC(packed: codes, firstBits: 10) { i in
            i == runLevel.count ? VC1ACSet.escape
                : UInt32(runLevel[i] >> 8) << 9 | UInt32(runLevel[i] & 0xFF) << 1 | (i >= startOfLast ? 1 : 0)
        }
    }
}

/// Transform type of a block, numbered as TTFRM (Table 53)
enum VC1Transform {
    static let t8x8: UInt32 = 0, t8x4: UInt32 = 1, t4x8: UInt32 = 2, t4x4: UInt32 = 3
}

/// All variable length codes of the progressive pictures, built once.
final class VC1Codes: @unchecked Sendable {
    static let shared = VC1Codes()

    // Quadrants of a block: bit 0 top left, bit 1 top right, bit 2 bottom left, bit 3 bottom right
    static let top: UInt32 = 0b0011, bottom: UInt32 = 0b1100, left: UInt32 = 0b0101, right: UInt32 = 0b1010, all: UInt32 = 0b1111

    let intraCBPCY = VC1VLC(packed: VC1Tables.intraCBPCY, firstBits: 9)
    let interCBPCY = [VC1Tables.interCBPCY0, VC1Tables.interCBPCY1, VC1Tables.interCBPCY2, VC1Tables.interCBPCY3]
        .map { VC1VLC(packed: $0, firstBits: 9) }
    let motionVector = [VC1Tables.motionVector0, VC1Tables.motionVector1, VC1Tables.motionVector2, VC1Tables.motionVector3]
        .map { VC1VLC(packed: $0, firstBits: 9) }
    /// Index TRANSDCTAB
    let lumaDC = [VC1Tables.lowMotionLumaDC, VC1Tables.highMotionLumaDC].map { VC1VLC(packed: $0, firstBits: 9) }
    let chromaDC = [VC1Tables.lowMotionChromaDC, VC1Tables.highMotionChromaDC].map { VC1VLC(packed: $0, firstBits: 9) }

    private static let highMotion = (
        VC1ACSet(codes: VC1Tables.highMotionIntraCodes, runLevel: VC1Tables.highMotionIntraRunLevel, startOfLast: VC1Tables.highMotionIntraStartOfLast),
        VC1ACSet(codes: VC1Tables.highMotionInterCodes, runLevel: VC1Tables.highMotionInterRunLevel, startOfLast: VC1Tables.highMotionInterStartOfLast))
    private static let midRate = (
        VC1ACSet(codes: VC1Tables.midRateIntraCodes, runLevel: VC1Tables.midRateIntraRunLevel, startOfLast: VC1Tables.midRateIntraStartOfLast),
        VC1ACSet(codes: VC1Tables.midRateInterCodes, runLevel: VC1Tables.midRateInterRunLevel, startOfLast: VC1Tables.midRateInterStartOfLast))
    private static let highRate = (
        VC1ACSet(codes: VC1Tables.highRateIntraCodes, runLevel: VC1Tables.highRateIntraRunLevel, startOfLast: VC1Tables.highRateIntraStartOfLast),
        VC1ACSet(codes: VC1Tables.highRateInterCodes, runLevel: VC1Tables.highRateInterRunLevel, startOfLast: VC1Tables.highRateInterStartOfLast))
    private static let lowMotion = (
        VC1ACSet(codes: VC1Tables.lowMotionIntraCodes, runLevel: VC1Tables.lowMotionIntraRunLevel, startOfLast: VC1Tables.lowMotionIntraStartOfLast),
        VC1ACSet(codes: VC1Tables.lowMotionInterCodes, runLevel: VC1Tables.lowMotionInterRunLevel, startOfLast: VC1Tables.lowMotionInterStartOfLast))
    /// Tables 71 and 72, index: coding set index + (PQINDEX > 8 ? 3 : 0)
    let intraAC = [highRate.0, highMotion.0, midRate.0, lowMotion.0, highMotion.0, midRate.0]
    let interAC = [highRate.1, highMotion.1, midRate.1, lowMotion.1, highMotion.1, midRate.1]

    // The following three groups are indexed by the rate class: PQUANT < 5, PQUANT < 13, above.

    /// TTMB, Tables 54 to 56. Symbol: quadrants | type << 4 | 64 if the type applies to the whole macroblock
    let ttmb: [VC1VLC] = {
        let t84 = VC1Transform.t8x4 << 4, t48 = VC1Transform.t4x8 << 4, t44 = VC1Transform.t4x4 << 4, mb: UInt32 = 64
        let symbols = [all, t84 | bottom, t84 | top, t84 | all, t48 | right, t48 | left, t48 | all, t44 | all]
        let values = symbols + symbols.map { $0 | mb }
        return [
            ["11", "101110", "1011111", "00", "10110", "10101", "01", "100", "10100", "1011110001", "101111001",
             "101111011", "101111000000", "101111000001", "10111100001", "101111010"],
            ["110", "0110", "0011", "0111", "1111", "1110", "000", "010", "10", "0010100", "0010001", "001011",
             "001001", "00100001", "0010101", "00100000"],
            ["110", "000", "1110", "00101", "010", "011", "0011", "1111", "10", "0010000001", "00100001", "001001",
             "00100000001", "001000001", "0010001", "00100000000"],
        ].map { VC1VLC(Array(zip($0, values))) }
    }()

    /// TTBLK, Tables 62 to 64. Symbol: quadrants | type << 4
    let ttblk: [VC1VLC] = {
        let t84 = VC1Transform.t8x4 << 4, t48 = VC1Transform.t4x8 << 4, t44 = VC1Transform.t4x4 << 4
        return [
            VC1VLC([("00", t84 | all), ("01", t48 | all), ("11", all), ("101", t44 | all), ("10000", t84 | top),
                    ("10001", t84 | bottom), ("10010", t48 | right), ("10011", t48 | left)]),
            VC1VLC([("11", all), ("000", t48 | right), ("001", t48 | left), ("010", t44 | all), ("011", t84 | all),
                    ("101", t48 | all), ("1000", t84 | bottom), ("1001", t84 | top)]),
            VC1VLC([("01", all), ("000", t48 | all), ("001", t44 | all), ("100", t84 | bottom), ("110", t48 | right),
                    ("111", t48 | left), ("1010", t84 | all), ("1011", t84 | top)]),
        ]
    }()

    /// SUBBLKPAT of 4x4 blocks, Tables 65 to 67. The standard counts 8 * SB0 + 4 * SB1 + 2 * SB2 + SB3; the symbol is
    /// converted to quadrants.
    let subblockPattern: [VC1VLC] = [
        [("1", 15), ("0000", 11), ("0001", 13), ("0010", 7), ("00110", 12), ("00111", 3), ("01000", 10), ("01001", 5),
         ("01010", 8), ("01011", 4), ("01100", 2), ("01110", 1), ("01111", 14), ("011010", 6), ("011011", 9)],
        [("01", 15), ("000", 2), ("0011", 12), ("1000", 3), ("1001", 10), ("1010", 5), ("1101", 8), ("1110", 1),
         ("1111", 4), ("00100", 6), ("00101", 9), ("10110", 14), ("10111", 7), ("11000", 13), ("11001", 11)],
        [("010", 4), ("011", 8), ("101", 1), ("110", 2), ("0001", 12), ("0010", 3), ("0011", 10), ("1000", 5),
         ("1111", 15), ("00000", 6), ("00001", 9), ("10010", 14), ("10011", 13), ("11100", 7), ("11101", 11)],
    ].map { (codes: [(String, UInt32)]) in
        VC1VLC(codes.map { ($0.0, $0.1 >> 3 & 1 | $0.1 >> 1 & 2 | $0.1 << 1 & 4 | $0.1 << 3 & 8) })
    }

    /// Tiles of six macroblocks, Table 81
    let tile: VC1VLC = {
        let sparse: [(UInt32, UInt32, Int)] = [
            (0, 1, 1), (1, 2, 4), (2, 3, 4), (3, 0, 8), (4, 4, 4), (5, 1, 8), (6, 2, 8), (8, 5, 4), (9, 3, 8), (10, 4, 8),
            (12, 5, 8), (16, 6, 4), (17, 6, 8), (18, 7, 8), (20, 8, 8), (24, 9, 8), (32, 7, 4), (33, 10, 8), (34, 11, 8),
            (36, 12, 8), (40, 13, 8), (48, 14, 8),
        ]
        var codes: [(code: UInt32, length: Int, symbol: UInt32)] = []
        for (k, code, length) in sparse {
            codes.append((code, length, k))
            codes.append((3 << UInt32(length) | code, 5 + length, k ^ 63))
        }
        for k in UInt32(0)..<64 where k.nonzeroBitCount == 3 { codes.append((2 << 5 | k & 31, 10, k)) }
        return VC1VLC(codes, firstBits: 9)
    }()

    // Scans as positions in the coefficient block, which is stored by columns (column * 8 + row), see `VC1Coefficients`.
    let intraScans: [UnsafeMutablePointer<UInt8>]
    let scan8x8: UnsafeMutablePointer<UInt8>
    /// Top, bottom
    let scan8x4: [UnsafeMutablePointer<UInt8>]
    /// Left, right
    let scan4x8: [UnsafeMutablePointer<UInt8>]
    /// The four quadrants, 16 positions each
    let scan4x4: [UnsafeMutablePointer<UInt8>]
    let dqScale: UnsafeMutablePointer<Int32>

    private init() {
        func scan(_ table: [UInt8], width: Int, x: Int = 0, y: Int = 0) -> UnsafeMutablePointer<UInt8> {
            let p = UnsafeMutablePointer<UInt8>.allocate(capacity: table.count)
            for (i, v) in table.enumerated() { p[i] = UInt8((Int(v) % width + x) * 8 + Int(v) / width + y) }
            return p
        }
        intraScans = [VC1Tables.intraNormalScan, VC1Tables.intraHorizontalScan, VC1Tables.intraVerticalScan].map { scan($0, width: 8) }
        scan8x8 = scan(VC1Tables.interScan8x8, width: 8)
        scan8x4 = [0, 4].map { scan(VC1Tables.interScan8x4, width: 8, y: $0) }
        scan4x8 = [0, 4].map { scan(VC1Tables.interScan4x8, width: 4, x: $0) }
        scan4x4 = [(0, 0), (4, 0), (0, 4), (4, 4)].map { scan(VC1Tables.interScan4x4, width: 4, x: $0.0, y: $0.1) }
        dqScale = .allocate(capacity: 64)
        dqScale.initialize(from: VC1Tables.dqScale, count: 64)
    }
}

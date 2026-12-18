/// Reads bits from the front (MSB first), including Exp-Golomb (H.264/HEVC). Past the end it returns zeros
/// and sets `overrun` instead of crashing.
struct BitReader {
    let bytes: [UInt8]
    private(set) var pos = 0
    private(set) var overrun = false

    init(_ b: [UInt8]) { bytes = b }

    var bitsLeft: Int { max(bytes.count * 8 - pos, 0) }

    mutating func bits(_ n: Int) -> Int {
        precondition(n <= 63)
        var v = 0
        for _ in 0..<n {
            let byte = pos >> 3
            var bit = 0
            if byte < bytes.count { bit = Int(bytes[byte] >> (7 - UInt8(pos & 7))) & 1 } else { overrun = true }
            v = v << 1 | bit
            pos += 1
        }
        return v
    }

    mutating func skip(_ n: Int) {
        pos += n
        if pos > bytes.count * 8 { overrun = true }
    }

    /// ue(v)
    mutating func ue() -> Int {
        var zeros = 0
        while bits(1) == 0 {
            zeros += 1
            if zeros > 31 || overrun { overrun = true; return 0 }
        }
        return zeros == 0 ? 0 : (1 << zeros) - 1 + bits(zeros)
    }

    /// se(v)
    mutating func se() -> Int {
        let k = ue()
        return k & 1 == 1 ? (k + 1) / 2 : -(k / 2)
    }
}

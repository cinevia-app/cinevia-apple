import Foundation

/// Hard telecine (NTSC): a 23.976 film whose 3:2 pulldown is already encoded into the 29.97 interlaced frames. The
/// film frames A B C D become the fields At Ab | Bt Bb Bt | Cb Ct | Db Dt Db, as video frames (top, bottom):
/// AA, BB, BC, CD, DD. Two of five frames are "combs" made of two film frames, one is a duplicate.
///
/// Reversal (inverse telecine) in two steps, like fieldmatch + decimate:
/// 1. **Field matching:** for the top field of every frame pick the bottom field that produces the least combing:
///    its own, that of the previous or that of the next frame. BC becomes BB (previous), CD becomes CC.
/// 2. **Dropping:** per five matched frames one is (almost) equal to its predecessor; it is dropped, the remaining
///    four run on the 24p grid (1001/24000 s).
///
/// Locking in only happens after two cycles with a clear duplicate frame, unlocking after three without. Real
/// interlaced video (every field its own point in time) has no duplicate frame and stays unchanged at 29.97.
public enum Telecine {
    /// An image plane (luma, 8 bit) with row stride
    public struct Plane {
        public let base: UnsafePointer<UInt8>
        public let rowStride: Int
        public let width: Int
        public let height: Int

        public init(base: UnsafePointer<UInt8>, rowStride: Int, width: Int, height: Int) {
            self.base = base; self.rowStride = rowStride; self.width = width; self.height = height
        }

        @inline(__always) func line(_ y: Int) -> UnsafePointer<UInt8> { base + y * rowStride }
    }

    /// Which bottom field belongs to the top field
    public enum Choice: String, Sendable, Codable {
        case own, priorFrame, next
    }

    /// Column step of the sample (every fourth column is enough for the decision)
    static let columnStep = 4

    /// Comb measure of a frame assembled from two fields (even lines from `up`, odd ones from `down`):
    /// number of samples at which a pixel differs from both vertical neighbors (from the other field) in the same
    /// direction by more than `threshold`, but not from the neighbors in its own field (two lines away). That way
    /// motion between the fields counts, fine horizontal lines in the picture hardly do.
    public static func comb(up: Plane, down: Plane, threshold: Int = 14) -> Int {
        let h = min(up.height, down.height), w = min(up.width, down.width)
        guard h >= 5 else { return 0 }
        let t2 = threshold * threshold
        var n = 0
        for y in 2..<(h - 2) {
            let own = y & 1 == 0 ? up : down, foreign = y & 1 == 0 ? down : up
            let m = own.line(y), a = foreign.line(y - 1), c = foreign.line(y + 1)
            let a2 = own.line(y - 2), c2 = own.line(y + 2)
            var x = 0
            while x < w {
                let b = Int(m[x])
                let d1 = b - Int(a[x]), d2 = b - Int(c[x])
                if d1 * d2 > t2 {
                    // Smooth within its own field? Then it is combing, not an image edge
                    let e1 = b - Int(a2[x]), e2 = b - Int(c2[x])
                    if abs(e1) + abs(e2) < abs(d1) + abs(d2) { n += 1 }
                }
                x += columnStep
            }
        }
        return n
    }

    /// Difference of two assembled frames (sum of absolute values, sampling every fourth column, every line)
    public static func difference(_ a: (up: Plane, down: Plane), _ b: (up: Plane, down: Plane)) -> Int {
        let h = min(a.up.height, b.up.height), w = min(a.up.width, b.up.width)
        var s = 0
        for y in 0..<h {
            let p = (y & 1 == 0 ? a.up : a.down).line(y), q = (y & 1 == 0 ? b.up : b.down).line(y)
            var x = 0
            while x < w {
                s += abs(Int(p[x]) - Int(q[x]))
                x += columnStep
            }
        }
        return s
    }

    /// Field choice from the three comb measures. The own field stays as long as it does not comb clearly; another
    /// one only if it yields less than half of the own.
    public static func choose(own: Int, priorFrame: Int?, next: Int?, minimum: Int) -> Choice {
        guard own > minimum else { return .own }
        var best = (Choice.own, own)
        if let v = priorFrame, v * 2 < own, v < best.1 { best = (.priorFrame, v) }
        if let n = next, n * 2 < own, n < best.1 { best = (.next, n) }
        return best.0
    }

    /// Detection state across the cycles
    public struct Detection: Sendable {
        public private(set) var isLockedIn = false
        public private(set) var cycles = 0
        public private(set) var telecineCycles = 0
        private var consecutiveYes = 0, consecutiveNo = 0

        public init() {}

        /// A cycle of five matched frames: `differences[i]` = difference to its predecessor.
        /// `combs`: how many frames were clearly combed without matching (hard telecine: two of five).
        /// Result: which frame is dropped (nil = keep all five, times as in the source).
        public mutating func cycle(differences: [Int], combs: Int, fileMotion: Int) -> Int? {
            guard differences.count == 5 else { return nil }
            cycles += 1
            let sorted = differences.enumerated().sorted { $0.element < $1.element }
            let small = sorted[0], second = sorted[1].element
            // Without motion (still image, black) the cycle says nothing: the state stays
            guard second > fileMotion else { return isLockedIn ? small.offset : nil }
            // Duplicate frame: the smallest far below the second smallest
            let yes = small.element * 4 < second && combs >= 1 && combs <= 3
            if yes { telecineCycles += 1; consecutiveYes += 1; consecutiveNo = 0 } else { consecutiveNo += 1; consecutiveYes = 0 }
            if !isLockedIn, consecutiveYes >= 2 { isLockedIn = true }
            if isLockedIn, consecutiveNo >= 3 { isLockedIn = false }
            return isLockedIn ? small.offset : nil
        }

        public mutating func reset() {
            isLockedIn = false; consecutiveYes = 0; consecutiveNo = 0
        }
    }
}

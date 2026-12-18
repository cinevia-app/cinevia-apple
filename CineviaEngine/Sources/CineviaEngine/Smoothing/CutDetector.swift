import FrameFeatures
import CoreVideo
import Foundation

// Cut detection for motion smoothing (Owner's finding, Blade Runner 2049 with highQuality: at cuts, blended frames of
// the last frame of the old shot and the first of the new one). The frame processor computes interpolated frames for
// every frame pair, even when the two have nothing to do with each other. So before every pair the converter compares
// two small signatures of the source frames; at a cut it computes nothing but shows the old frame up to the cut
// (timestamps stay on the grid, docs/spike-7-smoothing.md, cuts).

/// Small signature of a decoded frame: mean brightness per block (32 x 18) and a brightness histogram (32 bins).
/// Only the luma plane is read, 16 pixels per block (around 9000 reads per frame).
public struct FrameSignature: Sendable, Equatable {
    public static let columns = 32, lines = 18, slots = 32
    /// Brightness per block, 0...1, row by row
    public var blocks: [Float]
    /// Share of pixels per bin, sum 1
    public var histogram: [Float]
    /// Mean brightness 0...1
    public var medium: Float

    public init(blocks: [Float], histogram: [Float]) {
        self.blocks = blocks
        self.histogram = histogram
        medium = blocks.isEmpty ? 0 : blocks.reduce(0, +) / Float(blocks.count)
    }

    /// From brightness values 0...1 (tests, synthetic sequences): `value(x, y)` for x in 0..<width, y in 0..<height
    public static func off(width: Int, height: Int, value: (Int, Int) -> Float) -> FrameSignature {
        sample(width: width, height: height, value: value)
    }

    /// From a decoded frame: luma (plane 0) for biplanar/planar YUV with 8 or 16 bits per value, otherwise BGRA
    /// (8 bit) or RGhA (half float, highQuality), there as a weighted sum. nil for other formats (then no cut
    /// detection for this frame). The sampling is computed by the `FrameFeatures` module (built with -O even in Debug).
    public static func off(_ pb: CVPixelBuffer) -> FrameSignature? {
        guard CVPixelBufferLockBaseAddress(pb, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let b: Int, h: Int, line: Int, kind: FrameFeatures.ValueKind
        let base: UnsafeMutableRawPointer?
        if CVPixelBufferIsPlanar(pb), CVPixelBufferGetPlaneCount(pb) >= 1 {
            b = CVPixelBufferGetWidthOfPlane(pb, 0); h = CVPixelBufferGetHeightOfPlane(pb, 0)
            line = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
            base = CVPixelBufferGetBaseAddressOfPlane(pb, 0)
            // Bytes per value from the row length: 10-bit formats (x420, xf20, p010 ...) store every value in 16 bits
            kind = line >= b * 2 ? .sixteen : .eight
        } else {
            switch CVPixelBufferGetPixelFormatType(pb) {
            case kCVPixelFormatType_32BGRA: kind = .bgra
            // highQuality decodes to RGhA (finding 20c9adf: without_signature 131, all frames; cut detection had no effect
            // in this mode)
            case kCVPixelFormatType_64RGBAHalf: kind = .rgbaHalf
            default: return nil
            }
            b = CVPixelBufferGetWidth(pb); h = CVPixelBufferGetHeight(pb); line = CVPixelBufferGetBytesPerRow(pb)
            base = CVPixelBufferGetBaseAddress(pb)
        }
        guard b >= columns, h >= lines, let base else { return nil }
        var blocks = [Float](repeating: 0, count: columns * lines)
        var hist = [Float](repeating: 0, count: slots)
        blocks.withUnsafeMutableBufferPointer { bl in
            hist.withUnsafeMutableBufferPointer { hi in
                FrameFeatures.luma(base: base, lineGap: line, width: b, height: h, kind: kind,
                                  columns: columns, lines: lines, per: 4, slots: slots,
                                  blocks: bl.baseAddress!, histogram: hi.baseAddress!)
            }
        }
        return FrameSignature(blocks: blocks, histogram: hist)
    }

    private static func sample(width: Int, height: Int, value: (Int, Int) -> Float) -> FrameSignature {
        var blocks = [Float](repeating: 0, count: columns * lines)
        var hist = [Float](repeating: 0, count: slots)
        let per = 4  // 4 x 4 pixels per block
        var n: Float = 0
        for by in 0..<lines {
            for bx in 0..<columns {
                var sum: Float = 0
                for sy in 0..<per {
                    let y = min(height - 1, (by * per + sy) * height / (lines * per) + height / (lines * per * 2))
                    for sx in 0..<per {
                        let x = min(width - 1, (bx * per + sx) * width / (columns * per) + width / (columns * per * 2))
                        let v = min(1, max(0, value(x, y)))
                        sum += v
                        hist[min(slots - 1, Int(v * Float(slots)))] += 1
                        n += 1
                    }
                }
                blocks[by * columns + bx] = sum / Float(per * per)
            }
        }
        return FrameSignature(blocks: blocks, histogram: hist.map { $0 / max(n, 1) })
    }
}

/// Difference of two signatures
public struct FrameComparison: Sendable, Equatable {
    /// Histogram distance 0...1 (half L1 sum): 0 same distribution, 1 nothing in common
    public var histogram: Float
    /// Mean absolute block difference 0...1 (motion and cut)
    public var blocks: Float
    /// Jump in mean brightness 0...1 (flash, light on, hard fade to black)
    public var brightness: Float
    /// Combined value 0...1: the larger of histogram distance and three times the block difference
    public var value: Float { max(histogram, min(1, blocks * 3)) }

    public init(_ a: FrameSignature, _ b: FrameSignature) {
        (histogram, blocks) = FrameFeatures.distances(blocksA: a.blocks, blocksB: b.blocks,
                                                        histogramA: a.histogram, histogramB: b.histogram)
        brightness = abs(a.medium - b.medium)
    }
}

/// Decides per frame pair (in presentation order): interpolate or repeat the old frame. The value of a pair is
/// measured against the median of the last eight pairs (fast motion raises the median, a cut is an outlier), plus a
/// fixed lower bound. Hysteresis: `high` leads into the cut state, `low` is enough to stay in it (flashes, strobe,
/// hard frame sequences), for at most `maxOverrun` pairs; below that interpolation resumes.
/// A cut starts a new baseline: the pairs after it count against the new shot (Mad Max at 4511 s: with the old
/// baseline a fast zoom after the cut froze the frame for 20 pairs).
public struct CutDetector: Sendable {
    public enum Verdict: String, Sendable {
        /// Compute interpolated frames
        case interpolate
        /// Cut detected: old frame up to the cut
        case cut
        /// hard brightness jump (flash, light): like a cut
        case brightnessJump
        /// still in the cut state (hysteresis): repeat
        case tail

        public var retry: Bool { self != .interpolate }
    }

    public struct Thresholds: Sendable {
        /// Value from which a pair is a cut (with `factorHigh` above the median). Blade Runner 2049 in the fog: cuts
        /// at 0.19 and 0.25 with a median of 0.006 (99 % of pairs below 0.02), Mad Max one at 0.15; 0.30 missed them.
        public var high: Float = 0.12
        public var factorHigh: Float = 4
        /// Value from which a pair stays in the cut state (with `factorLow` above the median)
        public var low: Float = 0.10
        public var factorLow: Float = 2.5
        /// Histogram distance from which it is always a cut (the frames have hardly any brightness levels in common)
        public var histogramConfident: Float = 0.55
        /// Brightness jump from which the frame is repeated (with `factorLow` above the median)
        public var brightness: Float = 0.12
        /// Lower bound of the median (calm shots have values near 0)
        public var medianMin: Float = 0.02
        /// The overrun may last at most this many pairs (a flash is one to three frames)
        public var maxOverrun = 3
        /// The baseline needs this many values before a value relative to it can be a cut (otherwise right after a cut
        /// any fast motion counts as a new cut, measured against the lower bound)
        public var minBasis = 2
        public init() {}
    }

    public var thresholds = Thresholds()
    public private(set) var inCut = false
    private var history: [Float] = []
    private var overrunStreak = 0
    public private(set) var lastComparison: FrameComparison?

    public init(thresholds: Thresholds = Thresholds()) { self.thresholds = thresholds }

    /// Median of the last values without a cut (at least `medianMin`)
    public var median: Float {
        guard !history.isEmpty else { return thresholds.medianMin }
        let s = history.sorted()
        return max(thresholds.medianMin, s[s.count / 2])
    }

    /// After seeking: start over without history
    public mutating func reset() {
        inCut = false
        history = []
        overrunStreak = 0
        lastComparison = nil
    }

    /// Verdict for the pair (a, b). Without signatures (format not readable): interpolate as before.
    public mutating func assess(_ a: FrameSignature?, _ b: FrameSignature?) -> Verdict {
        guard let a, let b else { return .interpolate }
        let v = FrameComparison(a, b)
        lastComparison = v
        let w = v.value, m = median
        let verdict: Verdict
        let relative = history.count >= thresholds.minBasis && w >= thresholds.high && w >= thresholds.factorHigh * m
        if v.histogram >= thresholds.histogramConfident || relative {
            verdict = .cut
        } else if v.brightness >= thresholds.brightness && w >= thresholds.factorLow * m {
            verdict = .brightnessJump
        } else if inCut, overrunStreak < thresholds.maxOverrun, w >= thresholds.low, w >= thresholds.factorLow * m {
            verdict = .tail
        } else {
            verdict = .interpolate
        }
        switch verdict {
        case .cut, .brightnessJump:
            // new shot: new baseline, the value of the cut itself does not count
            history = []
            overrunStreak = 0
        case .tail, .interpolate:
            if verdict == .tail { overrunStreak += 1 }
            history.append(w)
            if history.count > 8 { history.removeFirst(history.count - 8) }
        }
        inCut = verdict.retry
        return verdict
    }
}

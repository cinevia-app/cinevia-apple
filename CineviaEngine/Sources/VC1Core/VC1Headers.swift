public enum VC1Error: Error, Equatable {
    /// Simple and main profile, or a color format other than 4:2:0
    case unsupportedProfile
    /// Field and frame interlace coding
    case interlacedPicture
    case missingSequenceHeader
    case damagedHeader
}

/// Sequence header of the advanced profile (6.1)
public struct VC1SequenceHeader: Equatable, Sendable {
    public var level = 0
    public var maxWidth = 0, maxHeight = 0
    /// Picture headers carry repeat flags (2:3 pulldown). The decoder returns every coded picture once.
    public var pulldown = false
    /// The sequence may contain interlace coded pictures; progressive ones are decoded all the same.
    public var interlace = false
    public var progressiveSegmentedFrame = false
    public var sampleAspect: (Int, Int) = (1, 1)
    /// Codes as in ITU-T H.273 (Tables 10 to 12 of the standard use the same numbers); nil if not present
    public var color: (primaries: Int, transfer: Int, matrix: Int)?
    var postProcessing = false, frameCounter = false, interpolationFlag = false
    var hrdBuckets = 0

    public static func == (a: Self, b: Self) -> Bool {
        a.level == b.level && a.maxWidth == b.maxWidth && a.maxHeight == b.maxHeight && a.pulldown == b.pulldown
            && a.interlace == b.interlace && a.progressiveSegmentedFrame == b.progressiveSegmentedFrame
            && a.sampleAspect == b.sampleAspect && a.color?.primaries == b.color?.primaries
            && a.color?.transfer == b.color?.transfer && a.color?.matrix == b.color?.matrix
            && a.postProcessing == b.postProcessing && a.frameCounter == b.frameCounter
            && a.interpolationFlag == b.interpolationFlag && a.hrdBuckets == b.hrdBuckets
    }

    init(_ b: inout VC1Bits) throws(VC1Error) {
        guard b.bits(2) == 3 else { throw .unsupportedProfile }
        level = b.bits(3)
        guard b.bits(2) == 1 else { throw .unsupportedProfile }
        b.skip(3 + 5) // FRMRTQ_POSTPROC, BITRTQ_POSTPROC
        postProcessing = b.bit()
        maxWidth = b.bits(12) * 2 + 2
        maxHeight = b.bits(12) * 2 + 2
        pulldown = b.bit()
        interlace = b.bit()
        frameCounter = b.bit()
        interpolationFlag = b.bit()
        b.skip(1)
        progressiveSegmentedFrame = b.bit()
        if b.bit() { // DISPLAY_EXT
            b.skip(14 + 14)
            if b.bit() {
                let ratio = b.bits(4)
                if ratio == 15 {
                    let w = b.bits(8) + 1, h = b.bits(8) + 1
                    sampleAspect = (w, h)
                } else {
                    let table = [(1, 1), (1, 1), (12, 11), (10, 11), (16, 11), (40, 33), (24, 11), (20, 11), (32, 11),
                                 (80, 33), (18, 11), (15, 11), (64, 33), (160, 99), (1, 1)]
                    sampleAspect = table[ratio]
                }
            }
            if b.bit() { b.skip(b.bit() ? 16 : 8 + 4) }
            if b.bit() {
                let p = b.bits(8), t = b.bits(8), m = b.bits(8)
                color = (p, t, m)
            }
        }
        if b.bit() { // HRD_PARAM_FLAG
            hrdBuckets = b.bits(5)
            b.skip(4 + 4 + hrdBuckets * 32)
        }
        if b.isOverrun { throw .damagedHeader }
    }
}

/// Entry-point header (6.2)
struct VC1EntryPoint {
    var brokenLink = false, closedEntry = false
    var panScan = false, loopFilter = false, fastChromaMotion = false, extendedMotion = false
    var variableTransform = false, overlap = false
    var dquant = 0, quantizer = 0
    var width = 0, height = 0
    /// RANGE_MAPY and RANGE_MAPUV; nil: no range mapping
    var rangeMapY: Int?, rangeMapUV: Int?

    init(_ b: inout VC1Bits, sequence: VC1SequenceHeader) throws(VC1Error) {
        brokenLink = b.bit()
        closedEntry = b.bit()
        panScan = b.bit()
        b.skip(1) // REFDIST_FLAG, interlace only
        loopFilter = b.bit()
        fastChromaMotion = b.bit()
        extendedMotion = b.bit()
        dquant = b.bits(2)
        variableTransform = b.bit()
        overlap = b.bit()
        quantizer = b.bits(2)
        b.skip(8 * sequence.hrdBuckets)
        width = sequence.maxWidth
        height = sequence.maxHeight
        if b.bit() {
            width = b.bits(12) * 2 + 2
            height = b.bits(12) * 2 + 2
        }
        if extendedMotion { b.skip(1) } // EXTENDED_DMV, interlace only
        if b.bit() { rangeMapY = b.bits(3) }
        if b.bit() { rangeMapUV = b.bits(3) }
        if b.isOverrun || dquant == 3 || width > sequence.maxWidth || height > sequence.maxHeight { throw .damagedHeader }
    }
}

enum VC1PictureType { case i, p, b, bi, skipped }

/// A flag per macroblock that is coded either in the picture header or in the macroblock layer ("raw", 8.7)
struct VC1Bitplane {
    var isRaw = false
    var bits: [UInt8]

    init(count: Int) { bits = [UInt8](repeating: 0, count: count) }

    mutating func parse(_ b: inout VC1Bits, width w: Int, height h: Int) {
        let invert = b.bit()
        isRaw = false
        // IMODE: 10 norm-2, 11 norm-6, 010 row skip, 011 column skip, 001 diff-2, 0001 diff-6, 0000 raw
        var norm2 = false, norm6 = false, diff = false
        if b.bit() {
            if b.bit() { norm6 = true } else { norm2 = true }
        } else if b.bit() {
            let byColumn = b.bit()
            bits.withUnsafeMutableBufferPointer { p in
                if byColumn { Self.columnSkip(&b, p, 0..<w, w, h) } else { Self.rowSkip(&b, p, 0..<h, from: 0, w) }
            }
        } else if b.bit() {
            norm2 = true; diff = true
        } else if b.bit() {
            norm6 = true; diff = true
        } else {
            isRaw = true
            return
        }
        bits.withUnsafeMutableBufferPointer { p in
            if norm2 {
                var i = 0
                if w * h & 1 != 0 { p[0] = b.bit() ? 1 : 0; i = 1 }
                while i < w * h {
                    if !b.bit() { p[i] = 0; p[i + 1] = 0 } else if b.bit() { p[i] = 1; p[i + 1] = 1 } else {
                        let second: UInt8 = b.bit() ? 1 : 0
                        p[i] = 1 - second; p[i + 1] = second
                    }
                    i += 2
                }
            } else if norm6 {
                let tile = VC1Codes.shared.tile
                let vertical = h % 3 == 0 && w % 3 != 0
                let tw = vertical ? 2 : 3, th = vertical ? 3 : 2
                let x0 = w % tw, y0 = h % th
                for y in stride(from: y0, to: h, by: th) {
                    for x in stride(from: x0, to: w, by: tw) {
                        let k = tile.decode(&b)
                        for i in 0..<6 { p[(y + i / tw) * w + x + i % tw] = UInt8(k >> UInt32(i) & 1) }
                    }
                }
                Self.columnSkip(&b, p, 0..<x0, w, h)
                Self.rowSkip(&b, p, 0..<y0, from: x0, w)
            }
            if diff {
                let a: UInt8 = invert ? 1 : 0
                for y in 0..<h {
                    for x in 0..<w {
                        let i = y * w + x
                        let predictor: UInt8
                        if x == 0 { predictor = y == 0 ? a : p[i - w] }
                        else if y == 0 { predictor = p[i - 1] }
                        else { predictor = p[i - 1] != p[i - w] ? a : p[i - 1] }
                        p[i] ^= predictor
                    }
                }
            } else if invert {
                for i in 0..<w * h { p[i] ^= 1 }
            }
        }
    }

    private static func rowSkip(_ b: inout VC1Bits, _ p: UnsafeMutableBufferPointer<UInt8>, _ rows: Range<Int>, from x0: Int, _ w: Int) {
        for y in rows {
            let coded = b.bit()
            for x in x0..<w { p[y * w + x] = coded && b.bit() ? 1 : 0 }
        }
    }

    private static func columnSkip(_ b: inout VC1Bits, _ p: UnsafeMutableBufferPointer<UInt8>, _ columns: Range<Int>, _ w: Int, _ h: Int) {
        for x in columns {
            let coded = b.bit()
            for y in 0..<h { p[y * w + x] = coded && b.bit() ? 1 : 0 }
        }
    }
}

enum VC1MotionMode { case one, mixed, oneHalfPel, oneHalfPelBilinear }

/// Picture header of a progressive picture (7.1.1)
struct VC1PictureHeader {
    var type = VC1PictureType.i
    var round = 0
    /// PQINDEX <= 8 selects the high rate coding sets
    var highRate = false
    var pquant = 1
    var halfStep = false
    var uniform = true
    var motionMode = VC1MotionMode.one
    /// k_x, k_y of Table 75
    var motionBits = (x: 9, y: 8)
    /// LUMSCALE, LUMSHIFT; nil: no intensity compensation
    var intensity: (scale: Int, shift: Int)?
    var bFraction = (scale: 128, atLeastHalf: true)
    var motionTable = 0, cbpTable = 0
    /// Transform type of all blocks; nil: signaled per macroblock
    var frameTransform: UInt32?
    var acSet = 0, acSetIntraLuma = 0, dcTable = 0
    /// CONDOVER: 0 none, 2 all, 3 per macroblock
    var conditionalOverlap = 0

    enum QuantizerProfile { case constant, edges, bilevel, arbitrary }
    var quantizerProfile = QuantizerProfile.constant
    /// Picture edges quantized with `alternateQuant`: bit 0 left, 1 top, 2 right, 3 bottom
    var quantizerEdges = 0
    var alternateQuant = 0
    var quantizerVaries: Bool { quantizerProfile != .constant }

    var isIntra: Bool { type == .i || type == .bi }

    /// Bitplanes: `skip`, `fourMotion` (P), `direct` (B), `acPrediction` and `overlap` (I, BI)
    struct Planes {
        var skip: VC1Bitplane, second: VC1Bitplane
        init(count: Int) { skip = .init(count: count); second = .init(count: count) }
        var fourMotion: VC1Bitplane { get { second } _modify { yield &second } }
        var direct: VC1Bitplane { get { second } _modify { yield &second } }
        var acPrediction: VC1Bitplane { get { skip } _modify { yield &skip } }
        var overlap: VC1Bitplane { get { second } _modify { yield &second } }
    }

    init(_ b: inout VC1Bits, sequence s: VC1SequenceHeader, entry e: VC1EntryPoint, planes: inout Planes,
         mbWidth w: Int, mbHeight h: Int) throws(VC1Error) {
        if s.interlace, b.bit() { throw .interlacedPicture }
        switch b.zerosInverted(limit: 4) {
        case 0: type = .p
        case 1: type = .b
        case 2: type = .i
        case 3: type = .bi
        default: type = .skipped
        }
        if s.frameCounter, type != .skipped { b.skip(8) }
        let fields = s.interlace && !s.progressiveSegmentedFrame
        var windows = fields ? 2 : 1
        if s.pulldown {
            if fields {
                b.skip(1)
                windows += b.bit() ? 1 : 0
            } else {
                windows += b.bits(2)
            }
        }
        if e.panScan, b.bit() { b.skip(windows * (18 + 18 + 14 + 14)) }
        if type == .skipped {
            if b.isOverrun { throw .damagedHeader }
            return
        }
        round = b.bits(1)
        if s.interlace { b.skip(1) }
        if s.interpolationFlag { b.skip(1) }
        if type == .b {
            var code = b.bits(3)
            if code == 7 { code = 7 + b.bits(4) }
            let numerators = [1, 1, 2, 1, 3, 1, 2, 3, 4, 1, 5, 1, 2, 3, 4, 5, 6, 1, 3, 5, 7]
            let denominators = [2, 3, 3, 4, 4, 5, 5, 5, 5, 6, 6, 7, 7, 7, 7, 7, 7, 8, 8, 8, 8]
            guard code < numerators.count else { throw .damagedHeader }
            let inverse = [256, 128, 85, 64, 51, 43, 37, 32]
            bFraction = (numerators[code] * inverse[denominators[code] - 1], numerators[code] * 2 >= denominators[code])
        }
        let index = b.bits(5)
        guard index > 0 else { throw .damagedHeader }
        highRate = index <= 8
        if index <= 8 { halfStep = b.bit() }
        pquant = index
        switch e.quantizer {
        case 0:
            uniform = index <= 8
            if index > 28 { pquant = index * 2 - 31 } else if index > 8 { pquant = index - 3 }
        case 1: uniform = b.bit()
        case 2: uniform = false
        default: uniform = true
        }
        if s.postProcessing { b.skip(2) }

        if isIntra {
            planes.acPrediction.parse(&b, width: w, height: h)
            if e.overlap, pquant <= 8, b.bit() {
                conditionalOverlap = b.bit() ? 3 : 2
                if conditionalOverlap == 3 { planes.overlap.parse(&b, width: w, height: h) }
            }
        } else {
            if e.extendedMotion {
                motionBits = [(9, 8), (10, 9), (12, 10), (13, 11)][b.zerosInverted(limit: 3)]
            }
            if type == .p {
                var mode = b.zeros(limit: 4)
                if mode == 3 {
                    // 0001: the mode follows once more, with 000 as the last code
                    let second = b.zeros(limit: 3)
                    let scale = b.bits(6), shift = b.bits(6)
                    intensity = (scale, shift)
                    mode = second == 3 ? 4 : second
                }
                let modes: [VC1MotionMode] = pquant > 12
                    ? [.oneHalfPelBilinear, .one, .oneHalfPel, .one, .mixed] : [.one, .mixed, .oneHalfPel, .one, .oneHalfPelBilinear]
                motionMode = modes[mode]
                if motionMode == .mixed { planes.fourMotion.parse(&b, width: w, height: h) }
            } else {
                motionMode = b.bit() ? .one : .oneHalfPelBilinear
                planes.direct.parse(&b, width: w, height: h)
            }
            planes.skip.parse(&b, width: w, height: h)
            motionTable = b.bits(2)
            cbpTable = b.bits(2)
            parseQuantizer(&b, e)
        }
        if !isIntra {
            frameTransform = VC1Transform.t8x8
            if e.variableTransform { frameTransform = b.bit() ? UInt32(b.bits(2)) : nil }
        }
        let base = highRate ? 0 : 3
        acSet = base + b.bits(1)
        if acSet != base { acSet += b.bits(1) }
        acSetIntraLuma = acSet
        if isIntra {
            acSetIntraLuma = base + b.bits(1)
            if acSetIntraLuma != base { acSetIntraLuma += b.bits(1) }
        }
        dcTable = b.bits(1)
        if isIntra { parseQuantizer(&b, e) }
        if b.isOverrun || quantizerVaries && quantizerProfile != .arbitrary && !(1...31).contains(alternateQuant) {
            throw .damagedHeader
        }
    }

    /// VOPDQUANT (Table 24)
    private mutating func parseQuantizer(_ b: inout VC1Bits, _ e: VC1EntryPoint) {
        guard e.dquant != 0 else { return }
        if e.dquant == 1 {
            guard b.bit() else { return }
            switch b.bits(2) {
            case 0: quantizerProfile = .edges; quantizerEdges = 0b1111
            case 1: quantizerProfile = .edges; quantizerEdges = [0b0011, 0b0110, 0b1100, 0b1001][b.bits(2)]
            case 2: quantizerProfile = .edges; quantizerEdges = 1 << b.bits(2)
            default:
                quantizerProfile = b.bit() ? .bilevel : .arbitrary
                if quantizerProfile == .arbitrary { return }
            }
        } else {
            quantizerProfile = .edges
            quantizerEdges = 0b1111
        }
        let difference = b.bits(3)
        alternateQuant = difference == 7 ? b.bits(5) : pquant + difference + 1
    }
}

extension VC1Bits {
    /// Counts one bits up to `limit`; the terminating zero bit is consumed, too.
    @inline(__always) mutating func zerosInverted(limit: Int) -> Int {
        var count = 0
        while count < limit, bit() { count += 1 }
        return count
    }
}

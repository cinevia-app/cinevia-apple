typealias VC1Vector = SIMD2<Int16>

/// What the reconstruction needs to know about a macroblock
struct VC1Macroblock {
    /// Index of the first residual word in `VC1PictureData.residual`
    var residualStart: UInt32 = 0
    /// Quadrants with coefficients, 4 bits per block (`VC1Codes.top` ...)
    var quadrants: UInt32 = 0
    /// Transform types, 2 bits per block
    var transforms: UInt16 = 0
    /// Bit per block: intra coded, residual words present
    var intra: UInt8 = 0, coded: UInt8 = 0
    /// Prediction from the previous / next anchor
    var forward = false, backward = false
    var fourVectors = false
    /// Overlap smoothing with neighbors that have it, too
    var overlap = false
    /// P: luma vectors of the four blocks (all four are set, 0 for intra). B: [0] forward, [1] backward
    var vectors: (VC1Vector, VC1Vector, VC1Vector, VC1Vector) = (.zero, .zero, .zero, .zero)
    /// P: [0]. B: [0] forward, [1] backward
    var chromaVectors: (VC1Vector, VC1Vector) = (.zero, .zero)
}

/// Result of the entropy decoding of a picture; reused from picture to picture.
///
/// `residual` holds per coded block a head (count | columns << 16 | rows << 24, the latter two as masks of columns and
/// rows with coefficients) and `count` coefficients (position << 16 | dequantized value). Positions count by columns
/// (column * 8 + row), so that the block needs one transposition less in the inverse transform.
final class VC1PictureData: @unchecked Sendable {
    let mbWidth: Int, mbHeight: Int
    let macroblocks: UnsafeMutablePointer<VC1Macroblock>
    private(set) var residual: UnsafeMutablePointer<UInt32>
    private(set) var residualCapacity: Int
    var residualCount = 0
    /// First macroblock row of a slice: no prediction and no filtering across its top edge
    let sliceStart: UnsafeMutablePointer<Bool>

    init(mbWidth: Int, mbHeight: Int) {
        self.mbWidth = mbWidth
        self.mbHeight = mbHeight
        macroblocks = .allocate(capacity: mbWidth * mbHeight)
        macroblocks.initialize(repeating: VC1Macroblock(), count: mbWidth * mbHeight)
        residualCapacity = 1 << 18
        residual = .allocate(capacity: residualCapacity)
        sliceStart = .allocate(capacity: mbHeight)
        sliceStart.initialize(repeating: false, count: mbHeight)
    }

    deinit {
        macroblocks.deallocate()
        residual.deallocate()
        sliceStart.deallocate()
    }

    /// Most words a macroblock can add
    static let wordsPerMacroblock = 6 * 65

    @inline(__always) func reserveMacroblock() {
        if residualCount + Self.wordsPerMacroblock > residualCapacity { grow() }
    }

    private func grow() {
        let larger = UnsafeMutablePointer<UInt32>.allocate(capacity: residualCapacity * 2)
        larger.update(from: residual, count: residualCount)
        residual.deallocate()
        residual = larger
        residualCapacity *= 2
    }
}

/// Predictors and vectors that live only while pictures are parsed; one instance per decoder.
final class VC1ParserMemory {
    let mbWidth: Int
    /// Quantized intra coefficients for the prediction, 16 per block: [0...7] first row (with DC), [8...15] first column.
    /// Ring of two macroblock rows, six blocks per macroblock.
    let prediction: UnsafeMutablePointer<Int16>
    /// P: vector of every luma block, row by row (2 * mbWidth per row)
    let vectors: UnsafeMutablePointer<VC1Vector>
    /// B: vector of every macroblock
    let forward: UnsafeMutablePointer<VC1Vector>, backward: UnsafeMutablePointer<VC1Vector>
    let quantizers: UnsafeMutablePointer<UInt8>
    /// Coefficients of an intra block before the dequantization
    let block: UnsafeMutablePointer<Int16>
    var planes: VC1PictureHeader.Planes

    init(mbWidth w: Int, mbHeight h: Int) {
        mbWidth = w
        prediction = .allocate(capacity: w * 2 * 6 * 16)
        prediction.initialize(repeating: 0, count: w * 2 * 6 * 16)
        vectors = .allocate(capacity: w * h * 4)
        vectors.initialize(repeating: .zero, count: w * h * 4)
        forward = .allocate(capacity: w * h)
        forward.initialize(repeating: .zero, count: w * h)
        backward = .allocate(capacity: w * h)
        backward.initialize(repeating: .zero, count: w * h)
        quantizers = .allocate(capacity: w * h)
        quantizers.initialize(repeating: 1, count: w * h)
        block = .allocate(capacity: 64)
        block.initialize(repeating: 0, count: 64)
        planes = .init(count: w * h)
    }

    deinit {
        prediction.deallocate(); vectors.deallocate(); forward.deallocate(); backward.deallocate()
        quantizers.deallocate(); block.deallocate()
    }
}

/// Entropy decoding of the macroblock layer (7.1.3, 7.1.4, 8.1 to 8.4) of one slice or picture
struct VC1MacroblockParser {
    private var bits: VC1Bits
    private let header: VC1PictureHeader
    private let entry: VC1EntryPoint
    private let codes = VC1Codes.shared
    private let data: VC1PictureData
    private let macroblocks: UnsafeMutablePointer<VC1Macroblock>
    private let memory: VC1ParserMemory
    private let mbWidth: Int, mbHeight: Int
    /// Vectors of the anchor for direct mode: written by P pictures, read by B pictures
    private let anchorVectors: UnsafeMutablePointer<VC1Vector>
    private var residual: UnsafeMutablePointer<UInt32>

    private let lumaDC: VC1VLC, chromaDC: VC1VLC
    private let intraAC: VC1ACSet, chromaAC: VC1ACSet, interAC: VC1ACSet
    private let motionCode: VC1VLC, cbpCode: VC1VLC, ttmb: VC1VLC, ttblk: VC1VLC, subblock: VC1VLC
    private let skipRaw: Bool, secondRaw: Bool
    private let skipPlane: UnsafePointer<UInt8>, secondPlane: UnsafePointer<UInt8>

    // Position
    private var x = 0, y = 0, index = 0
    private var firstRow = 0

    // Quantizer of the macroblock
    private var quant = 1, doubleQuant: Int32 = 2, quantOffset: Int32 = 0

    // Escape mode 3
    private var levelBits = 0, runBits = 0
    private var failed = false

    /// `planes` must stay valid during `parse`.
    init(bits: VC1Bits, header: VC1PictureHeader, entry: VC1EntryPoint, data: VC1PictureData, memory: VC1ParserMemory,
         anchorVectors: UnsafeMutablePointer<VC1Vector>, skipPlane: UnsafePointer<UInt8>, secondPlane: UnsafePointer<UInt8>) {
        self.bits = bits
        self.header = header
        self.entry = entry
        self.data = data
        self.memory = memory
        self.anchorVectors = anchorVectors
        self.skipPlane = skipPlane
        self.secondPlane = secondPlane
        macroblocks = data.macroblocks
        residual = data.residual
        mbWidth = data.mbWidth
        mbHeight = data.mbHeight
        skipRaw = memory.planes.skip.isRaw
        secondRaw = memory.planes.second.isRaw
        lumaDC = codes.lumaDC[header.dcTable]
        chromaDC = codes.chromaDC[header.dcTable]
        intraAC = codes.intraAC[header.acSetIntraLuma]
        chromaAC = codes.interAC[header.acSet]
        interAC = codes.interAC[header.acSet]
        motionCode = codes.motionVector[header.motionTable]
        cbpCode = codes.interCBPCY[header.cbpTable]
        let rate = header.pquant < 5 ? 0 : header.pquant < 13 ? 1 : 2
        ttmb = codes.ttmb[rate]
        ttblk = codes.ttblk[rate]
        subblock = codes.subblockPattern[rate]
    }

    /// Parses the rows and returns the number of intact macroblocks from the start of `rows`.
    mutating func parse(rows: Range<Int>) -> Int {
        firstRow = rows.lowerBound
        for row in rows {
            y = row
            for column in 0..<mbWidth {
                x = column
                index = row * mbWidth + column
                data.reserveMacroblock()
                residual = data.residual
                var mb = VC1Macroblock()
                mb.residualStart = UInt32(truncatingIfNeeded: data.residualCount)
                switch header.type {
                case .p: parseP(&mb)
                case .b: parseB(&mb)
                default: parseI(&mb)
                }
                macroblocks[index] = mb
                if failed || bits.isOverrun { return index - rows.lowerBound * mbWidth }
            }
        }
        return rows.count * mbWidth
    }

    // MARK: Quantizer

    /// The half step (HALFQP) belongs to PQUANT and not to a quantizer from the VOPDQUANT elements, even if it has the
    /// same value (7.1.1.7, 8.1.3.8).
    @inline(__always) private mutating func setQuantizer(_ value: Int, isPicture: Bool) {
        quant = value
        doubleQuant = Int32(2 * value + (header.halfStep && isPicture ? 1 : 0))
        quantOffset = header.uniform ? 0 : Int32(value)
        memory.quantizers[index] = UInt8(truncatingIfNeeded: doubleQuant)
    }

    /// Reads MQDIFF and ABSMQ if present
    @inline(__always) private mutating func parseQuantizer() {
        switch header.quantizerProfile {
        case .constant: setQuantizer(header.pquant, isPicture: true)
        case .bilevel: setAlternate(bits.bit())
        case .arbitrary:
            let difference = bits.bits(3)
            let value = difference == 7 ? bits.bits(5) : header.pquant + difference
            if value < 1 || value > 31 { failed = true }
            setQuantizer(min(max(value, 1), 31), isPicture: false)
        case .edges:
            let edges = (x == 0 ? 1 : 0) | (y == 0 ? 2 : 0) | (x == mbWidth - 1 ? 4 : 0) | (y == mbHeight - 1 ? 8 : 0)
            setAlternate(edges & header.quantizerEdges != 0)
        }
    }

    @inline(__always) private mutating func setAlternate(_ alternate: Bool) {
        setQuantizer(alternate ? header.alternateQuant : header.pquant, isPicture: !alternate)
    }

    @inline(__always) private static func dcStep(_ quant: Int) -> Int { quant < 3 ? 2 * quant : quant < 5 ? 8 : quant / 2 + 6 }

    // MARK: Coefficients

    /// Run, level and last flag of a coefficient (Figure 41)
    @inline(__always) private mutating func coefficient(_ set: borrowing VC1ACSet) -> (run: Int, level: Int32, last: Bool) {
        let symbol = set.vlc.decode(&bits)
        if symbol < VC1ACSet.escape {
            let level = Int32(symbol >> 1 & 0xFF)
            return (Int(symbol >> 9), bits.bit() ? -level : level, symbol & 1 != 0)
        }
        return escaped(set)
    }

    @inline(never) private mutating func escaped(_ set: borrowing VC1ACSet) -> (run: Int, level: Int32, last: Bool) {
        let mode = bits.zeros(limit: 2)
        if mode < 2 {
            let symbol = set.vlc.decode(&bits)
            guard symbol < VC1ACSet.escape else { failed = true; return (64, 0, true) }
            let last = symbol & 1 != 0
            var run = Int(symbol >> 9), level = Int(symbol >> 1 & 0xFF)
            if mode == 0 { level += Int(set.deltaLevel[run + (last ? 64 : 0)]) } else { run += Int(set.deltaRun[level + (last ? 64 : 0)]) + 1 }
            return (run, Int32(bits.bit() ? -level : level), last)
        }
        let last = bits.bit()
        if levelBits == 0 {
            if header.pquant < 8 || header.quantizerVaries { // Table 59
                levelBits = bits.bits(3)
                if levelBits == 0 { levelBits = 8 + bits.bits(2) }
            } else { // Table 60
                levelBits = 2 + bits.zeros(limit: 6)
            }
            runBits = 3 + bits.bits(2)
        }
        let run = bits.bits(runBits)
        let negative = bits.bit()
        let level = Int32(bits.bits(levelBits))
        return (run, negative ? -level : level, last)
    }

    @inline(__always) private func dequantized(_ level: Int32) -> Int32 {
        level &* doubleQuant &+ (level > 0 ? quantOffset : level < 0 ? -quantOffset : 0)
    }

    /// Appends the coefficients of an inter transform block. `count`: size of the transform block
    @inline(__always) private mutating func interCoefficients(_ scan: UnsafeMutablePointer<UInt8>, count: Int, to n: inout Int, _ mask: inout UInt32) {
        var i = 0
        while true {
            let (run, level, last) = coefficient(interAC)
            i &+= run
            if i >= count { failed = true; return }
            let position = UInt32(scan[i])
            residual[n] = position << 16 | UInt32(UInt16(truncatingIfNeeded: dequantized(level)))
            n &+= 1
            mask |= 1 << (16 &+ position >> 3) | 1 << (24 &+ position & 7)
            i &+= 1
            if last { return }
        }
    }

    /// State of the transform type signaling within a macroblock
    private struct TransformState {
        /// Symbol of TTMB until the first coded block has used it
        var first: UInt32?
        /// Type for all blocks; nil: TTBLK in every further block
        var fixed: UInt32?
    }

    @inline(__always) private mutating func transformState() -> TransformState {
        if let type = header.frameTransform { return .init(first: nil, fixed: type) }
        let symbol = ttmb.decode(&bits)
        return .init(first: symbol, fixed: symbol & 64 != 0 ? symbol >> 4 & 3 : nil)
    }

    @inline(__always) private mutating func interBlock(_ block: Int, _ state: inout TransformState, _ mb: inout VC1Macroblock) {
        var type: UInt32, quadrants: UInt32 = VC1Codes.all
        if let first = state.first {
            state.first = nil
            type = first >> 4 & 3
            quadrants = first & 15
            if type == VC1Transform.t4x4 { quadrants = subblock.decode(&bits) }
        } else if let fixed = state.fixed {
            type = fixed
            if type == VC1Transform.t4x4 {
                quadrants = subblock.decode(&bits)
            } else if type != VC1Transform.t8x8, bits.bit() {
                // Table 68: 10 only the second, 11 only the first subblock
                let first = bits.bit()
                quadrants = type == VC1Transform.t8x4 ? (first ? VC1Codes.top : VC1Codes.bottom) : (first ? VC1Codes.left : VC1Codes.right)
            }
        } else {
            let symbol = ttblk.decode(&bits)
            type = symbol >> 4 & 3
            quadrants = symbol & 15
            if type == VC1Transform.t4x4 { quadrants = subblock.decode(&bits) }
        }
        let head = data.residualCount
        var n = head + 1
        var mask: UInt32 = 0
        switch type {
        case VC1Transform.t8x8: interCoefficients(codes.scan8x8, count: 64, to: &n, &mask)
        case VC1Transform.t8x4:
            if quadrants & 1 != 0 { interCoefficients(codes.scan8x4[0], count: 32, to: &n, &mask) }
            if quadrants & 4 != 0 { interCoefficients(codes.scan8x4[1], count: 32, to: &n, &mask) }
        case VC1Transform.t4x8:
            if quadrants & 1 != 0 { interCoefficients(codes.scan4x8[0], count: 32, to: &n, &mask) }
            if quadrants & 2 != 0 { interCoefficients(codes.scan4x8[1], count: 32, to: &n, &mask) }
        default:
            for q in 0..<4 where quadrants >> UInt32(q) & 1 != 0 { interCoefficients(codes.scan4x4[q], count: 16, to: &n, &mask) }
        }
        residual[head] = UInt32(n - head - 1) | mask
        data.residualCount = n
        mb.coded |= 1 << UInt8(block)
        mb.quadrants |= quadrants << UInt32(4 * block)
        mb.transforms |= UInt16(type) << UInt16(2 * block)
        if bits.isOverrun { failed = true }
    }

    // MARK: Intra blocks

    private struct Neighbor {
        var prediction: UnsafeMutablePointer<Int16>
        /// double_quant of its macroblock
        var doubleQuant: Int
    }

    @inline(__always) private func prediction(_ mbX: Int, _ mbY: Int, _ block: Int) -> UnsafeMutablePointer<Int16> {
        memory.prediction + ((mbY & 1) * mbWidth + mbX) * 96 + block * 16
    }

    /// The intra coded block above, left or above left; nil if there is none in the slice. `current`: intra blocks of this macroblock
    @inline(__always) private func neighbor(_ block: Int, dx: Int, dy: Int, current: UInt8) -> Neighbor? {
        var mbX = x, mbY = y, other = block
        if block < 4 {
            var bx = block & 1 - dx, by = block >> 1 - dy
            if bx < 0 { bx = 1; mbX -= 1 }
            if by < 0 { by = 1; mbY -= 1 }
            other = by * 2 + bx
        } else {
            mbX -= dx
            mbY -= dy
        }
        if mbX < 0 || mbY < firstRow { return nil }
        if mbX == x && mbY == y {
            return current >> UInt8(other) & 1 != 0 ? .init(prediction: prediction(x, y, other), doubleQuant: Int(doubleQuant)) : nil
        }
        let i = mbY * mbWidth + mbX
        guard macroblocks[i].intra >> UInt8(other) & 1 != 0 else { return nil }
        return .init(prediction: prediction(mbX, mbY, other), doubleQuant: Int(memory.quantizers[i]))
    }

    /// Intra block with DC and AC prediction (8.1.3). `acCoded`: AC coefficients are present. `scans`: the scan depends
    /// on the prediction (I and BI pictures)
    private mutating func intraBlock(_ block: Int, acCoded: Bool, acPrediction: Bool, scans: Bool, _ mb: inout VC1Macroblock) {
        var difference = Int((block < 4 ? lumaDC : chromaDC).decode(&bits))
        if difference != 0 {
            if difference == 119 {
                difference = bits.bits(quant == 1 ? 10 : quant == 2 ? 9 : 8)
            } else if quant == 1 {
                difference = difference * 4 + bits.bits(2) - 3
            } else if quant == 2 {
                difference = difference * 2 + bits.bits(1) - 1
            }
            if bits.bit() { difference = -difference }
        }

        let step = Self.dcStep(quant)
        let a = neighbor(block, dx: 0, dy: 1, current: mb.intra), c = neighbor(block, dx: 1, dy: 0, current: mb.intra)
        let doubleQuant = Int(doubleQuant)
        let dqScale = codes.dqScale
        func dc(_ n: Neighbor) -> Int {
            let value = Int(n.prediction[0])
            return n.doubleQuant == doubleQuant ? value : (value * Self.dcStep(n.doubleQuant >> 1) * Int(dqScale[step]) + 0x20000) >> 18
        }
        var fromTop = false
        var predictor = 0
        if let a, let c {
            let da = dc(a), dc_ = dc(c)
            let db = neighbor(block, dx: 1, dy: 1, current: mb.intra).map(dc) ?? 0
            fromTop = abs(db - da) > abs(db - dc_)
            predictor = fromTop ? da : dc_
        } else if let a {
            fromTop = true
            predictor = dc(a)
        } else if let c {
            predictor = dc(c)
        }
        let value = predictor + difference

        // AC coefficients, quantized
        let coefficients = memory.block
        let scan = scans && acPrediction ? codes.intraScans[fromTop ? 1 : 2] : scans ? codes.intraScans[0] : codes.scan8x8
        let head = data.residualCount
        var n = head + 1
        if acCoded {
            var i = 1
            while true {
                let (run, level, last) = block < 4 ? coefficient(intraAC) : coefficient(chromaAC)
                i += run
                if i >= 64 { failed = true; break }
                let position = scan[i]
                coefficients[Int(position)] = Int16(truncatingIfNeeded: level)
                residual[n] = UInt32(position)
                n += 1
                i += 1
                if last { break }
            }
        }
        let codedEnd = n

        // Prediction of the first row or column; column c of row 0 is at position 8 * c, row r of column 0 at r.
        let source = fromTop ? a : c
        let stride = fromTop ? 8 : 1
        let predicted = acPrediction && source != nil
        if predicted, let source {
            let offset = fromTop ? 0 : 8
            if source.doubleQuant == doubleQuant {
                for k in 1..<8 { coefficients[k * stride] &+= source.prediction[offset + k] }
            } else {
                let from = source.doubleQuant - 1, to = Int(dqScale[doubleQuant - 1])
                for k in 1..<8 {
                    let scaled = (Int(source.prediction[offset + k]) * from * to + 0x20000) >> 18
                    coefficients[k * stride] &+= Int16(truncatingIfNeeded: scaled)
                }
            }
        }

        // Keep the quantized values for the neighbors
        let own = prediction(x, y, block)
        own[0] = Int16(truncatingIfNeeded: value)
        own[8] = own[0]
        for k in 1..<8 {
            own[k] = coefficients[8 * k]
            own[8 + k] = coefficients[k]
        }

        // Residual words: DC, then the coefficients outside of the predicted line, then the predicted line
        var mask: UInt32 = 1 << 16 | 1 << 24
        var out = head + 1
        let first = codedEnd > out ? residual[out] : 0
        residual[out] = UInt32(UInt16(truncatingIfNeeded: value * step))
        out += 1
        @inline(__always) func put(_ position: UInt32) {
            let level = Int32(coefficients[Int(position)])
            coefficients[Int(position)] = 0
            if level == 0 { return }
            residual[out] = position << 16 | UInt32(UInt16(truncatingIfNeeded: dequantized(level)))
            out += 1
            mask |= 1 << (16 + position >> 3) | 1 << (24 + position & 7)
        }
        // Entry i + 1 is read before it is written: `out` never gets ahead of `i + 1`.
        var position = first
        var i = head + 1
        while i < codedEnd {
            let next = i + 1 < codedEnd ? residual[i + 1] : 0
            let onLine = fromTop ? position & 7 == 0 : position < 8
            if !(predicted && onLine) { put(position) }
            position = next
            i += 1
        }
        if predicted { for k in 1..<8 { put(UInt32(k * stride)) } }
        residual[head] = UInt32(out - head - 1) | mask
        data.residualCount = out
        mb.coded |= 1 << UInt8(block)
        mb.quadrants |= VC1Codes.all << UInt32(4 * block)
        if bits.isOverrun { failed = true }
    }

    // MARK: I and BI

    private mutating func parseI(_ mb: inout VC1Macroblock) {
        let decoded = Int(codes.intraCBPCY.decode(&bits))
        // Prediction of the coded flags (Figure 34); the flags of the neighbors are in their transform field, which I pictures do not use.
        let above = y > firstRow ? Int(macroblocks[index - mbWidth].transforms) : 0
        let left = x > 0 ? Int(macroblocks[index - 1].transforms) : 0
        let corner = y > firstRow && x > 0 ? Int(macroblocks[index - mbWidth - 1].transforms) : 0
        let t2 = above >> 3 & 1, t3 = above >> 2 & 1, l1 = left >> 4 & 1, l3 = left >> 2 & 1, lt3 = corner >> 2 & 1
        let y0 = (lt3 == t2 ? l1 : t2) ^ decoded >> 5 & 1
        let y1 = (t2 == t3 ? y0 : t3) ^ decoded >> 4 & 1
        let y2 = (l1 == y0 ? l3 : y0) ^ decoded >> 3 & 1
        let y3 = (y0 == y1 ? y2 : y1) ^ decoded >> 2 & 1
        let cbp = y0 << 5 | y1 << 4 | y2 << 3 | y3 << 2 | decoded & 3

        let acPrediction = skipRaw ? bits.bit() : skipPlane[index] != 0
        switch header.conditionalOverlap {
        case 3: mb.overlap = secondRaw ? bits.bit() : secondPlane[index] != 0
        case 2: mb.overlap = true
        default: mb.overlap = header.pquant >= 9
        }
        parseQuantizer()
        mb.intra = 0x3F
        for block in 0..<6 {
            intraBlock(block, acCoded: cbp >> (5 - block) & 1 != 0, acPrediction: acPrediction, scans: true, &mb)
            if failed { return }
        }
        mb.transforms = UInt16(cbp)
    }

    // MARK: Motion vectors

    /// MVDATA (Figure 50), the differential in quarter pixels
    @inline(__always) private mutating func motionData() -> (dx: Int, dy: Int, more: Bool, intra: Bool) {
        var code = Int(motionCode.decode(&bits)) + 1
        let more = code >= 37
        if more { code -= 37 }
        let half = header.motionMode == .oneHalfPel || header.motionMode == .oneHalfPelBilinear ? 1 : 0
        if code == 0 { return (0, 0, more, false) }
        if code == 36 { return (0, 0, more, true) }
        if code >= 35 {
            let dx = bits.bits(header.motionBits.x - half), dy = bits.bits(header.motionBits.y - half)
            return (dx << half, dy << half, more, false)
        }
        @inline(__always) func component(_ size: Int, _ b: inout VC1Bits) -> Int {
            // size_table {0, 2, 3, 4, 5, 8}, offset_table {0, 1, 3, 7, 15, 31}
            if size == 0 { return 0 }
            let value = b.bits(size == 5 ? 8 - half : size + 1)
            let magnitude = value >> 1 + (1 << size - 1)
            return (value & 1 != 0 ? -magnitude : magnitude) << half
        }
        let dx = component(code % 6, &bits)
        let dy = component(code / 6, &bits)
        return (dx, dy, more, false)
    }

    @inline(__always) private static func median(_ a: Int16, _ b: Int16, _ c: Int16) -> Int16 { max(min(a, b), min(max(a, b), c)) }

    /// Preliminary predictor from A (above), B (diagonal) and C (left); nil: out of bounds (Figure 54)
    @inline(__always) private static func predict(_ a: VC1Vector?, _ b: VC1Vector?, _ c: VC1Vector?) -> VC1Vector {
        guard let a else { return c ?? .zero }
        if b == nil && c == nil { return a }
        let b = b ?? .zero, c = c ?? .zero
        return VC1Vector(median(a.x, b.x, c.x), median(a.y, b.y, c.y))
    }

    /// Limits a predictor so that at least one pixel of the block stays in the picture (8.3.5.3.4).
    /// `px`, `py`: position in quarter pixels; `low`: -60 for macroblocks, -28 for blocks
    @inline(__always) private func pullBack(_ v: VC1Vector, _ px: Int, _ py: Int, _ low: Int) -> VC1Vector {
        let vx = min(max(Int(v.x), low - px), mbWidth * 64 - 4 - px)
        let vy = min(max(Int(v.y), low - py), mbHeight * 64 - 4 - py)
        return VC1Vector(Int16(truncatingIfNeeded: vx), Int16(truncatingIfNeeded: vy))
    }

    /// Predictor plus differential, wrapped into the range of the picture (8.3.5.4.1)
    @inline(__always) private func add(_ v: VC1Vector, _ dx: Int, _ dy: Int) -> VC1Vector {
        let rx = 1 << (header.motionBits.x - 1), ry = 1 << (header.motionBits.y - 1)
        return VC1Vector(Int16(truncatingIfNeeded: (Int(v.x) + dx + rx) & (2 * rx - 1) - rx),
                         Int16(truncatingIfNeeded: (Int(v.y) + dy + ry) & (2 * ry - 1) - ry))
    }

    /// 8.3.5.4.3 to 8.3.5.4.5
    @inline(__always) private func chromaVector(_ v: VC1Vector) -> VC1Vector {
        @inline(__always) func component(_ value: Int16) -> Int16 {
            var c = (value &+ (value & 3 == 3 ? 1 : 0)) >> 1
            if entry.fastChromaMotion, c & 1 != 0 { c = c > 0 ? c - 1 : c + 1 }
            return c
        }
        return VC1Vector(component(v.x), component(v.y))
    }

    /// Hybrid prediction (Figure 55)
    @inline(__always) private mutating func hybrid(_ pre: VC1Vector, _ a: VC1Vector?, _ c: VC1Vector?) -> VC1Vector {
        guard let a, let c else { return pre }
        @inline(__always) func distance(_ o: VC1Vector) -> Int { abs(Int(pre.x) - Int(o.x)) + abs(Int(pre.y) - Int(o.y)) }
        if distance(a) > 32 || distance(c) > 32 { return bits.bit() ? a : c }
        return pre
    }

    // MARK: P

    /// Predictor of the macroblock (`block` nil) or of a luma block
    @inline(__always) private mutating func predictorP(block: Int?) -> VC1Vector {
        let stride = 2 * mbWidth
        let bx = 2 * x + (block ?? 0) & 1, by = 2 * y + (block ?? 0) >> 1
        let v = memory.vectors + by * stride + bx
        let hasAbove = by > 2 * firstRow, lastColumn = x == mbWidth - 1
        let a = hasAbove ? v[-stride] : nil
        let c = bx > 0 ? v[-1] : nil
        var b: VC1Vector?
        if hasAbove {
            switch block {
            case nil: // block 2 of the macroblock above right; block 3 above left in the last column
                b = mbWidth == 1 ? nil : lastColumn ? v[-stride - 1] : v[-stride + 2]
            case 0: b = x == 0 ? v[-stride + 1] : v[-stride - 1]
            case 1: b = lastColumn ? v[-stride - 1] : v[-stride + 1]
            case 2: b = v[-stride + 1]
            default: b = v[-stride - 1]
            }
        }
        let pre = pullBack(Self.predict(a, b, c), bx * 32, by * 32, block == nil ? -60 : -28)
        return hybrid(pre, a, c)
    }

    private mutating func parseP(_ mb: inout VC1Macroblock) {
        let four = header.motionMode == .mixed && (secondRaw ? bits.bit() : secondPlane[index] != 0)
        let skipped = skipRaw ? bits.bit() : skipPlane[index] != 0
        let v = memory.vectors + (2 * y) * (2 * mbWidth) + 2 * x
        let stride = 2 * mbWidth
        if !four {
            var data = (dx: 0, dy: 0, more: false, intra: false)
            if !skipped { data = motionData() }
            var vector = VC1Vector.zero
            if !data.intra {
                vector = add(predictorP(block: nil), data.dx, data.dy)
                mb.forward = true
                mb.chromaVectors.0 = chromaVector(vector)
            }
            v[0] = vector; v[1] = vector; v[stride] = vector; v[stride + 1] = vector
            mb.vectors = (vector, vector, vector, vector)
            anchorVectors[index] = vector
            if skipped { return }
            residualOneVector(intra: data.intra, more: data.more, &mb)
            return
        }

        mb.fourVectors = true
        mb.forward = true
        var cbp = 0
        if !skipped { cbp = Int(cbpCode.decode(&bits)) }
        var coded = 0
        for block in 0..<4 {
            var data = (dx: 0, dy: 0, more: false, intra: false)
            if cbp >> (5 - block) & 1 != 0 { data = motionData() }
            let p = v + (block >> 1) * stride + block & 1
            if data.intra {
                mb.intra |= 1 << UInt8(block)
                p.pointee = .zero
            } else {
                // A differential of zero leaves the predictor as it is
                let predictor = predictorP(block: block)
                p.pointee = add(predictor, data.dx, data.dy)
            }
            if data.more { coded |= 1 << block }
        }
        mb.vectors = (v[0], v[1], v[stride], v[stride + 1])
        let vector = combined(mb.vectors, intra: mb.intra)
        if mb.intra.nonzeroBitCount >= 3 { mb.intra |= 0x30 }
        anchorVectors[index] = vector
        mb.chromaVectors.0 = chromaVector(vector)
        if skipped { return }
        if cbp & 2 != 0 { coded |= 1 << 4 }
        if cbp & 1 != 0 { coded |= 1 << 5 }
        let inter = coded & ~Int(mb.intra)
        if mb.intra == 0 && inter == 0 { return }
        parseQuantizer()
        var acPrediction = false
        if mb.intra != 0 {
            var predictable = false
            for block in 0..<6 where mb.intra >> UInt8(block) & 1 != 0 {
                if neighbor(block, dx: 0, dy: 1, current: mb.intra) != nil || neighbor(block, dx: 1, dy: 0, current: mb.intra) != nil {
                    predictable = true
                    break
                }
            }
            if predictable { acPrediction = bits.bit() }
        }
        blocks(coded: coded, acPrediction: acPrediction, transform: inter != 0, &mb)
    }

    /// Vector that stands for a macroblock with four vectors in the color-difference planes and in direct mode (Figure 57, 8.4.5.4)
    private func combined(_ v: (VC1Vector, VC1Vector, VC1Vector, VC1Vector), intra: UInt8) -> VC1Vector {
        let all = [v.0, v.1, v.2, v.3]
        let inter = (0..<4).filter { intra >> UInt8($0) & 1 == 0 }.map { all[$0] }
        func component(_ get: (VC1Vector) -> Int16) -> Int16 {
            let s = inter.map { Int(get($0)) }
            switch s.count {
            case 4: return Int16(truncatingIfNeeded: (s.reduce(0, +) - s.max()! - s.min()!) / 2)
            case 3: return Self.median(get(inter[0]), get(inter[1]), get(inter[2]))
            case 2: return Int16(truncatingIfNeeded: (s[0] + s[1]) / 2)
            default: return 0
            }
        }
        return VC1Vector(component(\.x), component(\.y))
    }

    /// The rest of a macroblock with one kind of blocks, after its motion data (Tables 29 and 30)
    @inline(__always) private mutating func residualOneVector(intra: Bool, more: Bool, _ mb: inout VC1Macroblock) {
        if intra {
            mb.intra = 0x3F
            var cbp = 0, acPrediction = false
            if more {
                acPrediction = bits.bit()
                cbp = Int(cbpCode.decode(&bits))
                parseQuantizer()
            } else {
                parseQuantizer()
                acPrediction = bits.bit()
            }
            for block in 0..<6 {
                intraBlock(block, acCoded: cbp >> (5 - block) & 1 != 0, acPrediction: acPrediction, scans: false, &mb)
                if failed { return }
            }
        } else if more {
            codedInter(&mb)
        }
    }

    @inline(__always) private mutating func codedInter(_ mb: inout VC1Macroblock) {
        let cbp = Int(cbpCode.decode(&bits))
        parseQuantizer()
        if cbp == 0 { return }
        var state = transformState()
        for block in 0..<6 where cbp >> (5 - block) & 1 != 0 {
            interBlock(block, &state, &mb)
            if failed { return }
        }
    }

    /// Blocks of a macroblock with four vectors, `coded` by block number
    private mutating func blocks(coded: Int, acPrediction: Bool, transform: Bool, _ mb: inout VC1Macroblock) {
        var state = transform ? transformState() : TransformState()
        for block in 0..<6 {
            if mb.intra >> UInt8(block) & 1 != 0 {
                intraBlock(block, acCoded: coded >> block & 1 != 0, acPrediction: acPrediction, scans: false, &mb)
            } else if coded >> block & 1 != 0 {
                interBlock(block, &state, &mb)
            }
            if failed { return }
        }
    }

    // MARK: B

    @inline(__always) private func predictorB(_ field: UnsafeMutablePointer<VC1Vector>) -> VC1Vector {
        let v = field + index
        let hasAbove = y > firstRow
        let a = hasAbove ? v[-mbWidth] : nil
        let c = x > 0 ? v[-1] : nil
        let b = !hasAbove || mbWidth == 1 ? nil : x == mbWidth - 1 ? v[-mbWidth - 1] : v[-mbWidth + 1]
        return pullBack(Self.predict(a, b, c), x * 64, y * 64, -60)
    }

    /// Direct mode vectors (Figure 69)
    @inline(__always) private func directVectors() -> (VC1Vector, VC1Vector) {
        let v = anchorVectors[index]
        let scale = header.bFraction.scale
        let half = header.motionMode == .oneHalfPelBilinear
        @inline(__always) func scaled(_ value: Int16, _ factor: Int) -> Int16 {
            Int16(truncatingIfNeeded: half ? 2 * ((Int(value) * factor + 255) >> 9) : (Int(value) * factor + 128) >> 8)
        }
        return (pullBack(VC1Vector(scaled(v.x, scale), scaled(v.y, scale)), x * 64, y * 64, -60),
                pullBack(VC1Vector(scaled(v.x, scale - 256), scaled(v.y, scale - 256)), x * 64, y * 64, -60))
    }

    private mutating func parseB(_ mb: inout VC1Macroblock) {
        let direct = secondRaw ? bits.bit() : secondPlane[index] != 0
        let skipped = skipRaw ? bits.bit() : skipPlane[index] != 0
        var first = (dx: 0, dy: 0, more: false, intra: false)
        if direct {
            mb.forward = true
            mb.backward = true
        } else {
            if !skipped { first = motionData() }
            if first.intra {
                memory.forward[index] = .zero
                memory.backward[index] = .zero
                residualOneVector(intra: true, more: first.more, &mb)
                return
            }
            // BMVTYPE, Table 57
            if bits.bit() {
                if bits.bit() { mb.forward = true; mb.backward = true }
                else if header.bFraction.atLeastHalf { mb.forward = true } else { mb.backward = true }
            } else if header.bFraction.atLeastHalf { mb.backward = true } else { mb.forward = true }
        }

        // Both contexts always get a vector: the one that is not coded comes from direct mode (8.4.5.6.1).
        var vectors = (VC1Vector.zero, VC1Vector.zero)
        if direct || !(mb.forward && mb.backward) { vectors = directVectors() }
        var more = first.more
        if !direct {
            if mb.forward && mb.backward {
                var second = (dx: 0, dy: 0, more: false, intra: false)
                if first.more {
                    second = motionData()
                    if second.intra { failed = true; return }
                    more = second.more
                }
                vectors.1 = add(predictorB(memory.backward), first.dx, first.dy)
                vectors.0 = add(predictorB(memory.forward), second.dx, second.dy)
            } else if mb.forward {
                vectors.0 = add(predictorB(memory.forward), first.dx, first.dy)
            } else {
                vectors.1 = add(predictorB(memory.backward), first.dx, first.dy)
            }
        }
        memory.forward[index] = vectors.0
        memory.backward[index] = vectors.1
        mb.vectors.0 = vectors.0
        mb.vectors.1 = vectors.1
        if mb.forward { mb.chromaVectors.0 = chromaVector(vectors.0) }
        if mb.backward { mb.chromaVectors.1 = chromaVector(vectors.1) }
        if skipped || !direct && !more { return }
        codedInter(&mb)
    }
}

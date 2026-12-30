import Synchronization

/// Spreads the rows of a picture over several threads.
struct VC1Workers: Sendable {
    let count: Int

    /// Calls `body` once per row, in any order, and returns when all rows are done.
    func rows(_ rows: Int, _ body: @Sendable (Int) -> Void) {
        if count < 2 {
            for row in 0..<rows { body(row) }
            return
        }
        let next = Atomic(0)
        vc1ConcurrentPerform(count) {
            while true {
                let row = next.wrappingAdd(1, ordering: .relaxed).oldValue
                if row >= rows { return }
                body(row)
            }
        }
    }
}

/// Builds a picture from its parsed macroblocks. Nothing here depends on the order of the rows: intra prediction works
/// on coefficients and is part of the parsing.
struct VC1Reconstruction: @unchecked Sendable {
    let data: VC1PictureData
    let header: VC1PictureHeader
    let loopFilter: Bool
    /// Blocks are smoothed across their edges before the loop filter (8.5); nil without
    let overlap: VC1OverlapPlanes?
    let width: Int, height: Int
    let target: VC1Surface
    let forward: VC1Surface?, backward: VC1Surface?

    func run(_ workers: VC1Workers) {
        let rows = data.mbHeight
        workers.rows(rows) { row in
            withUnsafeTemporaryAllocation(byteCount: VC1Motion.scratchSize + 512 + 128, alignment: 64) { reconstruct(row, $0.baseAddress!) }
        }
        if let overlap {
            let inter = !header.isIntra
            workers.rows(rows) { overlap.smoothColumns($0, data, allIntra: inter) }
            workers.rows(rows) { overlap.smoothRows($0, data, allIntra: inter) }
            workers.rows(rows) { overlap.store($0, data, into: target) }
        }
        if loopFilter {
            let filter = VC1LoopFilter(surface: target, data: data, pquant: Int16(header.pquant), selective: header.type == .p)
            workers.rows(rows) { filter.filterBlockRows($0) }
            workers.rows(rows) { filter.filterRest($0) }
        }
    }

    private func plane(_ s: VC1Surface, chroma: Bool) -> VC1Motion.Plane {
        chroma ? .init(base: UnsafePointer(s.chroma), stride: s.stride, width: width / 2, height: height / 2)
            : .init(base: UnsafePointer(s.luma), stride: s.stride, width: width, height: height)
    }

    private func reconstruct(_ row: Int, _ memory: UnsafeMutableRawPointer) {
        let block = memory.bindMemory(to: Int16.self, capacity: 64)
        block.initialize(repeating: 0, count: 64)
        let second = (memory + 128).bindMemory(to: UInt8.self, capacity: 512)
        let scratch = second + 512
        let s = target.stride, round = header.round
        let bilinear = header.motionMode == .oneHalfPelBilinear
        let previous = forward ?? target, next = backward ?? target
        let f = (plane(previous, chroma: false), plane(previous, chroma: true))
        let b = (plane(next, chroma: false), plane(next, chroma: true))
        var m = UnsafePointer(data.macroblocks) + row * data.mbWidth
        for x in 0..<data.mbWidth {
            let mb = m.pointee
            m += 1
            let luma = target.luma + row * 16 * s + 16 * x, chroma = target.chroma + row * 8 * s + 16 * x
            if mb.forward {
                if mb.fourVectors {
                    let v = mb.vectors
                    if mb.intra & 1 == 0 { VC1Motion.luma(f.0, x: 16 * x, y: 16 * row, v.0, size: 8, bilinear: bilinear, round: round, to: luma, stride: s, scratch: scratch) }
                    if mb.intra & 2 == 0 { VC1Motion.luma(f.0, x: 16 * x + 8, y: 16 * row, v.1, size: 8, bilinear: bilinear, round: round, to: luma + 8, stride: s, scratch: scratch) }
                    if mb.intra & 4 == 0 { VC1Motion.luma(f.0, x: 16 * x, y: 16 * row + 8, v.2, size: 8, bilinear: bilinear, round: round, to: luma + 8 * s, stride: s, scratch: scratch) }
                    if mb.intra & 8 == 0 { VC1Motion.luma(f.0, x: 16 * x + 8, y: 16 * row + 8, v.3, size: 8, bilinear: bilinear, round: round, to: luma + 8 * s + 8, stride: s, scratch: scratch) }
                } else {
                    VC1Motion.luma(f.0, x: 16 * x, y: 16 * row, mb.vectors.0, size: 16, bilinear: bilinear, round: round, to: luma, stride: s, scratch: scratch)
                }
                if mb.intra & 0x30 == 0 {
                    VC1Motion.chroma(f.1, x: 8 * x, y: 8 * row, mb.chromaVectors.0, round: round, to: chroma, stride: s, scratch: scratch)
                }
                if mb.backward {
                    VC1Motion.luma(b.0, x: 16 * x, y: 16 * row, mb.vectors.1, size: 16, bilinear: bilinear, round: round, to: second, stride: 16, scratch: scratch)
                    VC1Motion.average(second, 16, into: luma, s, rows: 16)
                    VC1Motion.chroma(b.1, x: 8 * x, y: 8 * row, mb.chromaVectors.1, round: round, to: second, stride: 16, scratch: scratch)
                    VC1Motion.average(second, 16, into: chroma, s, rows: 8)
                }
            } else if mb.backward {
                VC1Motion.luma(b.0, x: 16 * x, y: 16 * row, mb.vectors.1, size: 16, bilinear: bilinear, round: round, to: luma, stride: s, scratch: scratch)
                VC1Motion.chroma(b.1, x: 8 * x, y: 8 * row, mb.chromaVectors.1, round: round, to: chroma, stride: s, scratch: scratch)
            }

            if mb.coded | mb.intra == 0 { continue }
            var words = UnsafePointer(data.residual) + Int(mb.residualStart)
            for i in 0..<6 {
                let intra = mb.intra >> UInt8(i) & 1 != 0, coded = mb.coded >> UInt8(i) & 1 != 0
                if !intra && !coded { continue }
                var residual: VC1Block
                if !coded {
                    // Only in damaged pictures
                    residual = (.zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero)
                } else {
                    let head = words[0], count = Int(head & 0xFFFF)
                    let type = intra ? 0 : UInt32(mb.transforms >> UInt16(2 * i) & 3)
                    if count == 1 && words[1] >> 16 == 0 && type == 0 {
                        // Only the DC coefficient: a flat block
                        let e = (12 * Int32(Int16(truncatingIfNeeded: words[1])) + 4) >> 3
                        let r = VC1Row(repeating: Int16(truncatingIfNeeded: (12 * e + 64) >> 7))
                        residual = (r, r, r, r, r, r, r, r)
                    } else {
                        for k in 1...max(count, 1) { block[Int(words[k] >> 16)] = Int16(truncatingIfNeeded: words[k]) }
                        switch type {
                        case VC1Transform.t8x8: residual = VC1InverseTransform.run(block, wide8: true, tall8: true)
                        case VC1Transform.t8x4: residual = VC1InverseTransform.run(block, wide8: true, tall8: false)
                        case VC1Transform.t4x8: residual = VC1InverseTransform.run(block, wide8: false, tall8: true)
                        default: residual = VC1InverseTransform.run(block, wide8: false, tall8: false)
                        }
                    }
                    words += count + 1
                }
                if intra, let overlap {
                    overlap.put(residual, x, row, i)
                    continue
                }
                if i < 4 {
                    addLuma(residual, luma + (i >> 1) * 8 * s + (i & 1) * 8, s, intra: intra)
                } else {
                    addChroma(residual, chroma, s, second: i == 5, intra: intra)
                }
            }
        }
    }

    @inline(__always) private func addLuma(_ r: VC1Block, _ p: UnsafeMutablePointer<UInt8>, _ s: Int, intra: Bool) {
        @inline(__always) func row(_ v: VC1Row, _ i: Int) {
            let q = p + i * s
            vc1Store(vc1Clamp((intra ? VC1Row(repeating: 128) : vc1Load(q)) &+ v), q)
        }
        row(r.0, 0); row(r.1, 1); row(r.2, 2); row(r.3, 3); row(r.4, 4); row(r.5, 5); row(r.6, 6); row(r.7, 7)
    }

    /// `p`: first pair of the block; `second`: Cr instead of Cb
    @inline(__always) private func addChroma(_ r: VC1Block, _ p: UnsafeMutablePointer<UInt8>, _ s: Int, second: Bool, intra: Bool) {
        @inline(__always) func row(_ v: VC1Row, _ i: Int) {
            let q = p + i * s
            let old = vc1Split(vc1Load16(q))
            let new = vc1Widen(vc1Clamp((intra ? VC1Row(repeating: 128) : second ? old.1 : old.0) &+ v))
            vc1Store16(second ? vc1Join(old.0, new) : vc1Join(new, old.1), q)
        }
        row(r.0, 0); row(r.1, 1); row(r.2, 2); row(r.3, 3); row(r.4, 4); row(r.5, 5); row(r.6, 6); row(r.7, 7)
    }
}

/// Unclamped residual of the intra blocks for overlap smoothing (8.5)
final class VC1OverlapPlanes: @unchecked Sendable {
    private let mbWidth: Int
    /// Luma, Cb, Cr with 16, 8 and 8 samples per macroblock
    private let planes: [(base: UnsafeMutablePointer<Int16>, stride: Int)]
    private let memory: UnsafeMutablePointer<Int16>

    init(mbWidth w: Int, mbHeight h: Int) {
        mbWidth = w
        memory = .allocate(capacity: w * h * 384)
        memory.initialize(repeating: 0, count: w * h * 384)
        planes = [(memory, 16 * w), (memory + w * h * 256, 8 * w), (memory + w * h * 320, 8 * w)]
    }

    deinit { memory.deallocate() }

    private func position(_ x: Int, _ y: Int, _ block: Int) -> (UnsafeMutablePointer<Int16>, Int) {
        if block < 4 { return (planes[0].base + (16 * y + (block >> 1) * 8) * planes[0].stride + 16 * x + (block & 1) * 8, planes[0].stride) }
        let p = planes[block - 3]
        return (p.base + 8 * y * p.stride + 8 * x, p.stride)
    }

    func put(_ r: VC1Block, _ x: Int, _ y: Int, _ block: Int) {
        let (p, s) = position(x, y, block)
        let rows = [r.0, r.1, r.2, r.3, r.4, r.5, r.6, r.7]
        for i in 0..<8 { for k in 0..<8 { p[i * s + k] = rows[i][k] } }
    }

    private static func smooth(_ p: UnsafeMutablePointer<Int16>, _ step: Int, odd: Bool) {
        let x0 = Int(p[-2 * step]), x1 = Int(p[-step]), x2 = Int(p[0]), x3 = Int(p[step])
        let r0 = odd ? 3 : 4, r1 = odd ? 4 : 3
        p[-2 * step] = Int16(truncatingIfNeeded: (7 * x0 + x3 + r0) >> 3)
        p[-step] = Int16(truncatingIfNeeded: (7 * x1 + x2 + x3 - x0 + r1) >> 3)
        p[0] = Int16(truncatingIfNeeded: (x0 + x1 + 7 * x2 - x3 + r0) >> 3)
        p[step] = Int16(truncatingIfNeeded: (x0 + 7 * x3 + r1) >> 3)
    }

    /// Whether the edge between block `b1` of `m1` and `b2` of `m2` is smoothed. `allIntra`: P pictures, where every
    /// edge between two intra blocks counts
    private static func joined(_ m1: VC1Macroblock, _ b1: Int, _ m2: VC1Macroblock, _ b2: Int, _ allIntra: Bool) -> Bool {
        m1.intra >> UInt8(b1) & m2.intra >> UInt8(b2) & 1 != 0 && (allIntra || m1.overlap && m2.overlap)
    }

    /// The vertical edges of a macroblock row
    func smoothColumns(_ y: Int, _ data: VC1PictureData, allIntra: Bool) {
        let m = data.macroblocks + y * mbWidth
        for x in 0..<mbWidth where m[x].intra != 0 {
            for (left, block, dx) in [(1, 0, 1), (3, 2, 1), (0, 1, 0), (2, 3, 0), (4, 4, 1), (5, 5, 1)] where x >= dx {
                guard Self.joined(m[x - dx], left, m[x], block, allIntra) else { continue }
                let (p, s) = position(x, y, block)
                for i in 0..<8 { Self.smooth(p + i * s, 1, odd: i & 1 != 0) }
            }
        }
    }

    /// The horizontal edges of a macroblock row, after all vertical ones
    func smoothRows(_ y: Int, _ data: VC1PictureData, allIntra: Bool) {
        let m = data.macroblocks + y * mbWidth
        let first = data.sliceStart[y]
        for x in 0..<mbWidth where m[x].intra != 0 {
            for (above, block, dy) in [(2, 0, 1), (3, 1, 1), (0, 2, 0), (1, 3, 0), (4, 4, 1), (5, 5, 1)] where dy == 0 || !first {
                guard Self.joined(m[x - dy * mbWidth], above, m[x], block, allIntra) else { continue }
                let (p, s) = position(x, y, block)
                for i in 0..<8 { Self.smooth(p + i, s, odd: i & 1 != 0) }
            }
        }
    }

    func store(_ y: Int, _ data: VC1PictureData, into target: VC1Surface) {
        let m = data.macroblocks + y * mbWidth, s = target.stride
        for x in 0..<mbWidth where m[x].intra != 0 {
            for block in 0..<6 where m[x].intra >> UInt8(block) & 1 != 0 {
                let (p, ps) = position(x, y, block)
                let out = block < 4 ? target.luma + (16 * y + (block >> 1) * 8) * s + 16 * x + (block & 1) * 8
                    : target.chroma + 8 * y * s + 16 * x + block - 4
                let step = block < 4 ? 1 : 2
                for i in 0..<8 { for k in 0..<8 { out[i * s + k * step] = UInt8(clamping: Int(p[i * ps + k]) + 128) } }
            }
        }
    }
}

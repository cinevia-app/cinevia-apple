/// In-loop deblocking (8.6)
struct VC1LoopFilter {
    let surface: VC1Surface
    let data: VC1PictureData
    let pquant: Int16
    /// P pictures: the edges depend on vectors, coefficients and transform types
    let selective: Bool

    /// Filters eight pixel pairs, two segments of four. `mask`: bit per segment
    @inline(__always) private static func kernel(_ p1: VC1Row, _ p2: VC1Row, _ p3: VC1Row, _ p4: VC1Row, _ p5: VC1Row, _ p6: VC1Row,
                                                 _ p7: VC1Row, _ p8: VC1Row, _ pquant: Int16, _ mask: Int) -> (VC1Row, VC1Row)? {
        let difference = p4 &- p5
        let a0 = (2 &* (p3 &- p6) &- 5 &* difference &+ 4) &>> 3
        let m0 = vc1Magnitude(a0), clip = vc1Magnitude(difference) &>> 1
        // Masks of ones: the pair passes if |a0| < PQUANT and clip != 0; most segments end here.
        let quick = vc1Sign(m0 &- pquant) & vc1Sign(0 &- clip)
        guard mask & 1 != 0 && quick[2] != 0 || mask & 2 != 0 && quick[6] != 0 else { return nil }
        let a1 = vc1Magnitude((2 &* (p1 &- p4) &- 5 &* (p2 &- p3) &+ 4) &>> 3)
        let a2 = vc1Magnitude((2 &* (p5 &- p8) &- 5 &* (p6 &- p7) &+ 4) &>> 3)
        let a3 = vc1Min(a1, a2)
        let pass = quick & vc1Sign(a3 &- m0)
        // The third pair decides about its segment.
        let low: Int16 = mask & 1 != 0 ? pass[2] : 0, high: Int16 = mask & 2 != 0 ? pass[6] : 0
        if low | high == 0 { return nil }
        // Nothing changes unless a0 and P4 - P5 have opposite signs.
        let active = pass & vc1Sign(a0 ^ difference) & VC1Row(low, low, low, low, high, high, high, high)
        let change = vc1Min((5 &* (m0 &- a3)) &>> 3, clip) & active
        let s = vc1Sign(difference)
        let signed = (change ^ s) &- s
        return (p4 &- signed, p5 &+ signed)
    }

    /// Edge above the row `p` points to, eight pixels wide
    @inline(__always) private func horizontal(_ p: UnsafeMutablePointer<UInt8>, _ mask: Int) {
        if mask == 0 { return }
        let s = surface.stride
        if let r = Self.kernel(vc1Load(p - 4 * s), vc1Load(p - 3 * s), vc1Load(p - 2 * s), vc1Load(p - s), vc1Load(p),
                               vc1Load(p + s), vc1Load(p + 2 * s), vc1Load(p + 3 * s), pquant, mask) {
            vc1Store(vc1Narrow(r.0), p - s)
            vc1Store(vc1Narrow(r.1), p)
        }
    }

    /// Edge left of the column `p` points to, eight pixels high
    @inline(__always) private func vertical(_ p: UnsafeMutablePointer<UInt8>, _ mask: Int) {
        if mask == 0 { return }
        let s = surface.stride, q = p - 4
        let t = vc1Transpose((vc1Load(q), vc1Load(q + s), vc1Load(q + 2 * s), vc1Load(q + 3 * s),
                              vc1Load(q + 4 * s), vc1Load(q + 5 * s), vc1Load(q + 6 * s), vc1Load(q + 7 * s)))
        if let r = Self.kernel(t.0, t.1, t.2, t.3, t.4, t.5, t.6, t.7, pquant, mask) {
            for i in 0..<8 {
                p[i * s - 1] = UInt8(truncatingIfNeeded: r.0[i])
                p[i * s] = UInt8(truncatingIfNeeded: r.1[i])
            }
        }
    }

    @inline(__always) private static func loadPairs(_ p: UnsafeMutablePointer<UInt8>) -> (VC1Row, VC1Row) {
        vc1Split(vc1Load16(p))
    }

    /// Edge above eight pixel pairs; one mask per color-difference plane
    @inline(__always) private func horizontalPairs(_ p: UnsafeMutablePointer<UInt8>, _ maskU: Int, _ maskV: Int) {
        if maskU | maskV == 0 { return }
        let s = surface.stride
        let a = Self.loadPairs(p - 4 * s), b = Self.loadPairs(p - 3 * s), c = Self.loadPairs(p - 2 * s), d = Self.loadPairs(p - s)
        let e = Self.loadPairs(p), f = Self.loadPairs(p + s), g = Self.loadPairs(p + 2 * s), h = Self.loadPairs(p + 3 * s)
        let u = maskU == 0 ? nil : Self.kernel(a.0, b.0, c.0, d.0, e.0, f.0, g.0, h.0, pquant, maskU)
        let v = maskV == 0 ? nil : Self.kernel(a.1, b.1, c.1, d.1, e.1, f.1, g.1, h.1, pquant, maskV)
        if u == nil && v == nil { return }
        vc1Store16(vc1Join(u?.0 ?? d.0, v?.0 ?? d.1), p - s)
        vc1Store16(vc1Join(u?.1 ?? e.0, v?.1 ?? e.1), p)
    }

    /// Edge left of the pixel pair `p` points to, eight pairs high
    @inline(__always) private func verticalPairs(_ p: UnsafeMutablePointer<UInt8>, _ maskU: Int, _ maskV: Int) {
        if maskU | maskV == 0 { return }
        let s = surface.stride, q = p - 8
        let r0 = Self.loadPairs(q), r1 = Self.loadPairs(q + s), r2 = Self.loadPairs(q + 2 * s), r3 = Self.loadPairs(q + 3 * s)
        let r4 = Self.loadPairs(q + 4 * s), r5 = Self.loadPairs(q + 5 * s), r6 = Self.loadPairs(q + 6 * s), r7 = Self.loadPairs(q + 7 * s)
        @inline(__always) func run(_ t: VC1Block, _ mask: Int, _ offset: Int) {
            let t = vc1Transpose(t)
            if let r = Self.kernel(t.0, t.1, t.2, t.3, t.4, t.5, t.6, t.7, pquant, mask) {
                for i in 0..<8 {
                    p[i * s - 2 + offset] = UInt8(truncatingIfNeeded: r.0[i])
                    p[i * s + offset] = UInt8(truncatingIfNeeded: r.1[i])
                }
            }
        }
        if maskU != 0 { run((r0.0, r1.0, r2.0, r3.0, r4.0, r5.0, r6.0, r7.0), maskU, 0) }
        if maskV != 0 { run((r0.1, r1.1, r2.1, r3.1, r4.1, r5.1, r6.1, r7.1), maskV, 1) }
    }

    // MARK: Selection of the edges in P pictures

    /// Bits 0 and 1 of the quadrants of a block: its upper (left) half; bits 2 and 3: the lower one
    @inline(__always) private static func rowBits(_ quadrants: UInt32, _ block: Int, lower: Bool) -> Int {
        Int(quadrants >> UInt32(4 * block + (lower ? 2 : 0)) & 3)
    }

    /// The same for columns: bit 0 the upper, bit 1 the lower quadrant
    @inline(__always) private static func columnBits(_ quadrants: UInt32, _ block: Int, right: Bool) -> Int {
        let q = quadrants >> UInt32(4 * block + (right ? 1 : 0))
        return Int(q & 1 | q >> 1 & 2)
    }

    @inline(__always) private static func vector(_ m: UnsafePointer<VC1Macroblock>, _ block: Int) -> VC1Vector {
        switch block {
        case 0: return m.pointee.vectors.0
        case 1: return m.pointee.vectors.1
        case 2: return m.pointee.vectors.2
        case 3: return m.pointee.vectors.3
        default: return m.pointee.chromaVectors.0
        }
    }

    /// Mask of the edge between block `b1` of `m1` (above or left) and block `b2` of `m2`
    @inline(__always) private static func edge(_ m1: UnsafePointer<VC1Macroblock>, _ b1: Int, _ m2: UnsafePointer<VC1Macroblock>, _ b2: Int, columns: Bool) -> Int {
        if (m1.pointee.intra >> UInt8(b1) | m2.pointee.intra >> UInt8(b2)) & 1 != 0 { return 3 }
        if vector(m1, b1) != vector(m2, b2) { return 3 }
        return columns
            ? columnBits(m1.pointee.quadrants, b1, right: true) | columnBits(m2.pointee.quadrants, b2, right: false)
            : rowBits(m1.pointee.quadrants, b1, lower: true) | rowBits(m2.pointee.quadrants, b2, lower: false)
    }

    /// Mask of the edge inside of a block with subblocks, 0 if there is none
    @inline(__always) private static func inner(_ m: UnsafePointer<VC1Macroblock>, _ block: Int, columns: Bool) -> Int {
        if m.pointee.intra >> UInt8(block) & 1 != 0 || m.pointee.coded >> UInt8(block) & 1 == 0 { return 0 }
        let type = UInt32(m.pointee.transforms >> UInt16(2 * block) & 3)
        guard type == VC1Transform.t4x4 || type == (columns ? VC1Transform.t4x8 : VC1Transform.t8x4) else { return 0 }
        let q = m.pointee.quadrants
        return columns ? columnBits(q, block, right: false) | columnBits(q, block, right: true)
            : rowBits(q, block, lower: false) | rowBits(q, block, lower: true)
    }

    // MARK: Rows

    /// First phase: the horizontal edges between blocks in a macroblock row. Rows are independent of each other.
    func filterBlockRows(_ row: Int) {
        let w = data.mbWidth, s = surface.stride
        let top = !data.sliceStart[row]
        let luma = surface.luma + row * 16 * s, chroma = surface.chroma + row * 8 * s
        var m = UnsafePointer(data.macroblocks) + row * w
        for x in 0..<w {
            let y0 = luma + 16 * x, c0 = chroma + 16 * x
            if selective {
                if top {
                    let above = m - w
                    horizontal(y0, Self.edge(above, 2, m, 0, columns: false))
                    horizontal(y0 + 8, Self.edge(above, 3, m, 1, columns: false))
                    horizontalPairs(c0, Self.edge(above, 4, m, 4, columns: false), Self.edge(above, 5, m, 5, columns: false))
                }
                horizontal(y0 + 8 * s, Self.edge(m, 0, m, 2, columns: false))
                horizontal(y0 + 8 * s + 8, Self.edge(m, 1, m, 3, columns: false))
            } else {
                if top {
                    horizontal(y0, 3)
                    horizontal(y0 + 8, 3)
                    horizontalPairs(c0, 3, 3)
                }
                horizontal(y0 + 8 * s, 3)
                horizontal(y0 + 8 * s + 8, 3)
            }
            m += 1
        }
    }

    /// Second phase, after the first one is complete for this row and the next: horizontal edges inside of the blocks,
    /// then the vertical edges between, then inside of the blocks. Rows are independent of each other.
    func filterRest(_ row: Int) {
        let w = data.mbWidth, s = surface.stride
        let luma = surface.luma + row * 16 * s, chroma = surface.chroma + row * 8 * s
        let first = UnsafePointer(data.macroblocks) + row * w
        if !selective {
            for x in 0..<w {
                let y0 = luma + 16 * x
                if x > 0 {
                    vertical(y0, 3)
                    vertical(y0 + 8 * s, 3)
                    verticalPairs(chroma + 16 * x, 3, 3)
                }
                vertical(y0 + 8, 3)
                vertical(y0 + 8 * s + 8, 3)
            }
            return
        }
        for x in 0..<w where first[x].transforms != 0 && first[x].coded != 0 {
            let m = first + x, y0 = luma + 16 * x
            horizontal(y0 + 4 * s, Self.inner(m, 0, columns: false))
            horizontal(y0 + 4 * s + 8, Self.inner(m, 1, columns: false))
            horizontal(y0 + 12 * s, Self.inner(m, 2, columns: false))
            horizontal(y0 + 12 * s + 8, Self.inner(m, 3, columns: false))
            horizontalPairs(chroma + 16 * x + 4 * s, Self.inner(m, 4, columns: false), Self.inner(m, 5, columns: false))
        }
        for x in 0..<w {
            let m = first + x, y0 = luma + 16 * x
            if x > 0 {
                let left = m - 1
                vertical(y0, Self.edge(left, 1, m, 0, columns: true))
                vertical(y0 + 8 * s, Self.edge(left, 3, m, 2, columns: true))
                verticalPairs(chroma + 16 * x, Self.edge(left, 4, m, 4, columns: true), Self.edge(left, 5, m, 5, columns: true))
            }
            vertical(y0 + 8, Self.edge(m, 0, m, 1, columns: true))
            vertical(y0 + 8 * s + 8, Self.edge(m, 2, m, 3, columns: true))
        }
        for x in 0..<w where first[x].transforms != 0 && first[x].coded != 0 {
            let m = first + x, y0 = luma + 16 * x
            vertical(y0 + 4, Self.inner(m, 0, columns: true))
            vertical(y0 + 12, Self.inner(m, 1, columns: true))
            vertical(y0 + 8 * s + 4, Self.inner(m, 2, columns: true))
            vertical(y0 + 8 * s + 12, Self.inner(m, 3, columns: true))
            verticalPairs(chroma + 16 * x + 8, Self.inner(m, 4, columns: true), Self.inner(m, 5, columns: true))
        }
    }
}

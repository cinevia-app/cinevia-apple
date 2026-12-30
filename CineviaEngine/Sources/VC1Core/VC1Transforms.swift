typealias VC1Block = (VC1Row, VC1Row, VC1Row, VC1Row, VC1Row, VC1Row, VC1Row, VC1Row)

@inline(__always) func vc1Transpose(_ b: VC1Block) -> VC1Block {
    @inline(__always) func low(_ x: VC1Row, _ y: VC1Row) -> VC1Row { VC1Row(x[0], y[0], x[1], y[1], x[2], y[2], x[3], y[3]) }
    @inline(__always) func high(_ x: VC1Row, _ y: VC1Row) -> VC1Row { VC1Row(x[4], y[4], x[5], y[5], x[6], y[6], x[7], y[7]) }
    let a0 = low(b.0, b.4), a1 = high(b.0, b.4), a2 = low(b.1, b.5), a3 = high(b.1, b.5)
    let a4 = low(b.2, b.6), a5 = high(b.2, b.6), a6 = low(b.3, b.7), a7 = high(b.3, b.7)
    let c0 = low(a0, a4), c1 = high(a0, a4), c2 = low(a1, a5), c3 = high(a1, a5)
    let c4 = low(a2, a6), c5 = high(a2, a6), c6 = low(a3, a7), c7 = high(a3, a7)
    return (low(c0, c4), high(c0, c4), low(c1, c5), high(c1, c5), low(c2, c6), high(c2, c6), low(c3, c7), high(c3, c7))
}

/// Inverse transform (Annex A). `block` holds the coefficients by columns; returns the residual by rows and clears `block`.
///
/// The first stage fits into 16 bits by the constraints of the standard. The second one needs 17 bits: it computes half
/// of the sums, which is exact because the even part is even and the rounding constant C8 compensates the odd part.
enum VC1InverseTransform {
    @inline(__always) static func run(_ block: UnsafeMutablePointer<Int16>, wide8: Bool, tall8: Bool) -> VC1Block {
        let rows = UnsafeMutableRawPointer(block).assumingMemoryBound(to: VC1Row.self)
        let d: VC1Block = (rows[0], rows[1], rows[2], rows[3], rows[4], rows[5], rows[6], rows[7])
        for i in 0..<8 { rows[i] = .zero }
        let e: VC1Block
        if wide8 { e = first8(d) } else {
            let l = first4(d.0, d.1, d.2, d.3), r = first4(d.4, d.5, d.6, d.7)
            e = (l.0, l.1, l.2, l.3, r.0, r.1, r.2, r.3)
        }
        let t = vc1Transpose(e)
        if tall8 { return second8(t) }
        let u = second4(t.0, t.1, t.2, t.3), v = second4(t.4, t.5, t.6, t.7)
        return (u.0, u.1, u.2, u.3, v.0, v.1, v.2, v.3)
    }

    @inline(__always) private static func first8(_ d: VC1Block) -> VC1Block {
        let s04 = 12 &* (d.0 &+ d.4) &+ 4, d04 = 12 &* (d.0 &- d.4) &+ 4
        let p26 = 16 &* d.2 &+ 6 &* d.6, q26 = 6 &* d.2 &- 16 &* d.6
        let e0 = s04 &+ p26, e3 = s04 &- p26, e1 = d04 &+ q26, e2 = d04 &- q26
        let o0 = 16 &* d.1 &+ 15 &* d.3 &+ 9 &* d.5 &+ 4 &* d.7
        let o1 = 15 &* d.1 &- 4 &* d.3 &- 16 &* d.5 &- 9 &* d.7
        let o2 = 9 &* d.1 &- 16 &* d.3 &+ 4 &* d.5 &+ 15 &* d.7
        let o3 = 4 &* d.1 &- 9 &* d.3 &+ 15 &* d.5 &- 16 &* d.7
        return ((e0 &+ o0) &>> 3, (e1 &+ o1) &>> 3, (e2 &+ o2) &>> 3, (e3 &+ o3) &>> 3,
                (e3 &- o3) &>> 3, (e2 &- o2) &>> 3, (e1 &- o1) &>> 3, (e0 &- o0) &>> 3)
    }

    @inline(__always) private static func first4(_ a: VC1Row, _ b: VC1Row, _ c: VC1Row, _ d: VC1Row) -> (VC1Row, VC1Row, VC1Row, VC1Row) {
        let s = 17 &* (a &+ c) &+ 4, t = 17 &* (a &- c) &+ 4
        let u = 22 &* b &+ 10 &* d, v = 10 &* b &- 22 &* d
        return ((s &+ u) &>> 3, (t &+ v) &>> 3, (t &- v) &>> 3, (s &- u) &>> 3)
    }

    @inline(__always) private static func second8(_ d: VC1Block) -> VC1Block {
        let s04 = 6 &* (d.0 &+ d.4) &+ 32, d04 = 6 &* (d.0 &- d.4) &+ 32
        let p26 = 8 &* d.2 &+ 3 &* d.6, q26 = 3 &* d.2 &- 8 &* d.6
        let e0 = s04 &+ p26, e3 = s04 &- p26, e1 = d04 &+ q26, e2 = d04 &- q26
        let h35 = (d.3 &+ d.5) &>> 1, h17 = (d.1 &+ d.7) &>> 1
        let o0 = 8 &* d.1 &+ 7 &* d.3 &+ 4 &* d.5 &+ 2 &* d.7 &+ h35
        let o1 = 7 &* d.1 &- 2 &* d.3 &- 8 &* d.5 &- 5 &* d.7 &+ h17
        let o2 = 4 &* d.1 &- 8 &* d.3 &+ 2 &* d.5 &+ 7 &* d.7 &+ h17
        let o3 = 2 &* d.1 &- 5 &* d.3 &+ 7 &* d.5 &- 8 &* d.7 &+ h35
        return ((e0 &+ o0) &>> 6, (e1 &+ o1) &>> 6, (e2 &+ o2) &>> 6, (e3 &+ o3) &>> 6,
                (e3 &- o3) &>> 6, (e2 &- o2) &>> 6, (e1 &- o1) &>> 6, (e0 &- o0) &>> 6)
    }

    @inline(__always) private static func second4(_ a: VC1Row, _ b: VC1Row, _ c: VC1Row, _ d: VC1Row) -> (VC1Row, VC1Row, VC1Row, VC1Row) {
        let s = a &+ c, t = a &- c
        let e = 8 &* s &+ (s &>> 1) &+ 32, f = 8 &* t &+ (t &>> 1) &+ 32
        let u = 11 &* b &+ 5 &* d, v = 5 &* b &- 11 &* d
        return ((e &+ u) &>> 6, (f &+ v) &>> 6, (f &- v) &>> 6, (e &- u) &>> 6)
    }
}

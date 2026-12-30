/// Motion compensation (8.3.6.5): bicubic and bilinear interpolation
enum VC1Motion {
    /// A plane of the reference picture with the true picture size; beyond it the edge pixels are repeated (8.3.2).
    struct Plane {
        let base: UnsafePointer<UInt8>
        let stride: Int
        /// In samples; a color-difference sample is a pair of bytes
        let width: Int, height: Int
    }

    /// Bytes of the scratch memory of a thread: a block with borders in `stride` 48 plus the intermediate rows
    static let scratchSize = 48 * 24 + 16 * 24 * 2 + 64

    @inline(never) private static func repeatEdges(_ p: Plane, x: Int, y: Int, width: Int, height: Int, pairs: Bool, _ out: UnsafeMutablePointer<UInt8>) {
        for row in 0..<height {
            let from = p.base + min(max(y + row, 0), p.height - 1) * p.stride
            let to = out + row * 48
            for column in 0..<width {
                let sx = min(max(x + column, 0), p.width - 1)
                if pairs {
                    to[2 * column] = from[2 * sx]
                    to[2 * column + 1] = from[2 * sx + 1]
                } else {
                    to[column] = from[sx]
                }
            }
        }
    }

    @inline(__always) private static func load16(_ p: UnsafePointer<UInt8>) -> VC1Bytes16 { vc1Load16(p) }
    @inline(__always) private static func load8(_ p: UnsafePointer<UInt8>) -> VC1Row { vc1Load(p) }
    @inline(__always) private static func load(_ p: UnsafePointer<Int16>) -> VC1Row { UnsafeRawPointer(p).loadUnaligned(as: VC1Row.self) }
    @inline(__always) private static func store(_ v: VC1Row, _ p: UnsafeMutablePointer<UInt8>) { vc1Store(vc1Clamp(v), p) }

    /// Bicubic filter for the shift 1, 2 or 3 quarters, without rounding
    @inline(__always) private static func filter(_ shift: Int, _ a: VC1Row, _ b: VC1Row, _ c: VC1Row, _ d: VC1Row) -> VC1Row {
        switch shift {
        case 1: return 53 &* b &+ 18 &* c &- 4 &* a &- 3 &* d
        case 2: return 9 &* (b &+ c) &- (a &+ d)
        default: return 18 &* b &+ 53 &* c &- 3 &* a &- 4 &* d
        }
    }

    /// Second pass of the two-dimensional filter: (sum + 64 - RND) >> 7, where the sum needs more than 16 bits
    @inline(__always) private static func wideFilter(_ shift: Int, _ a: VC1Row, _ b: VC1Row, _ c: VC1Row, _ d: VC1Row, _ round: Int32) -> VC1Row {
        typealias Wide = SIMD4<Int32>
        @inline(__always) func low(_ v: VC1Row) -> Wide { Wide(Int32(v[0]), Int32(v[1]), Int32(v[2]), Int32(v[3])) }
        @inline(__always) func high(_ v: VC1Row) -> Wide { Wide(Int32(v[4]), Int32(v[5]), Int32(v[6]), Int32(v[7])) }
        @inline(__always) func sum(_ a: Wide, _ b: Wide, _ c: Wide, _ d: Wide) -> Wide {
            switch shift {
            case 1: return (53 &* b &+ 18 &* c &- 4 &* a &- 3 &* d &+ round) &>> 7
            case 2: return (9 &* (b &+ c) &- (a &+ d) &+ round) &>> 7
            default: return (18 &* b &+ 53 &* c &- 3 &* a &- 4 &* d &+ round) &>> 7
            }
        }
        let l = unsafeBitCast(sum(low(a), low(b), low(c), low(d)), to: VC1Row.self)
        let h = unsafeBitCast(sum(high(a), high(b), high(c), high(d)), to: VC1Row.self)
        return VC1Row(l[0], l[2], l[4], l[6], h[0], h[2], h[4], h[6])
    }

    /// Luma prediction of a square block of 16 or 8 pixels at (x, y) displaced by `v` (quarter pixels)
    @inline(__always) static func luma(_ p: Plane, x: Int, y: Int, _ v: VC1Vector, size: Int, bilinear: Bool, round: Int,
                                       to out: UnsafeMutablePointer<UInt8>, stride outStride: Int, scratch: UnsafeMutablePointer<UInt8>) {
        let sx = x + Int(v.x) >> 2, sy = y + Int(v.y) >> 2
        let fx = Int(v.x) & 3, fy = Int(v.y) & 3
        var from = p.base + sy * p.stride + sx, stride = p.stride
        if sx < 1 || sy < 1 || sx + size + 2 > p.width || sy + size + 2 > p.height {
            repeatEdges(p, x: sx - 1, y: sy - 1, width: size + 3, height: size + 3, pairs: false, scratch)
            from = UnsafePointer(scratch + 49)
            stride = 48
        }
        if fx | fy == 0 {
            if size == 16 {
                for row in 0..<16 { UnsafeMutableRawPointer(out + row * outStride).storeBytes(of: load16(from + row * stride), as: SIMD16<UInt8>.self) }
            } else {
                for row in 0..<8 {
                    UnsafeMutableRawPointer(out + row * outStride).storeBytes(of: UnsafeRawPointer(from + row * stride).loadUnaligned(as: UInt64.self), as: UInt64.self)
                }
            }
            return
        }
        if bilinear {
            let r = VC1Row(repeating: Int16(8 - round))
            let wa = Int16((4 - fx) * (4 - fy)), wb = Int16(fx * (4 - fy)), wc = Int16((4 - fx) * fy), wd = Int16(fx * fy)
            for column in Swift.stride(from: 0, to: size, by: 8) {
                for row in 0..<size {
                    let s = from + row * stride + column
                    let sum = wa &* load8(s) &+ wb &* load8(s + 1) &+ wc &* load8(s + stride) &+ wd &* load8(s + stride + 1) &+ r
                    store(sum &>> 4, out + row * outStride + column)
                }
            }
            return
        }
        switch (fx, fy) {
        case (0, 1): vertical(1, from, stride, size, round, out, outStride)
        case (0, 2): vertical(2, from, stride, size, round, out, outStride)
        case (0, _): vertical(3, from, stride, size, round, out, outStride)
        case (1, 0): horizontal(1, from, stride, size, round, out, outStride)
        case (2, 0): horizontal(2, from, stride, size, round, out, outStride)
        case (_, 0): horizontal(3, from, stride, size, round, out, outStride)
        case (1, 1): both(1, 1, from, stride, size, round, out, outStride, scratch)
        case (2, 1): both(2, 1, from, stride, size, round, out, outStride, scratch)
        case (_, 1): both(3, 1, from, stride, size, round, out, outStride, scratch)
        case (1, 2): both(1, 2, from, stride, size, round, out, outStride, scratch)
        case (2, 2): both(2, 2, from, stride, size, round, out, outStride, scratch)
        case (_, 2): both(3, 2, from, stride, size, round, out, outStride, scratch)
        case (1, _): both(1, 3, from, stride, size, round, out, outStride, scratch)
        case (2, _): both(2, 3, from, stride, size, round, out, outStride, scratch)
        default: both(3, 3, from, stride, size, round, out, outStride, scratch)
        }
    }

    @inline(__always) private static func vertical(_ f: Int, _ from: UnsafePointer<UInt8>, _ stride: Int, _ size: Int, _ round: Int,
                                                   _ out: UnsafeMutablePointer<UInt8>, _ outStride: Int) {
        // r = 1 - RND
        let r = VC1Row(repeating: Int16((f == 2 ? 8 : 32) - 1 + round)), shift: Int16 = f == 2 ? 4 : 6
        for column in Swift.stride(from: 0, to: size, by: 8) {
            var s = from + column - stride
            var a = load8(s), b = load8(s + stride), c = load8(s + 2 * stride)
            s += 3 * stride
            for row in 0..<size {
                let d = load8(s)
                store((filter(f, a, b, c, d) &+ r) &>> shift, out + row * outStride + column)
                a = b; b = c; c = d
                s += stride
            }
        }
    }

    @inline(__always) private static func horizontal(_ f: Int, _ from: UnsafePointer<UInt8>, _ stride: Int, _ size: Int, _ round: Int,
                                                     _ out: UnsafeMutablePointer<UInt8>, _ outStride: Int) {
        // r = RND
        let r = VC1Row(repeating: Int16((f == 2 ? 8 : 32) - round)), shift: Int16 = f == 2 ? 4 : 6
        for row in 0..<size {
            for column in Swift.stride(from: 0, to: size, by: 8) {
                let s = from + row * stride + column
                store((filter(f, load8(s - 1), load8(s), load8(s + 1), load8(s + 2)) &+ r) &>> shift, out + row * outStride + column)
            }
        }
    }

    @inline(__always) private static func both(_ fx: Int, _ fy: Int, _ from: UnsafePointer<UInt8>, _ stride: Int, _ size: Int, _ round: Int,
                                               _ out: UnsafeMutablePointer<UInt8>, _ outStride: Int, _ scratch: UnsafeMutablePointer<UInt8>) {
        // Vertical first, with a shift of 1 (both halves), 3 (one of them) or 5 (none)
        let shift = fx == 2 ? (fy == 2 ? 1 : 3) : (fy == 2 ? 3 : 5)
        let r = VC1Row(repeating: Int16(1 << (shift - 1) - 1 + round)), s16 = Int16(shift)
        let middle = UnsafeMutableRawPointer(scratch + 48 * 24).assumingMemoryBound(to: Int16.self) // 24 per row
        for column in Swift.stride(from: 0, to: size + 3, by: 8) {
            var s = from + column - 1 - stride
            var a = load8(s), b = load8(s + stride), c = load8(s + 2 * stride)
            s += 3 * stride
            for row in 0..<size {
                let d = load8(s)
                UnsafeMutableRawPointer(middle + row * 24 + column).storeBytes(of: (filter(fy, a, b, c, d) &+ r) &>> s16, as: VC1Row.self)
                a = b; b = c; c = d
                s += stride
            }
        }
        let wide = Int32(64 - round)
        for row in 0..<size {
            for column in Swift.stride(from: 0, to: size, by: 8) {
                let m = UnsafePointer(middle + row * 24 + column)
                store(wideFilter(fx, load(m), load(m + 1), load(m + 2), load(m + 3), wide), out + row * outStride + column)
            }
        }
    }

    /// Bilinear prediction of the 8x8 block of both color-difference planes at (x, y)
    @inline(__always) static func chroma(_ p: Plane, x: Int, y: Int, _ v: VC1Vector, round: Int,
                                         to out: UnsafeMutablePointer<UInt8>, stride outStride: Int, scratch: UnsafeMutablePointer<UInt8>) {
        let sx = x + Int(v.x) >> 2, sy = y + Int(v.y) >> 2
        let fx = v.x & 3, fy = v.y & 3
        var from = p.base + sy * p.stride + 2 * sx, stride = p.stride
        if sx < 0 || sy < 0 || sx + 9 > p.width || sy + 9 > p.height {
            repeatEdges(p, x: sx, y: sy, width: 9, height: 9, pairs: true, scratch)
            from = UnsafePointer(scratch)
            stride = 48
        }
        if fx | fy == 0 {
            for row in 0..<8 { UnsafeMutableRawPointer(out + row * outStride).storeBytes(of: load16(from + row * stride), as: SIMD16<UInt8>.self) }
            return
        }
        // Even bytes are Cb and odd ones Cr; the sums stay below 2^12.
        let r = VC1Row(repeating: Int16(8 - round))
        let wa = (4 - fx) * (4 - fy), wb = fx * (4 - fy), wc = (4 - fx) * fy, wd = fx * fy
        var a = vc1Split(load16(from)), b = vc1Split(load16(from + 2))
        for row in 0..<8 {
            let s = from + (row + 1) * stride
            let c = vc1Split(load16(s)), d = vc1Split(load16(s + 2))
            let u = (wa &* a.0 &+ wb &* b.0 &+ wc &* c.0 &+ wd &* d.0 &+ r) &>> 4
            let v = (wa &* a.1 &+ wb &* b.1 &+ wc &* c.1 &+ wd &* d.1 &+ r) &>> 4
            vc1Store16(vc1Join(u, v), out + row * outStride)
            a = c; b = d
        }
    }

    /// Mean of two predictions, rounded up (8.4.5.3); 16 bytes per row
    @inline(__always) static func average(_ other: UnsafePointer<UInt8>, _ otherStride: Int, into out: UnsafeMutablePointer<UInt8>, _ stride: Int, rows: Int) {
        for row in 0..<rows {
            let p = out + row * stride
            let a = load16(p), b = load16(other + row * otherStride)
            // (a + b + 1) >> 1 without a ninth bit
            vc1Store16((a | b) &- ((a ^ b) &>> 1), p)
        }
    }

    /// Remaps a reference picture for intensity compensation (8.3.8).
    static func compensateIntensity(_ from: VC1Surface, into to: VC1Surface, scale lumaScale: Int, shift lumaShift: Int, rows: Range<Int>) {
        let scale: Int, shift: Int
        if lumaScale == 0 {
            scale = -64
            shift = 255 * 64 - lumaShift * 2 * 64 + (lumaShift > 31 ? 128 * 64 : 0)
        } else {
            scale = lumaScale + 32
            shift = lumaShift * 64 - (lumaShift > 31 ? 64 * 64 : 0)
        }
        // Stays within 16 bits for all values of LUMSCALE and LUMSHIFT
        func map(_ a: UnsafePointer<UInt8>, _ b: UnsafeMutablePointer<UInt8>, _ count: Int, _ offset: Int) {
            let s = Int16(scale), o = VC1Row(repeating: Int16(offset + 32))
            for i in Swift.stride(from: 0, to: count, by: 8) { store((s &* load8(a + i) &+ o) &>> 6, b + i) }
        }
        let bytes = from.stride * 16
        for row in rows {
            map(from.luma + row * bytes, to.luma + row * bytes, bytes, shift)
            map(from.chroma + row * bytes / 2, to.chroma + row * bytes / 2, bytes / 2, 128 * 64 - 128 * scale)
        }
    }
}

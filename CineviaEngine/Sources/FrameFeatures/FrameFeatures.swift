/// Compute kernel of the frame signature for smoothing's cut detection (`FrameSignature` in the engine). Separate module,
/// built with -O even in Debug like the deinterlacer: without optimization the pixel loop took 1.3 ms per 4K frame in
/// the decoder callback (Owner's finding, Debug build 8051163: smoothing switched itself off).
///
/// Only luma is read on a fixed grid (`columns * per` by `lines * per` pixels, not the whole frame): the downscaled
/// image comes from point sampling, the block means and the histogram from that. Downscaling the whole frame
/// (vImage, Metal) reads 8 million values per 4K frame instead of 9216 and would be more expensive.
public enum FrameFeatures {
    public enum ValueKind: Sendable {
        /// one byte per luma value (8 bit, plane 0)
        case eight
        /// 16 bits per value, value in the upper bits (10-bit formats x420, p010 ...)
        case sixteen
        /// BGRA with 8 bit, luma as a weighted sum
        case bgra
        /// RGBA with 16-bit half float per channel (`RGhA`, source format of the processor in highQuality), luma as a
        /// weighted sum of the encoded values (0...1, clipped above)
        case rgbaHalf
    }

    /// Half float (IEEE 754 binary16) as Float, without `Float16` (missing on Intel Macs). Negatives and NaN as 0.
    @inline(__always) static func half(_ h: UInt16) -> Float {
        let e = UInt32(h >> 10) & 0x1f, m = UInt32(h & 0x3ff)
        if h & 0x8000 != 0 || e == 31 { return h & 0x8000 != 0 ? 0 : (m == 0 ? 1 : 0) }
        if e == 0 { return Float(m) / 16_777_216 }  // subnormal: m * 2^-24
        return Float(bitPattern: ((e + 112) << 23) | (m << 13))
    }

    /// Samples `columns * per` by `lines * per` pixels and writes the block means (0...1, row by row, `columns * lines`
    /// values) and the histogram (shares, `slots` values, `slots` a power of two up to 256) to `blocks` and
    /// `histogram`. Grid: point k of an axis with n points lies at `k * length / n + length / (2 n)`.
    public static func luma(base: UnsafeRawPointer, lineGap: Int, width: Int, height: Int, kind: ValueKind,
                            columns: Int, lines: Int, per: Int, slots: Int,
                            blocks: UnsafeMutablePointer<Float>, histogram: UnsafeMutablePointer<Float>) {
        let nx = columns * per, ny = lines * per
        var xs = [Int](repeating: 0, count: nx)
        for k in 0..<nx { xs[k] = min(width - 1, k * width / nx + width / (nx * 2)) }
        var sums = [UInt32](repeating: 0, count: columns * lines)
        var binCounts = [UInt32](repeating: 0, count: slots)
        // Bin from the 8- or 16-bit value: upper bits
        var levels = 0
        while (1 << levels) < slots { levels += 1 }
        let shift8 = 8 - levels, shift16 = 16 - levels
        xs.withUnsafeBufferPointer { xs in
            sums.withUnsafeMutableBufferPointer { sums in
                binCounts.withUnsafeMutableBufferPointer { fz in
                    for k in 0..<ny {
                        let y = min(height - 1, k * height / ny + height / (ny * 2))
                        let line = base + y * lineGap
                        let block = (k / per) * columns
                        switch kind {
                        case .eight:
                            let p = line.assumingMemoryBound(to: UInt8.self)
                            for i in 0..<nx {
                                let v = UInt32(p[xs[i]])
                                sums[block + i / per] &+= v << 8 | v
                                fz[Int(v) >> shift8] &+= 1
                            }
                        case .sixteen:
                            let p = line.assumingMemoryBound(to: UInt16.self)
                            for i in 0..<nx {
                                let v = UInt32(p[xs[i]])
                                sums[block + i / per] &+= v
                                fz[Int(v) >> shift16] &+= 1
                            }
                        case .rgbaHalf:
                            let p = line.assumingMemoryBound(to: UInt16.self)
                            for i in 0..<nx {
                                let o = xs[i] * 4
                                let y = 0.2126 * half(p[o]) + 0.7152 * half(p[o + 1]) + 0.0722 * half(p[o + 2])
                                let l = UInt32(min(1, max(0, y)) * 65535 + 0.5)
                                sums[block + i / per] &+= l
                                fz[Int(l) >> shift16] &+= 1
                            }
                        case .bgra:
                            let p = line.assumingMemoryBound(to: UInt8.self)
                            for i in 0..<nx {
                                let o = xs[i] * 4
                                // 0.0722 B + 0.7152 G + 0.2126 R in 1/65536 (sum 65536), to 16 bits (white 65535)
                                let g = 4732 &* UInt32(p[o]) &+ 46871 &* UInt32(p[o + 1]) &+ 13933 &* UInt32(p[o + 2])
                                let l = (g &* 257) >> 16
                                sums[block + i / per] &+= l
                                fz[Int(l) >> shift16] &+= 1
                            }
                        }
                    }
                }
            }
        }
        // Sums are 16-bit values (8 bit as v * 257)
        let divisor = Float(per * per) * 65535
        for i in 0..<(columns * lines) { blocks[i] = Float(sums[i]) / divisor }
        let n = Float(nx * ny)
        for i in 0..<slots { histogram[i] = Float(binCounts[i]) / n }
    }

    /// Half L1 sum of the histograms and mean absolute block difference of two signatures (arrays of equal length)
    public static func distances(blocksA: [Float], blocksB: [Float], histogramA: [Float], histogramB: [Float])
        -> (histogram: Float, blocks: Float) {
        var h: Float = 0
        let nh = min(histogramA.count, histogramB.count)
        histogramA.withUnsafeBufferPointer { x in
            histogramB.withUnsafeBufferPointer { y in
                for i in 0..<nh { h += abs(x[i] - y[i]) }
            }
        }
        var d: Float = 0
        let nb = min(blocksA.count, blocksB.count)
        blocksA.withUnsafeBufferPointer { x in
            blocksB.withUnsafeBufferPointer { y in
                for i in 0..<nb { d += abs(x[i] - y[i]) }
            }
        }
        return (h / 2, nb == 0 ? 0 : d / Float(nb))
    }
}

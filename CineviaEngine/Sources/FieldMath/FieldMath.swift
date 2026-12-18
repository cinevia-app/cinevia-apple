/// Compute kernel of deinterlacing (`Deinterlacer` in the engine): one field as a full frame per output frame. Separate
/// module, built with -O even in Debug: without optimization the loop takes many times longer per pixel (50 fps at 720x576).
public enum FieldMath {
    /// One field of a plane (8 bits per value; for the chroma plane Cb and Cr alternating) as a full frame in `target`.
    ///
    /// Lines of parity `parity` (0: even lines, top field) come from `current`. The other lines motion-adaptively:
    /// where the line and its two neighbor lines change by at most `threshold` compared with the previous frame
    /// (`before`), the picture is still and the line comes from the other field (weave, full resolution).
    /// Where it moves, from the average of the neighbor lines of the own field (field doubling, no combing).
    /// Without `before` or with `threshold` < 0 average everywhere (pure field doubling).
    /// Returns: number of averaged values (moving pixels).
    public static func field(target: UnsafeMutablePointer<UInt8>, targetStride: Int,
                                current: UnsafePointer<UInt8>, currentStride: Int,
                                before: UnsafePointer<UInt8>?, previousStride: Int,
                                bytesPerRow n: Int, height: Int, parity: Int, threshold: Int) -> Int {
        guard height >= 2, n > 0 else { return 0 }
        var isMoving = 0
        let p = parity & 1
        for y in 0..<height {
            let z = target + y * targetStride
            let own = current + y * currentStride
            if y & 1 == p {
                z.update(from: own, count: n)
                continue
            }
            // Neighbor lines in the own field (at the edge the one that exists)
            let yo = y - 1 >= 0 ? y - 1 : y + 1
            let yu = y + 1 < height ? y + 1 : y - 1
            let a = current + yo * currentStride, c = current + yu * currentStride
            if let before, threshold >= 0 {
                let v = before + y * previousStride
                let va = before + yo * previousStride, vc = before + yu * previousStride
                for x in 0..<n {
                    // still: the missing line and both neighbor lines same as in the previous frame
                    let o = Int(own[x]), d = o - Int(v[x])
                    let present = Int(a[x]) - Int(va[x]), dc = Int(c[x]) - Int(vc[x])
                    if d <= threshold && d >= -threshold && present <= threshold && present >= -threshold && dc <= threshold && dc >= -threshold {
                        z[x] = UInt8(truncatingIfNeeded: o)
                    } else {
                        z[x] = UInt8(truncatingIfNeeded: (Int(a[x]) + Int(c[x]) + 1) >> 1)
                        isMoving += 1
                    }
                }
            } else {
                for x in 0..<n { z[x] = UInt8(truncatingIfNeeded: (Int(a[x]) + Int(c[x]) + 1) >> 1) }
                isMoving += n
            }
        }
        return isMoving
    }
}

import CoreMedia
import CoreVideo
@testable import CineviaEngine
import Testing

/// Cut detection of smoothing (Owner's finding: blended frames at cuts). Synthetic sequences: two areas with a
/// gradient and a moving square, cuts in between, fast motion, a flash, a crossfade. The converter
/// itself needs the frame processor (not in the VM, not in the simulator); what is checked is what it decides per pair and
/// what it then shows at each grid time.
@Suite("Smoothing cut detection")
struct CutTests {
    static let width = 320, height = 180

    /// Area with a horizontal gradient (`reason` to `reason + 0.3`) and a bright square at `x`
    static func image(reason: Float, square x: Int, page: Int = 40, bright: Float = 0.95) -> FrameSignature {
        FrameSignature.off(width: width, height: height) { px, py in
            if px >= x && px < x + page && py >= 70 && py < 70 + page { return bright }
            return reason + 0.3 * Float(px) / Float(width)
        }
    }

    static func verdicts(_ episode: [FrameSignature]) -> [CutDetector.Verdict] {
        var e = CutDetector()
        return zip(episode, episode.dropFirst()).map { e.assess($0, $1) }
    }

    @Test func twoCutsWithMotionBetween() {
        // shot A (dark, square moving right), cut to B (bright, moving left), cut to C (dark, large square)
        var episode: [FrameSignature] = []
        for i in 0..<24 { episode.append(Self.image(reason: 0.1, square: 20 + i * 6)) }
        for i in 0..<24 { episode.append(Self.image(reason: 0.55, square: 260 - i * 6, bright: 0.05)) }
        for i in 0..<24 { episode.append(Self.image(reason: 0.15, square: 40 + i * 4, page: 90)) }
        let u = Self.verdicts(episode)
        // pair i is (i, i+1): the cuts lie between 23/24 and 47/48
        let retried = u.indices.filter { u[$0].retry }
        #expect(u[23] == .cut, "cut A->B: \(u[23])")
        #expect(u[47] == .cut, "cut B->C: \(u[47])")
        // otherwise at most one pair of follow-through right after a cut
        let remaining = retried.filter { $0 != 23 && $0 != 47 }
        #expect(remaining.allSatisfy { [24, 48].contains($0) && u[$0] == .tail }, "otherwise repeated: \(remaining.map { "\($0) \(u[$0])" })")
    }

    @Test func fastMotionIsNotACut() {
        // large square, 30 points per frame (almost a tenth of the width): values high but even
        let episode = (0..<40).map { Self.image(reason: 0.2, square: ($0 * 30) % 260, page: 80) }
        let u = Self.verdicts(episode)
        #expect(u.filter(\.retry).isEmpty, "fast motion repeated:\(u.enumerated().filter { $0.1.retry }.map { "\($0.0) \($0.1)" })")
    }

    @Test func flashIsRepeatedThenInterpolated() {
        // one frame 0.2 brighter (flash, muzzle flash); before and after it the same calm shot
        var episode = (0..<12).map { Self.image(reason: 0.2, square: 100 + $0 * 2) }
        episode[6] = Self.image(reason: 0.4, square: 112, bright: 1)
        let u = Self.verdicts(episode)
        #expect(u[5].retry, "into the flash: \(u[5])")
        #expect(u[6].retry, "out of the flash: \(u[6])")
        #expect(u[7] == .interpolate && u[8] == .interpolate, "afterwards again: \(u[7]) \(u[8])")
        #expect(u.enumerated().filter { $0.1.retry }.map(\.0) == [5, 6], "\(u)")
    }

    @Test func crossfadeStaysInterpolated() {
        // 24 frames crossfading from A to B: every pair changes little, the processor renders the fade smoothly
        let a = Self.image(reason: 0.1, square: 40), b = Self.image(reason: 0.55, square: 220, bright: 0.05)
        var episode = (0..<8).map { _ in a }
        for i in 1...24 {
            let t = Float(i) / 24
            episode.append(FrameSignature(blocks: zip(a.blocks, b.blocks).map { $0 * (1 - t) + $1 * t },
                                      histogram: zip(a.histogram, b.histogram).map { $0 * (1 - t) + $1 * t }))
        }
        episode += (0..<8).map { _ in b }
        let u = Self.verdicts(episode)
        #expect(u.allSatisfy { $0 == .interpolate }, "\(u.enumerated().filter { $0.1.retry }.map { "\($0.0) \($0.1)" })")
    }

    @Test func afterSeekingWithoutHistory() {
        var e = CutDetector()
        let a = Self.image(reason: 0.1, square: 40), b = Self.image(reason: 0.6, square: 200, bright: 0.05)
        for _ in 0..<5 { _ = e.assess(a, a) }
        #expect(e.assess(a, b) == .cut)
        e.reset()
        #expect(!e.inCut)
        #expect(e.median == e.thresholds.medianMin)
        // without a signature (format not readable): interpolate as before
        #expect(e.assess(nil, b) == .interpolate)
    }

    /// At a cut every grid time before b shows the old frame; the times are the same as without a cut
    @Test func planAtCutRepeatsWithSameGrid() {
        let source = CMTime(value: 1001, timescale: 24000), off = CMTime(value: 1001, timescale: 60000)
        let a = CMTimeMultiply(source, multiplier: 100), b = CMTimeMultiply(source, multiplier: 101)
        let times = FrameRateConverter.gridTimes(a: a, b: b, outputDuration: off)
        #expect(times.count >= 2 && times.count <= 3, "\(times.count) grid times per 23.976 frame at 59.94")
        let normal = FrameRateConverter.plan(times, retry: false)
        let cut = FrameRateConverter.plan(times, retry: true)
        #expect(normal.contains { if case .between = $0.1 { return true } else { return false } }, "interpolated frames without a cut: \(normal)")
        #expect(cut.allSatisfy { $0.1 == .sourceA }, "only the old frame at the cut: \(cut)")
        #expect(cut.map(\.0) == normal.map(\.0), "grid unchanged")
        // consecutive intervals yield a gapless grid with equal spacing
        var all: [CMTime] = []
        for k in 100..<124 {
            let z = FrameRateConverter.gridTimes(a: CMTimeMultiply(source, multiplier: Int32(k)),
                                                  b: CMTimeMultiply(source, multiplier: Int32(k + 1)), outputDuration: off)
            all += FrameRateConverter.plan(z, retry: k % 5 == 0).map(\.0)
        }
        let distances = zip(all, all.dropFirst()).map { CMTimeSubtract($1, $0) }
        #expect(distances.allSatisfy { CMTimeCompare($0, off) == 0 }, "even: \(Set(distances.map(\.seconds)))")
    }

    // MARK: Signature from real buffers

    static func buffer(_ type: OSType, width: Int = 64, height: Int = 36, fill: (UnsafeMutableRawPointer, Int, Int, Int) -> Void) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, type, nil, &pb)
        guard let pb else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        if CVPixelBufferIsPlanar(pb), let p = CVPixelBufferGetBaseAddressOfPlane(pb, 0) {
            fill(p, CVPixelBufferGetBytesPerRowOfPlane(pb, 0), width, height)
        } else if let p = CVPixelBufferGetBaseAddress(pb) {
            fill(p, CVPixelBufferGetBytesPerRow(pb), width, height)
        }
        return pb
    }

    @Test func signatureFrom8And10BitAndBGRA() throws {
        // left half dark, right half bright
        let eight = try #require(Self.buffer(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) { p, line, b, h in
            for y in 0..<h { for x in 0..<b { p.storeBytes(of: UInt8(x < b / 2 ? 32 : 224), toByteOffset: y * line + x, as: UInt8.self) } }
        })
        let isTenBit = try #require(Self.buffer(kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange) { p, line, b, h in
            for y in 0..<h { for x in 0..<b { p.storeBytes(of: UInt16(x < b / 2 ? 32 : 224) << 8, toByteOffset: y * line + x * 2, as: UInt16.self) } }
        })
        let bgra = try #require(Self.buffer(kCVPixelFormatType_32BGRA) { p, line, b, h in
            for y in 0..<h { for x in 0..<b { for k in 0..<4 { p.storeBytes(of: UInt8(x < b / 2 ? 32 : 224), toByteOffset: y * line + x * 4 + k, as: UInt8.self) } } }
        })
        // RGhA (highQuality): half float per channel, 32/255 and 224/255 as binary16
        func half(_ f: Float) -> UInt16 {
            let bits = f.bitPattern
            let e = Int((bits >> 23) & 0xff) - 127 + 15
            return UInt16(e << 10) | UInt16((bits >> 13) & 0x3ff)
        }
        let rgha = try #require(Self.buffer(kCVPixelFormatType_64RGBAHalf) { p, line, b, h in
            for y in 0..<h { for x in 0..<b { for k in 0..<4 {
                p.storeBytes(of: half(x < b / 2 ? 32 / 255 : 224 / 255), toByteOffset: y * line + x * 8 + k * 2, as: UInt16.self)
            } } }
        })
        for (name, pb) in [("8 Bit", eight), ("10 Bit", isTenBit), ("BGRA", bgra), ("RGhA", rgha)] {
            let s = try #require(FrameSignature.off(pb), "\(name) readable")
            #expect(abs(s.blocks[0] - 32 / 255) < 0.01, "\(name) left \(s.blocks[0])")
            #expect(abs(s.blocks[FrameSignature.columns - 1] - 224 / 255) < 0.01, "\(name) right \(s.blocks[FrameSignature.columns - 1])")
            #expect(abs(s.medium - 128 / 255) < 0.01, "\(name) mean \(s.medium)")
            #expect(abs(s.histogram.reduce(0, +) - 1) < 0.001)
        }
        // same frames: difference 0; left/right swapped: blocks maximal, histogram equal
        let s8 = try #require(FrameSignature.off(eight)), s10 = try #require(FrameSignature.off(isTenBit))
        #expect(FrameComparison(s8, s10).value < 0.01)
        var mirrored = s8
        mirrored.blocks = (0..<FrameSignature.lines).flatMap { z in s8.blocks[(z * FrameSignature.columns)..<((z + 1) * FrameSignature.columns)].reversed() }
        let v = FrameComparison(s8, mirrored)
        #expect(v.histogram < 0.001 && v.blocks > 0.6, "\(v)")
    }
}

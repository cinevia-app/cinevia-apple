import Foundation

/// Memory of a decoded picture: luma and interleaved color difference (NV12), dimensions rounded up to macroblocks.
final class VC1Surface: @unchecked Sendable {
    let mbWidth: Int, mbHeight: Int
    /// Bytes per row of both planes
    let stride: Int
    let luma: UnsafeMutablePointer<UInt8>
    let chroma: UnsafeMutablePointer<UInt8>
    /// Vector per macroblock for direct mode of the B pictures before this one
    let vectors: UnsafeMutablePointer<VC1Vector>
    private let memory: UnsafeMutableRawPointer

    init(mbWidth: Int, mbHeight: Int) {
        self.mbWidth = mbWidth
        self.mbHeight = mbHeight
        stride = (mbWidth * 16 + 63) & ~63
        let count = stride * mbHeight * 24
        memory = .allocate(byteCount: count, alignment: 64)
        memory.initializeMemory(as: UInt8.self, repeating: 128, count: count)
        luma = memory.assumingMemoryBound(to: UInt8.self)
        chroma = luma + stride * mbHeight * 16
        vectors = .allocate(capacity: mbWidth * mbHeight)
        vectors.initialize(repeating: .zero, count: mbWidth * mbHeight)
    }

    deinit {
        memory.deallocate()
        vectors.deallocate()
    }

    func copyPixels(from other: VC1Surface) {
        memory.copyMemory(from: other.memory, byteCount: stride * mbHeight * 24)
    }
}

/// Hands surfaces out and takes them back when nobody holds them any more.
final class VC1SurfacePool: @unchecked Sendable {
    private let lock = NSLock()
    private var free: [VC1Surface] = []

    func take(mbWidth: Int, mbHeight: Int) -> VC1SurfaceLease {
        let surface = lock.withLock { () -> VC1Surface? in
            free.removeAll { $0.mbWidth != mbWidth || $0.mbHeight != mbHeight }
            return free.popLast()
        }
        return VC1SurfaceLease(surface: surface ?? VC1Surface(mbWidth: mbWidth, mbHeight: mbHeight), pool: self)
    }

    fileprivate func giveBack(_ surface: VC1Surface) {
        lock.withLock { if free.count < 8 { free.append(surface) } }
    }
}

final class VC1SurfaceLease: Sendable {
    let surface: VC1Surface
    private let pool: VC1SurfacePool

    init(surface: VC1Surface, pool: VC1SurfacePool) {
        self.surface = surface
        self.pool = pool
    }

    deinit { pool.giveBack(surface) }
}

/// A decoded picture in display order
public struct VC1Frame: Sendable {
    public let width: Int, height: Int
    /// The number passed to `VC1Decoder.decode` with the packet of this picture
    public let tag: Int64
    /// The number of the packet that made this picture due: its own for a B picture, the one of the next anchor for an
    /// anchor. nil at the end of the stream. Its decoding time is the display time of this picture.
    public internal(set) var releaseTag: Int64?
    /// The picture was damaged; missing parts were taken from the previous one.
    public let isDamaged: Bool
    let lease: VC1SurfaceLease
    let rangeMapY: Int?, rangeMapUV: Int?

    /// Copies the picture into an NV12 buffer (8 bits, video range as coded).
    public func copy(luma: UnsafeMutablePointer<UInt8>, lumaStride: Int, chroma: UnsafeMutablePointer<UInt8>, chromaStride: Int) {
        let s = lease.surface
        for y in 0..<height { Self.copyRow(s.luma + y * s.stride, luma + y * lumaStride, width, rangeMapY) }
        for y in 0..<(height + 1) / 2 { Self.copyRow(s.chroma + y * s.stride, chroma + y * chromaStride, (width + 1) & ~1, rangeMapUV) }
    }

    /// Range mapping (6.2.15.1) applies to the output only, not to the reference pictures.
    private static func copyRow(_ from: UnsafeMutablePointer<UInt8>, _ to: UnsafeMutablePointer<UInt8>, _ count: Int, _ range: Int?) {
        guard let range else {
            to.update(from: from, count: count)
            return
        }
        for x in 0..<count { to[x] = UInt8(clamping: ((Int(from[x]) - 128) * (range + 9) + 4) >> 3 + 128) }
    }
}

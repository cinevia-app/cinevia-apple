import CoreVideo
import Foundation
import IOSurface

/// Counts the smoothing pools (finding f657137: holders 95-110 MB, but remainder 608 MB). The pools (decoder, compact
/// input, target buffers, compact output) do not report a size; their buffers are IOSurfaces. Every place that gets a
/// buffer from a pool reports it here.
///
/// Counted are the surfaces that are **still alive** (weak reference to the IOSurface), split into in use (someone
/// holds the buffer, `IOSurfaceIsInUse`) and free (lies in the pool). Up to Engine 22 it counted the distinct surfaces
/// of
/// the last 10 s; if a pool keeps allocating new ones and freeing old ones, that gave a multiple (in the VM target pool
/// 1.3 GB with a 697 MB process), and `rest_without_pools_mb` became negative.
final class PoolCounter: @unchecked Sendable {
    private let lock = NSLock()
    private final class Entry {
        weak var flaeche: IOSurface?
        let bytes: Int
        let format: OSType
        init(_ s: IOSurface, bytes: Int, format: OSType) { flaeche = s; self.bytes = bytes; self.format = format }
    }
    private var pools: [String: [UInt32: Entry]] = [:]
    /// Per pool: how many surfaces were newly added in total (allocations; if it grows during playback, the pool keeps
    /// allocating)
    private var new: [String: Int] = [:]
    private var sinceCleanup = 0

    func observe(_ name: String, _ pb: CVPixelBuffer) {
        guard let s = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() else { return }
        let id = IOSurfaceGetID(s)
        lock.withLock {
            if let e = pools[name]?[id], e.flaeche === s { return }
            pools[name, default: [:]][id] = Entry(s, bytes: IOSurfaceGetAllocSize(s), format: CVPixelBufferGetPixelFormatType(pb))
            new[name, default: 0] += 1
            sinceCleanup += 1
            if sinceCleanup > 200 { cleanup(); sinceCleanup = 0 }
        }
    }

    /// Under lock: forget dead surfaces
    private func cleanup() {
        for k in pools.keys { pools[k] = pools[k]?.filter { $0.value.flaeche != nil } }
    }

    struct Status {
        var pools: [FrameRateConverter.Memory.BufferHolder] = []
        /// IOSurface ID -> bytes of all living surfaces (for the union with the holders)
        var surfaces: [UInt32: Int] = [:]
    }

    func snapshot() -> Status {
        lock.withLock {
            cleanup()
            var st = Status()
            for (name, e) in pools.sorted(by: { $0.key < $1.key }) {
                var h = FrameRateConverter.Memory.BufferHolder(name: name)
                var formats: [String: Int] = [:]
                var bytes = 0, freeBytes = 0
                for (id, x) in e {
                    guard let s = x.flaeche else { continue }
                    h.count += 1; bytes += x.bytes
                    if !IOSurfaceIsInUse(s) { h.freeSpace += 1; freeBytes += x.bytes }
                    formats[DecoderProbe.fourCC(x.format), default: 0] += 1
                    st.surfaces[id] = x.bytes
                }
                h.mb = (Double(bytes) / 1_048_576 * 10).rounded() / 10
                h.freeMB = (Double(freeBytes) / 1_048_576 * 10).rounded() / 10
                h.new = new[name] ?? 0
                h.formats = formats.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
                st.pools.append(h)
            }
            return st
        }
    }
}

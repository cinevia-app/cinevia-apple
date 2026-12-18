import CoreVideo
import Foundation
import IOSurface

/// Free buffers of the own pools volatile (task Engine 24, item 3; lever from offen.md 1a (1)).
///
/// IOSurface buffers count fully in the footprint even when they lie free in the pool (Engine 22); on testmac that was
/// 61 MB in the four pools in finding 556e014-4. Set volatile (`IOSurfaceSetPurgeable` volatile) they no longer count
/// (`MemoryRegionsTests.purgeableInFootprint`: footprint +0.1 instead of +128 MB) and the kernel may take their
/// pages away under memory pressure.
///
/// - Only the own pools (compact input, target, compact output): only this code takes their buffers out, so it can
///   set them non-volatile again while doing so. VideoToolbox fills the decoder pool itself (no hook when taking out).
/// - **Taking out and sweeping under one lock:** free means `IOSurfaceIsInUse` false; a buffer is only put into use
///   again here, so nobody can take it out between check and set. A volatile buffer is never in use.
/// - **Emptied by the kernel** (`kIOSurfacePurgeableEmpty` when setting non-volatile): the kernel recreates the pages on
///   the next write (content undefined). All three pools are pure targets (conversion or processor write the whole
///   frame), so the buffer is thereby recreated; another buffer from the pool would add nothing. Counted in
///   `flushed`, the cost (page faults on write) shows in the conversion or processor time.
/// - Sweeping happens when taking out, at most every `sweepIntervalS` per pool (cost: one `IOSurfaceIsInUse` per free
///   surface, a state change once per trip into the pool and back), and from `sweepAll` (pause, resting).
///
/// `SMOOTHING_POOL_VOLATILE=0` switches it off (comparison, default on; rationale in docs/offen.md 1b).
final class VolatilePools: @unchecked Sendable {
    static var preset: Bool { ProcessInfo.processInfo.environment["SMOOTHING_POOL_VOLATILE"] != "0" }
    static let sweepIntervalS = 0.1
    /// States from IOSurfaceTypes.h (the macros do not reach Swift)
    static let fixed: UInt32 = 0          // kIOSurfacePurgeableNonVolatile
    static let volatile: UInt32 = 1     // kIOSurfacePurgeableVolatile
    static let empty: UInt32 = 2          // kIOSurfacePurgeableEmpty
    static let unchanged: UInt32 = 3  // kIOSurfacePurgeableKeepCurrent

    let on: Bool
    private let lock = NSLock()
    private final class Entry {
        weak var flaeche: IOSurface?
        let bytes: Int
        var volatile = false
        init(_ s: IOSurface) { flaeche = s; bytes = IOSurfaceGetAllocSize(s) }
    }
    private var pools: [String: [UInt32: Entry]] = [:]
    private var swept: [String: UInt64] = [:]

    struct Status: Sendable, Codable, Equatable {
        /// State changes: set volatile, non-volatile again when taken out, of those emptied by the kernel
        var isSet = 0
        var fixed = 0
        var flushed = 0
        /// Currently volatile per pool (count, MB)
        var count: [String: Int] = [:]
        var mb: [String: Double] = [:]
        var mbTotal: Double { mb.values.reduce(0, +) }
    }
    private var counter = Status()

    init(on: Bool = VolatilePools.preset) { self.on = on }

    /// Buffer from an own pool: set non-volatile (if it was volatile), sweeping the pool's free ones in the process
    func fetch(_ name: String, _ pool: CVPixelBufferPool) -> CVPixelBuffer? {
        lock.withLock {
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pb)
            guard on, let pb, let s = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() else { return pb }
            let id = IOSurfaceGetID(s)
            if let e = pools[name]?[id], e.flaeche === s {
                if e.volatile { fixed(e, s) }
            } else {
                pools[name, default: [:]][id] = Entry(s)
            }
            let now = DispatchTime.now().uptimeNanoseconds
            if now &- (swept[name] ?? 0) >= UInt64(Self.sweepIntervalS * 1e9) {
                swept[name] = now
                sweep(name)
            }
            return pb
        }
    }

    /// Sweep all pools (pause, resting, when reading the statistics)
    func sweepAll() {
        guard on else { return }
        lock.withLock { for n in pools.keys { sweep(n) } }
    }

    /// Under lock
    private func fixed(_ e: Entry, _ s: IOSurface) {
        var old: UInt32 = 0
        IOSurfaceSetPurgeable(s, Self.fixed, &old)
        e.volatile = false
        counter.fixed += 1
        if old == Self.empty { counter.flushed += 1 }
    }

    /// Under lock: free surfaces volatile, forget dead ones
    private func sweep(_ name: String) {
        guard var p = pools[name] else { return }
        for (id, e) in p {
            guard let s = e.flaeche else { p[id] = nil; continue }
            if !e.volatile, !IOSurfaceIsInUse(s) {
                var old: UInt32 = 0
                IOSurfaceSetPurgeable(s, Self.volatile, &old)
                e.volatile = true
                counter.isSet += 1
            }
        }
        pools[name] = p
    }

    func snapshot() -> Status {
        lock.withLock {
            var st = counter
            for (name, p) in pools {
                var n = 0, bytes = 0
                for e in p.values where e.volatile && e.flaeche != nil { n += 1; bytes += e.bytes }
                st.count[name] = n
                st.mb[name] = (Double(bytes) / 1_048_576 * 10).rounded() / 10
            }
            return st
        }
    }

    /// For tests: the state the kernel leaves after memory pressure cannot be reproduced (no call empties a specific
    /// surface); `state` reads it without changing it
    static func state(_ pb: CVPixelBuffer) -> UInt32? {
        guard let s = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() else { return nil }
        var old: UInt32 = 0
        IOSurfaceSetPurgeable(s, Self.unchanged, &old)
        return old
    }
}

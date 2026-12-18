import Darwin
import Foundation

/// Process memory per area (task Engine 22, item 2): what lies outside the counted holders and pools
/// (finding f657137: remainder around 600 MB, 219 MB without smoothing), read from the process itself instead of guessed.
///
/// Two sources, both without Instruments:
/// - **Ledger** from `task_vm_info`: `phys_footprint` (the Activity Monitor number), of which anonymous memory
///   (`internal`), compressed, and the tagged accounts the kernel attributes to its own graphics, media and neural
///   memory (`ledger_tag_*_footprint`). IOSurfaces and Metal buffers the process owns end up there, even when they
///   are not mapped (decoder pool, target pool, processor internals).
/// - **Regions** by tag (`mach_vm_region_recurse`): per area (malloc, IOSurface, IOAccelerator/Metal, CoreMedia,
///   images, stack, ...) dirty and swapped-out pages (what counts as footprint) and resident.
///
/// The sum of the regions does not equal the footprint: tagged ownership without a mapping is missing from the regions,
/// and the kernel counts mapped IOSurfaces via their account, not as anonymous memory. That is why both are listed.
public struct MemoryRegions: Sendable, Codable, Equatable {
    public struct ByteRange: Sendable, Codable, Equatable {
        public var name: String
        /// Dirty and swapped-out/compressed pages (MB): the part that counts in the footprint
        public var mb: Double
        public var residentMB: Double
        public var regions: Int
    }

    public var footprintMB = 0.0
    public var footprintPeakMB = 0.0
    /// Anonymous memory (malloc, stacks, mapped private pages) and compressed
    public var internalMB = 0.0
    public var compressedMB = 0.0
    /// Tagged ownership (IOSurface/Metal, media, Neural Engine), including the compressed share
    public var graphicsMB = 0.0
    public var mediaMB = 0.0
    public var neuralMB = 0.0
    /// Non-volatile purgeable memory (Metal heaps, CoreImage caches, IOSurfaces): counts in the footprint but is not a
    /// separate block on top. What the process has mapped is also in `internalValue` (with a graphics tag in `grafik`); only
    /// owned, unmapped memory is added here alone. That is why intern + grafik + purgeable is larger than the
    /// footprint (`MemoryRegionsTests.purgeableInFootprint`, finding 556e014-4).
    public var purgeableMB = 0.0
    /// Purgeable memory marked volatile: does not count in the footprint (the kernel may discard it)
    public var purgeableVolatileMB = 0.0
    /// Regions by tag, largest first
    public var ranges: [ByteRange] = []
    /// Duration of the measurement (walking the regions), ms
    public var measurementMs = 0.0

    /// Area of a tag (`VM_MEMORY_*` from mach/vm_statistics.h)
    static func range(tag: UInt32) -> String {
        switch Int32(tag) {
        case 0: return "without_tag"
        case VM_MEMORY_MALLOC, VM_MEMORY_MALLOC_SMALL, VM_MEMORY_MALLOC_LARGE, VM_MEMORY_MALLOC_HUGE, VM_MEMORY_REALLOC,
             VM_MEMORY_MALLOC_TINY, VM_MEMORY_MALLOC_LARGE_REUSABLE, VM_MEMORY_MALLOC_LARGE_REUSED, VM_MEMORY_MALLOC_NANO,
             VM_MEMORY_MALLOC_MEDIUM, VM_MEMORY_MALLOC_PROB_GUARD:
            return "malloc"
        case VM_MEMORY_IOSURFACE: return "iosurface"
        case VM_MEMORY_IOACCELERATOR: return "ioaccelerator"
        case VM_MEMORY_IOKIT: return "iokit"
        case VM_MEMORY_VIDEOBITSTREAM, VM_MEMORY_CM_XPC, VM_MEMORY_CM_RPC, VM_MEMORY_CM_MEMORYPOOL, VM_MEMORY_CM_READCACHE,
             VM_MEMORY_CM_CRABS, VM_MEMORY_CM_REGWARP, VM_MEMORY_CM_HLS:
            return "coremedia"
        case VM_MEMORY_AUDIO, VM_MEMORY_EAR_DECODER: return "audio"
        case VM_MEMORY_CGIMAGE, VM_MEMORY_COREIMAGE, VM_MEMORY_IMAGEIO, VM_MEMORY_COLORSYNC: return "images"
        case VM_MEMORY_COREGRAPHICS, VM_MEMORY_COREGRAPHICS_DATA, VM_MEMORY_COREGRAPHICS_SHARED,
             VM_MEMORY_COREGRAPHICS_FRAMEBUFFERS, VM_MEMORY_COREGRAPHICS_BACKINGSTORES, VM_MEMORY_COREGRAPHICS_XALLOC,
             VM_MEMORY_LAYERKIT, VM_MEMORY_COREUI, VM_MEMORY_COREUIFILE, VM_MEMORY_COREUI_CACHED_IMAGE_DATA, VM_MEMORY_APPKIT,
             VM_MEMORY_ATS:
            return "ui"
        case VM_MEMORY_NEURAL: return "neural"
        case VM_MEMORY_STACK, VM_MEMORY_GUARD: return "stack"
        case VM_MEMORY_DYLIB, VM_MEMORY_DYLD, VM_MEMORY_DYLD_MALLOC, VM_MEMORY_SWIFT_RUNTIME, VM_MEMORY_SWIFT_METADATA,
             VM_MEMORY_OBJC_DISPATCHERS, VM_MEMORY_OS_ALLOC_ONCE, VM_MEMORY_LIBDISPATCH, VM_MEMORY_FOUNDATION:
            return "runtime"
        case VM_MEMORY_ACCELERATE, VM_MEMORY_GLSL, VM_MEMORY_OPENCL: return "compute"
        default: return "other_\(tag)"
        }
    }

    /// Measures now (walking the regions: around 1-5 ms for a few thousand regions; do not call under a hot lock)
    public static func measure() -> MemoryRegions {
        let t0 = DispatchTime.now().uptimeNanoseconds
        var s = MemoryRegions()
        let mb = { (b: Double) in (b / 1_048_576 * 10).rounded() / 10 }
        var info = task_vm_info_data_t()
        var n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) }
        }
        if r == KERN_SUCCESS {
            s.footprintMB = mb(Double(info.phys_footprint))
            s.footprintPeakMB = mb(Double(info.ledger_phys_footprint_peak))
            s.internalMB = mb(Double(info.internal))
            s.compressedMB = mb(Double(info.compressed))
            s.graphicsMB = mb(Double(info.ledger_tag_graphics_footprint + info.ledger_tag_graphics_footprint_compressed))
            s.mediaMB = mb(Double(info.ledger_tag_media_footprint + info.ledger_tag_media_footprint_compressed))
            s.neuralMB = mb(Double(info.ledger_tag_neural_footprint + info.ledger_tag_neural_footprint_compressed))
            s.purgeableMB = mb(Double(info.ledger_purgeable_nonvolatile + info.ledger_purgeable_novolatile_compressed))
            s.purgeableVolatileMB = mb(Double(info.ledger_purgeable_volatile + info.ledger_purgeable_volatile_compressed))
        }
        let page = Double(getpagesize())
        struct Sum { var dirty = 0.0; var resident = 0.0; var regions = 0 }
        var per: [String: Sum] = [:]
        // `vm_region_recurse_64` instead of `mach_vm_region_recurse`: the latter is missing from the iOS and tvOS SDK
        var address: vm_address_t = 0
        var depth: natural_t = 0   // stays 0: no submaps
        var steps = 0
        while steps < 100_000 {
            steps += 1
            var size: vm_size_t = 0
            var ri = vm_region_submap_info_data_64_t()
            var c = mach_msg_type_number_t(MemoryLayout<vm_region_submap_info_data_64_t>.size / MemoryLayout<natural_t>.size)
            let kr = withUnsafeMutablePointer(to: &ri) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(c)) {
                    vm_region_recurse_64(mach_task_self_, &address, &size, &depth, $0, &c)
                }
            }
            guard kr == KERN_SUCCESS else { break }
            // Do not walk submaps (shared library cache): thousands of regions, hardly any own pages; their share of
            // the footprint is in the ledger `internalValue`
            if ri.is_submap != 0 { address += size; continue }
            // Shared mappings (shared library cache, files) count only with their own pages
            let dirty: Double
            switch Int32(ri.share_mode) {
            case SM_PRIVATE, SM_COW, SM_PRIVATE_ALIASED, SM_LARGE_PAGE:
                dirty = Double(ri.pages_dirtied) + Double(ri.pages_swapped_out)
            default:
                dirty = ri.external_pager != 0 ? 0 : Double(ri.pages_dirtied) + Double(ri.pages_swapped_out)
            }
            let name = range(tag: ri.user_tag)
            per[name, default: Sum()].dirty += dirty * page
            per[name, default: Sum()].resident += Double(ri.pages_resident) * page
            per[name, default: Sum()].regions += 1
            address += size
        }
        s.ranges = per.map { ByteRange(name: $0.key, mb: mb($0.value.dirty), residentMB: mb($0.value.resident), regions: $0.value.regions) }
            .filter { $0.mb >= 0.1 || $0.residentMB >= 1 }
            .sorted { $0.mb > $1.mb || ($0.mb == $1.mb && $0.name < $1.name) }
        s.measurementMs = (Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6 * 100).rounded() / 100
        return s
    }

    private static let buffer = Buffer()
    private final class Buffer: @unchecked Sendable {
        let lock = NSLock()
        var last: (time: Double, value: MemoryRegions)?
    }

    /// Like `measure()`, but at most once per `intervalS` (diagnostics and HUD ask often)
    public static func measureBuffered(intervalS: Double = 1) -> MemoryRegions {
        let now = ProcessInfo.processInfo.systemUptime
        if let z = buffer.lock.withLock({ buffer.last }), now - z.time < intervalS { return z.value }
        let w = measure()
        buffer.lock.withLock { buffer.last = (now, w) }
        return w
    }

    /// MB of an area (0 if it does not exist)
    public func mb(_ name: String) -> Double { ranges.first { $0.name == name }?.mb ?? 0 }

    /// One line for logs and engine-probe
    public var line: String {
        var t = String(format: "footprint %.1f MB (peak %.1f): internal %.1f, compressed %.1f, graphics %.1f, media %.1f, neural %.1f, purgeable %.1f (volatile %.1f)",
                       footprintMB, footprintPeakMB, internalMB, compressedMB, graphicsMB, mediaMB, neuralMB, purgeableMB,
                       purgeableVolatileMB)
        t += "; regions: " + ranges.prefix(10).map { String(format: "%@ %.1f", $0.name, $0.mb) }.joined(separator: ", ")
        return t + String(format: " (%.1f ms)", measurementMs)
    }
}

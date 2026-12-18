import CoreMedia
import CoreVideo
import Foundation
import IOSurface
import Testing
import VideoToolbox
@testable import CineviaEngine

/// Memory per region (task Engine 22, item 2): where do frame buffers, pools and decoders end up in the footprint?
@Suite("Memory per region", .serialized)
struct MemoryRegionsTests {
    @Test func measureReturnsRegions() {
        Timing.observe()
        let s = MemoryRegions.measure()
        print("REGIONS: " + s.line)
        #expect(s.footprintMB > 0)
        #expect(s.mb("malloc") > 0)
        #expect(s.measurementMs < Timing.limit(100, underLoad: 500), "\(s.measurementMs) ms, \(Timing.loadText)")
    }

    /// Where do IOSurface frame buffers from a pool count, written as by the decoder?
    @Test func iosurfaceBuffersInFootprint() throws {
        let before = MemoryRegions.measure()
        var pool: CVPixelBufferPool?
        let attrs: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_64RGBAHalf,
                                    kCVPixelBufferWidthKey as String: 1920, kCVPixelBufferHeightKey as String: 1080,
                                    kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary,
                                    kCVPixelBufferMetalCompatibilityKey as String: true]
        CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool)
        let p = try #require(pool)
        var buffer: [CVPixelBuffer] = []
        for _ in 0..<10 {
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, p, &pb)
            let b = try #require(pb)
            CVPixelBufferLockBaseAddress(b, [])
            memset(CVPixelBufferGetBaseAddress(b), 0x3c, CVPixelBufferGetDataSize(b))
            CVPixelBufferUnlockBaseAddress(b, [])
            buffer.append(b)
        }
        let used = MemoryRegions.measure()
        buffer.removeAll()
        let freeSpace = MemoryRegions.measure()
        CVPixelBufferPoolFlush(p, [.excessBuffers])
        let flushed = MemoryRegions.measure()
        func d(_ a: MemoryRegions, _ b: MemoryRegions) -> String {
            String(format: "footprint %+.1f, internal %+.1f, graphics %+.1f, media %+.1f, iosurface %+.1f, untagged %+.1f",
                   b.footprintMB - a.footprintMB, b.internalMB - a.internalMB, b.graphicsMB - a.graphicsMB, b.mediaMB - a.mediaMB,
                   b.mb("iosurface") - a.mb("iosurface"), b.mb("without_tag") - a.mb("without_tag"))
        }
        print("IOSURFACE 10x RGhA 1080p (158 MB) allocated: " + d(before, used))
        print("IOSURFACE back in the pool: " + d(before, freeSpace))
        print("IOSURFACE after flush: " + d(before, flushed))
        print("REGIONS allocated: " + used.line)
        MeasurementRun.check(used.footprintMB - before.footprintMB > 140,
                        String(format: "10 written RGhA buffers count in the footprint: %+.1f MB (> 140)",
                               used.footprintMB - before.footprintMB))
    }

    /// Finding 556e014-4: does `purgeable` (ledger purgeable non-volatile) count in the footprint, and twice with `internalValue`
    /// or `grafik`? Allocate and write 128 MB each, then set volatile; the deltas show which account grows.
    @Test func purgeableInFootprint() throws {
        let mb128 = 128 * 1_048_576
        func d(_ a: MemoryRegions, _ b: MemoryRegions) -> String {
            String(format: "footprint %+.1f, internal %+.1f, purgeable %+.1f, graphics %+.1f, iosurface %+.1f, ioaccelerator %+.1f",
                   b.footprintMB - a.footprintMB, b.internalMB - a.internalMB, b.purgeableMB - a.purgeableMB, b.graphicsMB - a.graphicsMB,
                   b.mb("iosurface") - a.mb("iosurface"), b.mb("ioaccelerator") - a.mb("ioaccelerator"))
        }
        // 1. Purgeable vm_allocate (like Metal heaps and CoreImage caches underneath)
        var a0 = MemoryRegions.measure()
        var adr: vm_address_t = 0
        #expect(vm_allocate(mach_task_self_, &adr, vm_size_t(mb128), VM_FLAGS_ANYWHERE | VM_FLAGS_PURGABLE) == KERN_SUCCESS)
        memset(UnsafeMutableRawPointer(bitPattern: adr), 0x5a, mb128)
        let a1 = MemoryRegions.measure()
        var state = VM_PURGABLE_VOLATILE
        vm_purgable_control(mach_task_self_, adr, VM_PURGABLE_SET_STATE, &state)
        let a2 = MemoryRegions.measure()
        print("PURGEABLE vm 128 MB written: " + d(a0, a1))
        print("PURGEABLE vm set volatile: " + d(a0, a2))
        vm_deallocate(mach_task_self_, adr, vm_size_t(mb128))
        let nonVolatile = a1.footprintMB - a0.footprintMB, volatile = a2.footprintMB - a0.footprintMB
        // 2. IOSurface without pool (like decoder and target buffers)
        a0 = MemoryRegions.measure()
        let w = 4096, h = mb128 / (4096 * 4)
        let f = try #require(IOSurfaceCreate([kIOSurfaceWidth: w, kIOSurfaceHeight: h, kIOSurfaceBytesPerElement: 4,
                                              kIOSurfacePixelFormat: kCVPixelFormatType_32BGRA] as CFDictionary))
        IOSurfaceLock(f, [], nil)
        memset(IOSurfaceGetBaseAddress(f), 0x5a, IOSurfaceGetAllocSize(f))
        IOSurfaceUnlock(f, [], nil)
        let s1 = MemoryRegions.measure()
        var old: UInt32 = 0
        IOSurfaceSetPurgeable(f, 1, &old)   // kIOSurfacePurgeableVolatile
        let s2 = MemoryRegions.measure()
        print("PURGEABLE IOSurface 128 MB written: " + d(a0, s1))
        print("PURGEABLE IOSurface set volatile: " + d(a0, s2))
        withExtendedLifetime(f) {}
        print("PURGEABLE balance: footprint - internal - purgeable - graphics - media - neural - compressed = "
              + String(format: "%.1f MB", s1.footprintMB - s1.internalMB - s1.purgeableMB - s1.graphicsMB - s1.mediaMB - s1.neuralMB - s1.compressedMB))
        MeasurementRun.check(nonVolatile > 100, String(format: "non-volatile purgeable memory counts in the footprint: %+.1f MB (> 100)", nonVolatile))
        MeasurementRun.check(volatile < 20, String(format: "once set volatile it no longer counts: %+.1f MB (< 20)", volatile))
    }

    /// The smoothing path at 1080p without a processor (VM): decoder 420v, compact input, target pool, compact output.
    /// Footprint, regions and pools per stage; shows what stays in the pools after the flow.
    @Test func smoothingPath1080p() async throws {
        let images = try StallTests.h264(count: 144, w: 1920, h: 1080)
        let mock = StallTests.Mock(hangAt: nil)
        // Let the encoder's source frames be released first, otherwise the footprint drops during the measurement
        try await Task.sleep(for: .milliseconds(1500))
        var levels: [(String, MemoryRegions, FrameRateConverter.Memory?)] = []
        levels.append(("before", MemoryRegions.measure(), nil))
        var w: FrameRateConverter? = try StallTests.converter(images, mock)
        levels.append(("set_up", MemoryRegions.measure(), w!.statsSnapshot.memory))
        // Like the renderer: the last 24 output frames stay held, older ones go back
        var output: [CMSampleBuffer] = []
        for part in stride(from: 0, to: images.count, by: 24) {
            try await StallTests.drive(w!, images[part..<min(part + 24, images.count)], output: &output)
            if output.count > 24 { output.removeFirst(output.count - 24) }
        }
        levels.append(("in_flow", MemoryRegions.measure(), w!.statsSnapshot.memory))
        try await StallTests.complete(w!, output: &output)
        output.removeAll()
        levels.append(("picked_up", MemoryRegions.measure(), w!.statsSnapshot.memory))
        try await Task.sleep(for: .milliseconds(2000))
        levels.append(("idle_2_s", MemoryRegions.measure(), w!.statsSnapshot.memory))
        let decoderPool = w!.statsSnapshot.decoderPoolDrain
        print("PATH cleared: \(w!.statsSnapshot.poolsCleared) (\(w!.statsSnapshot.poolsClearedReason ?? "-")), decoder pool: \(decoderPool ?? "-")")
        w!.idle = true
        try await Task.sleep(for: .milliseconds(100))
        levels.append(("rest", MemoryRegions.measure(), w!.statsSnapshot.memory))
        let ids = w!.poolCounter.snapshot().surfaces
        w!.invalidate()
        weak var weak = w
        w = nil
        try await Task.sleep(for: .milliseconds(700))
        levels.append(("approved", MemoryRegions.measure(), nil))
        print("PATH converter still there after release: \(weak != nil)")
        func alive() -> [String: Int] {
            var per: [String: Int] = [:]
            for id in ids.keys { if let f = IOSurfaceLookup(id) { per[DecoderProbe.fourCC(IOSurfaceGetPixelFormat(f)), default: 0] += 1 } }
            return per
        }
        print("PATH pool surfaces still alive after release: \(alive()) of \(ids.count)")
        try await Task.sleep(for: .milliseconds(3000))
        levels.append(("nach_3_s", MemoryRegions.measure(), nil))
        print("PATH still alive after 3 s: \(alive())")
        let base = levels[0].1
        for (name, b, sp) in levels {
            var t = String(format: "PATH %-12@ footprint %+7.1f  iosurface %+7.1f  purgeable %+7.1f  malloc %+6.1f  graphics %+6.1f  media %+6.1f",
                           name, b.footprintMB - base.footprintMB, b.mb("iosurface") - base.mb("iosurface"),
                           b.purgeableMB - base.purgeableMB, b.mb("malloc") - base.mb("malloc"), b.graphicsMB - base.graphicsMB,
                           b.mediaMB - base.mediaMB)
            if let sp {
                t += String(format: "  holder %.1f, with_pools %.1f, rest_without_pools %.1f; ", sp.uniqueMB, sp.withPoolsMB, sp.remainderWithoutPoolsMB)
                t += sp.pools.map { "\($0.name) \($0.count)/\($0.mb) (free \($0.freeSpace)/\($0.freeMB), new \($0.new))" }.joined(separator: ", ")
            }
            print(t)
        }
        let flow = levels[2].1, freeSpace = levels[7].1
        MeasurementRun.check(flow.footprintMB - base.footprintMB > 20,
                        String(format: "the path holds frame buffers: %+.1f MB (> 20)", flow.footprintMB - base.footprintMB))
        // The kernel frees released surfaces with a delay (in the VM still 350 MB after release, 3.5 MB after 3 s)
        MeasurementRun.check(freeSpace.footprintMB - base.footprintMB < 40,
                        String(format: "3 s after invalidate little remains: %+.1f MB (< 40)", freeSpace.footprintMB - base.footprintMB))
        // Idle (1.5 s without access): free buffers released, only the held ones remain
        let empty = try #require(levels[3].2), still = try #require(levels[4].2)
        let freeBefore = empty.pools.reduce(0.0) { $0 + $1.freeMB }, freeAfter = still.pools.reduce(0.0) { $0 + $1.freeMB }
        print(String(format: "PATH free in the pools: dequeued %.1f MB, after idle %.1f MB", freeBefore, freeAfter))
        // Own pools (input, compact, target) always empty. `clearPools` only reaches the decoder pool if the session
        // names the pool it outputs from (hardware decoder). In the VM (software decoder, no AppleM2ScalerParavirtDriver)
        // it names a side pool without IOSurface; the decoder holds the 34 free output surfaces (about 100 MB) internally
        // until the session ends (after invalidate 0 alive, footprint +1 MB). Task Engine 28, item 5; docs/offen.md 1f.
        // The test was last green only in full runs (check run 25: decoder 2 surfaces after idle); on its own it has been
        // red since session 27, even on the state it came with (7bec7c8).
        let own = still.pools.filter { $0.name != "decoder" }.reduce(0.0) { $0 + $1.freeMB }
        let decoderFree = still.pools.first { $0.name == "decoder" }?.freeMB ?? 0
        #expect(own < 40, "after idle \(own) MB are still free in input, compact and target")
        if decoderPool?.hasSuffix("the decoder holds them") == true {
            // Hardware decoder (finding 11, Apple TV): the flush reaches the pool, the decoder still holds its surfaces
            print("PATH decoder pool \(decoderPool ?? "-"): \(decoderFree) MB free until the end of the session")
        } else if decoderPool?.hasPrefix("purged") == true {
            #expect(decoderFree < 40, "Decoder pool cleared, but still \(decoderFree) MB free")
        } else {
            #expect(decoderPool?.hasPrefix("not reachable") == true, "Decoder pool: \(decoderPool ?? "-")")
            print("PATH decoder pool \(decoderPool ?? "-"): \(decoderFree) MB free until the end of the session")
        }
        #expect(still.withPoolsMB < empty.withPoolsMB - 100)
    }

    /// Does a VTPixelTransferSession hold on to the surfaces of its targets after the pool has released them?
    @Test func transferSessionKeepsTargets() throws {
        func pool(_ f: OSType) throws -> CVPixelBufferPool {
            var p: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, [kCVPixelBufferPixelFormatTypeKey as String: f, kCVPixelBufferWidthKey as String: 1920,
                                               kCVPixelBufferHeightKey as String: 1080,
                                               kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary,
                                               kCVPixelBufferMetalCompatibilityKey as String: true] as CFDictionary, &p)
            return try #require(p)
        }
        let source = try pool(kCVPixelFormatType_64RGBAHalf)
        var target: CVPixelBufferPool! = try pool(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        var ts: VTPixelTransferSession?
        VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &ts)
        var t: VTPixelTransferSession! = try #require(ts)
        ts = nil
        var ids: [UInt32] = []
        var held: [CVPixelBuffer] = []
        for _ in 0..<20 { try autoreleasepool {
            var q: CVPixelBuffer?, z: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, source, &q)
            CVPixelBufferPoolCreatePixelBuffer(nil, target, &z)
            let qq = try #require(q), zz = try #require(z)
            #expect(VTPixelTransferSessionTransferImage(t, from: qq, to: zz) == noErr)
            ids.append(IOSurfaceGetID(CVPixelBufferGetIOSurface(zz)!.takeUnretainedValue()))
            held.append(zz)
        } }
        held.removeAll()
        CVPixelBufferPoolFlush(target, [.excessBuffers])
        let immediately = ids.filter { IOSurfaceLookup($0) != nil }.count
        Thread.sleep(forTimeInterval: 0.5)
        let afterFlush = ids.filter { IOSurfaceLookup($0) != nil }.count
        VTPixelTransferSessionInvalidate(t)
        Thread.sleep(forTimeInterval: 0.5)
        let afterInvalidate = ids.filter { IOSurfaceLookup($0) != nil }.count
        var x: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, target, &x); x = nil
        CVPixelBufferPoolFlush(target, [.excessBuffers])
        let afterCreation = ids.filter { IOSurfaceLookup($0) != nil }.count
        target = nil
        Thread.sleep(forTimeInterval: 0.5)
        let withoutPool = ids.filter { IOSurfaceLookup($0) != nil }.count
        t = nil
        Thread.sleep(forTimeInterval: 0.5)
        let withoutSession = ids.filter { IOSurfaceLookup($0) != nil }.count
        print("TRANSFER: after creation and flush \(afterCreation), without pool \(withoutPool), session released \(withoutSession)")
        // Finding in the VM: 20, 20, 0 (only releasing the session gives up the surfaces; hence `clearPool` with a new session)
        MeasurementRun.check(withoutSession == 0, "Surfaces still alive after releasing the session: \(withoutSession) (expected 0)")
        // Cross-check without transfer: the same pool buffers only created and written
        let without = try pool(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        var ids2: [UInt32] = []
        for _ in 0..<20 {
            var z: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, without, &z)
            let zz = try #require(z)
            CVPixelBufferLockBaseAddress(zz, []); memset(CVPixelBufferGetBaseAddressOfPlane(zz, 0), 7, 1000); CVPixelBufferUnlockBaseAddress(zz, [])
            ids2.append(IOSurfaceGetID(CVPixelBufferGetIOSurface(zz)!.takeUnretainedValue()))
        }
        CVPixelBufferPoolFlush(without, [.excessBuffers])
        Thread.sleep(forTimeInterval: 0.5)
        print("TRANSFER cross-check without transfer: \(Set(ids2).count) surfaces, after flush \(ids2.filter { IOSurfaceLookup($0) != nil }.count) alive")
        print("TRANSFER: 20 targets, right after flush \(immediately), after 0.5 s \(afterFlush) alive, after invalidating the session \(afterInvalidate)")
    }

    /// Does the session's cache grow during the flow when the pool ages out old buffers and creates new ones?
    @Test func transferSessionInFlowWithAging() throws {
        func pool(_ f: OSType, alter: Double? = nil) throws -> CVPixelBufferPool {
            var p: CVPixelBufferPool?
            let pa: [String: Any] = alter.map { [kCVPixelBufferPoolMaximumBufferAgeKey as String: $0] } ?? [:]
            CVPixelBufferPoolCreate(nil, pa as CFDictionary, [kCVPixelBufferPixelFormatTypeKey as String: f, kCVPixelBufferWidthKey as String: 1920,
                                               kCVPixelBufferHeightKey as String: 1080,
                                               kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary,
                                               kCVPixelBufferMetalCompatibilityKey as String: true] as CFDictionary, &p)
            return try #require(p)
        }
        let source = try pool(kCVPixelFormatType_64RGBAHalf), target = try pool(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, alter: 0.1)
        var ts: VTPixelTransferSession?
        VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &ts)
        let t = try #require(ts)
        var q: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, source, &q)
        let qq = try #require(q)
        var ids = Set<UInt32>()
        for _ in 0..<20 {
            var held: [CVPixelBuffer] = []
            for _ in 0..<3 {
                var z: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, target, &z)
                let zz = try #require(z)
                #expect(VTPixelTransferSessionTransferImage(t, from: qq, to: zz) == noErr)
                ids.insert(IOSurfaceGetID(CVPixelBufferGetIOSurface(zz)!.takeUnretainedValue()))
                held.append(zz)
            }
            held.removeAll()
            Thread.sleep(forTimeInterval: 0.3)   // longer than the maximum age: the pool releases them at the next creation
        }
        let alive = ids.filter { IOSurfaceLookup($0) != nil }.count
        print("TRANSFER-FLOW: \(ids.count) surfaces created (pool needs 3), of which alive \(alive)")
        // In the VM: 6 of 6, also over 20 rounds; the cache does not grow without limit during the flow. A measurement
        // like the footprints (`MeasurementRun.check`, logged in CI): under external load (release build alongside) more
        // surfaces were alive, the pool's aging depends on the clock
        MeasurementRun.check(alive <= 8, "\(alive) of \(ids.count) surfaces alive (<= 8), \(Timing.loadText)")
        withExtendedLifetime(t) {}
    }
}

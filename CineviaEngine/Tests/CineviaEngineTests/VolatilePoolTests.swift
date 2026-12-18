import CoreMedia
import CoreVideo
import Foundation
import IOSurface
import Testing
@testable import CineviaEngine

/// Task Engine 24, item 3: free buffers of our own pools volatile, fixed again when taken out.
@Suite("Volatile pools", .serialized)
struct VolatilePoolTests {
    /// Pool like the compact path (1080p 420v, IOSurface, Metal)
    static func pool(_ format: OSType = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) throws -> CVPixelBufferPool {
        var pool: CVPixelBufferPool?
        let attrs: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: format,
                                    kCVPixelBufferWidthKey as String: 1920, kCVPixelBufferHeightKey as String: 1080,
                                    kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary,
                                    kCVPixelBufferMetalCompatibilityKey as String: true]
        CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool)
        return try #require(pool)
    }

    static func write(_ b: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(b, [])
        for e in 0..<max(1, CVPixelBufferGetPlaneCount(b)) {
            let n = CVPixelBufferGetBytesPerRowOfPlane(b, e) * CVPixelBufferGetHeightOfPlane(b, e)
            memset(CVPixelBufferGetBaseAddressOfPlane(b, e), 0x5a, n)
        }
        CVPixelBufferUnlockBaseAddress(b, [])
    }

    /// Free buffers become volatile (no longer count), taken-out ones fixed; buffers in use stay fixed
    @Test func freeVolatileUsedFixed() throws {
        let p = try Self.pool()
        let f = VolatilePools(on: true)
        var used: [CVPixelBuffer] = []
        for _ in 0..<16 {
            let b = try #require(f.fetch("compact", p))
            Self.write(b)
            used.append(b)
        }
        let full = MemoryRegions.measure()
        // Ten back into the pool (no reference left except in the pool)
        let ids = Set(used.suffix(10).compactMap { CVPixelBufferGetIOSurface($0).map { IOSurfaceGetID($0.takeUnretainedValue()) } })
        used.removeLast(10)
        f.sweepAll()
        let st = f.snapshot()
        let volatile = MemoryRegions.measure()
        print(String(format: "VOLATILE: 16 x 420v 1080p, 10 back: %d volatile (%.1f MB), footprint %.1f -> %.1f MB (%+.1f)",
                     st.count["compact"] ?? 0, st.mb["compact"] ?? 0, full.footprintMB, volatile.footprintMB,
                     volatile.footprintMB - full.footprintMB))
        #expect(st.count["compact"] == 10, "the ten free ones, not the six in use")
        #expect(st.isSet == 10)
        MeasurementRun.check(volatile.footprintMB - full.footprintMB < -20,
                        String(format: "ten free 420v buffers (about 30 MB) no longer count: %+.1f MB (< -20)",
                               volatile.footprintMB - full.footprintMB))
        for b in used { #expect(VolatilePools.state(b) == VolatilePools.fixed) }
        // Take out again: the same surfaces come back fixed
        var wieder: [CVPixelBuffer] = []
        for _ in 0..<10 { wieder.append(try #require(f.fetch("compact", p))) }
        let reusedIDs = Set(wieder.compactMap { CVPixelBufferGetIOSurface($0).map { IOSurfaceGetID($0.takeUnretainedValue()) } })
        let st2 = f.snapshot()
        #expect(reusedIDs == ids, "the pool returns the free surfaces")
        for b in wieder { #expect(VolatilePools.state(b) == VolatilePools.fixed) }
        #expect(st2.fixed == 10)
        #expect(st2.count["compact"] == 0)
        MeasurementRun.check(st2.flushed == 0, "without memory pressure the kernel empties nothing: \(st2.flushed) emptied")
    }

    @Test func whenOffEverythingStaysFixed() throws {
        let p = try Self.pool()
        let f = VolatilePools(on: false)
        var b: [CVPixelBuffer] = []
        for _ in 0..<6 { b.append(try #require(f.fetch("target", p))) }
        b.removeAll()
        f.sweepAll()
        let c = try #require(f.fetch("target", p))
        #expect(VolatilePools.state(c) == VolatilePools.fixed)
        #expect(f.snapshot().isSet == 0)
    }

    /// Cost per take-out in flow (like the compact path: ring of 24 in use, per frame one back and one out), on
    /// versus off; the clock at 59.94 has 16.7 ms per frame
    @Test func costsInFlow() throws {
        func run(_ on: Bool) throws -> (meanUs: Double, maxUs: Double, isSet: Int) {
            let p = try Self.pool()
            let f = VolatilePools(on: on)
            var ring: [CVPixelBuffer] = []
            var sum = 0.0, highest = 0.0
            let n = 1500
            for i in 0..<n {
                // CPU time of the thread (taking out is synchronous and single-threaded; on the busy runner the wall
                // clock also counted the wait for a core)
                let t = Timing.threadTime()
                let b = try #require(f.fetch("compact", p))
                let us = (Timing.threadTime() - t) * 1e6
                if i >= 100 { sum += us; highest = max(highest, us) }
                ring.append(b)
                if ring.count > 24 { ring.removeFirst() }
                // Burst as in the feeder: every 50 frames 12 back at once
                if i % 50 == 49 { ring.removeFirst(12) }
                // Time passes as in flow (shortened) so that the sweep (at most every 100 ms) kicks in
                Thread.sleep(forTimeInterval: 0.001)
            }
            return (sum / Double(n - 100), highest, f.snapshot().isSet)
        }
        let off = try run(false), on = try run(true)
        print(String(format: "COST per take-out (CPU time): off %.1f us (max %.0f), on %.1f us (max %.0f), %d set volatile, ",
                     off.meanUs, off.maxUs, on.meanUs, on.maxUs, on.isSet) + Timing.loadText)
        #expect(on.isSet > 0)
        #expect(on.meanUs < 500, "far below one clock tick (16.7 ms)")
    }

    /// The real path with a processor mock: output as without, counters run, after the flow the free buffers lie
    /// volatile
    @Test func converterWithMock() async throws {
        let images = try StallTests.h264(count: 96)
        let mock = StallTests.Mock(hangAt: nil)
        let w = try StallTests.converter(images, mock)
        #expect(w.volatile.on == VolatilePools.preset)
        var output: [CMSampleBuffer] = []
        try await StallTests.drive(w, images, output: &output)
        try await StallTests.complete(w, output: &output)
        let middle = w.statsSnapshot.memory
        output.removeAll()
        let sp = w.statsSnapshot.memory
        print("CONVERTER VOLATILE: on \(sp.volatilePoolsOn), \(sp.volatilePoolsMB) MB, set \(sp.volatileSet), "
              + "fixed \(sp.volatileFixed), emptied \(sp.volatileEmptied); pools "
              + sp.pools.map { "\($0.name) \($0.count)/\($0.mb) free \($0.freeSpace) volatile \($0.volatile)/\($0.volatileMB)" }
                .joined(separator: ", ") + "; set during flow \(middle.volatileSet)")
        #expect(mock.count >= 40)
        if sp.volatilePoolsOn {
            #expect(sp.volatileSet > 0)
            #expect(sp.volatileFixed > 0, "during flow volatile buffers came back into use")
            #expect(sp.volatilePoolsMB > 0, "after the flow free buffers lie volatile")
            #expect(sp.pools.first { $0.name == "decoder" }?.volatile ?? 0 == 0, "decoder pool stays untouched")
        }
    }
}

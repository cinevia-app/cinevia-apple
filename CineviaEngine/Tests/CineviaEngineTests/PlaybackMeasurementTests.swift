import Foundation
import Testing
@testable import CineviaEngine

@Suite("Playback measurements")
struct PlaybackMeasurementTests {
    @Test func perSecondValuesFromTwoSnapshots() {
        var a = PlaybackCounter.Status()
        a.requested = 10_000_000; a.preserved = 9_000_000; a.requestsDone = 3; a.requestNs = 300_000_000
        a.demuxNs = 1_000_000_000; a.demuxWaitNs = 400_000_000; a.demuxBytes = 20 << 20; a.fullNs = 0; a.frameStarvation = 2
        var n = a
        // One second: 12 MB requested, 8 MB received (2 requests of 50 ms each), 10 MiB payload in 300 ms, of which 100 ms
        // waiting for the network, 500 ms sleep because of full queues
        n.requested += 12_000_000; n.preserved += 8_000_000; n.requestsDone += 2; n.requestNs += 100_000_000
        n.requestNsMax = 60_000_000; n.open = 2; n.pendingBytes = 8 << 20
        n.demuxNs += 300_000_000; n.demuxWaitNs += 100_000_000; n.demuxBytes += 10 << 20
        n.fullNs += 500_000_000; n.frameStarvation += 5; n.networkBuffered = 12 << 20; n.networkBufferedInFlight = 4 << 20
        var e = PlaybackMeter.Engine(position: 61.23, state: "playing")
        e.hitches = 2; e.hitchMs = 1500; e.discarded = 7; e.aheadBlocks = 3; e.blockMB = 4
        let w = PlaybackMeter.values(e, old: a, new: n, dt: 1, cpu: 42.4, droppedBefore: 4)
        #expect(w.requestedMbit == 96)
        #expect(w.receivedMbit == 64)
        #expect(w.requests == 2 && w.requestMs == 50 && w.requestMsMax == 60)
        #expect(w.open == 2 && w.pendingMB == 8)
        #expect(w.demuxMsPerMB == 20)       // 200 ms of pure compute time for 10 MiB
        #expect(w.demuxMBs == 10)
        #expect(w.networkWaitMs == 100 && w.fullMs == 500 && w.frameStarvation == 5)
        #expect(w.networkBufferMB == 12 && w.networkInFlightMB == 4)
        #expect(w.discarded == 7 && w.droppedLastSecond == 3)
        #expect(w.cpu == 42)
        #expect(w.line.contains("netz_er_mbit=64.0") && w.line.contains("demux_ms_je_mb=20.00") && w.line.contains("hitch=2"))
        #expect(w.display.count == 7)
    }

    @Test func noDataNoDemuxRate() {
        let a = PlaybackCounter.Status()
        let w = PlaybackMeter.values(PlaybackMeter.Engine(position: 0, state: "loading"), old: a, new: a, dt: 1, cpu: nil,
                                       droppedBefore: nil)
        #expect(w.demuxMsPerMB == nil && w.requestMs == nil && w.droppedLastSecond == nil)
        #expect(w.line.contains("demux_ms_je_mb=-"))
    }

    @Test func firstCallWithoutValues() {
        var m = PlaybackMeter()
        let e = PlaybackMeter.Engine(position: 1, state: "playing")
        #expect(m.measure(e, snapshot: .init(), now: 10, cpuTime: 1, requestNsMax: 0) == nil)
        let w = m.measure(e, snapshot: .init(), now: 11, cpuTime: 1.5, requestNsMax: 0)
        #expect(w?.cpu == 50)
    }
}

/// `AnnexB.split` with memchr (Engine 52) yields the same as the previous byte-by-byte search
@Suite("Annex B fast equals slow")
struct AnnexBFastTests {
    static func slow(_ b: [UInt8]) -> [Range<Int>] {
        var starts: [(code: Int, payload: Int)] = []
        var i = 0
        let n = b.count
        while i + 2 < n {
            if b[i] == 0, b[i + 1] == 0 {
                if b[i + 2] == 1 { starts.append((i, i + 3)); i += 3; continue }
                if b[i + 2] == 0, i + 3 < n, b[i + 3] == 1 { starts.append((i, i + 4)); i += 4; continue }
            }
            i += 1
        }
        var out: [Range<Int>] = []
        for (k, s) in starts.enumerated() {
            var end = k + 1 < starts.count ? starts[k + 1].code : n
            while end > s.payload, b[end - 1] == 0 { end -= 1 }
            if end > s.payload { out.append(s.payload..<end) }
        }
        return out
    }

    @Test func equalRanges() {
        var g = SystemRandomNumberGenerator()
        let cases: [[UInt8]] = [
            [], [0], [0, 0, 1], [0, 0, 1, 5], [0, 0, 0, 1, 9, 0, 0, 1, 7], [0, 0, 0, 0, 1, 3, 0, 0], [1, 0, 0, 1, 0, 0, 1, 1],
            [0, 0, 1, 0, 0, 1], [0, 0, 1, 0, 1], [5, 0, 0, 0, 1],
        ]
        for f in cases { #expect(AnnexB.split(f) == Self.slow(f), "\(f)") }
        // random data with many zeros and ones (frequent start codes, edge cases at the boundaries)
        for _ in 0..<500 {
            let n = Int.random(in: 0..<200, using: &g)
            let b = (0..<n).map { _ in [0, 0, 0, 1, UInt8.random(in: 0...255, using: &g)].randomElement(using: &g)! }
            #expect(AnnexB.split(b) == Self.slow(b))
        }
    }
}

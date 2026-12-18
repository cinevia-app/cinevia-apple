import CoreMedia
import Foundation
import Testing
@testable import CineviaEngine

/// Clock mock (docs/offen.md 0s (1)): display at 60, 120 and 50 Hz vs. content at 23.976, 24, 25, 29.97 and 50i.
/// Finding on the Mac (120 Hz, Running Man as DVD): content 25, consumed 25, shown 20.9, dropped 5 per second.
struct CadenceTests {
    static let show: [Double] = [60, 120, 50]
    /// 50i: 50 fields per second, 50 frames after deinterlacing
    static let contents: [Double] = [24000.0 / 1001, 24, 25, 30000.0 / 1001, 50]

    /// Frames on an exact grid are dropped on no display that ticks at least as fast as the content,
    /// regardless of how the display rounds and where its tick lies (phase). So the engine's grid is not the cause.
    @Test func gridWithoutDropping() {
        for hz in Self.show {
            for content in Self.contents where content <= hz + 0.01 {
                for rounding in Cadence.Rounding.allCases {
                    for phase in stride(from: 0.0, to: 1 / hz, by: 1 / hz / 7) {
                        let e = Cadence.simulate(Cadence.raster(rate: content, count: Int(content * 10)), hz: hz, phase: phase,
                                                 rounding: rounding)
                        #expect(e.discarded == 0, "\(hz) Hz, \(content)/s, \(rounding), phase \(phase)")
                    }
                }
            }
        }
    }

    /// Pattern in ticks: 25 at 120 Hz is 4.8 ticks per frame, i.e. four times 5 and once 4 (spread 3.3 ms, visible
    /// as a slight judder); at 100 Hz 4 ticks each, at 50 Hz 2 ticks each, without spread.
    @Test func patternAndSpread() {
        let f = Cadence.simulate(Cadence.raster(rate: 25, count: 250), hz: 120, phase: 0.001)
        print("CADENCE 25 at 120 Hz: \(f.statsSnapshot.pattern), sequence \(f.statsSnapshot.episode), spread \(f.statsSnapshot.spreadMs) ms")
        #expect(f.statsSnapshot.pattern == "5:199 4:50" || f.statsSnapshot.pattern.hasPrefix("5:"), "\(f.statsSnapshot.pattern)")
        #expect(abs(f.statsSnapshot.spreadMs - 3.33) < 0.2)
        #expect(!f.statsSnapshot.isUniform(hz: 120))
        for (hz, ticks) in [(100.0, "4"), (50.0, "2")] {
            let g = Cadence.simulate(Cadence.raster(rate: 25, count: 250), hz: hz, phase: 0.001)
            #expect(g.discarded == 0)
            #expect(g.statsSnapshot.pattern == "\(ticks):249", "\(hz) Hz: \(g.statsSnapshot.pattern)")
            #expect(g.statsSnapshot.spreadMs < 0.01)
            #expect(g.statsSnapshot.isUniform(hz: hz))
        }
        // 24p at 120 Hz: 5 ticks each; 23.976 at 119.88 Hz likewise
        #expect(Cadence.simulate(Cadence.raster(rate: 24, count: 240), hz: 120, phase: 0.0003).statsSnapshot.pattern == "5:239")
        let movie = Cadence.simulate(Cadence.raster(rate: 24000.0 / 1001, count: 240), hz: 120000.0 / 1001, phase: 0.0003)
        #expect(movie.statsSnapshot.pattern == "5:239")
        // 23.976 at 60 Hz: 3:2 cadence (2.5 ticks per frame), spread 8.3 ms
        let nf = Cadence.simulate(Cadence.raster(rate: 24000.0 / 1001, count: 240), hz: 60, phase: 0.0003)
        #expect(nf.discarded == 0)
        #expect(nf.statsSnapshot.spreadMs > 7)
    }

    /// Which faults drop 5 of 25 frames per second (Owner's finding), and which do not.
    @Test func reproduceFinding() {
        let images = Cadence.raster(rate: 25, count: 250)
        // (1) timestamps with jitter up to 8 ms (rounding to 90 kHz, field anchor): at 120 Hz no dropping, only spread
        var jitter = images
        for i in jitter.indices { jitter[i].pts += Double((i * 7919) % 17 - 8) / 1000 }
        let z = Cadence.simulate(jitter, hz: 120, phase: 0.002)
        #expect(z.discarded == 0)
        // (2) field instead of frame timestamps: every frame twice (20 ms each): at 120 Hz no dropping of the fields
        let fields = Cadence.raster(rate: 50, count: 500)
        #expect(Cadence.simulate(fields, hz: 120, phase: 0.002).discarded == 0)
        // (3) decoding just before the time (ready 2 ms before, composition needs 4 ms): frame arrives one tick later,
        //     nothing is dropped, but the sequence judders
        let tight = images.map { Cadence.Frame(pts: $0.pts, ready: $0.pts - 0.002) }
        let k = Cadence.simulate(tight, hz: 120, phase: 0.001, leadIn: 0.004)
        #expect(k.discarded == 0)
        // (4) the display takes a new frame only every sixth tick (composition at 20 Hz): exactly the finding,
        //     20 shown and 5 dropped per second
        let six = Cadence.simulate(images, hz: 120, phase: 0.001, onlyEveryNth: 6)
        let s = Double(images.count) / 25
        print("CADENCE every 6th tick: shown \(Double(six.wasShown) / s)/s, dropped \(Double(six.discarded) / s)/s")
        #expect(abs(Double(six.discarded) / s - 5) < 0.2)
        #expect(abs(Double(six.wasShown) / s - 20) < 0.2)
        // ... and at 100 Hz (a multiple of 25) with every fourth take nothing dropped
        #expect(Cadence.simulate(images, hz: 100, phase: 0.001, onlyEveryNth: 4).discarded == 0)
        // (5) frame ready only after its time (decoding takes longer than a frame interval): dropped
        let late = images.enumerated().map { i, b in Cadence.Frame(pts: b.pts, ready: i % 5 == 4 ? b.pts + 0.045 : b.pts - 0.01) }
        // (the last one has no successor and arrives late)
        #expect(Cadence.simulate(late, hz: 120, phase: 0.001).discarded == 49)
    }

    @Test func displayRate() {
        func r(_ content: Double, _ maxHz: Double, fixed: [Double]? = nil) -> Double? {
            Cadence.displayRate(content: content, maxHz: maxHz, fixed: fixed).map { ($0 * 1000).rounded() / 1000 }
        }
        #expect(r(25, 120) == 100)
        #expect(r(25, 60) == 50)
        #expect(r(50, 120) == 100)
        #expect(r(24, 120) == 120)
        #expect(r(24000.0 / 1001, 120) == 119.88)
        #expect(r(30000.0 / 1001, 120) == 119.88)
        #expect(r(60000.0 / 1001, 120) == 119.88)
        #expect(r(24000.0 / 1001, 60) == 47.952)
        #expect(r(30, 24) == nil)
        // fixed rates (display without ProMotion): only what is available
        #expect(r(25, 60, fixed: [60]) == nil)
        #expect(r(25, 60, fixed: [60, 50]) == 50)
        #expect(r(24000.0 / 1001, 60, fixed: [60, 59.94, 50, 48, 47.952]) == 47.952)
        #expect(Cadence.matches(hz: 100, content: 25))
        #expect(!Cadence.matches(hz: 120, content: 25))
        #expect(Cadence.matches(hz: 120000.0 / 1001, content: 24000.0 / 1001))
    }

    /// Finding iPad 9: ProMotion runs only fixed steps, 100 and 50 Hz do not exist
    @Test func panelRate() {
        let ipad = Cadence.panelIPad, iphone = Cadence.panelIPhone
        // smoothing output: 59.94 and 60 stay 2 ticks each at 120 Hz
        #expect(Cadence.panelRate(content: 60000.0 / 1001, panel: ipad) == 120)
        #expect(Cadence.panelRate(content: 60, panel: ipad) == 120)
        // 50 frames/s and 25 frames/s fit no step (that is why smoothing converts 25 -> 60 there)
        #expect(Cadence.panelRate(content: 50, panel: ipad) == nil)
        #expect(Cadence.panelRate(content: 25, panel: ipad) == nil)
        #expect(Cadence.panelRate(content: 50, panel: iphone) == nil)
        // film without smoothing: 5 ticks per frame at 120 Hz, also with 23.976
        #expect(Cadence.panelRate(content: 24, panel: ipad) == 120)
        #expect(Cadence.panelRate(content: 24000.0 / 1001, panel: ipad) == 120)
        #expect(Cadence.panelRate(content: 30000.0 / 1001, panel: ipad) == 120)
        // display without ProMotion (fixed 60 Hz)
        #expect(Cadence.panelRate(content: 60000.0 / 1001, panel: [60]) == 60)
        #expect(Cadence.panelRate(content: 24, panel: [60]) == nil)
        #expect(Cadence.panelRate(content: 30, panel: [60]) == 60)
        // with a tight tolerance (Mac, fixed modes) 59.94 does not fit 120
        #expect(Cadence.panelRate(content: 60000.0 / 1001, panel: ipad, tolerance: 0.0002) == nil)
    }

    /// 25 frames/s: 50/s where the display can do 50 Hz; 60/s on iPhone and iPad. 12 output frames per 5 source frames,
    /// evenly on the grid, at most 3 grid times per interval
    @Test func grid25To60() throws {
        #expect(try FrameRateConverter.outputDuration(forSourceRate: 25, raster: .freeSpace) == CMTime(value: 1, timescale: 50))
        let d = try FrameRateConverter.outputDuration(forSourceRate: 25, raster: .sixty)
        #expect(d == CMTime(value: 1, timescale: 60))
        // film stays at 59.94, fast sources stay
        #expect(try FrameRateConverter.outputDuration(forSourceRate: 24000.0 / 1001, raster: .sixty) == CMTime(value: 1001, timescale: 60000))
        #expect(throws: (any Error).self) { try FrameRateConverter.outputDuration(forSourceRate: 50, raster: .sixty) }
        #expect(FrameRateConverter.interpolatedFramesPerInterval(sourceRate: 25, outputDuration: 1.0 / 60) == 2)
        #expect(FrameRateConverter.interpolatedFramesPerInterval(sourceRate: 25, outputDuration: 1.0 / 50) == 1)
        #expect(FrameRateConverter.interpolatedFramesPerInterval(sourceRate: 24000.0 / 1001, outputDuration: 1001.0 / 60000) == 2)
        var times: [Double] = [], passedThrough = 0, between = 0, most = 0
        for i in 0..<25 {
            let a = CMTime(value: Int64(i) * 40, timescale: 1000), b = CMTime(value: Int64(i + 1) * 40, timescale: 1000)
            let z = FrameRateConverter.gridTimes(a: a, b: b, outputDuration: d)
            most = max(most, z.count)
            for (t, p) in z {
                times.append(t.seconds)
                if p < 0.05 || p > 0.95 { passedThrough += 1 } else { between += 1 }
            }
        }
        // one second: 60 frames, each 1/60 s after the previous one, 5 of them source frames
        #expect(times.count == 60)
        #expect(zip(times, times.dropFirst()).allSatisfy { abs($1 - $0 - 1.0 / 60) < 1e-9 })
        #expect(passedThrough == 5 && between == 55)
        #expect(most == 3)
        #expect(Cadence.matches(hz: 120, content: 60))
    }

    /// Statistics from measured times: intervals, spread, pattern
    @Test func statisticsFromTimes() {
        let times = [0, 5, 10, 15, 20, 24, 29, 34, 39, 44, 48].map { Double($0) / 120 }
        let s = Cadence.Stats(times, hz: 120)
        #expect(s.count == 10)
        #expect(s.pattern == "5:8 4:2")
        #expect(s.episode == "5 5 5 5 4 5 5 5 5 4")
        #expect(abs(s.framesPerSecond - 25) < 0.01)
        #expect(Cadence.Stats([], hz: 120).count == 0)
    }

    /// Interlaced PAL DVD (scripts/test-files-pal.sh): the demuxer delivers frame timestamps on a 40 ms grid,
    /// no field times; at 120 Hz the mock therefore drops nothing.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: TestData.url("pal_film.vob").path)))
    func palDemuxerGrid() async throws {
        for name in ["pal_film.vob", "pal_fields.vob"] {
            let d = try await ProgramStreamDemuxer.open(try FileByteSource(url: TestData.url(name)))
            let t = try #require(await d.tracks.first { $0.kind == .video })
            var pts: [Double] = []
            while let p = try await d.nextPacket() {
                if p.track == t.number { pts.append(p.timestamp.seconds) }
            }
            pts.sort()
            let a = zip(pts.dropFirst(), pts).map { $0 - $1 }
            #expect(a.allSatisfy { abs($0 - 0.04) < 0.0001 }, "\(name): \(a.filter { abs($0 - 0.04) >= 0.0001 }.prefix(5))")
            let e = Cadence.simulate(pts.map { Cadence.Frame(pts: $0) }, hz: 120, phase: 0.0007)
            #expect(e.discarded == 0, "\(name)")
        }
    }

    /// Run AL in full screen (Engine session 19): 25p at 50 Hz is a smooth "2 2 2" at every phase and with timebase jitter
    /// below the distance to the tick boundary; the Owner's "3 1" ticks came from the sampling, not from the scheduling.
    @Test func fullScreen50HzEveryPhase() {
        var random: UInt64 = 12345
        func jitter(_ max: Double) -> Double {
            random = random &* 6364136223846793005 &+ 1442695040888963407
            return (Double(random >> 11) / Double(1 << 53) * 2 - 1) * max
        }
        for phaseMs in stride(from: 0.5, to: 20, by: 1.5) {
            // timebase jitter at most 0.4 ms; the phase keeps at least 0.5 ms distance to the boundary
            let images = (0..<500).map { i in Cadence.Frame(pts: Double(i) / 25 + jitter(0.0004)) }
            let e = Cadence.simulate(images, hz: 50, phase: phaseMs / 1000)
            #expect(e.discarded == 0, "phase \(phaseMs) ms")
            #expect(e.statsSnapshot.pattern == "2:\(e.statsSnapshot.count)", "phase \(phaseMs) ms: \(e.statsSnapshot.pattern)")
        }
    }

    /// Replica of the sampling: the renderer swaps the shown buffer about 1 ms after the tick (0.5 to 1.5 ms). If the
    /// measurement also reads about 1 ms after the tick, it sees the new frame sometimes at this tick, sometimes at the next
    /// ("3 1"); read half a tick later the sequence is smooth.
    @Test func sampleInMidSwap() {
        var random: UInt64 = 99
        func equal(_ a: Double, _ b: Double) -> Double {
            random = random &* 6364136223846793005 &+ 1442695040888963407
            return a + Double(random >> 11) / Double(1 << 53) * (b - a)
        }
        let period = 1.0 / 50
        func measure(lag: () -> Double) -> Cadence.Stats {
            // frame n appears at tick 2n; the buffer is swapped shortly after the tick
            var change: [Double] = [], wasShown = -1
            var swapped: [Double] = (0..<250).map { n in Double(2 * n) * period + equal(0.0005, 0.0015) }
            swapped.append(.infinity)
            for tick in 0..<500 {
                let t = Double(tick) * period
                let readFile = t + lag()
                let image = (swapped.firstIndex { $0 > readFile } ?? 0) - 1
                if image != wasShown { change.append(t); wasShown = image }
            }
            return Cadence.Stats(change, hz: 50)
        }
        let old = measure { equal(0.0007, 0.0013) }
        let new = measure { period / 2 + equal(-0.001, 0.001) }
        #expect(old.spreadMs > 2, "old: \(old.pattern)")
        #expect(old.pattern.contains("3:") && old.pattern.contains("1:"))
        #expect(new.spreadMs < 0.001 && new.pattern == "2:\(new.count)", "new: \(new.pattern)")
    }
}

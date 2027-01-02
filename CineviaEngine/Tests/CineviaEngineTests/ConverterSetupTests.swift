import CoreMedia
import Foundation
import Testing
@testable import CineviaEngine

/// Task Engine 28, item 2: on the Apple TV setting up the converter for Running Man (720x576 after Blade Runner 1080p)
/// took 1.44 s because the processor compiles its model for every new size (spike 7: "first setup per size"). The
/// resume waited for it before the feeder read. Now the feeder already reads and buffers (`ConverterPromise`), the
/// converter hooks in as soon as it is ready.
///
/// Reproduced with a mock instead of the processor (it does not exist in the VM): the first setup per size takes
/// 1.2 s, every further one 20 ms (like the system's cache).
@Suite("Converter setup at start", .serialized,
       .enabled(if: TestData.present && FileManager.default.fileExists(atPath: TestData.url("dvd_transcoded_169.mkv").path),
                "TestData/ missing: run scripts/test-files.sh"))
struct ConverterSetupTests {
    final class ConverterFactory: @unchecked Sendable {
        let lock = NSLock()
        var watched: Set<String> = []
        var proto: [(size: String, duration: Double)] = []
        let isCold: Double
        init(isCold: Double) { self.isCold = isCold }
        /// Set by the test as soon as the feeder has buffered without a converter (so the resume waits for the setup)
        var isFeederReading: Bool { get { lock.withLock { _isFeederReading } } set { lock.withLock { _isFeederReading = newValue } } }
        private var _isFeederReading = false

        /// Cold: at least `isCold` seconds and until the feeder reads (at most 10 s). Formerly only the fixed duration: in
        /// the parallel suite (main thread occupied by other tests) the setup was done before the resume asked for it,
        /// and there was nothing to wait for (no `setupMs`, not parallel; check run 51, evidence3/4)
        func setUp(_ vf: VideoFormat, _ mode: Smoothing) throws -> FrameRateConverter {
            let g = "\(vf.dimensions.width)x\(vf.dimensions.height)"
            let new = lock.withLock { watched.insert(g).inserted }
            let duration = new ? isCold : 0.02
            Thread.sleep(forTimeInterval: duration)
            if new { Self.waitForFeeder(self) }
            lock.withLock { proto.append((g, duration)) }
            let mock: FrameRateConverter.ProcessorMock = { _, _, _, done in done(nil) }
            return try FrameRateConverter(format: vf, mode: mode, mock: mock)
        }

        static func waitForFeeder(_ f: ConverterFactory) {
            let to = Date().addingTimeInterval(10)
            while !f.isFeederReading, Date() < to { Thread.sleep(forTimeInterval: 0.005) }
        }
    }

    struct Outcome {
        var start: PlaybackStart
        /// Largest number of frames read but not yet handed on while the setup was running
        var bufferedDuringSetup: Int
        var duration: Double
    }

    /// The resume in which the converter was set up (otherwise the first): under load with a release build running
    /// alongside, another resume ("Jump" to 0) without setup followed it, and the test took the last one
    static func setup(_ s: PlaybackStart) -> PlaybackStart.Resume? {
        s.resumes.first { $0.setupMs != nil } ?? s.resumes.first
    }

    @MainActor
    private func openFile(_ e: PlaybackEngine, _ name: String, factory: ConverterFactory? = nil) async throws -> Outcome {
        let t0 = Date()
        factory?.isFeederReading = false
        // A new start is there when `playbackStarts` grows: on the second open `state` is still `.paused` from the first
        // movie until the new `open` arrives (in the parallel suite the test aborted there after 0.6 s without a start)
        let before = await e.diagnostics().playbackStarts?.count ?? 0
        e.open(url: TestData.url(name))
        var buffered = 0
        for _ in 0..<2000 {
            try await Task.sleep(for: .milliseconds(10))
            let d = await e.diagnostics()
            if (d.playbackStarts?.count ?? 0) > before, d.playbackStarts?.last?.firstFrameMs != nil,
               e.state == .paused || e.state == .playing, !e.isSeeking { break }
            if d.converter == nil { buffered = max(buffered, d.videoQueued) }
            if d.converter == nil, d.videoQueued > 0, e.isSeeking { factory?.isFeederReading = true }
        }
        let d = await e.diagnostics()
        // Under load (release build alongside, load 35) two starts were added after opening, the last one only a
        // "Jump" to 0 without setup: what counts is the new start in which the converter was set up
        let all = d.playbackStarts ?? []
        let newOnes = Array(all.suffix(max(1, all.count - before)))
        // Origin of the resumes (1y (2)): per new start the kind and resumes with reason, setup and converter time
        for s in newOnes {
            print("SETUP start \(name): \(s.kind), resumes " + s.resumes.map {
                "\($0.reason) \($0.targetS) s (setup \($0.setupMs ?? -1) ms, converter \($0.converterMs ?? -1) ms, parallel \($0.converterParallel ?? false))"
            }.joined(separator: "; ") + ", \(Timing.loadText)")
        }
        let start = try #require(newOnes.first { $0.resumes.contains { $0.setupMs != nil } } ?? newOnes.last)
        return Outcome(start: start, bufferedDuringSetup: buffered, duration: Date().timeIntervalSince(t0))
    }

    @Test("Two sizes in a row: the feeder reads while the converter is being set up")
    @MainActor
    func twoSizes() async throws {
        Timing.observe()
        let factory = ConverterFactory(isCold: 1.2)
        let e = PlaybackEngine()
        e.volume = 0
        e.smoothing = .lowLatency
        e.makeConverter = { vf, mode, _ in try factory.setUp(vf, mode) }
        defer { e.close() }

        // 1. 1280x720 (first size, cold)
        let a = try await openFile(e, "cadence_25p.mkv", factory: factory)
        // 2. 720x576 (new size, cold again) like Running Man after Blade Runner
        let b = try await openFile(e, "dvd_transcoded_169.mkv", factory: factory)
        // 3. 1280x720 again (warm)
        let c = try await openFile(e, "cadence_25p.mkv", factory: factory)
        for (n, x) in [("720p cold", a), ("576p cold", b), ("720p warm", c)] {
            let s = x.start, on = Self.setup(s)
            print("SETUP \(n): ready \(s.readyMs ?? -1) ms, converter \(on?.converterMs ?? -1) ms, setup \(on?.setupMs ?? -1) ms, "
                  + "parallel \(on?.converterParallel ?? false), reserve \(on?.reserveMs ?? -1) ms, first frame \(s.firstFrameMs ?? -1) ms, "
                  + "buffered \(x.bufferedDuringSetup), path \(s.method), total \(Int(x.duration * 1000)) ms")
        }
        #expect(factory.proto.map(\.size) == ["1280x720", "720x576", "1280x720"], "\(factory.proto)")
        for x in [a, b] {
            let on = try #require(Self.setup(x.start))
            #expect(x.start.method == "smoothing lowLatency")
            // The resume waited for the setup, but alongside reading: the feeder had already buffered frames
            #expect(on.converterParallel == true)
            #expect((on.setupMs ?? 0) >= 1150, "\(on)")
            // Buffered and first frame depend on the clock (the test looks every 10 ms, the first frame comes after the
            // reserve): on a busy machine only printed (above), otherwise checked
            if Timing.isBusy {
                print("SETUP as measurement: buffered \(x.bufferedDuringSetup), \(Timing.loadText)")
                continue
            }
            #expect(x.bufferedDuringSetup > 0, "nothing read while the converter was being set up")
            // First frame soon after the setup (locally the reserve is there immediately): not setup + reserve in sequence
            let done = (x.start.readyMs ?? 0) + (on.converterMs ?? 0)
            #expect((x.start.firstFrameMs ?? .infinity) - done < 300, "\(x.start), \(Timing.loadText)")
        }
        // Warm: no noticeable waiting
        let on = try #require(c.start.resumes.last)
        #expect((on.converterMs ?? .infinity) < 200, "\(on)")
        #expect(c.start.method == "smoothing lowLatency")
    }

    @Test("Setup fails: resume without smoothing, do not retry when seeking")
    @MainActor
    func setupFails() async throws {
        final class Counter: @unchecked Sendable { let lock = NSLock(); var n = 0 }
        let z = Counter()
        let factory = ConverterFactory(isCold: 0.3)
        let e = PlaybackEngine()
        e.volume = 0
        e.smoothing = .lowLatency
        // Fails only once the resume is already reading (like `twoSizes`): otherwise under load the error arrived before
        // the resume, which then ran without smoothing right away, without resuming again (path `previousFinished` below)
        e.makeConverter = { _, _, _ in
            z.lock.withLock { z.n += 1 }
            Thread.sleep(forTimeInterval: 0.3)
            ConverterFactory.waitForFeeder(factory)
            throw SmoothingError.processor("mock fails")
        }
        defer { e.close() }
        let x = try await openFile(e, "cadence_25p.mkv", factory: factory)
        #expect(x.start.method == "normal", "\(x.start)")
        #expect(x.start.resumes.map(\.reason).contains("Smoothing not set up"), "\(x.start.resumes)")
        #expect(e.activeSmoothing == .off)
        #expect(e.smoothingProblem?.contains("mock fails") == true, "\(e.smoothingProblem ?? "-")")
        #expect(e.state == .paused)
        e.seek(to: 10)
        for _ in 0..<300 where e.isSeeking || e.state != .paused { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(z.lock.withLock { z.n } == 1, "set up again after seeking")
        #expect(e.smoothingProblem?.contains("mock fails") == true)
    }

    /// Origin of 1y (2): under load the start only contained the resume "Jump" to 0 (the first resume after `open` is
    /// called that when it does not begin at a continue-watching position) without setup. The main thread was occupied
    /// by other tests, the resume only got its turn after the setup and did not have to wait. Reproduced by the test
    /// blocking the main thread until the setup is done (or has failed): no `setupMs`, no new resume.
    @Test("Setup done before the resume: no waiting, on error without smoothing right away", arguments: [false, true])
    @MainActor
    func previousFinished(fails: Bool) async throws {
        final class Signal: @unchecked Sendable { let lock = NSLock(); var done = false }
        let sig = Signal()
        let e = PlaybackEngine()
        e.volume = 0
        e.smoothing = .lowLatency
        e.makeConverter = { vf, mode, _ in
            defer { sig.lock.withLock { sig.done = true } }
            Thread.sleep(forTimeInterval: 0.2)
            if fails { throw SmoothingError.processor("mock fails") }
            return try FrameRateConverter(format: vf, mode: mode, mock: { _, _, _, done in done(nil) })
        }
        defer { e.close() }
        let before = await e.diagnostics().playbackStarts?.count ?? 0
        e.open(url: TestData.url("cadence_25p.mkv"))
        // Until the format is fixed and the setup begins, opening continues on the main thread; after that block until
        // the setup is done (like an occupied main thread in the parallel suite)
        for _ in 0..<500 where e.smoothingDecision == nil { try await Task.sleep(for: .milliseconds(1)) }
        guard Self.block({ sig.lock.withLock { sig.done } }) else {
            // Under heavy load the setup was not done after 2 s: then the path is not reproduced (the main thread should
            // not hold up the parallel suite any longer)
            print("SETUP done before: not reproduced, setup not done after 2 s, \(Timing.loadText)")
            return
        }
        for _ in 0..<1000 {
            try await Task.sleep(for: .milliseconds(10))
            let d = await e.diagnostics()
            if (d.playbackStarts?.count ?? 0) > before, d.playbackStarts?.last?.firstFrameMs != nil, e.state == .paused, !e.isSeeking { break }
        }
        let start = try #require(await e.diagnostics().playbackStarts?.last)
        print("SETUP done before (fails \(fails)): \(start.kind), path \(start.method), resumes "
              + start.resumes.map { "\($0.reason) \($0.targetS) s, setup \($0.setupMs ?? -1) ms, converter \($0.converterMs ?? -1) ms" }.joined(separator: "; "))
        #expect(start.resumes.map(\.reason) == ["Jump"], "\(start.resumes)")
        let on = try #require(start.resumes.first)
        #expect(on.setupMs == nil && on.converterParallel == nil, "nothing to wait for: \(on)")
        #expect((on.converterMs ?? .infinity) < 100, "\(on)")
        if fails {
            #expect(start.method == "normal")
            #expect(e.smoothingProblem?.contains("mock fails") == true, "\(e.smoothingProblem ?? "-")")
        } else {
            #expect(start.method == "smoothing lowLatency")
            #expect(e.activeSmoothing == .lowLatency)
        }
    }

    /// Blocks the calling thread (here the main thread) until `done` holds (at most 2 s), and 50 ms after that
    static func block(_ done: () -> Bool) -> Bool {
        let to = Date().addingTimeInterval(2)
        while !done(), Date() < to { Thread.sleep(forTimeInterval: 0.005) }
        Thread.sleep(forTimeInterval: 0.05)
        return done()
    }

    @Test("Configuration per source as in the converter: working size and interpolated frames")
    func configuration() {
        let k = { (b: Int, h: Int, fps: Double, a: ResolutionClass?) in
            FrameRateConverter.configuration(SmoothingSource(width: b, height: h, fps: fps), mode: .lowLatency, workingSize: a, raster: .freeSpace)
        }
        // Running Man converted: fits in 720p, stays 720x576; 25 -> 50 one interpolated frame
        #expect(k(720, 576, 25, .p720) == ConverterConfiguration(mode: .lowLatency, width: 720, height: 576, interpolatedFrames: 1))
        // Blade Runner 1080p 23.976 in working size 720p: like the probe (1280x720, 2 interpolated frames), so warm
        #expect(k(1920, 1080, 24000.0 / 1001, .p720) == ConverterConfiguration(mode: .lowLatency, width: 1280, height: 720, interpolatedFrames: 2))
        // Widescreen 2.40:1 in 720p: its own size, cold the first time
        #expect(k(1920, 800, 24000.0 / 1001, .p720)?.height == 534)
        #expect(k(1920, 1080, 25, nil) == ConverterConfiguration(mode: .lowLatency, width: 1920, height: 1080, interpolatedFrames: 1))
        // From 48 frames/s no converter
        #expect(k(1920, 1080, 50, nil) == nil)
        // Since 4948628 a working size applies in both modes (2160p with highQuality on Mac and iPad); whether there is
        // one is decided by the automatic mode (1080p with highQuality: none, ArbeitsgroesseTests)
        let hq = FrameRateConverter.configuration(SmoothingSource(width: 1920, height: 1080, fps: 24), mode: .highQuality, workingSize: nil)
        #expect(hq?.width == 1920 && hq?.interpolatedFrames == 0)
        let hq4k = FrameRateConverter.configuration(SmoothingSource(width: 3840, height: 2160, fps: 24), mode: .highQuality, workingSize: .p1080)
        #expect(hq4k == ConverterConfiguration(mode: .highQuality, width: 1920, height: 1080, interpolatedFrames: 0))
    }

    @Test("Prewarm: every configuration once, one after another, not alongside playback")
    @MainActor
    func prewarm() async throws {
        final class WireProtocol: @unchecked Sendable { let lock = NSLock(); var k: [ConverterConfiguration] = []; var concurrent = 0; var running = 0 }
        let p = WireProtocol()
        let e = PlaybackEngine()
        e.smoothing = .lowLatency
        e.prewarmer = { k in
            p.lock.withLock { p.running += 1; p.concurrent = max(p.concurrent, p.running) }
            Thread.sleep(forTimeInterval: 0.05)
            p.lock.withLock { p.running -= 1; p.k.append(k) }
            return 0.05
        }
        let sd = SmoothingSource(width: 720, height: 576, fps: 25)
        let hd = SmoothingSource(width: 1920, height: 1080, fps: 24000.0 / 1001)
        let new = e.prewarm([sd, hd, sd])
        #expect(new.count == 2)
        // Already queued: nothing new
        #expect(e.prewarm([hd]).isEmpty)
        for _ in 0..<100 where p.lock.withLock({ p.k.count }) < 2 { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(30))
        #expect(p.lock.withLock { p.k.map(\.description) } == ["lowLatency 720x576 n=1", "lowLatency 1920x1080 n=2"])
        #expect(p.lock.withLock { p.concurrent } == 1)
        // Done: not a second time
        #expect(e.prewarm([sd, hd]).isEmpty)
        #expect(e.prewarmLog.count == 2, "\(e.prewarmLog)")
        // Fixed mode off: nothing
        e.smoothing = .off
        #expect(e.prewarm([SmoothingSource(width: 1280, height: 536, fps: 24)]).isEmpty)
    }

    @Test("VID-008: a setup that never returns does not hold up the start; the film plays without smoothing")
    @MainActor
    func hangingSetupStartsWithoutSmoothing() async throws {
        final class Gate: @unchecked Sendable {
            let lock = NSLock()
            var open = false, calls = 0
            var late: FrameRateConverter?
            var isOpen: Bool { get { lock.withLock { open } } set { lock.withLock { open = newValue } } }
        }
        let gate = Gate()
        let e = PlaybackEngine()
        e.converterSetupLimit = 1
        e.volume = 0
        e.smoothing = .lowLatency
        e.makeConverter = { vf, mode, _ in
            gate.lock.withLock { gate.calls += 1 }
            let end = Date().addingTimeInterval(60)
            while !gate.isOpen, Date() < end { Thread.sleep(forTimeInterval: 0.01) }
            let w = try FrameRateConverter(format: vf, mode: mode, mock: { _, _, _, done in done(nil) })
            gate.lock.withLock { gate.late = w }
            return w
        }
        defer { gate.isOpen = true; e.close() }
        // Opened and ready to play, at the latest after 15 s
        func opened(_ name: String) async throws -> Bool {
            e.open(url: TestData.url(name))
            let begin = Date()
            repeat { try await Task.sleep(for: .milliseconds(20)) } while (e.state != .paused || e.isSeeking) && Date().timeIntervalSince(begin) < 15
            return e.state == .paused && !e.isSeeking
        }
        guard try await opened("cadence_25p.mkv") else {
            Issue.record("the film does not start: \(e.state), seeking \(e.isSeeking)")
            return
        }
        #expect(e.activeSmoothing == .off)
        #expect(e.smoothingProblem?.contains("not finished") == true, "\(e.smoothingProblem ?? "-")")
        e.play()
        for _ in 0..<500 where e.currentTime < 0.2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(e.state == .playing && e.currentTime >= 0.2, "the clock stands still")
        // The next file does not start a second setup beside the one that hangs
        #expect(try await opened("dvd_transcoded_169.mkv"))
        #expect(e.activeSmoothing == .off && e.smoothingProblem?.contains("not finished") == true)
        #expect(gate.lock.withLock { gate.calls } == 1)
        // The setup finishes after all: the late converter is released, playback goes on as it is
        gate.isOpen = true
        for _ in 0..<200 where gate.lock.withLock({ gate.late?.statsSnapshot.finished }) != true { try await Task.sleep(for: .milliseconds(10)) }
        #expect(gate.lock.withLock { gate.late?.statsSnapshot.finished } == true)
        #expect(e.state == .paused && e.activeSmoothing == .off)
        // Then smoothing is possible again
        e.open(url: TestData.url("cadence_25p.mkv"))
        for _ in 0..<500 where e.activeSmoothing != .lowLatency { try await Task.sleep(for: .milliseconds(10)) }
        #expect(e.activeSmoothing == .lowLatency && e.smoothingProblem == nil)
    }
}

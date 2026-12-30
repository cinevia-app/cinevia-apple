import AVFoundation
import IOSurface
import CineviaEngine
import CineviaProtocol
import QuartzCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Diagnostics overlay (HUD) during playback: what actually arrives on the screen. On/off via the setting
/// "Diagnostics", `set_diagnostics_overlay`, the launch argument `-hud` and on tvOS a long press of Play/Pause.
///
/// Labels: "measured" = counted by the app (CADisplayLink, display layer), "stream" = from the file,
/// "system" or "display reports" = information from the operating system, "derived" = computed from other numbers.
/// tvOS does not reveal the mode of the HDMI output itself (no public API); the HUD says so.
@Observable @MainActor final class HUDMeasurement {
    static let shared = HUDMeasurement()

    /// Display tick: median of the intervals of the last second
    private(set) var displayHz: Double?
    /// Frames the display layer actually showed in the last second (changes of the displayed buffer)
    private(set) var shownPerSecond: Double?
    /// Display link calls in the last second (missed ticks: main thread busy; then
    /// `shownPerSecond` is only a lower bound)
    private(set) var ticksPerSecond = 0
    /// Sum of the frames that should have come according to the content rate and were not shown (since the measurement started)
    private(set) var missing = 0
    /// Samples of the last second without a frame (`displayedPixelBuffer` nil) and with a frame: shows whether the pixel count
    /// sees anything at all (finding 68af257: after the fallback shown 0 at 24 frames per second)
    private(set) var samplesWithoutFrame = 0
    private(set) var samplesWithFrame = 0
    private(set) var running = false
    /// Frames per second that became due according to the renderer's timebase (distinct PTS of the visibly enqueued
    /// frames between two timebase points); independent of the display tick
    private(set) var duePerSecond: Double?
    /// Frames per second consumed by the renderer (visibly enqueued minus those not yet due at the timebase)
    private(set) var consumedPerSecond: Double?
    /// Renderer counters (AVVideoPerformanceMetrics): shown (total minus dropped) and dropped per second,
    /// dropped and corrupted since the start of the measurement
    private(set) var rendererDisplayedPerSecond: Double?
    private(set) var rendererDroppedPerSecond: Double?
    private(set) var rendererDropped: Int?
    /// Frames shown since the start of the measurement (counter instead of rate)
    private(set) var rendererDisplayed: Int?
    /// Pixel count per display tick: on tvOS only with -hud-pixel (at 24 Hz output it aliases, on the device
    /// 12-13/s instead of 23.98/s; the renderer's counters are authoritative)
    nonisolated static let countPixels: Bool = {
        #if os(tvOS)
        return ProcessInfo.processInfo.arguments.contains("-hud-pixel")
        #else
        return true
        #endif
    }()
    private(set) var rendererCorrupted: Int?
    /// Cadence from the frame changes of the last 5 s (pixels per tick): intervals, spread, pattern in ticks
    private(set) var cadence: Cadence.Stats?
    /// Target from the timebase (run AL in full screen, residual jitter with a matching display): which frame was due at each tick
    /// according to the timebase, computed at the tick's timestamp (not when the main thread got its turn). Separates
    /// real renderer delay from sampling measurement errors.
    private(set) var expected: ExpectedCadence?
    private(set) var rendererDelay: Double?
    private(set) var isRendererAvailable: Bool?

    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var ticks: [CFTimeInterval] = []
    @ObservationIgnored private var images: [CFTimeInterval] = []
    @ObservationIgnored private var change: [CFTimeInterval] = []
    @ObservationIgnored private var lastId: UInt64?
    @ObservationIgnored private weak var engine: PlaybackEngine?
    @ObservationIgnored private var user = 0
    @ObservationIgnored private var lastEvaluation: CFTimeInterval = 0
    @ObservationIgnored private var expectedRemainder = 0.0
    @ObservationIgnored private var target: NSObject?
    @ObservationIgnored private var timeBase: [(t: CFTimeInterval, tb: Double)] = []
    /// Ticks at which a new frame became due according to the timebase: time, PTS, phase (timebase at the tick minus PTS)
    @ObservationIgnored private var expectedChanges: [(t: CFTimeInterval, pts: Double, phase: Double)] = []
    @ObservationIgnored private var expectedPTS: Double?
    @ObservationIgnored private var phaseDrift: Task<Void, Never>?
    @ObservationIgnored private let sampler = PixelSampler()
    /// Per measured frame change: ticks after the target (0 = at the due tick) and phase of the frame
    @ObservationIgnored private var offset: [(t: CFTimeInterval, ticks: Int, phase: Double, sampleMs: Double)] = []
    /// Per tick: how long after the timestamp the main thread sampled (ms)
    @ObservationIgnored private var sampling: [(t: CFTimeInterval, ms: Double)] = []
    @ObservationIgnored private var consumption: [(t: CFTimeInterval, n: Int)] = []
    @ObservationIgnored private var renderer: [(t: CFTimeInterval, m: PlaybackEngine.RendererFrameMetrics)] = []
    @ObservationIgnored private var rendererStart: PlaybackEngine.RendererFrameMetrics?

    /// Starts the measurement (counter per user: HUD, control); `end` stops when nobody measures any more.
    func start(_ engine: PlaybackEngine) {
        self.engine = engine
        user += 1
        guard link == nil else { return }
        let z = Tick { [weak self] l in self?.tick(l) }
        #if canImport(UIKit)
        let l = CADisplayLink(target: z, selector: #selector(Tick.fire(_:)))
        #else
        guard let l = NSScreen.main?.displayLink(target: z, selector: #selector(Tick.fire(_:))) else { return }
        #endif
        // Match frame rate: the measuring link must not pull the display to its maximum rate
        MatchFrameRate.shared.apply(on: l)
        l.add(to: .main, forMode: .common)
        link = l
        target = z
        running = true
        StutterLog.shared.start()
        // Measurement run: shift the phase of the frames against the tick by 2 ms every 5 s (does the residual jitter depend on the phase?)
        if LaunchArguments.isSet("-clock-phase-drift") {
            phaseDrift?.cancel()
            phaseDrift = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    guard let self, self.running else { return }
                    self.engine?.shiftClock(0.002)
                }
            }
        }
        cadence = nil
        ticks.removeAll(); images.removeAll(); change.removeAll(); missing = 0; expectedRemainder = 0; lastEvaluation = 0
        expectedChanges.removeAll(); offset.removeAll(); expectedPTS = nil; expected = nil
        timeBase.removeAll(); consumption.removeAll(); renderer.removeAll(); rendererStart = nil
    }

    func end() {
        user = max(0, user - 1)
        guard user == 0 else { return }
        link?.invalidate()
        link = nil
        phaseDrift?.cancel()
        phaseDrift = nil
        target = nil
        StutterLog.shared.end()
        lastId = nil
        running = false
        displayHz = nil
        shownPerSecond = nil
        duePerSecond = nil
        consumedPerSecond = nil
        rendererDisplayedPerSecond = nil
        rendererDroppedPerSecond = nil
    }

    /// Query the renderer's counters (from the HUD loop, every 0.5 s)
    func queryRenderer() async {
        guard let engine, running else { return }
        guard let m = await engine.rendererFrameMetrics() else { isRendererAvailable = false; return }
        isRendererAvailable = true
        let t = CACurrentMediaTime()
        // New renderer pass (counters smaller): start over
        if let l = renderer.last, m.total < l.m.total { renderer.removeAll(); rendererStart = nil }
        if rendererStart == nil { rendererStart = m }
        renderer.append((t, m))
        // The renderer's counters jump in bursts: average the rate over 5 s
        renderer.removeAll { $0.t < t - 5.1 }
        if let a = renderer.first, t - a.t > 4.5 {
            let dt = t - a.t
            rendererDisplayedPerSecond = Double((m.total - m.dropped) - (a.m.total - a.m.dropped)) / dt
            rendererDroppedPerSecond = Double(m.dropped - a.m.dropped) / dt
        }
        if let s = rendererStart {
            rendererDisplayed = (m.total - m.dropped) - (s.total - s.dropped)
            rendererDropped = m.dropped - s.dropped
            rendererCorrupted = m.corrupted - s.corrupted
            rendererDelay = m.accumulatedDelay - s.accumulatedDelay
        }
    }

    /// Per tick: remember the timebase time; in the evaluation the due and consumed frames of the last second
    private func evaluateTimebase(_ engine: PlaybackEngine, _ t: CFTimeInterval, evaluate: Bool) {
        let tb = engine.videoTimebaseSeconds
        // Timebase jump (seek, new pass): clear the window
        if let l = timeBase.last, tb < l.tb || tb - l.tb > 1.5 { timeBase.removeAll(); consumption.removeAll() }
        timeBase.append((t, tb))
        timeBase.removeAll { $0.t < t - 1.05 }
        guard evaluate else { return }
        if let a = timeBase.first, t - a.t > 0.5, let n = engine.dueVideoFrames(after: a.tb, upTo: tb) {
            duePerSecond = Double(n) / (t - a.t)
        }
        if let z = engine.shownVideoFrames(at: tb) {
            let c = z.enqueued - z.pending
            if let l = consumption.last, c < l.n { consumption.removeAll() }
            consumption.append((t, c))
            consumption.removeAll { $0.t < t - 1.05 }
            if let a = consumption.first, t - a.t > 0.5 { consumedPerSecond = Double(c - a.n) / (t - a.t) }
        }
    }

    private func tick(_ l: CADisplayLink) {
        let t = l.timestamp
        ticks.append(t)
        ticks.removeAll { $0 < t - 1 }
        sampleExpected(t)
        // Read the displayed buffer half a tick after the tick, on a queue of its own (run AL in full screen): the
        // renderer swaps it about 1 ms after the tick, exactly when the display link fired; the sampling saw the new
        // frame sometimes at this tick, sometimes at the next one (ticks "3 1" instead of "2 2", spread 5.75 ms at 50 Hz)
        let period = l.targetTimestamp - l.timestamp
        if Self.countPixels, !StutterLog.off("hud_pixel"), let engine, !DisplayMode.shared.isSwitching {
            let lag = Self.samplingDelay ?? (period > 0.002 && period < 0.1 ? period / 2 : 0.004)
            sampler.plane(t, to: t + lag, renderer: engine.displayLayer.sampleBufferRenderer)
        }
        let (without, with) = sampler.counter()
        samplesWithoutFrame = without; samplesWithFrame = with
        for (ta, identifier) in sampler.results() {
            if identifier != lastId { images.append(ta); change.append(ta); rememberOffset(ta) }
            lastId = identifier
        }
        images.removeAll { $0 < t - 1 }
        change.removeAll { $0 < t - 5 }
        afterSampling(t)
    }

    /// `-hud-abtasten-ms <n>`: read the displayed buffer n ms after the tick instead of after half a tick (0: immediately,
    /// as until engine session 18)
    nonisolated static let samplingDelay: Double? = {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-hud-sample-ms"), i + 1 < a.count, let ms = Double(a[i + 1]) else { return nil }
        return ms / 1000
    }()

    private func afterSampling(_ t: CFTimeInterval) {
        let evaluate = t - lastEvaluation >= 0.25
        if let engine { evaluateTimebase(engine, t, evaluate: evaluate) }
        guard evaluate else { return }
        let dt = lastEvaluation > 0 ? t - lastEvaluation : 0
        lastEvaluation = t
        let distances = zip(ticks.dropFirst(), ticks).map { $0 - $1 }.filter { $0 > 0.003 && $0 < 0.1 }.sorted()
        displayHz = distances.count >= 5 ? 1 / distances[distances.count / 2] : nil
        ticksPerSecond = ticks.count
        // Cadence only while playing (when stopped there are no changes)
        if let engine, engine.state == .playing, change.count >= 10 { cadence = Cadence.Stats(change, hz: displayHz) }
        if let engine, engine.state == .playing, expectedChanges.count >= 10, let hz = displayHz {
            expected = ExpectedCadence(change: expectedChanges, offset: offset, hz: hz)
        }
        let span = (images.last ?? t) - (images.first ?? t)
        shownPerSecond = images.count >= 2 && span > 0.5 ? Double(images.count - 1) / span : (images.isEmpty ? 0 : nil)
        // If the renderer does not give out a displayed frame (always in the VM, finding 68af257 after the fallback on the Mac), 0 is
        // not a measurement: then nil ("not readable") instead of 0 shown frames
        if images.isEmpty, samplesWithFrame == 0, samplesWithoutFrame > 0 { shownPerSecond = nil }
        // Missing (derived): expected = content rate (or target rate of smoothing) times rate, while playing
        if let engine, engine.state == .playing, dt > 0, dt < 1, let expected = Self.expectedRate(engine) {
            expectedRemainder += expected * Double(engine.playbackRate) * dt - Double(images.filter { $0 > t - dt }.count)
            if expectedRemainder > 1.5 { missing += Int(expectedRemainder - 0.5); expectedRemainder = 0.5 }
            if expectedRemainder < -2 { expectedRemainder = -2 }
        }
    }

    /// Per tick: which frame is due according to the timebase at the tick's timestamp (newest enqueued with
    /// PTS ≤ timebase). If it changes, that is the frame's target tick; the phase says how shortly before the tick it became
    /// due (near 0 or near one tick: then a breath of jitter decides the tick).
    private func sampleExpected(_ t: CFTimeInterval) {
        expectedChanges.removeAll { $0.t < t - 5 }
        offset.removeAll { $0.t < t - 5 }
        sampling.append((t, (CACurrentMediaTime() - t) * 1000))
        sampling.removeAll { $0.t < t - 5 }
        guard let engine, engine.state == .playing, let tb = engine.videoTimebaseSeconds(host: t),
              let pts = engine.videoFramePTS(after: tb - 0.5, upTo: tb).last else { return }
        if let a = expectedPTS, pts < a || pts - a > 1 { expectedChanges.removeAll(); offset.removeAll() }
        if pts != expectedPTS { expectedChanges.append((t, pts, tb - pts)); expectedPTS = pts }
    }

    /// Measured change at `t`: assign it to the last target change up to then (in ticks; the renderer never shows before
    /// the timebase, a constant offset is its latency). Not to the nearest one: with two ticks per frame and
    /// one tick of latency two target changes are equally far away.
    private func rememberOffset(_ t: CFTimeInterval) {
        guard let hz = displayHz, hz > 0, let s = expectedChanges.last(where: { $0.t <= t + 0.25 / hz }),
              t - s.t < 0.5 else { return }
        // Sampling at the target tick: if the main thread got its turn early there, it may not have seen the new frame yet
        let fromPoint = sampling.min(by: { abs($0.t - s.t) < abs($1.t - s.t) })?.ms ?? -1
        offset.append((t, Int(((t - s.t) * hz).rounded()), s.phase, fromPoint))
    }

    nonisolated static let legacyPath = ProcessInfo.processInfo.arguments.contains("-hud-checksum")

    nonisolated static func identifier(_ pb: CVPixelBuffer) -> UInt64 {
        // IOSurface and content: if either of the two changes, it is a new frame (pools may reuse surfaces)
        // With IOSurface, identifier and seed suffice (the decoder writes every frame into it, the seed counts up meanwhile):
        // the checksum locked the displayed surface for the CPU every tick, on the main thread (run AL, stutter on the
        // Mac with HUD). Without IOSurface the checksum of a few pixels remains.
        if let f = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() {
            let k = UInt64(IOSurfaceGetID(f)) | (UInt64(IOSurfaceGetSeed(f)) << 32)
            // `-hud-checksum`: old path with checksum (comparison, run AL)
            return legacyPath ? k &* 31 &+ checksum(pb) : k
        }
        return checksum(pb)
    }

    /// Uncompressed formats whose memory may be read line by line (compressed buffers of the hardware decoder,
    /// e.g. "&8v0", have no readable lines)
    nonisolated private static let readable: Set<OSType> = [
        kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
        kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_422YpCbCr10BiPlanarFullRange,
        kCVPixelFormatType_32BGRA, kCVPixelFormatType_32ARGB,
    ]

    nonisolated private static func checksum(_ pb: CVPixelBuffer) -> UInt64 {
        guard readable.contains(CVPixelBufferGetPixelFormatType(pb)) else { return 0 }
        let planar = CVPixelBufferIsPlanar(pb)
        if planar, CVPixelBufferGetPlaneCount(pb) < 1 { return 0 }
        guard CVPixelBufferLockBaseAddress(pb, .readOnly) == kCVReturnSuccess else { return 0 }
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = planar ? CVPixelBufferGetBaseAddressOfPlane(pb, 0) : CVPixelBufferGetBaseAddress(pb) else { return 0 }
        let line = planar ? CVPixelBufferGetBytesPerRowOfPlane(pb, 0) : CVPixelBufferGetBytesPerRow(pb)
        let height = planar ? CVPixelBufferGetHeightOfPlane(pb, 0) : CVPixelBufferGetHeight(pb)
        let width = (planar ? CVPixelBufferGetWidthOfPlane(pb, 0) : CVPixelBufferGetWidth(pb)) * (planar ? 1 : 4)
        // Read only within the visible width (not in the row padding), and only if the numbers fit together
        guard line > 0, height > 16, width > 16, width <= line else { return 0 }
        if let f = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue(), IOSurfaceGetAllocSize(f) < line * height { return 0 }
        var h: UInt64 = 1469598103934665603
        let p = base.assumingMemoryBound(to: UInt8.self)
        for i in 0..<256 {
            let y = (height * (i % 16 + 1)) / 17, x = (width * (i / 16 + 1)) / 17
            h = (h ^ UInt64(p[y * line + x])) &* 1099511628211
        }
        return h
    }

    static func expectedRate(_ engine: PlaybackEngine) -> Double? {
        if let z = engine.converterTargetRate, z > 0 { return z }
        if let z = engine.deinterlaceOutputRate, z > 0 { return z }
        return engine.videoFormat?.frameRate
    }

    /// Target for the display link (NSObject, holds the measurement only weakly)
    @MainActor private final class Tick: NSObject {
        let f: @MainActor (CADisplayLink) -> Void
        init(_ f: @escaping @MainActor (CADisplayLink) -> Void) { self.f = f }
        @objc func fire(_ l: CADisplayLink) { f(l) }
    }
}

/// Reads the renderer's displayed buffer at a fixed time after the tick, away from the main thread (whose
/// delay would otherwise shift the sampling). Result: per tick the identifier of the displayed frame, in order.
final class PixelSampler: @unchecked Sendable {
    private let queue = DispatchQueue(label: "hud.sample", qos: .userInteractive)
    private let lock = NSLock()
    private var done: [(t: CFTimeInterval, identifier: UInt64)] = []
    private var withoutImage: [CFTimeInterval] = []
    private var withImage: [CFTimeInterval] = []

    /// Read for the tick `t` at media time `to`
    func plane(_ t: CFTimeInterval, to: CFTimeInterval, renderer: AVSampleBufferVideoRenderer) {
        nonisolated(unsafe) let r = renderer
        let lag = max(0, to - CACurrentMediaTime())
        queue.asyncAfter(deadline: .now() + lag) { [weak self] in
            guard let self else { return }
            guard let pb = r.displayedPixelBuffer() else {
                self.lock.withLock { self.withoutImage.append(t); self.withoutImage.removeAll { $0 < t - 1 } }
                return
            }
            self.lock.withLock { self.withImage.append(t); self.withImage.removeAll { $0 < t - 1 } }
            // The renderer gives out a new buffer object per call; a new frame is recognized by the IOSurface
            // behind it (the decoder pool switches it per frame), without IOSurface by a checksum of a few pixels.
            let k = HUDMeasurement.identifier(pb)
            self.lock.withLock { self.done.append((t, k)); if self.done.count > 240 { self.done.removeFirst(120) } }
        }
    }

    /// Samples of the last second without and with a frame
    func counter() -> (without: Int, with: Int) { lock.withLock { (withoutImage.count, withImage.count) } }

    /// Collect finished samples (sorted by tick)
    func results() -> [(t: CFTimeInterval, identifier: UInt64)] {
        lock.withLock { let f = done.sorted { $0.t < $1.t }; done.removeAll(); return f }
    }
}

/// Target cadence from the timebase and how the measured changes deviate from it (last 5 s)
struct ExpectedCadence {
    /// Cadence as it should be according to the timebase (ticks at which a new frame became due)
    let statsSnapshot: Cadence.Stats
    /// Measured change minus target in ticks, most frequent first ("0:118 1:2"; constant is latency, spread is not)
    let offset: String
    /// Smallest distance of a frame becoming due to the tick boundary in ms (near 0: timebase jitter decides)
    let limitMinMs: Double
    /// Mean distance to the tick boundary in ms
    let limitMeanMs: Double
    /// Measured changes that deviate from the most frequent offset: offset in ticks and phase in ms (the last eight)
    let deviating: [(ticks: Int, phaseMs: Double, sampleMs: Double)]
    /// Fraction of deviating changes
    let deviatingFraction: Double

    /// Sampling at the target tick (ms after the timestamp), mean for matching and for deviating changes
    let sampleMatchingMs: Double
    let sampleDeviatingMs: Double

    init(change: [(t: CFTimeInterval, pts: Double, phase: Double)], offset v: [(t: CFTimeInterval, ticks: Int, phase: Double, sampleMs: Double)], hz: Double) {
        statsSnapshot = Cadence.Stats(change.map(\.t), hz: hz)
        let period = 1 / hz
        // Distance to the boundary: the phase is the time the frame was already due at the tick (0 … one period)
        let distance = change.map { w -> Double in let p = w.phase.truncatingRemainder(dividingBy: period); return min(abs(p), abs(period - p)) * 1000 }
        limitMinMs = distance.min() ?? 0
        limitMeanMs = distance.isEmpty ? 0 : distance.reduce(0, +) / Double(distance.count)
        var h: [Int: Int] = [:]
        for x in v { h[x.ticks, default: 0] += 1 }
        let sorted = h.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        offset = sorted.map { "\($0.key):\($0.value)" }.joined(separator: " ")
        let mode = sorted.first?.key ?? 0
        let fromPoint = v.filter { $0.ticks != mode }
        deviating = fromPoint.suffix(8).map { ($0.ticks - mode, $0.phase * 1000, $0.sampleMs) }
        deviatingFraction = v.isEmpty ? 0 : Double(fromPoint.count) / Double(v.count)
        func medium(_ x: [Double]) -> Double { x.isEmpty ? -1 : x.reduce(0, +) / Double(x.count) }
        sampleMatchingMs = medium(v.filter { $0.ticks == mode }.map(\.sampleMs))
        sampleDeviatingMs = medium(fromPoint.map(\.sampleMs))
    }
}

/// HUD state as numbers (for the control) and as lines (for the overlay)
struct HUDState {
    var values: [String: JSONValue] = [:]
    var lines: [(String, String)] = []

    @MainActor static func readInto(_ engine: PlaybackEngine, _ d: PlaybackDiagnostics?) -> HUDState {
        let m = HUDMeasurement.shared
        let a = DisplayMode.shared.snapshot().object ?? [:]
        var s = HUDState()
        var w: [String: JSONValue] = [:]
        func k(_ x: Double, _ n: Int = 2) -> String { String(format: "%.\(n)f", x).replacingOccurrences(of: ".", with: ",") }

        // Output
        var off: [String] = []
        if let hz = m.displayHz {
            w["output_hz_measured"] = .number((hz * 100).rounded() / 100)
            off.append("\(k(hz)) Hz measured (display tick, median 1 s)")
        } else {
            off.append(m.running ? "Hz: measuring …" : "Hz: measurement off")
        }
        var reports: [String] = []
        if case .object(let mo)? = a["mode"], let b = mo["width"]?.whole, let h = mo["height"]?.whole {
            reports.append("\(b)×\(h)")
            w["display_mode"] = .text("\(b)x\(h)")
        }
        if let mx = a["max_frames_s"]?.whole {
            reports.append("max \(mx) frames/s")
            w["display_max_frames_s"] = .whole(mx)
        }
        off.append("Display reports " + (reports.isEmpty ? "nothing" : reports.joined(separator: ", ")))
        #if os(tvOS)
        var kr: [String] = []
        if case .object(let ko)? = a["criteria"], let r = ko["frame_rate"]?.number, let dy = ko["dynamic_range"]?.text {
            kr.append("Criteria \(k(r, 3)) \(dy.uppercased()) set")
        } else {
            kr.append("Criteria none")
        }
        kr.append("Mode switch \(a["switch_running"]?.bool == true ? "running" : "no")")
        kr.append("Matching \(a["adjust_allowed"]?.bool == true ? "on" : "off")")
        off.append(kr.joined(separator: " · "))
        w["criteria_set"] = a["criteria_set"] ?? .bool(false)
        w["switch_running"] = a["switch_running"] ?? .bool(false)
        w["adjust_allowed"] = a["adjust_allowed"] ?? .bool(false)
        off.append("HDMI mode itself: not readable (no API)")
        #endif
        w["hdmi_readable"] = .bool(false)
        let ba = MatchFrameRate.shared
        var frameRateLine = "Match frame rate \(MatchFrameRate.isEnabled ? "on" : "off")"
        if let z = ba.target { frameRateLine += " · target \(k(z, 3)) Hz" }
        if let hz = m.displayHz, let i = HUDMeasurement.expectedRate(engine) {
            let q = hz / i
            frameRateLine += " · \(k(q, 2)) ticks per frame" + (abs(q - q.rounded()) < q * 0.005 ? " (fits)" : " (does not fit)")
            w["ticks_per_frame"] = .number((q * 100).rounded() / 100)
        }
        off.append(frameRateLine + " · \(ba.reason)")
        w["frame_rate_adjust"] = .bool(MatchFrameRate.isEnabled)
        if let z = ba.target { w["frame_rate_target_hz"] = .number((z * 1000).rounded() / 1000) }
        s.lines.append(("OUTPUT", off.joined(separator: "\n")))

        // Video
        var vid: [String] = []
        let content = engine.videoFormat?.frameRate
        var v1: [String] = []
        if let content {
            v1.append("Content \(k(content, 3))/s (stream)")
            w["content_frames_s"] = .number((content * 1000).rounded() / 1000)
        }
        if let f = m.duePerSecond {
            v1.append("due \(k(f, 2))/s (timebase)")
            w["due_frames_s"] = .number((f * 100).rounded() / 100)
        }
        if let c = m.consumedPerSecond {
            v1.append("consumed \(k(c, 2))/s (enqueued − pending)")
            w["consumed_frames_s"] = .number((c * 100).rounded() / 100)
        }
        if !v1.isEmpty { vid.append(v1.joined(separator: " · ")) }
        // Renderer itself (AVVideoPerformanceMetrics): the authoritative number of shown and dropped frames
        if let g = m.rendererDisplayedPerSecond, let v = m.rendererDroppedPerSecond {
            // totalNumberOfFrames runs ahead of the display (counts frames on entry, on the device 26.9/s at 23.98 Hz):
            // as a counter "accepted", what counts is "dropped"
            _ = g
            var r = "Renderer accepted \(m.rendererDisplayed ?? 0) · dropped \(m.rendererDropped ?? 0)"
            if v > 0 { r += " (\(k(v, 1))/s)" }
            if let b = m.rendererCorrupted, b > 0 { r += " · corrupted \(b)" }
            vid.append(r + " (Renderer)")
            w["renderer_accepted_frames_s"] = .number((g * 100).rounded() / 100)
            w["renderer_discarded_frames_s"] = .number((v * 10).rounded() / 10)
        } else {
            vid.append(m.isRendererAvailable == false ? "Renderer: no counters" : "Renderer: measuring …")
        }
        if let n = m.rendererDropped { w["renderer_discarded"] = .whole(n) }
        if let n = m.rendererDisplayed { w["renderer_accepted"] = .whole(n) }
        if let b = m.rendererCorrupted { w["renderer_damaged"] = .whole(b) }
        if let d = m.rendererDelay { w["renderer_delay_s"] = .number((d * 1000).rounded() / 1000) }
        if let a = m.isRendererAvailable { w["renderer_counter"] = .bool(a) }
        var v3: [String] = []
        if HUDMeasurement.countPixels {
            w["samples_without_frame_s"] = .whole(m.samplesWithoutFrame)
            w["samples_with_frame_s"] = .whole(m.samplesWithFrame)
        }
        if HUDMeasurement.countPixels, m.shownPerSecond == nil, m.samplesWithoutFrame > 0, m.samplesWithFrame == 0 {
            v3.append("Pixels: not readable (renderer gives out no displayed frame)")
            w["shown_readable"] = .bool(false)
        }
        if HUDMeasurement.countPixels, let g = m.shownPerSecond {
            w["shown_readable"] = .bool(true)
            // Sampled per display tick: missed ticks (main thread) skip frames, then only a lower bound.
            // With tick ≈ content rate (24 Hz output) exactly one frame falls on each tick; if the tick is at the change,
            // it sees the same one twice and misses the next (aliasing): then the pixel value counts too few.
            let gap = (m.displayHz ?? 0) > 0 && Double(m.ticksPerSecond) < (m.displayHz ?? 0) * 0.9
            let alias = content.map { abs((m.displayHz ?? 0) - $0) < 1.5 } ?? false
            v3.append("Pixels \(gap ? "≥" : "")\(k(g, 1))/s\(alias ? " (tick ≈ content, unreliable)" : " (per tick)")")
            w["shown_frames_s"] = .number((g * 10).rounded() / 10)
            w["shown_lower_bound"] = .bool(gap)
            w["shown_aliasing"] = .bool(alias)
        }
        w["ticks_s"] = .whole(m.ticksPerSecond)
        let late = d?.videoLate ?? 0
        w["late_queued"] = .whole(late)
        if HUDMeasurement.countPixels { w["missing_derived"] = .whole(m.missing) }
        var gl = "Smoothing off"
        if let ga = d?.activeSmoothing, ga != "off" {
            gl = "Smoothing \(ga)" + (engine.converterTargetRate.map { " → \(k($0))/s" } ?? "")
            // Cut detection: at cuts the converter repeats the old frame instead of blending
            if let ws = d?.converter, ws.cutDetection {
                gl += " · cuts \(ws.cutsDetected + ws.brightnessJumps) (repeated \(ws.retried), interpolated \(ws.interpolatedFrames))"
            }
            // Source, working size and upscaling (task Engine 33: 4K computes in 1080p or 720p)
            if let ws = d?.converter, let a = ws.workingSize {
                gl += " · working size \(a), interpolated frames upscaled"
                    + (ws.compactMsMean > 0 ? " (\(k(ws.compactMsMean)) ms)" : "")
            } else if let ws = d?.converter, let q = ws.source {
                gl += " · full size \(q)"
            }
            // Latency limit: pairs without interpolated frames because the lead to the tick was not enough; lead of the last pair
            if let ws = d?.converter {
                gl += " · skipped \(ws.skippedPairs)" + (ws.leadMsLast.map { " · lead \(k($0, 0)) ms" } ?? "")
            }
            // Rest after fallback (original rate) and cause (external load, thermals)
            if d?.smoothingIdle == true {
                gl += " · resting" + (d?.smoothingSafetyNet?.restartInS.map { ", restart in \(k($0, 0)) s" } ?? "")
            }
            if let u = d?.smoothingSafetyNet?.loadCause { gl += " · \(u)" }
            // iPhone/iPad: rests because of Low Power Mode or battery (restart when the condition ends)
            // Power saving (Engine 24): rests because occluded, too hot or lacking power; restart when the reason ends
            if d?.smoothingPowerSavingIdle == true { gl += " · resting (\(d?.smoothingPowerSavingReason ?? "power saving"))" }
        } else if let e = d?.smoothingChoice {
            gl = "Smoothing off" + (e.automatic ? " (automatic: \(e.reason))" : "")
        }
        if let e = d?.smoothingChoice, e.automatic, d?.activeSmoothing != "off" { gl += " · automatic" }
        w["smoothing"] = .text(d?.activeSmoothing ?? "off")
        w["smoothing_idle"] = .bool(d?.smoothingIdle ?? false)
        if let g = d?.smoothingPowerReason { w["smoothing_power"] = .text(g) }
        w["smoothing_power_idle"] = .bool(d?.smoothingPowerIdle ?? false)
        if let g = d?.smoothingPowerSavingReason { w["smoothing_power_saving"] = .text(g) }
        w["smoothing_power_saving_idle"] = .bool(d?.smoothingPowerSavingIdle ?? false)
        if let t = d?.smoothingPowerSaving?.thermal { w["thermal"] = .text(t) }
        if let e = d?.smoothingChoice { w["smoothing_choice"] = .text(e.reason) }
        if let ws = d?.converter {
            if let q = ws.source { w["smoothing_source"] = .text(q) }
            if let a = ws.workingSize { w["smoothing_working_size"] = .text(a) }
            if let h = ws.upscaling { w["smoothing_upscaling"] = .text(h) }
        }
        if let z = engine.converterTargetRate { w["smoothing_target_rate"] = .number((z * 1000).rounded() / 1000) }
        if let ws = d?.converter {
            w["smoothing_cuts_detected"] = .whole(ws.cutsDetected)
            w["smoothing_brightness_jumps"] = .whole(ws.brightnessJumps)
            w["smoothing_interpolated"] = .whole(ws.interpolatedFrames)
            w["smoothing_repeated"] = .whole(ws.retried)
            w["smoothing_skipped"] = .whole(ws.skippedPairs)
            if let v = ws.leadMsLast { w["smoothing_lead_ms"] = .number(v) }
        }
        v3.append("enqueued late \(late)" + (HUDMeasurement.countPixels ? " · missing \(m.missing) (from pixels)" : "") + " · \(gl)")
        vid.append(v3.joined(separator: " · "))
        // Start and seek (task Engine 20, item 3): first frame and first interpolated frame after the last start
        if let st = d?.playbackStarts?.last {
            vid.append("Start " + st.short)
            if let g = st.shownMs { w["start_frame_ms"] = .number(g.rounded()) }
            if let p = st.pairMs { w["start_smooth_ms"] = .number(p.rounded()) }
            w["start_resumed"] = .whole(st.resumes.count)
        }
        // Cadence (pixels per tick, 5 s): intervals of the frame changes, spread and pattern in display ticks
        if let kd = m.cadence {
            var z = "Cadence \(k(kd.meanMs, 1)) ms ± \(k(kd.spreadMs, 1)) (\(k(kd.smallestMs, 1))–\(k(kd.largestMs, 1)))"
            if !kd.pattern.isEmpty { z += " · ticks \(kd.pattern)" }
            vid.append(z + (kd.isUniform(hz: m.displayHz ?? 0) ? " · even" : " · uneven"))
            w["cadence_mean_ms"] = .number((kd.meanMs * 100).rounded() / 100)
            w["cadence_spread_ms"] = .number((kd.spreadMs * 100).rounded() / 100)
            w["cadence_smallest_ms"] = .number((kd.smallestMs * 100).rounded() / 100)
            w["cadence_largest_ms"] = .number((kd.largestMs * 100).rounded() / 100)
            w["cadence_pattern"] = .text(kd.pattern)
            w["cadence_episode"] = .text(kd.episode)
            w["cadence_frames_s"] = .number((kd.framesPerSecond * 100).rounded() / 100)
            w["cadence_even"] = .bool(kd.isUniform(hz: m.displayHz ?? 0))
        }
        // Target from the timebase: pattern, offset of the measurement, distance to the tick boundary (run AL, residual jitter)
        if let s = m.expected {
            vid.append("Target (timebase) ± \(k(s.statsSnapshot.spreadMs, 1)) ms · ticks \(s.statsSnapshot.pattern) · offset \(s.offset) · boundary ≥ \(k(s.limitMinMs, 1)) ms")
            w["target_spread_ms"] = .number((s.statsSnapshot.spreadMs * 100).rounded() / 100)
            w["target_pattern"] = .text(s.statsSnapshot.pattern)
            w["target_offset"] = .text(s.offset)
            w["target_limit_min_ms"] = .number((s.limitMinMs * 100).rounded() / 100)
            w["target_limit_mean_ms"] = .number((s.limitMeanMs * 100).rounded() / 100)
            w["target_deviating_share"] = .number((s.deviatingFraction * 1000).rounded() / 1000)
            w["target_deviating"] = .list(s.deviating.map { .text("\($0.ticks > 0 ? "+" : "")\($0.ticks) at phase \(k($0.phaseMs, 1)) ms, sampled \(k($0.sampleMs, 1)) ms") })
            w["target_sample_matching_ms"] = .number((s.sampleMatchingMs * 100).rounded() / 100)
            w["target_sample_deviating_ms"] = .number((s.sampleDeviatingMs * 100).rounded() / 100)
        }
        // Interlacing: detected and how it is handled (the engine's own path) or without deinterlacing
        if let z = d?.interlaced {
            let mode = z.mode == "video" ? "Video 50i → \(k(z.outputRate, 0))p \(z.procedure.rawValue) (moving \(k(z.motionFraction * 100, 1)) %)"
                                           : "Film (fields from one frame) → \(k(z.outputRate, 0))p woven"
            vid.append("Interlacing: \(mode) · combed \(z.combed) · changes \(z.change) · \(k(z.msPerFrame, 1)) ms/frame")
            w["interlaced"] = .text(z.mode)
            w["interlacing_method"] = .text(z.mode == "video" ? z.procedure.rawValue : "weave")
            w["interlacing_output_frames_s"] = .number(z.outputRate)
        } else if engine.videoFormat?.codecType == kCMVideoCodecType_MPEG2Video {
            vid.append("Interlacing: no own path (renderer weaves)")
            w["interlaced"] = .text("without_deinterlacing")
        }
        // VC-1: decoded by the engine itself
        if let z = d?.vc1 {
            vid.append("VC-1 (own decoder): \(z.decoded) pictures · damaged \(z.damaged) · errors \(z.errors) · parsing \(k(z.parseMsPerFrame, 1)) ms/frame · \(z.threads) threads"
                       + (z.isOnGrid ? " · 24p grid" : "") + (z.gridRestarts > 0 ? " (\(z.gridRestarts) restarts)" : "")
                       + (z.lastError.map { " · \($0)" } ?? ""))
            w["vc1_decoded"] = .whole(z.decoded)
            w["vc1_damaged"] = .whole(z.damaged)
            w["vc1_dropped"] = .whole(z.dropped)
            w["vc1_errors"] = .whole(z.errors)
            w["vc1_film_grid"] = .text(z.isOnGrid ? "yes" : "no")
        }
        // Angle (Blu-ray, DVD): the one playing out of all, last error when switching
        if engine.angleCount > 1 || engine.angleError != nil {
            vid.append("Angle \(engine.angle) of \(engine.angleCount)" + (engine.angleError.map { " · error: \($0)" } ?? ""))
        }
        w["angle"] = .whole(engine.angle)
        w["angle_count"] = .whole(engine.angleCount)
        s.lines.append(("VIDEO", vid.joined(separator: "\n")))

        // Picture
        var image: [String] = []
        let dyn: String
        if d?.displayedDolbyVision == true { dyn = "Dolby Vision" }
        else if d?.displayedTransfer == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String) { dyn = "HDR10" }
        else if d?.displayedTransfer == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String) { dyn = "HLG" }
        else if d?.displayedPixelFormat != nil { dyn = "SDR" }
        else { dyn = "–" }
        w["dynamic_range_frame"] = .text(dyn)
        var b1 = "\(dyn) (frame at the layer)"
        if let e = a["edr_current"]?.number {
            b1 += " · EDR \(k(e)) (system, \(a["hdr_active"]?.bool == true ? "HDR active" : "SDR"))"
            w["edr_current"] = .number(e)
        }
        image.append(b1)
        if let pf = d?.displayedPixelFormat {
            image.append("\(pf) \(d?.displayedSize ?? "")" + (engine.videoFormat.map { " · stream \($0.dimensions.width)×\($0.dimensions.height)" } ?? "")
                        + " · display \(d?.displayedAspect ?? "-")" + (d?.pixelAspect.map { " (pixel \($0))" } ?? ""))
            w["picture_format"] = .text(pf)
            w["size"] = .text(d?.displayedSize ?? "")
            w["aspect_ratio"] = .text(d?.displayedAspect ?? "")
            if let p = d?.pixelAspect { w["pixel_aspect_ratio"] = .text(p) }
        }
        // Geometry (finding Apple TV 13, bars on the left): position of the layer and edges in points, original and interpolated frame
        if let z = VideoPlacement.shared.hudLine(wasShown: d?.displayedGeometry) {
            image.append(z)
            w["position"] = .text(z)
        }
        if let kinds = d?.frameGeometry, !kinds.isEmpty {
            let z = kinds.map(\.short).joined(separator: " · ")
            image.append(z)
            w["frames_geometry"] = .text(z)
        }
        s.lines.append(("PICTURE", image.joined(separator: "\n")))

        // Audio
        var audio: [String] = []
        // Without audio: test mode (-audio off, app.audio_off) or watchdog stage 3; the picture runs on the synchronizer's clock
        if let off = d?.audioOff {
            audio.append(off)
            w["audio_off"] = .text(off)
        }
        if let af = d?.audioFormat {
            audio.append(af + (d?.audioDecoder.map { " · \($0)" } ?? ""))
            w["audio_format"] = .text(af)
            if let dec = d?.audioDecoder { w["audio_decoder"] = .text(dec) }
        }
        let vms = Int(((d?.audioOffset ?? 0) * 1000).rounded())
        w["offset_ms"] = .whole(vms)
        var t2 = "Offset \(vms >= 0 ? "+" : "")\(vms) ms"
        if let v = d?.ahead {
            t2 += " · lead \(k(v, 1)) s"
            w["lead_s"] = .number((v * 10).rounded() / 10)
        }
        audio.append(t2)
        // Audio buffer and underruns (run AG): buffer read/at the renderer, underruns, buffering, automatically flushed
        if let fromPoint = d?.audioBuffer {
            var t3 = "Buffer \(fromPoint.seconds.map { k($0, 1) } ?? "–") s (renderer \(fromPoint.rendererSeconds.map { k($0, 1) } ?? "–"))"
            t3 += " · underruns \(fromPoint.underruns) · buffering \(fromPoint.bufferingStops) · flushed \(fromPoint.autoFlushes)"
            let discarded = (d?.audioBroken ?? 0) + (d?.audioDuplicate ?? 0)
            if fromPoint.late > 0 || discarded > 0 { t3 += " · late \(fromPoint.late) · dropped \(discarded)" }
            audio.append(t3)
            // Timestamps: retimed = container rounded, attached to the end of the previous one; discontinuities = real gaps
            audio.append("Timestamps retimed \(fromPoint.retimed) (up to \(k(fromPoint.retimeMaxMs, 2)) ms) · discontinuities \(fromPoint.discontinuities)")
            // Interventions in the audio in the last 60 s (spike AC-3): all 0 in a calm run
            if let r = d?.audioRegulation {
                let m = { (a: AudioRegulation.Kind) in r.minute[a.rawValue] ?? 0 }
                audio.append("Interventions per min: rate \(m(.rate)) (buffering \(r.bufferingPerMinute)) · clock \(m(.tick)) · volume \(m(.volume)) · offset \(m(.offset)) · \(r.algorithm)")
                w["ton_rate_min"] = .whole(m(.rate))
                w["ton_takt_min"] = .whole(m(.tick))
                w["audio_volume_min"] = .whole(m(.volume))
                w["audio_offset_min"] = .whole(m(.offset))
                w["audio_buffer_min"] = .whole(r.bufferingPerMinute)
                w["audio_algorithm"] = .text(r.algorithm)
            }
            w["audio_matched"] = .whole(fromPoint.retimed)
            w["audio_jumps"] = .whole(fromPoint.discontinuities)
            if let s = fromPoint.seconds { w["audio_buffer_s"] = .number((s * 10).rounded() / 10) }
            w["audio_underruns"] = .whole(fromPoint.underruns)
            w["audio_late"] = .whole(fromPoint.late)
            w["audio_purged"] = .whole(fromPoint.autoFlushes)
            w["buffer"] = .whole(fromPoint.bufferingStops)
        }
        if let io = d?.io, io.waitsLastMinute > 0 {
            audio.append("Network waited \(io.waitsLastMinute)×, \(Int(io.waitMsLastMinute)) ms in 60 s (longest \(Int(io.longestWaitMsLastMinute)) ms)")
        }
        w["network_wait_times_min"] = .whole(d?.io?.waitsLastMinute ?? 0)
        w["network_wait_time_ms_min"] = .whole(Int(d?.io?.waitMsLastMinute ?? 0))
        if let z = ServerLoadWatchdog.shared.hudLine { audio.append("Server " + z) }
        // Connection watchdog: state and probe path (GET /health, older servers GET /server)
        if let v = ConnectionWatchdog.shared {
            let method = v.probePath == .server ? "/server" : "/health"
            audio.append("Connection \(v.state.rawValue) · probe \(method)" + (v.separated ? " · attempt \(v.attempts)" : ""))
            w["connection"] = .text(v.state.rawValue)
            w["connection_probe"] = .text(method)
        }
        w["server_last_high"] = .bool(ServerLoadWatchdog.shared.high)
        s.lines.append(("AUDIO", audio.joined(separator: "\n")))
        // Subtitles: image tracks from the own decoder or as images from the server (schedule, loaded, in flight)
        if let n = engine.selectedSubtitleTrack, let t = engine.tracks.first(where: { $0.number == n }) {
            var ut = "#\(n) \(t.codec) \(t.language)"
            if let q = d?.subtitleSource { ut += " · \(q)" }
            // Recognized (recognize_subtitles): the text comes from the server's text recognition, not from the disc
            if t.isRecognized { ut += " · recognized" }
            w["subtitles_recognized"] = .bool(t.isRecognized)
            if let b = d?.serverSubtitles {
                ut += "\nSchedule \(b.schedule) · \(b.items) images · loaded \(b.imagesLoaded) (\(b.bytes / 1024) KB) · in flight \(b.inFlightCount)/\(b.maxInFlight)"
                    + " · cache \(b.cacheCount) · missed \(b.missed)" + (b.failure > 0 ? " · errors \(b.failure)" : "")
                w["subtitle_frames_loaded"] = .whole(b.imagesLoaded)
                w["subtitle_frames_in_flight_max"] = .whole(b.maxInFlight)
                w["subtitle_frames_missed"] = .whole(b.missed)
                if let p = b.beingReadPercent { w["subtitle_being_read_percent"] = .whole(p) }
                w["subtitle_being_read_requests"] = .whole(b.beingReadRequests)
            }
            if let r = d?.subtitleImage { ut += "\nImage \(r)" }
            w["subtitle_source"] = d?.subtitleSource.map { .text($0) } ?? .null
            s.lines.append(("SUBTITLES", ut))
        }
        if let f = d?.feederFailure ?? d?.videoRendererError ?? d?.audioRendererError { s.lines.append(("ERROR", f)) }
        // UI fluidity (scrolling the library, measured); only after the first scroll
        if let z = Fluidity.shared.hudLine() { s.lines.append(("UI", z)) }
        // Last jump (double tap, touch surface, arrow key), while it is fresh
        if let l = TouchSeeking.shared.lastJump, Date().timeIntervalSince(l.scheduled_at) < 30 {
            let before = Int(Date().timeIntervalSince(l.scheduled_at).rounded())
            s.lines.append(("SEEK", TouchSeeking.text(l.snapshot) + " \(before) s ago"))
            w["sprung"] = .object(["seconds": .whole(l.snapshot.direction * l.snapshot.seconds), "geste": .text(l.snapshot.touchGesture), "forward_s": .whole(before)])
        }
        s.values = w
        return s
    }
}

/// The overlay: top left, monospaced, semi-transparent, without focus and without hit testing
struct DiagnosticsHUD: View {
    /// For the tvOS gesture (VideoLayerView): toggles AppSettings.hud; set at app launch
    static var switchOver: @MainActor () -> Void = {}

    @Environment(PlaybackEngine.self) private var engine
    @State private var d: PlaybackDiagnostics?
    @State private var snapshot = HUDState()

    var body: some View {
        overlay.task { await measure() }
    }

    private func measure() async {
        HUDMeasurement.shared.start(engine)
        defer { HUDMeasurement.shared.end() }
        while !Task.isCancelled {
            d = await engine.diagnostics()
            await HUDMeasurement.shared.queryRenderer()
            StutterLog.shared.renderer(discarded: HUDMeasurement.shared.rendererDropped, waitQueue: d?.videoQueued,
                                             position: engine.currentTime)
            snapshot = HUDState.readInto(engine, d)
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    private var overlay: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let d {
                Text(verbatim: "\(d.state) · \(TimeFormat.text(d.time)) / \(TimeFormat.text(d.duration)) · Rate \(d.rate)")
                    .foregroundStyle(.white.opacity(0.7))
            }
            ForEach(snapshot.lines, id: \.0) { z in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: z.0).foregroundStyle(z.0 == "ERROR" ? Color.failure : .yellow).frame(width: Self.column, alignment: .leading)
                    Text(verbatim: z.1)
                }
            }
        }
        .font(Self.typeface)
        .foregroundStyle(.white)
        .padding(10)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
        .environment(\.colorScheme, .dark)
        // Wrap long lines instead of making the overlay wider than the screen (finding Apple TV 13)
        .fixedSize(horizontal: false, vertical: true)
        .focusable(false)
        .allowsHitTesting(false)
        .identifier("diagnose")
    }

    #if os(tvOS)
    static let rand: CGFloat = 40
    static let barClearance: CGFloat = 110
    static let typeface = Font.system(size: 20, design: .monospaced)
    static let column: CGFloat = 100
    #else
    static let rand: CGFloat = 12
    static let barClearance: CGFloat = 56
    static let typeface = Font.system(size: 11, design: .monospaced)
    static let column: CGFloat = 58
    #endif
}

import CineviaEngine
import CineviaProtocol
import Foundation
import Observation

/// Automatic motion smoothing in the app (task Engine 18): the customer sets nothing.
///
/// - Test at the first launch per device and after every OS update (`SmoothingRealtimeProbe`, in the background, with a
///   time limit), result in `app.smoothing.probe`; if incomplete (time limit), it measures again at the next launch.
/// - Preference `app.smoothing`: `automatic` (default) gives the engine the automatic mode with the test; the fixed
///   values exist only under diagnostics (expert choice) and via control.
/// - Running measurement: the engine reports the mean processor time per playback; it is stored as `msRunning` on the
///   test, the next choice takes the higher number (finding 68af257: 35 ms per pair during playback).
/// - Finding testmac 11.11.2026 (one unhealthy night kept the automatic mode permanently off): unhealthy runs do not count
///   (unhealthy smoothing measurement), the running measurement ages (device restart, 7 days, no date), and if it blocks
///   a mode that the test allows, the automatic mode tries a measurement run after 12 hours (`SmoothingMeasurementRun`).
@MainActor @Observable
final class SmoothingService {
    static let shared = SmoothingService()
    static let probeKey = "app.smoothing.probe"
    /// Delay after launch: the app's startup (library, posters) gets the GPU first
    static let startDelayS = 3.0

    private(set) var probe: SmoothingProbeResult?
    private(set) var running = false
    @ObservationIgnored private weak var engine: PlaybackEngine?
    /// Energy (Energy.swift): learned consumption of this device with and without smoothing; `Basis` = state at app launch
    var consumption = PowerConsumption()
    @ObservationIgnored var baseConsumption = PowerConsumption()
    var consumptionEngine: PlaybackEngine? { engine }
    @ObservationIgnored private weak var settings: AppSettings?
    @ObservationIgnored private var defaults: UserDefaults = .standard

    /// Does the saved test apply to this device and system?
    var isProbeValid: Bool {
        probe?.applies(device: SmoothingRealtimeProbe.device, system: SmoothingRealtimeProbe.system) == true
    }

    /// Preference for this launch only (launch argument `-smoothing`), not saved; takes precedence over the saved one until
    /// the expert choice or control sets one (otherwise the test would restore the saved one when it finishes)
    private(set) var startPreference: SmoothingPreference?

    var wish: SmoothingPreference { startPreference ?? SmoothingPreference(rawValue: settings?.smoothing ?? "") ?? .automatic }

    /// At app launch: load the saved test, pass the preference to the engine, schedule the test, receive running measurement
    func connectTo(engine: PlaybackEngine, settings: AppSettings, defaults: UserDefaults = .standard) {
        self.engine = engine
        self.settings = settings
        self.defaults = defaults
        if LaunchArguments.smoothingHDREightBit {
            AutoSmoothing.hdrEightBitInWorkingSize = true
            LaunchArguments.log("SMOOTHING test mode: HDR from 2160p with 8-bit interpolated frames allowed")
        }
        if let d = defaults.data(forKey: Self.probeKey) { probe = try? JSONDecoder().decode(SmoothingProbeResult.self, from: d) }
        if var p = probe {
            let method = p.ageRunning(boot: SmoothingMeasurementRun.deviceBoot)
            if !method.isEmpty {
                probe = p
                save()
                for w in method { LaunchArguments.log("SMOOTHING running measurement discarded: \(w)") }
            }
        }
        engine.processorMeasurement = { [weak self] m in self?.recordMeasurement(m) }
        connectConsumption(engine: engine, defaults: defaults)
        apply()
        if !isProbeValid || LaunchArguments.isSet("-smoothing-probe-new") {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.startDelayS))
                self?.startProbe()
            }
        }
    }

    /// Pass the preference to the engine (with automatic, together with the test). Order: first the fixed mode, then set
    /// or clear the automatic mode, so the engine reinitializes at most once.
    func apply() {
        guard let engine else { return }
        let w = wish
        if let fixed = w.fixed {
            engine.smoothing = FrameRateConverter.available(fixed) ? fixed : .off
            engine.autoSmoothing = nil
        } else {
            engine.autoSmoothing = AutoSmoothing(probe: isProbeValid ? probe : nil, isProbeRunning: running)
        }
    }

    /// Preference for this launch, without changing the saved one (launch argument `-smoothing`)
    func onlyThisStart(_ w: SmoothingPreference) {
        startPreference = w
        apply()
    }

    /// Set the preference (expert choice, control)
    func setPreference(_ w: SmoothingPreference) {
        startPreference = nil
        settings?.smoothing = w.rawValue
        apply()
    }

    /// Detail page: prewarm processor models for the title's versions (engine `prewarm`, task Engine 28
    /// item 2). The first setup of a size takes time (Apple TV 1.44 s for 720x576, the system compiles the
    /// model); by the time Play is pressed it is usually done, and the system keeps it across app restarts.
    /// Only versions this device decodes itself; the automatic mode rules out Dolby Vision and sources from 48 frames/s.
    func prewarm(_ variants: [File]) {
        guard let engine, !running else { return }
        let sources = variants.compactMap(Self.source)
        let new = engine.prewarm(sources)
        if !new.isEmpty { LaunchArguments.log("SMOOTHING prewarming: \(new.map(\.description).joined(separator: ", "))") }
    }

    static func source(_ d: File) -> SmoothingSource? {
        guard let v = d.tech.video, v.width > 0, v.height > 0,
              v.codec == .h264 || v.codec == .hevc || (v.codec == .mpeg2 && DVDVersion.supportsMPEG2) else { return nil }
        let dv = v.hdr.contains { $0 == .dv5 || $0 == .dv7 || $0 == .dv8 }
        let hdr = !dv && v.hdr.contains { $0 == .hdr10 || $0 == .hdr10plus || $0 == .hlg }
        return SmoothingSource(width: v.width, height: v.height, fps: v.frameRate, hdr: hdr, dolbyVision: dv)
    }

    /// Test in the background (time limit in `SmoothingRealtimeProbe`); if one is already running, do nothing
    func startProbe() {
        guard !running else { return }
        running = true
        apply()
        LaunchArguments.log("SMOOTHING_PROBE start (\(SmoothingRealtimeProbe.device), \(SmoothingRealtimeProbe.system))")
        Task.detached(priority: .utility) {
            let result = SmoothingRealtimeProbe.runLoop()
            await MainActor.run { SmoothingService.shared.probeFinished(result) }
        }
    }

    private func probeFinished(_ e: SmoothingProbeResult) {
        running = false
        // Carry over running measurements from the old test if device and system are the same (only the test is new)
        var new = e
        if let old = probe, old.device == e.device, old.system == e.system {
            for i in new.items.indices {
                guard let a = old.items.first(where: { $0.mode == new.items[i].mode && $0.resolutionClass == new.items[i].resolutionClass }) else { continue }
                new.items[i].msRunning = a.msRunning
                new.items[i].msRunningDate = a.msRunningDate
                new.items[i].msRunningBoot = a.msRunningBoot
                new.items[i].msRunningChecked = a.msRunningChecked
                new.items[i].msRunningDiscarded = a.msRunningDiscarded
            }
        }
        probe = new
        save()
        for z in e.items {
            LaunchArguments.log("SMOOTHING_PROBE \(z.mode) \(z.resolutionClass): runnable=\(z.isRunnable) ms=\(z.msMean.map { String(format: "%.1f", $0) } ?? "-")"
                               + " realtime=\(z.realtime24) 10bit=\(z.tenBit)\(z.reason.map { " (\($0))" } ?? "")")
        }
        LaunchArguments.log("SMOOTHING_PROBE done in \(e.durationS) s, complete=\(e.complete)")
        apply()
    }

    /// Store a playback's running measurement on the test; an unhealthy one only as discarded (diagnostics), it does not count
    func recordMeasurement(_ m: SmoothingMeasurement, now: Date = Date()) {
        // Row of the test: class, in working size from 2160p "2160p@720p" (measured with scaling, Engine 33)
        guard var p = probe, let i = p.items.firstIndex(where: { $0.mode == m.mode.rawValue && $0.resolutionClass == m.line }) else { return }
        p.items[i].msRunningChecked = now
        if let unhealthy = m.unhealthy {
            p.items[i].msRunningDiscarded = String(format: "%.1f ms: %@", m.ms, unhealthy)
            LaunchArguments.log("SMOOTHING running measurement \(m.mode.rawValue) \(m.line): \(m.ms) ms per pair discarded (\(unhealthy))")
        } else {
            p.items[i].msRunning = m.ms
            p.items[i].msRunningDate = now
            p.items[i].msRunningBoot = SmoothingMeasurementRun.deviceBoot
            LaunchArguments.log("SMOOTHING running measurement \(m.mode.rawValue) \(m.line): \(m.ms) ms per pair (\(m.calls) calls)")
        }
        probe = p
        save()
        // For the next playback; the current one decides on its own (switch)
        if wish == .automatic, let engine, engine.autoSmoothing != nil {
            engine.autoSmoothingWithoutRestart(AutoSmoothing(probe: isProbeValid ? p : nil, isProbeRunning: running))
        }
    }

    private func save() {
        if let p = probe, let d = try? JSONEncoder().encode(p) { defaults.set(d, forKey: Self.probeKey) }
    }

    /// Rows for the diagnostics view and control
    var probeRows: [SmoothingProbeResult.Entry] { probe?.items ?? [] }
}

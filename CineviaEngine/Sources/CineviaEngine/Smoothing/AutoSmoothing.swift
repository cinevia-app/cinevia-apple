import Darwin
import Foundation
#if os(iOS)
import UIKit
#endif

/// The app's preference for motion smoothing (setting `app.smoothing`). Default is `automatic`: the customer sets
/// nothing, the app chooses per playback by device, probe and source (task Engine 18, the Owner's product goal).
/// The fixed values exist only under Diagnostics (expert choice) and via the control interface.
public enum SmoothingPreference: String, Sendable, CaseIterable, Codable {
    case automatic, off, lowLatency, highQuality

    /// Fixed mode, nil for `automatic`
    public var fixed: Smoothing? { self == .automatic ? nil : Smoothing(rawValue: rawValue) }
}

/// Size class for the probe: up to 1280 x 720 (720p, also DVD), up to 1920 points edge and
/// 2 073 600 (1080p), or above (2160p). 720p has its own row since finding iPad 377e001 (M1: highQuality
/// 1080p 67 ms, lowLatency 1080p -19730 on every call): whether a mode works smaller is measured by the probe
/// itself.
/// If the 720p row is missing or does not run, the 1080p row applies (the processor never needs less there).
public enum ResolutionClass: String, Sendable, Codable, CaseIterable {
    case p1080 = "1080p", p2160 = "2160p", p720 = "720p"

    public static func from(width: Int, height: Int) -> ResolutionClass {
        if width > 1920 || height > 1080 || width * height > 2_073_600 { return .p2160 }
        return width <= 1280 && height <= 720 ? .p720 : .p1080
    }

    /// Probe row for a source of this class that computes in `work` (task Engine 33, item 2): for 2160p its own
    /// row "2160p@1080p" or "2160p@720p", measured with downscaling and upscaling; 1080p at working size
    /// 720p uses the 720p row as before (processor only). Without a working size, the class itself.
    public func line(work: ResolutionClass?) -> String {
        guard let work, work != self else { return rawValue }
        return self == .p2160 ? "\(rawValue)@\(work.rawValue)" : work.rawValue
    }

    /// Working sizes that come into question for a source of this class, largest first (2160p: 1080p, then 720p;
    /// 1080p: 720p only for lowLatency, finding iPad 7 and finding iPad 8 "no working size for highQuality")
    public func workingSizes(_ m: Smoothing) -> [ResolutionClass] {
        switch self {
        case .p2160: [.p1080, .p720]
        case .p1080: m == .lowLatency ? [.p720] : []
        case .p720: []
        }
    }

    /// Size the probe measures with
    public var probeSize: (Int, Int) {
        switch self {
        case .p720: (1280, 720)
        case .p1080: (1920, 1080)
        case .p2160: (3840, 2160)
        }
    }
}

/// Result of the smoothing probe (`SmoothingRealtimeProbe`), stored per device and OS version. The app runs it
/// on first launch and after every OS update; `get_smoothing` reports it.
public struct SmoothingProbeResult: Sendable, Codable, Equatable {
    public struct Entry: Sendable, Codable, Equatable {
        public var mode: String
        public var resolutionClass: String
        /// Could the processor run at all (API, isSupported, size limit, session, no errors)?
        public var isRunnable: Bool
        /// Real time at 23.976 frames/s (mean at most `AutoSmoothing.realtimeShare` of the source interval)
        public var realtime24: Bool
        /// Mean and largest time per frame pair (2 interpolated frames), without the first calls (startup)
        public var msMean: Double?
        public var msMax: Double?
        public var calls: Int
        public var failure: Int
        /// startSession (the first time per size the system compiles the model, 10-13 s on the Mac)
        public var setupDurationMs: Double?
        /// Pixel format the processor works in, and whether it holds 10 bit (or more) (HDR10 without banding)
        public var pixelFormat: String?
        public var tenBit: Bool
        /// Mean per probe block (from version 3: three blocks, `msMean` is their median)
        public var msBlocks: [Double]?
        /// Unscored warm-up calls (from version 3)
        public var warmupCalls: Int?
        /// Rows "2160p@1080p" and "2160p@720p" (from version 4): share of downscaling (one source frame per pair) and
        /// upscaling (two interpolated frames) in `msMean`
        public var msScaling: Double?
        /// Why not runnable or not real time (human-readable, for diagnostics)
        public var reason: String?
        /// Running measurement (mean per pair over a whole playback, stored by the app): counts if it is higher
        /// than the probe (Owner's finding: the probe measures the idle processor, playback needs more)
        public var msRunning: Double?
        /// When and in which device uptime (system boot time, `core.boottime`) `msRunning` was measured. Without a
        /// date, after a device restart or after `SmoothingMeasurementRun.maxAgeS` it no longer applies
        /// (`SmoothingProbeResult.ageRunning`).
        public var msRunningDate: Date?
        public var msRunningBoot: Date?
        /// Last playback with this mode, including an unhealthy one (for the interval between measurement runs)
        public var msRunningChecked: Date?
        /// Last discarded running measurement with reason (diagnostics), e.g. "103.3 ms: window occluded"
        public var msRunningDiscarded: String?
        /// Decisive time per pair: the higher of probe and running measurement
        public var msEffective: Double? { msMean.map { max($0, msRunning ?? 0) } }

        /// Measurement run due (self-healing, finding testmac 11.11.2026): the running measurement keeps the mode above the
        /// limit, the probe does not, and the last playback with the mode is `SmoothingMeasurementRun.intervalS` ago.
        /// Then the next playback may try the mode once more with the probe's number; the safety net catches a run
        /// that is really too slow as usual, and its measurement replaces the old one.
        public func isMeasurementRunDue(limit: Double, now: Date) -> Bool {
            guard let l = msRunning, l > limit, let p = msMean, p <= limit else { return false }
            let last = max(msRunningDate ?? .distantPast, msRunningChecked ?? .distantPast)
            return now.timeIntervalSince(last) >= SmoothingMeasurementRun.intervalS
        }

        public init(mode: String, resolutionClass: String, isRunnable: Bool = false, realtime24: Bool = false, msMean: Double? = nil,
                    msMax: Double? = nil, calls: Int = 0, failure: Int = 0, setupDurationMs: Double? = nil, pixelFormat: String? = nil,
                    tenBit: Bool = false, reason: String? = nil) {
            self.mode = mode; self.resolutionClass = resolutionClass; self.isRunnable = isRunnable; self.realtime24 = realtime24
            self.msMean = msMean; self.msMax = msMax; self.calls = calls; self.failure = failure
            self.setupDurationMs = setupDurationMs; self.pixelFormat = pixelFormat; self.tenBit = tenBit; self.reason = reason
        }
    }

    /// Device model (`hw.machine`, e.g. AppleTV14,1) and OS version: if either changes, the app measures again
    public var device: String
    public var system: String
    /// Probe version; a new version (different measurement, different threshold) measures again
    public var version: Int
    public var date: Date
    public var durationS: Double
    /// false: time limit reached or cancelled; the app measures again on the next launch
    public var complete: Bool
    public var items: [Entry]

    public init(device: String, system: String, version: Int = SmoothingRealtimeProbe.version, date: Date = Date(),
                durationS: Double = 0, complete: Bool = true, items: [Entry] = []) {
        self.device = device; self.system = system; self.version = version; self.date = date
        self.durationS = durationS; self.complete = complete; self.items = items
    }

    /// Discards running measurements that no longer apply: without a date (stored before this rule), older than
    /// `SmoothingMeasurementRun.maxAgeS` or from an earlier device uptime (restart; `boot` with 60 s tolerance,
    /// the boot time shifts with the clock). Returns the discarded ones as text (log).
    @discardableResult
    public mutating func ageRunning(now: Date = Date(), boot: Date?) -> [String] {
        var method: [String] = []
        for i in items.indices {
            guard let ms = items[i].msRunning else { continue }
            let e = items[i]
            let reason: String? = if let d = e.msRunningDate {
                if now.timeIntervalSince(d) > SmoothingMeasurementRun.maxAgeS {
                    String(format: "older than %.0f days", SmoothingMeasurementRun.maxAgeS / 86400)
                } else if let b = boot, let mb = e.msRunningBoot, abs(b.timeIntervalSince(mb)) > 60 {
                    "device restarted"
                } else if boot != nil, e.msRunningBoot == nil { "without device boot time" } else { nil }
            } else { "without date" }
            guard let reason else { continue }
            items[i].msRunning = nil
            items[i].msRunningDate = nil
            items[i].msRunningBoot = nil
            items[i].msRunningDiscarded = String(format: "%.1f ms: %@", ms, reason)
            method.append("\(e.mode) \(e.resolutionClass) \(items[i].msRunningDiscarded!)")
        }
        return method
    }

    /// Row by key ("1080p", "2160p@720p"); for size classes like `item(_:_:)`
    public func item(_ mode: Smoothing, line: String) -> Entry? {
        if let k = ResolutionClass(rawValue: line) { return item(mode, k) }
        return items.first { $0.mode == mode.rawValue && $0.resolutionClass == line }
    }

    public func item(_ mode: Smoothing, _ resolutionClass: ResolutionClass) -> Entry? {
        let e = items.first { $0.mode == mode.rawValue && $0.resolutionClass == resolutionClass.rawValue }
        // 720p without its own runnable row (probe before version 2, time limit): the 1080p row as before
        if resolutionClass == .p720, e?.isRunnable != true, let g = item(mode, .p1080), g.isRunnable { return g }
        return e
    }

    /// Does the stored probe still apply to this device, this OS and this probe?
    public func applies(device: String, system: String) -> Bool {
        complete && self.device == device && self.system == system && version == SmoothingRealtimeProbe.version
    }
}

/// Source, as far as the choice needs it (from `VideoFormat`, directly in tests)
public struct SmoothingSource: Sendable, Equatable {
    public var width: Int
    public var height: Int
    public var fps: Double?
    /// HDR with PQ or HLG (HDR10, HLG), without Dolby Vision
    public var hdr: Bool
    /// Dolby Vision that the engine outputs as Dolby Vision (RPU)
    public var dolbyVision: Bool

    public init(width: Int, height: Int, fps: Double?, hdr: Bool = false, dolbyVision: Bool = false) {
        self.width = width; self.height = height; self.fps = fps; self.hdr = hdr; self.dolbyVision = dolbyVision
    }

    public init(_ f: VideoFormat) {
        let dv = f.dolbyVision?.output != nil
        self.init(width: Int(f.dimensions.width), height: Int(f.dimensions.height), fps: f.frameRate,
                  hdr: !dv && f.isHDR, dolbyVision: dv)
    }
}

/// What the automatic mode (or the fixed preference) chose for a playback, and why
public struct SmoothingDecision: Sendable, Equatable, Codable {
    public var mode: Smoothing
    /// true: chosen automatically; false: fixed preference (expert choice)
    public var automatic: Bool
    public var reason: String
    /// off due to Low Power Mode or battery (`SmoothingPower`): when the state ends, the engine chooses again
    public var dueToPower: Bool?

    public init(mode: Smoothing, automatic: Bool, reason: String, dueToPower: Bool? = nil) {
        self.mode = mode; self.automatic = automatic; self.reason = reason; self.dueToPower = dueToPower
    }
}

/// Device power for the automatic mode (task Engine 21, item 4): on iPhone and iPad no smoothing in
/// Low Power Mode or with less than 20 % battery when unplugged. The processor computes each frame pair on GPU/ANE (Mac:
/// 25-30 ms per 41.7 ms); that costs battery, while the original rate with a matching cadence does without it. Unchanged
/// when plugged in, on the Mac and on Apple TV. Rationale for the thresholds in docs/offen.md 0y (4).
public struct SmoothingPower: Sendable, Equatable, Codable {
    public var lowPowerMode: Bool
    /// 0 ... 1, nil: unknown (Simulator, Mac without battery)
    public var battery: Double?
    /// Plugged in (charging or full); nil: unknown
    public var onPower: Bool?

    /// Below this charge when unplugged, no smoothing. 20 %: that is where iOS itself offers Low Power Mode; whoever
    /// declines it should still not pay battery for interpolated frames. Unplugged, the charge only falls, so there is
    /// no oscillation around the threshold (it does not apply when plugged in).
    public static let batteryLimit = 0.20

    public init(lowPowerMode: Bool = false, battery: Double? = nil, onPower: Bool? = nil) {
        self.lowPowerMode = lowPowerMode; self.battery = battery; self.onPower = onPower
    }

    /// Reason for no smoothing or resting, nil: power plays no role
    public func reason(_ p: AutoSmoothing.Platform) -> String? {
        guard p == .iOS else { return nil }
        if lowPowerMode { return "Low Power Mode" }
        if let a = battery, a >= 0, a < Self.batteryLimit, onPower == false {
            return String(format: "battery %.0f %% unplugged (below %.0f %%)", a * 100, Self.batteryLimit * 100)
        }
        return nil
    }

    /// What the engine does during a playback when the power state changes (testable without a device)
    public enum Step: String, Sendable, Equatable { case none, resting, warmRestart, reselect }

    /// `reason`: now; `isIdle`: converter is already resting due to power; `converter`: smoothing is running (or
    /// resting);
    /// `offDueToPower`: the choice for this file was "aus" due to power
    public static func step(reason: String?, isIdle: Bool, converter: Bool, offDueToPower: Bool) -> Step {
        if converter {
            if reason != nil, !isIdle { return .resting }
            if reason == nil, isIdle { return .warmRestart }
            return .none
        }
        return reason == nil && offDueToPower ? .reselect : .none
    }

    /// For testing in the Simulator (which has neither battery nor Low Power Mode): `SMOOTHING_POWER` with
    /// `power_saving` or `battery=0.15,mains=0`
    static func fromEnvironment(_ t: String) -> SmoothingPower {
        var s = SmoothingPower()
        for part in t.split(separator: ",") {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            switch kv[0] {
            case "power_saving": s.lowPowerMode = kv.count < 2 || kv[1] != "0"
            case "battery": s.battery = kv.count > 1 ? Double(kv[1]) : nil
            case "mains": s.onPower = kv.count > 1 ? kv[1] != "0" : nil
            default: break
            }
        }
        return s
    }

    /// Device state now
    @MainActor public static func now() -> SmoothingPower {
        if let t = ProcessInfo.processInfo.environment["SMOOTHING_POWER"] { return fromEnvironment(t) }
        #if os(iOS)
        let d = UIDevice.current
        if !d.isBatteryMonitoringEnabled { d.isBatteryMonitoringEnabled = true }
        let battery = d.batteryLevel < 0 ? nil : Double(d.batteryLevel)
        let network: Bool? = switch d.batteryState {
        case .unknown: nil
        case .unplugged: false
        default: true
        }
        return SmoothingPower(lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled, battery: battery, onPower: network)
        #elseif os(macOS)
        return SmoothingPower(lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
        #else
        return SmoothingPower()
        #endif
    }
}

/// Choice of smoothing per playback, without a customer setting.
///
/// Rules (task Engine 18, rationale in docs/offen.md 0v):
/// - Dolby Vision never (the second path decodes itself, the RPU would be lost).
/// - Sources at 48 frames/s or more never (already smooth).
/// - A preferred order per platform: Mac and iPad/iPhone `highQuality`, then `lowLatency`; Apple TV only
///   `lowLatency` (`VTFrameRateConversionConfiguration` does not exist on tvOS).
/// - A mode only comes into question if the probe has run for the size class (1080p/2160p) and the processor
///   needs at most `realtimeShare` of the source interval per frame pair (the rest for decoder and display).
/// - Reserve (Owner's finding with 68af257: highQuality on the Mac at 35 of 41.7 ms, one spike switched it off): the
///   preferred mode only if it needs at most `reserveFraction`; otherwise the fastest of the possible modes.
///   The higher number of probe and running measurement is decisive (`msEffective`).
/// - HDR only via a path that holds 10 bit (`highQuality` computes in RGBA half float; `lowLatency` outputs
///   8 bit 4:2:0 and would only come into question if the probe reports a 10-bit format).
/// - Without a valid probe (still running, time limit, Simulator) no smoothing: rather the original rate with a matching
///   cadence than an attempt that stutters.
public struct AutoSmoothing: Sendable, Equatable {
    public enum Platform: String, Sendable, Codable { case macOS, iOS, tvOS }

    /// Share of the source interval the processor may need per pair on average (0.9 x 41.7 ms = 37.5 ms at 23.976)
    public static let realtimeShare = 0.9
    /// Share up to which the preferred mode applies without comparison (reserve for spikes, Owner: about 70 %)
    public static let reserveFraction = 0.7

    /// Test mode only (visual check on Apple TV, task Engine 33): HDR from 2160p also with an 8-bit processor when
    /// it computes at working size. The originals stay 10 bit (x420), only the upscaled interpolated frames have 8 bit
    /// per channel (banding possible in dark gradients). Default off; `SMOOTHING_HDR_8BIT=1` or app
    /// `-smoothing-hdr-8bit`.
    nonisolated(unsafe) public static var hdrEightBitInWorkingSize = ProcessInfo.processInfo.environment["SMOOTHING_HDR_8BIT"] == "1"

    public var platform: Platform
    public var probe: SmoothingProbeResult?
    /// Device power at the time of the choice (set by the engine per choice); nil: plays no role
    public var stream: SmoothingPower?
    /// Probe is currently running (for the reason)
    public var isProbeRunning: Bool
    /// Time of the choice (measurement run due?); nil: now. For tests.
    public var now: Date?

    public init(platform: Platform = .current, probe: SmoothingProbeResult?, isProbeRunning: Bool = false) {
        self.platform = platform; self.probe = probe; self.isProbeRunning = isProbeRunning
    }

    /// Order of the modes per platform
    public var order: [Smoothing] {
        switch platform {
        case .macOS, .iOS: [.highQuality, .lowLatency]
        case .tvOS: [.lowLatency]
        }
    }

    public func choice(_ q: SmoothingSource) -> SmoothingDecision {
        func off(_ g: String) -> SmoothingDecision { .init(mode: .off, automatic: true, reason: g) }
        if q.dolbyVision { return off("Dolby Vision stays on the normal path (RPU)") }
        let fps = q.fps ?? 24
        if fps >= 48 { return off(String(format: "source already has %.2f frames/s", fps)) }
        if let g = stream?.reason(platform) {
            return .init(mode: .off, automatic: true, reason: "\(g): no smoothing (saving battery)", dueToPower: true)
        }
        guard let probe else {
            return off(isProbeRunning ? "smoothing probe still running" : "no smoothing probe for this device")
        }
        let (possible, reasons) = candidates(q, probe)
        guard let earliest = possible.first else {
            return off(reasons.isEmpty ? "no mode on this platform" : reasons.joined(separator: "; "))
        }
        let intervalMs = 1000 / max(fps, 1)
        let resolutionClass = ResolutionClass.from(width: q.width, height: q.height)
        func text(_ k: (mode: Smoothing, ms: Double, workingSize: ResolutionClass?), _ addition: String) -> String {
            let work = k.workingSize.map {
                " at working size \($0.rawValue)" + (resolutionClass == .p2160 ? " (interpolated frames upscaled, measured with scaling)" : "")
            } ?? ""
            let isTenBit = probe.item(k.mode, line: resolutionClass.line(work: k.workingSize))?.tenBit ?? true
            let hdr = !q.hdr ? "" : isTenBit ? ", HDR with 10 bit" : ", HDR: interpolated frames 8 bit, originals 10 bit (test mode)"
            var t = String(format: "%@ %@%@: %.1f ms per pair = %.0f %% of the %.1f ms budget%@%@", k.mode.rawValue,
                           resolutionClass.rawValue, work, k.ms, k.ms / intervalMs * 100, intervalMs, hdr, addition)
            if let e = probe.item(k.mode, line: resolutionClass.line(work: k.workingSize)), let l = e.msRunning,
               e.isMeasurementRunDue(limit: intervalMs * Self.realtimeShare, now: now ?? Date()) {
                t += String(format: "; measurement run: running measurement %.1f ms%@ is measured again", l,
                            e.msRunningDate.map { " from " + $0.formatted(.iso8601) } ?? "")
            }
            return t
        }
        // Preferred mode with reserve, otherwise the fastest (on a tie, the platform's order)
        if earliest.mode == order.first, earliest.ms <= intervalMs * Self.reserveFraction {
            return .init(mode: earliest.mode, automatic: true, reason: text(earliest, ""))
        }
        let fastest = possible.min { $0.ms < $1.ms } ?? earliest
        let preferred = possible.first { $0.mode == order.first }
        let addition: String
        if fastest.mode == order.first {
            addition = " (no reserve, no faster mode)"
        } else if let b = preferred {
            addition = String(format: " (instead of %@ with %.1f ms, over %.0f %%)", b.mode.rawValue, b.ms, Self.reserveFraction * 100)
        } else {
            addition = " (instead of \(order.first?.rawValue ?? "-"): \(reasons.first ?? "not possible"))"
        }
        return .init(mode: fastest.mode, automatic: true, reason: text(fastest, addition))
    }

    /// Modes that run in real time for the source (platform order, with effective time per pair and
    /// working size), and reasons for the others.
    ///
    /// Working size (finding iPad 7, iPad M1): `lowLatency` 1080p fails there at the processor's size limit
    /// (-19730, also with other phases), 720p runs in 22.5 ms. If a 1080p mode `lowLatency` does not work
    /// (fails or too slow), it computes in 720p if the probe's own 720p row is runnable and real time;
    /// the original frames stay 1080p. From 1080p only for `lowLatency` (highQuality was not faster
    /// on the iPad in 720p).
    ///
    /// 2160p (task Engine 33, item 2): the same logic in both modes with the rows "2160p@1080p" and "2160p@720p",
    /// which include downscaling and upscaling; 1080p before 720p, the first with reserve, otherwise the first in real
    /// time. HDR only if the processor holds 10 bit (as with 1080p); Dolby Vision never.
    public func candidates(_ q: SmoothingSource, _ probe: SmoothingProbeResult)
        -> ([(mode: Smoothing, ms: Double, workingSize: ResolutionClass?)], [String]) {
        let resolutionClass = ResolutionClass.from(width: q.width, height: q.height)
        let intervalMs = 1000 / max(q.fps ?? 24, 1)
        let limit = intervalMs * Self.realtimeShare
        var reasons: [String] = []
        var possible: [(mode: Smoothing, ms: Double, workingSize: ResolutionClass?)] = []
        /// Time per pair if the mode works in this row; otherwise the reason
        func check(_ m: Smoothing, _ k: ResolutionClass, _ e: SmoothingProbeResult.Entry?, work: Bool = false) -> (ms: Double?, reason: String?) {
            guard let e else { return (nil, "\(m.rawValue) \(k.rawValue) not probed") }
            guard e.isRunnable, let effective = e.msEffective else { return (nil, "\(m.rawValue) \(k.rawValue): \(e.reason ?? "does not run")") }
            // Self-healing: only the running measurement is above the limit and old enough, then use the probe
            let ms = e.isMeasurementRunDue(limit: limit, now: now ?? Date()) ? (e.msMean ?? effective) : effective
            guard ms <= limit else {
                return (nil, String(format: "%@ %@: %.1f ms per pair, limit %.1f ms", m.rawValue, k.rawValue, ms, limit))
            }
            if q.hdr, !e.tenBit, !(work && resolutionClass == .p2160 && Self.hdrEightBitInWorkingSize) {
                return (nil, "\(m.rawValue): HDR, but only 8 bit (\(e.pixelFormat ?? "?"))")
            }
            return (ms, nil)
        }
        for m in order {
            let full = check(m, resolutionClass, probe.item(m, resolutionClass))
            if let ms = full.ms { possible.append((m, ms, nil)); continue }
            // Working sizes, largest first; the first with reserve, otherwise the first in real time (task Engine 33:
            // "processor budget with reserve as before"). Only the probe's own rows (720p without fallback to 1080p).
            var work: [(k: ResolutionClass, ms: Double)] = []
            var workReasons: [String] = []
            for a in resolutionClass.workingSizes(m) {
                let z = resolutionClass.line(work: a)
                let r = check(m, a, probe.items.first { $0.mode == m.rawValue && $0.resolutionClass == z }, work: true)
                if let ms = r.ms { work.append((a, ms)) } else if resolutionClass == .p2160 {
                    workReasons.append((r.reason ?? "not possible").replacingOccurrences(of: " \(a.rawValue)", with: " \(z)"))
                }
            }
            if let a = work.first(where: { $0.ms <= intervalMs * Self.reserveFraction }) ?? work.first {
                possible.append((m, a.ms, a.k))
                continue
            }
            reasons.append(([full.reason ?? "\(m.rawValue) \(resolutionClass.rawValue) not possible"] + workReasons).joined(separator: ", "))
        }
        return (possible, reasons)
    }

    /// Working size for a mode and a source as `candidates` chooses it (nil: source size); for every
    /// converter of the engine (start, switch via the switch)
    public func workingSize(forValue mode: Smoothing, _ q: SmoothingSource) -> ResolutionClass? {
        guard let probe else { return nil }
        return candidates(q, probe).0.first { $0.mode == mode }?.workingSize
    }

    /// Replacement during playback (spike or running measurement above the reserve): another possible mode that
    /// according to the probe is faster than the current one now (`runningMs`). nil: none, then smoothing rests.
    public func fallback(forValue mode: Smoothing, _ q: SmoothingSource, runningMs: Double) -> Smoothing? {
        guard let probe else { return nil }
        return candidates(q, probe).0.filter { $0.mode != mode && $0.ms < runningMs }.min { $0.ms < $1.ms }?.mode
    }
}

public extension AutoSmoothing.Platform {
    static var current: Self {
        #if os(tvOS)
        .tvOS
        #elseif os(iOS)
        .iOS
        #else
        .macOS
        #endif
    }
}

/// Is a playback fit to be a running measurement (`msRunning`)? Finding testmac 11.11.2026: an unhealthy night (window
/// occluded, audio broken, processor 103 ms on average instead of the probe's 30.9 ms) kept the automatic mode off
/// permanently; without smoothing no new measurement arises, the value stayed forever. The engine collects the reasons
/// per converter, the app discards an unhealthy measurement, lets healthy ones age and tries a measurement run after
/// `intervalS` (`Entry.isMeasurementRunDue`).
public struct SmoothingMeasurementRun: Sendable, Equatable {
    /// Idle share of the output frames from which the measurement does not count (the time per pair then comes from a
    /// few, often cold calls around the idle phase)
    public static let idleFractionLimit = 0.25
    /// Share of seconds with a load cause (foreign load, system full, thermals, power saving) from which it does not
    /// count
    public static let loadShareLimit = 0.1
    /// Maximum age of a running measurement (7 days: system services, indexing, updates change the situation)
    public static let maxAgeS: Double = 7 * 86400
    /// Interval between measurement runs while the running measurement blocks a mode (12 hours: at most one attempt per
    /// evening; a device that is really too slow falls back via the safety net during the measurement run as usual)
    public static let intervalS: Double = 12 * 3600

    public private(set) var reasons: [String] = []
    public private(set) var seconds = 0
    public private(set) var loadSeconds = 0
    public private(set) var lastLoad: String?

    public init() {}

    /// Device boot time (`core.boottime`): if it changes, a running measurement no longer applies
    public static let deviceBoot: Date? = {
        var tv = timeval()
        var size = MemoryLayout<timeval>.stride
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&mib, 2, &tv, &size, nil, 0) == 0, tv.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(tv.tv_sec) + TimeInterval(tv.tv_usec) / 1_000_000)
    }()

    /// A reason for the whole run (display hidden, audio problem); duplicates count once
    public mutating func remember(_ g: String) { if !reasons.contains(g) { reasons.append(g) } }

    /// Load measurement about every second (`SmoothingLoad.cause`, nil: quiet)
    public mutating func second(loadCause: String?) {
        seconds += 1
        if let u = loadCause { loadSeconds += 1; lastLoad = u }
    }

    /// Verdict on the run with the converter's counters; nil: healthy
    public func unhealthy(overdue: Int, emergencyPairs: Int, idleFrames: Int, emitted: Int) -> String? {
        var g = reasons
        if overdue > 0 || emergencyPairs > 0 {
            g.append("emergency mode (\(overdue) overdue calls, \(emergencyPairs) pairs)")
        }
        if emitted > 0, Double(idleFrames) / Double(emitted) >= Self.idleFractionLimit {
            g.append(String(format: "idle share %.0f %%", Double(idleFrames) / Double(emitted) * 100))
        }
        if seconds > 0, Double(loadSeconds) / Double(seconds) >= Self.loadShareLimit {
            g.append(String(format: "load in %d of %d s (%@)", loadSeconds, seconds, lastLoad ?? "?"))
        }
        return g.isEmpty ? nil : g.joined(separator: "; ")
    }
}

/// Running measurement of a playback for the app (`PlaybackEngine.processorMeasurement`)
public struct SmoothingMeasurement: Sendable, Equatable {
    public var mode: Smoothing
    public var resolutionClass: ResolutionClass
    /// Probe row the measurement applies to ("720p", "2160p@720p"); if not given, the class
    public var line: String
    /// Mean per pair in milliseconds (rows "2160p@…": with downscaling and upscaling, like the probe)
    public var ms: Double
    public var calls: Int
    /// Why the run is unfit (nil: healthy); the app then discards the number
    public var unhealthy: String?

    public init(mode: Smoothing, resolutionClass: ResolutionClass, line: String? = nil, ms: Double, calls: Int, unhealthy: String? = nil) {
        self.mode = mode; self.resolutionClass = resolutionClass; self.line = line ?? resolutionClass.rawValue; self.ms = ms; self.calls = calls
        self.unhealthy = unhealthy
    }
}

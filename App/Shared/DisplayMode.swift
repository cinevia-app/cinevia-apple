import AVFoundation
import os
import CineviaEngine
import CineviaProtocol
import QuartzCore
#if os(tvOS)
import AVKit
#endif
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Active display mode for diagnostics (`diagnose` under "display", DIAGNOSE lines in the log), so that
/// nobody has to check at the TV.
///
/// Public interfaces only. What the HDMI output really drives (frame rate, dynamic range), tvOS does not reveal
/// directly: `AVDisplayCriteria` has no readable properties, `displayedHz`/`displayedRange` are not
/// public API. Therefore:
/// - Frame rate: measured from the interval between screen refreshes (CADisplayLink), which is the output's rate;
///   plus the screen's `maximumFramesPerSecond`.
/// - Dynamic range: `currentEDRHeadroom` > 1 means the output is currently in HDR mode (SDR gives 1);
///   `potentialEDRHeadroom` and `AVPlayer.eligibleForHDRPlayback` tell whether TV and device can do HDR.
/// - Criteria: what the app itself set as `preferredDisplayCriteria` (from the video format), plus
///   `isDisplayCriteriaMatchingEnabled` (setting "Match frame rate/dynamic range") and
///   `isDisplayModeSwitchInProgress` with the number and duration of mode switches.
/// `AVPlayer.eligibleForHDRPlayback`, but never on the main thread. The first query fills the decoder directory in
/// VideoToolbox (`pthread_once`) and waits while another thread is filling it: on the Mac this way the
/// first `diagnose` after launch held the main thread for over 1 s, a running scroll job of the control ran
/// out meanwhile and "aborted after one line" (Engine 29, resolved in Engine 30 with `sample`). Read once at launch
/// in the background and again when the system reports a change (different TV, HDR at the output on/off); until then
/// `nil` (diagnostics: null, HDR setup hint: unknown, checked again afterwards).
enum HDRCapability {
    private static let cache = OSAllocatedUnfairLock<Bool?>(initialState: nil)
    nonisolated(unsafe) private static var observer: NSObjectProtocol?

    static var value: Bool? { cache.withLock { $0 } }

    /// At app launch (once)
    @MainActor static func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: AVPlayer.eligibleForHDRPlaybackDidChangeNotification,
                                                            object: nil, queue: nil) { _ in readFile() }
        readFile()
    }

    private static func readFile() {
        Task.detached(priority: .utility) {
            let w = AVPlayer.eligibleForHDRPlayback
            let old = cache.withLock { x -> Bool? in defer { x = w }; return x }
            guard old != w else { return }
            await MainActor.run { Setup.shared?.check() }
        }
    }
}

@MainActor final class DisplayMode {
    static let shared = DisplayMode()

    /// What the app requested as display criteria (nil: none, i.e. the mode for the UI)
    struct DisplayModeRequest {
        let frameRate: Double
        let dynamicRange: String
        let width: Int
        let height: Int
    }
    private(set) var wish: DisplayModeRequest?
    private var requestSince: Date?

    private var switchCount = 0
    private var switchStart: Date?
    private var lastSwitchDuration: Double?
    private var lastSwitchEnd: Date?

    private var measurement: MeasurementRun?
    private var observer: [NSObjectProtocol] = []

    #if canImport(UIKit)
    /// Window of the video layer (tvOS: its avDisplayManager); otherwise the app's first window
    weak var window: UIWindow?
    #endif

    private init() {
        #if os(tvOS)
        let nc = NotificationCenter.default
        observer.append(nc.addObserver(forName: .AVDisplayManagerModeSwitchStart, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { DisplayMode.shared.switchBegan() }
        })
        observer.append(nc.addObserver(forName: .AVDisplayManagerModeSwitchEnd, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { DisplayMode.shared.switchEnded() }
        })
        #endif
    }

    /// Last events of the display criteria (set, clear, mode switch) with reason, for diagnostics
    private(set) var events: [String] = []
    private let beginning = Date()

    private func event(_ text: String) {
        LaunchArguments.log("DISPLAY " + text)
        events.append(String(format: "%.1f s ", Date().timeIntervalSince(beginning)) + text)
        if events.count > 20 { events.removeFirst(events.count - 20) }
    }

    #if os(tvOS)
    /// System setting "Match Content > Match Frame Rate"; nil without a window
    var isMatchingAllowed: Bool? { (assignedWindow ?? window ?? Self.firstWindow())?.avDisplayManager.isDisplayCriteriaMatchingEnabled }
    #endif

    /// Is an HDMI mode switch in progress right now? Meanwhile the app reads nothing from the screen and no
    /// pixels of the video layer (crash on the device with -hud). Without an end notification it counts as over after 15 s.
    var isSwitching: Bool {
        if let b = switchStart, Date().timeIntervalSince(b) < 15 { return true }
        #if os(tvOS)
        if let f = assignedWindow, f.avDisplayManager.isDisplayModeSwitchInProgress { return true }
        #endif
        return false
    }

    private func switchBegan() {
        switchCount += 1
        switchStart = Date()
        #if os(tvOS)
        let isSet = assignedWindow.map { $0.avDisplayManager.preferredDisplayCriteria != nil }
        event("Mode switch begins (\(switchCount)), criteria \(isSet == true ? "set" : "none")")
        #else
        event("Mode switch begins (\(switchCount))")
        #endif
    }

    private func switchEnded() {
        let end = Date()
        if let b = switchStart { lastSwitchDuration = end.timeIntervalSince(b) }
        switchStart = nil
        lastSwitchEnd = end
        measurement?.reset()
        event("Mode switch ended after \(lastSwitchDuration.map { String(format: "%.2f s", $0) } ?? "?")")
        let number = switchCount
        if measurement == nil { measurement = MeasurementRun() }
        measurement?.queried()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.checkAfterSwitch()
            try? await Task.sleep(for: .seconds(2))
            guard let self, self.switchCount == number, !self.isSwitching else { return }
            self.measurement?.queried()
            let hz = self.measurement?.hz.map { String(format: "%.3f Hz", $0) } ?? "no measurement"
            self.event("After mode switch \(number): measured \(hz), \(self.modeText() ?? "mode ?")")
        }
    }

    #if os(tvOS)
    /// What makes up the criteria; same key = do nothing (no new AVDisplayCriteria object, no mode switch)
    private struct LookupKey: Equatable {
        let milliHz: Int, width: Int, height: Int, dynamicRange: String, codec: CMVideoCodecType
    }
    private var isSet: LookupKey?
    private var assignedFormat: VideoFormat?
    private weak var assignedWindow: UIWindow?
    private var clearTask: Task<Void, Never>?
    private var reapplied = false
    private var setCount = 0
    private var clearOperations = 0
    /// Calls of kriterienWuenschen, including those without effect (previously each of them set a new AVDisplayCriteria)
    private var requestCalls = 0

    /// `rate`: output rate (target rate of smoothing), otherwise the format's frame rate
    private static func key(_ f: VideoFormat, rate: Double?) -> LookupKey {
        let d = f.extensions[kCMFormatDescriptionExtension_TransferFunction as String] as? String
        return LookupKey(milliHz: Int(((rate ?? f.frameRate ?? 0) * 1000).rounded()), width: Int(f.dimensions.width),
                          height: Int(f.dimensions.height), dynamicRange: dynamicRange(format: f, transfer: d), codec: f.codecType)
    }

    /// Criteria for the current playback. Exactly once per video format: UI changes (bar, card,
    /// diagnostics, view rebuild) call this again and then change nothing. A pending clear is canceled.
    /// `rate`: output rate if it differs from the format's frame rate (smoothing on: 59.94 instead of 23.976); if it
    /// changes during playback, that counts like a different video format (owner's finding, smoothing on the Mac).
    func requestCriteria(_ format: VideoFormat, rate: Double? = nil, window f: UIWindow, occasion: String) {
        requestCalls += 1
        // Setting "Match Frame Rate" off: no criteria (the TV stays in the UI's mode)
        guard MatchFrameRate.isEnabled else {
            if isSet != nil { clearCriteria("setting Match Frame Rate off") }
            return
        }
        if let a = clearTask {
            a.cancel()
            clearTask = nil
            event("Clear canceled (\(occasion))")
        }
        window = f
        let s = Self.key(format, rate: rate)
        guard s != isSet || assignedWindow !== f else { return }
        let reason: String
        if let old = assignedWindow, old !== f {
            old.avDisplayManager.preferredDisplayCriteria = nil
            reason = "different window"
        } else {
            reason = isSet == nil ? "playback begins"
                : isSet.map { LookupKey(milliHz: s.milliHz, width: $0.width, height: $0.height, dynamicRange: $0.dynamicRange, codec: $0.codec) } == s
                    ? "different output rate" : "different video format"
        }
        set(format, s, f, reason: "\(reason), \(occasion)")
    }

    private func set(_ format: VideoFormat, _ s: LookupKey, _ f: UIWindow, reason: String) {
        if s != isSet { reapplied = false }
        let m = f.avDisplayManager
        m.preferredDisplayCriteria = AVDisplayCriteria(refreshRate: Float(Double(s.milliHz) / 1000),
                                                       formatDescription: format.formatDescription)
        isSet = s
        assignedFormat = format
        assignedWindow = f
        setCount += 1
        rememberPreference(format, rate: Double(s.milliHz) / 1000)
        event(String(format: "Criteria set %.3f Hz %@ %dx%d (reason: %@; matching %@, mode switch %@)",
                        Double(s.milliHz) / 1000, s.dynamicRange, s.width, s.height, reason,
                        m.isDisplayCriteriaMatchingEnabled ? "on" : "off", isSwitching ? "running" : "none"))
        // Simulator: simulate the mode switch as on the device (start/end notifications, 2.9 s), for HUD and diagnostics
        if LaunchArguments.isSet("-display-switch-replay") {
            NotificationCenter.default.post(name: .AVDisplayManagerModeSwitchStart, object: m)
            Task {
                try? await Task.sleep(for: .seconds(2.9))
                NotificationCenter.default.post(name: .AVDisplayManagerModeSwitchEnd, object: m)
            }
        }
    }

    /// Video layer removed from the window, but the playback view still there (full-screen card over it): log only
    func layerFromWindow() {
        guard isSet != nil else { return }
        event("Video layer removed from the window (card over it), criteria stay")
    }

    /// Release the criteria (playback view closed). Delayed by 2 s: if the
    /// layer comes back in that time (SwiftUI rebuilds it), everything stays as it is.
    func releaseCriteria(reason: String, delayed: Bool = true) {
        guard isSet != nil else { return }
        clearTask?.cancel()
        guard delayed else { clearCriteria(reason); return }
        event("Clear scheduled in 2 s (\(reason))")
        clearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.clearCriteria(reason)
        }
    }

    private func clearCriteria(_ reason: String) {
        clearTask = nil
        assignedWindow?.avDisplayManager.preferredDisplayCriteria = nil
        isSet = nil
        assignedFormat = nil
        assignedWindow = nil
        clearOperations += 1
        rememberPreference(nil)
        event("Criteria cleared (reason: \(reason))")
    }

    /// After a mode switch: are the criteria still there? The app clears them only via kriterienLoeschen (with a
    /// log line); if they are missing anyway, it sets them again once per format and writes that to the log.
    private func checkAfterSwitch() {
        guard let f = assignedWindow, let s = isSet, let format = assignedFormat, !isSwitching else { return }
        guard f.avDisplayManager.preferredDisplayCriteria == nil else { return }
        if reapplied {
            event("Criteria empty after the mode switch (not by the app), already set again once: leaving it")
        } else {
            reapplied = true
            set(format, s, f, reason: "empty after the mode switch, not cleared by the app")
        }
    }
    #else
    private func checkAfterSwitch() {}
    #endif

    /// Remember the request for diagnostics
    private func rememberPreference(_ format: VideoFormat?, rate: Double? = nil) {
        if let format {
            let d = format.extensions[kCMFormatDescriptionExtension_TransferFunction as String] as? String
            wish = DisplayModeRequest(frameRate: rate ?? format.frameRate ?? 0, dynamicRange: Self.dynamicRange(format: format, transfer: d),
                            width: Int(format.dimensions.width), height: Int(format.dimensions.height))
        } else {
            wish = nil
        }
        requestSince = Date()
    }

    private func modeText() -> String? {
        guard case .object(let m)? = display()["mode"], let b = m["width"]?.whole, let h = m["height"]?.whole else { return nil }
        return "mode \(b)x\(h)"
    }

    private static func dynamicRange(format: VideoFormat, transfer: String?) -> String {
        if format.dolbyVision?.output != nil { return "dolby_vision" }
        if transfer == kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String { return "hdr10" }
        if transfer == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String { return "hlg" }
        return "sdr"
    }

    /// State for diagnostics. Starts the frame rate measurement on the first query (runs as long as it is queried).
    func snapshot() -> JSONValue {
        var o: [String: JSONValue] = [:]
        if measurement == nil { measurement = MeasurementRun() }
        measurement?.queried()
        if let hz = measurement?.hz { o["measured_hz"] = .number((hz * 1000).rounded() / 1000) }

        let screenInfo = display()
        o.merge(screenInfo) { _, new in new }
        // Remembered instead of asked on the main thread (Engine 30: held diagnose for over 1 s after launch)
        o["hdr_possible"] = HDRCapability.value.map { .bool($0) } ?? .null

        o["switch_running"] = .bool(isSwitching)
        #if os(tvOS)
        if let window = assignedWindow ?? window ?? Self.firstWindow() {
            let m = window.avDisplayManager
            o["switch_system"] = .bool(m.isDisplayModeSwitchInProgress)
            o["adjust_allowed"] = .bool(m.isDisplayCriteriaMatchingEnabled)
            o["criteria_set"] = .bool(m.preferredDisplayCriteria != nil)
        }
        o["criteria_app"] = .bool(isSet != nil)
        o["criteria_set_count"] = .whole(setCount)
        o["criteria_deleted_count"] = .whole(clearOperations)
        o["criteria_preference_calls"] = .whole(requestCalls)
        o["criteria_delete_scheduled"] = .bool(clearTask != nil)
        #endif
        o["events"] = .list(events.map { .text($0) })
        if let w = wish {
            o["criteria"] = ["frame_rate": .number((w.frameRate * 1000).rounded() / 1000), "dynamic_range": .text(w.dynamicRange),
                              "width": .whole(w.width), "height": .whole(w.height),
                              "since_s": .number(Self.rounded(requestSince.map { Date().timeIntervalSince($0) } ?? 0))]
        }
        o["switches"] = .whole(switchCount)
        if let d = lastSwitchDuration { o["last_switch_s"] = .number(Self.rounded(d)) }
        if let e = lastSwitchEnd { o["since_switch_s"] = .number(Self.rounded(Date().timeIntervalSince(e))) }
        return .object(o)
    }

    /// Short form for the diagnostics display
    func line() -> String? {
        guard case .object(let o) = snapshot() else { return nil }
        var t: [String] = []
        if case .object(let m)? = o["mode"], let b = m["width"]?.whole, let h = m["height"]?.whole { t.append("\(b)x\(h)") }
        if let hz = o["measured_hz"]?.number { t.append(String(format: "%.3f Hz", hz)) }
        if let a = o["hdr_active"]?.bool { t.append(a ? "HDR" : "SDR") }
        if case .object(let k)? = o["criteria"], let r = k["frame_rate"]?.number, let d = k["dynamic_range"]?.text {
            t.append(String(format: "Request %.3f %@", r, d))
        }
        if o["switch_running"]?.bool == true { t.append("switching") }
        return t.isEmpty ? nil : "Display " + t.joined(separator: " · ")
    }

    /// Screen values. During a mode switch the last state read (screen_stale), so that nothing
    /// accesses UIScreen while tvOS switches the HDMI mode.
    private var lastScreen: [String: JSONValue] = [:]
    private func display() -> [String: JSONValue] {
        if isSwitching {
            var o = lastScreen
            o["screen_stale"] = .bool(true)
            return o
        }
        var o: [String: JSONValue] = [:]
        #if canImport(UIKit)
        let window = self.window ?? Self.firstWindow()
        let screen = window?.windowScene?.screen ?? UIScreen.main
        if let m = screen.currentMode {
            o["mode"] = ["width": .whole(Int(m.size.width)), "height": .whole(Int(m.size.height)),
                          "pixel_aspect_ratio": .number(Double(m.pixelAspectRatio))]
        }
        o["max_frames_s"] = .whole(screen.maximumFramesPerSecond)
        o["native_size"] = .text("\(Int(screen.nativeBounds.width))x\(Int(screen.nativeBounds.height))")
        o["edr_current"] = .number(Self.rounded(screen.currentEDRHeadroom))
        o["edr_possible"] = .number(Self.rounded(screen.potentialEDRHeadroom))
        o["hdr_active"] = .bool(screen.currentEDRHeadroom > 1.001)
        o["color_space"] = .text(screen.traitCollection.displayGamut == .P3 ? "p3" : "srgb")
        #elseif canImport(AppKit)
        if let s = NSScreen.main {
            o["mode"] = ["width": .whole(Int(s.frame.width * s.backingScaleFactor)),
                          "height": .whole(Int(s.frame.height * s.backingScaleFactor))]
            o["max_frames_s"] = .whole(s.maximumFramesPerSecond)
            o["edr_current"] = .number(Self.rounded(s.maximumExtendedDynamicRangeColorComponentValue))
            o["edr_possible"] = .number(Self.rounded(s.maximumPotentialExtendedDynamicRangeColorComponentValue))
            o["hdr_active"] = .bool(s.maximumExtendedDynamicRangeColorComponentValue > 1.001)
        }
        #endif
        lastScreen = o
        return o
    }

    private static func rounded(_ x: Double) -> Double { (x * 100).rounded() / 100 }
    private static func rounded(_ x: CGFloat) -> Double { rounded(Double(x)) }

    #if canImport(UIKit)
    private static func firstWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? scenes.first?.windows.first
    }
    #endif
}

/// Measures the refresh rate at the output. Runs only while diagnostics are queried (ends 10 s after
/// the last query), and takes the median of the last intervals.
@MainActor private final class MeasurementRun: NSObject {
    private var distances: [Double] = []
    private var last: CFTimeInterval?
    private var lastFetch = Date()
    private var link: CADisplayLink?

    override init() {
        super.init()
        start()
    }

    private func start() {
        #if canImport(UIKit)
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        #else
        guard let l = NSScreen.main?.displayLink(target: self, selector: #selector(tick(_:))) else { return }
        #endif
        MatchFrameRate.shared.apply(on: l)
        l.add(to: .main, forMode: .common)
        link = l
    }

    func queried() {
        lastFetch = Date()
        if link == nil { start() }
    }

    func reset() {
        distances.removeAll()
        last = nil
    }

    var hz: Double? {
        guard distances.count >= 10 else { return nil }
        let s = distances.sorted()
        let m = s[s.count / 2]
        return m > 0 ? 1 / m : nil
    }

    @objc private func tick(_ l: CADisplayLink) {
        if let v = last {
            let d = l.timestamp - v
            // Do not count outliers (missed ticks, mode switches)
            if d > 0.004, d < 0.1 {
                distances.append(d)
                if distances.count > 120 { distances.removeFirst(distances.count - 120) }
            }
        }
        last = l.timestamp
        if Date().timeIntervalSince(lastFetch) > 10 {
            l.invalidate()
            link = nil
            last = nil
        }
    }
}

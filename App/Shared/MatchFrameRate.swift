import CineviaEngine
import CineviaProtocol
import Foundation
import QuartzCore
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Setting "Match Frame Rate" (on by default, docs/offen.md 0s (1)): during playback the display runs at a whole
/// multiple of the content rate so that every frame stays up for the same number of ticks (25 fps at 120 Hz is 4.8 ticks
/// per frame: pattern 5 5 5 5 4, the picture judders).
///
/// - tvOS: `preferredDisplayCriteria` from the video format (frame rate and HDR, `DisplayMode`); the TV only switches
///   if "Match Frame Rate" is on in the system settings. With the setting off the app sets no criteria.
/// - macOS with variable rate: a display link with `preferredFrameRateRange` at the multiple (the cadence's display rate:
///   25 → 100 Hz, 24 → 120, 23.976 → 119.88, 50 → 100) keeps the display there as long as the playback view exists.
///   All display links of the app (HUD, measurement) get the same range so they do not pull the display to 120 Hz.
///   Without variable rate (60 Hz display) it only works if the fixed rate already is a multiple; the diagnostics
///   then say so.
/// - iPadOS/iOS (finding iPad 9: requested 100 Hz, the display stayed at 119.93 Hz): ProMotion only runs fixed steps
///   (iPad Pro 120, 60, 40, 30, 24 Hz; iPhone additionally 80 and 48), 100 and 50 Hz do not exist, and an app cannot
///   force a rate. The app therefore requests the highest step that is a multiple of the output rate
///   (the cadence's panel rate: 59.94 and 60 → 120, 24 → 120); smoothing there converts 25 fps to 60 instead of 50
///   (the frame rate converter's output grid). Without a matching step (25 fps without smoothing) the highest: 4.8 ticks per
///   frame at 120 Hz is the smallest error the panel offers.
/// - macOS additionally (run AL on the MacBook Pro, 10.11.2026: target 100 Hz, the display stayed at 120 Hz): in a
///   window macOS does not set the panel rate from the display link (the range only throttles its callbacks;
///   variable rate is for full-screen apps). In full screen the app therefore switches the display mode to a fixed
///   rate with a whole multiple (ProMotion displays offer 47.95, 48, 50, 59.94 and 60 Hz at the same resolution:
///   25 fps → 50 Hz) while playback runs in full screen (`CGDisplaySetDisplayMode` applies only to this app and
///   reverts on its own when it quits). Off with `app.display_toggle` (setting, control).
extension Notification.Name {
    /// The display mode was switched (Mac: `CGDisplaySetDisplayMode` there or back). The display goes dark briefly;
    /// the smoothing safety net begins a new startup (`PlaybackEngine` display mode switched).
    static let cineviaDisplayModeSwitched = Notification.Name("cinevia.displayModeSwitched")
}

@MainActor final class MatchFrameRate {
    static let shared = MatchFrameRate()

    nonisolated static let key = "app.frame_rate_adjust"
    /// Mac: switch the display mode in full screen (on by default)
    nonisolated static let displaySwitchKey = "app.display_toggle"
    nonisolated static var isSwitchingAllowed: Bool {
        UserDefaults.standard.object(forKey: displaySwitchKey) == nil ? true : UserDefaults.standard.bool(forKey: displaySwitchKey)
    }
    /// Setting (UserDefaults, on by default; `-app.frame_rate_adjust NO` as launch argument)
    nonisolated static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: key) == nil ? true : UserDefaults.standard.bool(forKey: key)
    }

    /// Output rate of the current playback (content or smoothing target rate; nil: no playback view)
    private(set) var content: Double?
    /// Requested display rate (nil: nothing requested)
    private(set) var target: Double?
    private(set) var reason = "no playback"
    private var holders: CADisplayLink?
    private weak var viewNode: AnyObject?
    private var links: [WeakLink] = []
    private var events: [String] = []
    private let beginning = Date()

    private struct WeakLink { weak var link: CADisplayLink? }

    /// Range for display links while a rate is requested
    var range: CAFrameRateRange? {
        target.map { CAFrameRateRange(minimum: Float($0), maximum: Float($0), preferred: Float($0)) }
    }

    /// Register an app display link: it gets the range now and on every change
    func apply(on link: CADisplayLink) {
        links.removeAll { $0.link == nil }
        links.append(WeakLink(link: link))
        if let b = range { link.preferredFrameRateRange = b }
    }

    /// Highest rate and whether the display has a variable refresh rate (ProMotion)
    private func display(_ window: AnyObject?) -> (maxHz: Double, isVariable: Bool) {
        #if canImport(UIKit)
        let screen = (window as? UIView)?.window?.windowScene?.screen ?? UIScreen.main
        let m = Double(screen.maximumFramesPerSecond)
        return (m, m > 60)
        #else
        let screen = (window as? NSView)?.window?.screen ?? NSScreen.main
        let m = Double(screen?.maximumFramesPerSecond ?? 60)
        let isVariable = (screen.map { $0.maximumRefreshInterval > $0.minimumRefreshInterval + 0.0005 }) ?? false
        return (m, isVariable)
        #endif
    }

    #if os(iOS)
    /// Panel steps: ProMotion on iPad or iPhone, otherwise the fixed rate
    private func panel(_ window: AnyObject?) -> [Double] {
        let screen = (window as? UIView)?.window?.windowScene?.screen ?? UIScreen.main
        let m = Double(screen.maximumFramesPerSecond)
        guard m > 60 else { return [m] }
        return UIDevice.current.userInterfaceIdiom == .phone ? Cadence.panelIPhone : Cadence.panelIPad
    }
    #endif

    /// Playback view with content rate (`nil`: view gone or rate unknown). `viewNode`: the video view (for the
    /// correct screen and the display link on the Mac).
    func playback(content new: Double?, viewNode: AnyObject?) {
        self.viewNode = new == nil ? nil : (viewNode ?? self.viewNode)
        let rate = new.flatMap { $0 > 1 ? $0 : nil }
        let on = Self.isEnabled
        var z: Double?
        var g: String
        if rate == nil {
            g = "no playback"
        } else if !on {
            g = "setting off"
        } else {
            #if os(tvOS)
            // tvOS: the system switches the TV via the display criteria (display mode)
            z = rate
            g = "display criteria (system: Match Frame Rate)"
            #elseif os(iOS)
            let p = panel(viewNode)
            let levels = p.map { String(format: "%.0f", $0) }.joined(separator: ", ")
            if let r = Cadence.panelRate(content: rate!, panel: p) {
                z = r
                g = "multiple (display supports \(levels) Hz)"
            } else {
                z = p.max()
                g = String(format: "no multiple of %.3f among \(levels) Hz: highest step", rate!)
            }
            #else
            let a = display(viewNode)
            if a.isVariable {
                z = Cadence.displayRate(content: rate!, maxHz: a.maxHz)
                g = z == nil ? "no multiple up to \(Int(a.maxHz)) Hz" : "multiple (variable display up to \(Int(a.maxHz)) Hz)"
            } else {
                z = Cadence.displayRate(content: rate!, maxHz: a.maxHz, fixed: [a.maxHz])
                g = z == nil ? String(format: "display fixed at %.0f Hz, no multiple of %.3f", a.maxHz, rate!) : "fixed display already matches"
            }
            #endif
        }
        guard z != target || rate != content || g != reason else { return }
        content = rate
        target = z
        reason = g
        event(String(format: "content %@, target %@ (%@)", rate.map { String(format: "%.3f", $0) } ?? "-",
                        z.map { String(format: "%.3f Hz", $0) } ?? "none", g))
        #if !os(tvOS)
        hold(viewNode)
        #endif
        #if os(macOS)
        adjustMode(rate: on ? rate : nil, viewNode: self.viewNode)
        #endif
        let b = range ?? .default
        for l in links { l.link?.preferredFrameRateRange = b }
    }

    /// Setting toggled: reassess the current playback (tvOS: off clears the criteria immediately, on sets them with the
    /// next update of the video layer)
    func settingChanged() {
        #if os(tvOS)
        if !Self.isEnabled { DisplayMode.shared.releaseCriteria(reason: "setting Match Frame Rate off", delayed: false) }
        #endif
        let i = content
        content = nil
        playback(content: i, viewNode: viewNode)
    }

    #if !os(tvOS)
    /// Display link that holds the display at the target (does nothing else)
    private func hold(_ viewNode: AnyObject?) {
        holders?.invalidate()
        holders = nil
        guard let b = range else { return }
        let target = EmptyTarget()
        #if canImport(UIKit)
        let l = CADisplayLink(target: target, selector: #selector(EmptyTarget.tick(_:)))
        #else
        guard let l = (viewNode as? NSView)?.displayLink(target: target, selector: #selector(EmptyTarget.tick(_:)))
            ?? NSScreen.main?.displayLink(target: target, selector: #selector(EmptyTarget.tick(_:))) else { return }
        #endif
        l.preferredFrameRateRange = b
        l.add(to: .main, forMode: .common)
        holders = l
    }

    private final class EmptyTarget: NSObject {
        @objc func tick(_ l: CADisplayLink) {}
    }
    #endif

    #if os(macOS)
    /// From switching: display and previous mode (to switch back)
    private var switchedMode: (display: CGDirectDisplayID, before: CGDisplayMode, now: CGDisplayMode)?
    private var modeReason = "not needed"
    private var isObserving = false

    /// Full screen on or off: reassess
    private func observeFullScreen() {
        guard !isObserving else { return }
        isObserving = true
        for n in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { MatchFrameRate.shared.settingChanged() }
            }
        }
    }

    /// In full screen switch to a mode with a whole multiple, otherwise (or without playback) switch back
    private func adjustMode(rate: Double?, viewNode: AnyObject?) {
        observeFullScreen()
        let window = (viewNode as? NSView)?.window
        guard let rate, Self.isSwitchingAllowed, let window, window.styleMask.contains(.fullScreen),
              let number = window.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            modeReason = rate == nil ? "no playback" : !Self.isSwitchingAllowed ? "setting off"
                : window?.styleMask.contains(.fullScreen) == true ? "screen unknown" : "full screen only"
            switchBack()
            return
        }
        let id = CGDirectDisplayID(number.uint32Value)
        // Already switched on this display: does the mode still match the rate?
        if let u = switchedMode, u.display == id, Cadence.displayRate(content: rate, maxHz: u.now.refreshRate, fixed: [u.now.refreshRate]) != nil {
            return
        }
        // Rate has changed (smoothing on/off, angle, version): choose again starting from the original mode without
        // switching back first (the panel would otherwise switch twice); if the original one matches, back to it
        let soFar = switchedMode?.display == id ? switchedMode : nil
        if soFar == nil { switchBack() }
        guard let current = soFar?.before ?? CGDisplayCopyDisplayMode(id) else { modeReason = "mode not readable"; return }
        if current.refreshRate > 0, Cadence.displayRate(content: rate, maxHz: current.refreshRate, fixed: [current.refreshRate]) != nil {
            switchBack()
            modeReason = String(format: "mode %.2f Hz already matches", current.refreshRate)
            return
        }
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        let modes = (CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] ?? []).filter {
            $0.width == current.width && $0.height == current.height && $0.pixelWidth == current.pixelWidth
                && $0.pixelHeight == current.pixelHeight && $0.refreshRate > 0 && $0.isUsableForDesktopGUI()
        }
        let rates = modes.map(\.refreshRate)
        guard let hz = Cadence.displayRate(content: rate, maxHz: rates.max() ?? 0, fixed: rates),
              let mode = modes.first(where: { $0.refreshRate == hz }) else {
            modeReason = "no mode with a multiple (rates: " + Set(rates).sorted().map { String(format: "%.2f", $0) }.joined(separator: ", ") + ")"
            event("mode: " + modeReason)
            switchBack()
            return
        }
        let e = CGDisplaySetDisplayMode(id, mode, nil)
        guard e == .success else {
            modeReason = "switch rejected (\(e.rawValue))"
            event("mode: " + modeReason)
            switchBack()
            return
        }
        switchedMode = (id, current, mode)
        NotificationCenter.default.post(name: .cineviaDisplayModeSwitched, object: nil)
        if let b = soFar {
            modeReason = String(format: "switched %.2f → %.2f Hz (full screen, output %.3f/s, previously %.2f Hz)",
                                current.refreshRate, hz, rate, b.now.refreshRate)
        } else {
            modeReason = String(format: "switched %.2f → %.2f Hz (full screen)", current.refreshRate, hz)
        }
        event("mode " + modeReason)
    }

    private func switchBack() {
        guard let u = switchedMode else { return }
        switchedMode = nil
        let e = CGDisplaySetDisplayMode(u.display, u.before, nil)
        if e == .success { NotificationCenter.default.post(name: .cineviaDisplayModeSwitched, object: nil) }
        event(String(format: "mode back to %.2f Hz (%@)", u.before.refreshRate, e == .success ? "ok" : "error \(e.rawValue)"))
    }

    private func modeState() -> JSONValue {
        var o: [String: JSONValue] = ["allowed": .bool(Self.isSwitchingAllowed), "reason": .text(modeReason),
                                     "switched": .bool(switchedMode != nil)]
        if let u = switchedMode {
            o["before_hz"] = .number((u.before.refreshRate * 1000).rounded() / 1000)
            o["now_hz"] = .number((u.now.refreshRate * 1000).rounded() / 1000)
        }
        return .object(o)
    }
    #endif

    private func event(_ t: String) {
        LaunchArguments.log("FRAME_RATE " + t)
        events.append(String(format: "%.1f s ", Date().timeIntervalSince(beginning)) + t)
        if events.count > 12 { events.removeFirst(events.count - 12) }
    }

    /// State for `diagnose` (under "frame_rate_adjust") and the settings
    func snapshot(measuredHz: Double?) -> JSONValue {
        var o: [String: JSONValue] = ["setting": .bool(Self.isEnabled), "reason": .text(reason),
                                     "events": .list(events.map { .text($0) })]
        if let i = content { o["content_frames_s"] = .number((i * 1000).rounded() / 1000) }
        if let z = target { o["target_hz"] = .number((z * 1000).rounded() / 1000) }
        #if !os(tvOS)
        o["link_holds"] = .bool(holders != nil)
        #endif
        #if os(iOS)
        // Panel steps (ProMotion only runs these; smoothing therefore converts 25 fps to 60/s)
        o["panel_hz"] = .list(panel(viewNode).map { .number($0) })
        #endif
        #if os(macOS)
        o["mode"] = modeState()
        #endif
        if let hz = measuredHz {
            o["display_hz"] = .number((hz * 100).rounded() / 100)
            if let i = content {
                o["ticks_per_frame"] = .number((Cadence.ticksPerFrame(hz: hz, content: i) * 100).rounded() / 100)
                // measured to within 0.5 %: 120 instead of 119.88 counts as matching
                let q = hz / i
                o["matches"] = .bool(q >= 1 && abs(q - q.rounded()) < q * 0.005)
            }
        }
        return .object(o)
    }

    /// One line for the settings (UI, without the diagnostic reason text)
    func line(measuredHz: Double?) -> String {
        func k(_ x: Double) -> String { String(format: "%.3f", x).replacingOccurrences(of: ".", with: ",") }
        var t: [String] = []
        if let i = content { t.append(String(localized: "Content \(k(i)) frames/s")) }
        if let z = target { t.append(String(localized: "Display requested \(k(z)) Hz")) }
        if let hz = measuredHz { t.append(String(localized: "measured \(k(hz)) Hz")) }
        return t.joined(separator: " · ")
    }
}

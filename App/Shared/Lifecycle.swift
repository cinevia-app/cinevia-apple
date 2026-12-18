import CineviaEngine
import CineviaProtocol
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// When did the app go to the background, and why? (Finding 11, item 4: on the Apple TV the control was repeatedly
/// "Connection refused" after the end of a device run, the console showed no transition.)
///
/// Records scene changes and system notifications (active, inactive, background, foreground, memory warning, termination) with
/// the time: as console line `LIFECYCLE …`, in `diagnose` (`lifecycle`) and in UserDefaults, so that the
/// next launch shows how the previous one ended (in the background the app closes the control listener, after that
/// it can no longer be queried via the control; if the system terminates it there, only this record remains).
///
/// The system does not give the reason (Home, screensaver, sleep). Each event therefore carries the context:
/// is playback running, is the screensaver blocked, how long ago was the last focus change (on the
/// Apple TV it comes from the remote or the control). `presumedCause` derives from that: no focus change for a long time and
/// no playback -> screensaver or sleep; a focus change shortly before -> Home or app switcher.
///
/// `-wach on` (iOS, tvOS, Debug and Release test only): screensaver and sleep blocked while the app is in the
/// foreground; for device runs that still want to read after the script ends. The lock is set again on every activation:
/// set once in `App.init` (before UIKit starts) it did not hold on the Apple TV (finding 14: all entries "screensaver
/// allowed", screensaver after 156 s). `sperre_neu_gesetzt` counts how often it was off at that point.
@MainActor
enum Lifecycle {
    struct Event: Codable, Equatable {
        var time: Date
        var event: String
        var playback: String
        var screensaverBlocked: Bool
        var focusAgoS: Int?
        var presumedCause: String?
        /// Footprint of the process in MB (`phys_footprint`, which counts toward the memory limit of tvOS/iOS), so that a
        /// memory warning and the termination after it have a number (finding Apple TV 20: warning without playback)
        var memoryMB: Double?
    }

    static let limit = 30
    /// From this many seconds without a focus change, a move to the background without playback counts as screensaver
    static let idleS = 120
    private static let key = "app.lifecycle"
    private(set) static var events: [Event] = []
    /// How the previous run ended (from UserDefaults at launch)
    private(set) static var previousRun: [Event] = []
    private static var lastFocus = Date()
    private static var wasActive = false
    private static weak var engine: PlaybackEngine?
    private static var observer: [NSObjectProtocol] = []
    /// How often `-wach on` found the lock off on activation and set it again
    private(set) static var lockReappliedCount = 0

    static var keepAwake: Bool {
        #if (DEBUG || TESTMODE) && !os(macOS)
        LaunchArguments.value("-awake") == "on"
        #else
        false
        #endif
    }

    static func start(_ e: PlaybackEngine) {
        engine = e
        if let d = UserDefaults.standard.data(forKey: key), let v = try? JSONDecoder().decode([Event].self, from: d) {
            previousRun = v
            if let l = v.last { LaunchArguments.log("LIFECYCLE previous run ended: \(text(l))") }
        }
        #if canImport(UIKit)
        let pairs: [(Notification.Name, String)] = [
            (UIApplication.willResignActiveNotification, "becoming inactive"),
            (UIApplication.didEnterBackgroundNotification, "in background"),
            (UIApplication.willEnterForegroundNotification, "coming to foreground"),
            (UIApplication.didBecomeActiveNotification, "active"),
            (UIApplication.didReceiveMemoryWarningNotification, "memory warning"),
            (UIApplication.willTerminateNotification, "terminating"),
        ]
        for (n, name) in pairs {
            observer.append(NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { remember(name) }
            })
        }
        #endif
        remember("launched")
    }

    /// Focus change (remote, keyboard, control): measure of "someone is operating it right now"
    static func focus() { lastFocus = Date() }

    static func scenePhaseChanged(_ phase: ScenePhase) {
        let name = switch phase {
        case .active: "scene active"
        case .inactive: "scene inactive"
        case .background: "scene in background"
        @unknown default: "scene \(phase)"
        }
        remember(name)
    }

    /// `-wach on`: set the lock if it is off (at launch and on every activation)
    static func setKeepAwake(_ occasion: String) {
        #if canImport(UIKit)
        guard keepAwake, !UIApplication.shared.isIdleTimerDisabled else { return }
        UIApplication.shared.isIdleTimerDisabled = true
        lockReappliedCount += 1
        LaunchArguments.log("LIFECYCLE screensaver lock (-awake on) was off, set again at \(occasion) (time \(lockReappliedCount)), now "
                           + (UIApplication.shared.isIdleTimerDisabled ? "blocked" : "still allowed"))
        #endif
    }

    static func remember(_ name: String) {
        // Before the entry, so that it reports the state after setting
        if ["launched", "active", "scene active", "coming to foreground"].contains(name) { setKeepAwake(name) }
        let w: String
        if let e = engine {
            w = e.state == .playing ? "playing" : e.state == .paused ? "paused" : "none"
        } else {
            w = "none"
        }
        #if canImport(UIKit)
        let locked = UIApplication.shared.isIdleTimerDisabled || w == "playing"
        #else
        let locked = w == "playing"
        #endif
        let before = Int(Date().timeIntervalSince(lastFocus).rounded())
        var e = Event(time: Date(), event: name, playback: w, screensaverBlocked: locked, focusAgoS: before)
        e.memoryMB = FrameRateConverter.currentFootprintMB
        if name == "active" || name == "scene active" { wasActive = true }
        // At launch the scene is briefly inactive before it becomes active: no guess there
        if wasActive, name.contains("background") || name.contains("inactive") {
            if !locked && before >= idleS {
                e.presumedCause = "Screensaver or sleep (\(before) s without focus change, no playback)"
            } else if before < 10 {
                e.presumedCause = "Home, app switcher or Control Center (focus change \(before) s ago)"
            } else {
                e.presumedCause = "unclear (focus change \(before) s ago, playback \(w))"
            }
        }
        events.append(e)
        if events.count > limit { events.removeFirst(events.count - limit) }
        LaunchArguments.log("LIFECYCLE \(text(e))")
        if let d = try? JSONEncoder().encode(events) { UserDefaults.standard.set(d, forKey: key) }
    }

    static func text(_ e: Event) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        var s = "\(f.string(from: e.time)) \(e.event), playback \(e.playback), screensaver \(e.screensaverBlocked ? "blocked" : "allowed")"
        if let v = e.focusAgoS { s += ", focus change \(v) s ago" }
        if let m = e.memoryMB, m > 0 { s += ", memory \(Int(m.rounded())) MB" }
        if let v = e.presumedCause { s += " -> \(v)" }
        return s
    }

    static func json() -> JSONValue {
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        func j(_ e: Event) -> JSONValue {
            .object(["time": .text(f.string(from: e.time)), "event": .text(e.event), "playback": .text(e.playback),
                     "screensaver_locked": .bool(e.screensaverBlocked), "focus_forward_s": e.focusAgoS.map { .whole($0) } ?? .null,
                     "memory_mb": e.memoryMB.map { .number($0) } ?? .null,
                     "guess": e.presumedCause.map { .text($0) } ?? .null])
        }
        return .object(["events": .list(events.map(j)), "previous_run": .list(previousRun.suffix(8).map(j)),
                        "awake": .bool(keepAwake), "rest_from_s": .whole(idleS), "lock_new_set": .whole(lockReappliedCount),
                        "screensaver_locked_now": .bool(screensaverBlockedNow)])
    }

    /// Whether the lock is currently set (UIKit), independent of playback
    static var screensaverBlockedNow: Bool {
        #if canImport(UIKit)
        UIApplication.shared.isIdleTimerDisabled
        #else
        false
        #endif
    }
}

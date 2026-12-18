import CineviaEngine
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Is anyone watching the picture? (Task Engine 24, item 2.) Reports `displayHidden` to the engine; smoothing then rests
/// (no processor call, source frames at their time) and resumes without a restart when visible again.
///
/// - Mac: window occluded (`occlusionState`), in the Dock, app hidden, screen asleep, session locked or
///   switched. Finding 556e014-4: when occluded the renderer discarded 5-8 frames per second, the processor computed for nothing.
/// - iPhone/iPad: scene not active (Control Center, app switcher, locked) or in the background.
/// - Apple TV: app in the background (inactive there usually means: an overlay lies over the still visible picture).
///
/// Hiding takes effect only after `delayS` (a quick look at Mission Control or the app switcher should not cost a
/// cold startup), becoming visible immediately.
@MainActor
enum DisplayWatchdog {
    static let delayS = 1.0
    private static weak var engine: PlaybackEngine?
    private static var sceneReason: String?
    private static var pending: Task<Void, Never>?
    #if os(macOS)
    private static var screenAsleep = false
    private static var sessionInactive = false
    private static var observer: [NSObjectProtocol] = []
    #endif

    static func connectTo(_ e: PlaybackEngine) {
        engine = e
        #if os(macOS)
        let ws = NSWorkspace.shared.notificationCenter
        let pairs: [(NotificationCenter, Notification.Name, @MainActor @Sendable () -> Void)] = [
            (ws, NSWorkspace.screensDidSleepNotification, { screenAsleep = true }),
            (ws, NSWorkspace.screensDidWakeNotification, { screenAsleep = false }),
            (ws, NSWorkspace.sessionDidResignActiveNotification, { sessionInactive = true }),
            (ws, NSWorkspace.sessionDidBecomeActiveNotification, { sessionInactive = false }),
            (.default, NSApplication.didHideNotification, {}),
            (.default, NSApplication.didUnhideNotification, {}),
        ]
        for (hub, name, tun) in pairs {
            observer.append(hub.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { tun(); check() }
            })
        }
        #endif
    }

    #if os(macOS)
    /// From the main view's window (`MacEveryday.rememberWindow`): observe visibility
    static func observeWindow(_ w: NSWindow) {
        for n in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                  NSWindow.didDeminiaturizeNotification] {
            observer.append(NotificationCenter.default.addObserver(forName: n, object: w, queue: .main) { _ in
                MainActor.assumeIsolated { check() }
            })
        }
        check()
    }

    /// Reason on the Mac, nil: visible (or no window yet)
    static func macReason() -> String? {
        if screenAsleep { return "Screen off" }
        if sessionInactive { return "Session locked or switched" }
        if NSApp.isHidden { return "App hidden" }
        guard let w = MacEveryday.window else { return nil }
        if w.isMiniaturized { return "Window in Dock" }
        if !w.occlusionState.contains(.visible) { return "Window occluded" }
        return nil
    }
    #endif

    /// From the scene (iOS, tvOS; no effect on the Mac, the window applies there)
    static func scenePhaseChanged(_ phase: ScenePhase) {
        #if os(iOS)
        sceneReason = switch phase {
        case .active: nil
        case .inactive: "Scene inactive"
        default: "App in background"
        }
        #elseif os(tvOS)
        sceneReason = phase == .background ? "App in background" : nil
        #endif
        check()
    }

    /// Current reason (for diagnostics and engine)
    static var reason: String? {
        #if os(macOS)
        macReason()
        #else
        sceneReason
        #endif
    }

    static func check() {
        guard let e = engine else { return }
        let g = reason
        pending?.cancel()
        pending = nil
        if g == nil {
            if e.displayHidden != nil { e.displayHidden = nil }
            return
        }
        guard e.displayHidden == nil else {
            if e.displayHidden != g { e.displayHidden = g }
            return
        }
        pending = Task { @MainActor in
            try? await Task.sleep(for: .seconds(delayS))
            guard !Task.isCancelled, let now = reason, let e = engine else { return }
            e.displayHidden = now
        }
    }
}

#if os(macOS)
import AppKit
import SwiftUI

/// Mac in everyday use (task Engine session 16): window size and position persist across restarts
/// (`app.window_frame`, even when SwiftUI recreates the window), and during playback neither the
/// screen saver nor sleep kicks in (`ProcessInfo.beginActivity`, only while playing; pause releases it).
enum MacEveryday {
    static let windowName = "MainWindow"
    static let key = "app.window_frame"
    /// The window of the main view (the first one that reports in)
    @MainActor private(set) static weak var window: NSWindow?
    @MainActor private static var observer: [NSObjectProtocol] = []

    /// From the main view's window: apply the remembered frame (not in full screen, only if it fits on a screen)
    /// and remember every change. Own key instead of AppKit autosave: SwiftUI sets its own autosave name on the
    /// window after creating it (finding of this session), so a name set once did not stick.
    @MainActor static func rememberWindow(_ w: NSWindow) {
        guard window == nil else { return }
        window = w
        DisplayWatchdog.observeWindow(w)
        // Apply after SwiftUI (it sets size and position in the same pass)
        DispatchQueue.main.async {
            var adopted = false
            if let t = UserDefaults.standard.string(forKey: key), !w.styleMask.contains(.fullScreen) {
                let r = NSRectFromString(t)
                if r.width >= 320, r.height >= 240, NSScreen.screens.contains(where: { $0.visibleFrame.intersects(r) }) {
                    w.setFrame(r, display: true)
                    adopted = true
                }
            }
            LaunchArguments.log("WINDOW \(windowName) \(adopted ? "frame restored" : "no remembered frame") \(NSStringFromRect(w.frame))")
            for n in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.willCloseNotification] {
                observer.append(NotificationCenter.default.addObserver(forName: n, object: w, queue: .main) { _ in
                    MainActor.assumeIsolated {
                        // Do not remember full screen (next launch starts windowed)
                        guard let f = window, !f.styleMask.contains(.fullScreen) else { return }
                        UserDefaults.standard.set(NSStringFromRect(f.frame), forKey: key)
                    }
                })
            }
        }
    }

    private nonisolated(unsafe) static var activity: NSObjectProtocol?

    /// Prevent screen saver and sleep during playback
    @MainActor static func preventSleep(_ on: Bool) {
        if on, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled, .userInitiated],
                                                               reason: "Playback")
        } else if !on, let a = activity {
            ProcessInfo.processInfo.endActivity(a)
            activity = nil
        }
    }

    @MainActor static var sleepPrevented: Bool { activity != nil }

    /// For `diagnose` under `mac`
    @MainActor static func snapshot() -> [String: Any] {
        let w = window
        return ["rest_locked": sleepPrevented, "window_known": w != nil,
                "window_remembered": UserDefaults.standard.string(forKey: key) != nil,
                "fullscreen": w?.styleMask.contains(.fullScreen) ?? false,
                "frame": w.map { NSStringFromRect($0.frame) } ?? "",
                // Finding 556e014-4: display clock delivered 0 samples (occluded, screen off or locked?)
                "window_visible": w.map { $0.occlusionState.contains(.visible) } ?? false,
                "screen": w?.screen?.localizedName ?? "",
                "app_active": NSApp.isActive,
                // Task Engine 24, item 2: reason why smoothing is paused (nil: visible)
                "display_hidden": DisplayWatchdog.reason ?? ""]
    }
}

/// Invisible in the background of the main view: reports the window as soon as it exists
struct WindowRememberer: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { ViewState() }
    func updateNSView(_ v: NSView, context: Context) {}

    final class ViewState: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let w = window { MainActor.assumeIsolated { MacEveryday.rememberWindow(w) } }
        }
    }
}
#endif

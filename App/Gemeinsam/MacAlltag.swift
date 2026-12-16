#if os(macOS)
import AppKit
import SwiftUI

/// Mac im Alltag (Auftrag Engine-Sitzung 16): Fenstergroesse und -lage bleiben ueber Neustarts (`app.fenster_rahmen`,
/// auch wenn SwiftUI das Fenster neu anlegt), und waehrend der Wiedergabe gehen weder
/// Bildschirmschoner noch Ruhezustand an (`ProcessInfo.beginActivity`, nur solange gespielt wird; Pause gibt frei).
enum MacAlltag {
    static let fensterName = "Hauptfenster"
    static let schluessel = "app.fenster_rahmen"
    /// Das Fenster der Hauptansicht (das erste, das sich meldet)
    @MainActor private(set) static weak var fenster: NSWindow?
    @MainActor private static var beobachter: [NSObjectProtocol] = []

    /// Vom Fenster der Hauptansicht: gemerkten Rahmen uebernehmen (nicht im Vollbild, nur wenn er auf einen Bildschirm
    /// passt) und jede Aenderung merken. Eigener Schluessel statt AppKit-Autosave: SwiftUI setzt dem Fenster nach dem
    /// Anlegen seinen eigenen Autosave-Namen (Befund dieser Sitzung), der einmal gesetzte Name hielt nicht.
    @MainActor static func fensterMerken(_ w: NSWindow) {
        guard fenster == nil else { return }
        fenster = w
        AnzeigeWaechter.fensterBeobachten(w)
        // Nach SwiftUI anwenden (es legt Groesse und Lage im selben Durchlauf fest)
        DispatchQueue.main.async {
            var uebernommen = false
            if let t = UserDefaults.standard.string(forKey: schluessel), !w.styleMask.contains(.fullScreen) {
                let r = NSRectFromString(t)
                if r.width >= 320, r.height >= 240, NSScreen.screens.contains(where: { $0.visibleFrame.intersects(r) }) {
                    w.setFrame(r, display: true)
                    uebernommen = true
                }
            }
            Startargumente.log("FENSTER \(fensterName) \(uebernommen ? "Rahmen uebernommen" : "ohne gemerkten Rahmen") \(NSStringFromRect(w.frame))")
            for n in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.willCloseNotification] {
                beobachter.append(NotificationCenter.default.addObserver(forName: n, object: w, queue: .main) { _ in
                    MainActor.assumeIsolated {
                        // Vollbild nicht merken (beim naechsten Start im Fenster)
                        guard let f = fenster, !f.styleMask.contains(.fullScreen) else { return }
                        UserDefaults.standard.set(NSStringFromRect(f.frame), forKey: schluessel)
                    }
                })
            }
        }
    }

    private nonisolated(unsafe) static var aktivitaet: NSObjectProtocol?

    /// Waehrend der Wiedergabe Bildschirmschoner und Ruhezustand unterbinden
    @MainActor static func ruheSperren(_ an: Bool) {
        if an, aktivitaet == nil {
            aktivitaet = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled, .userInitiated],
                                                               reason: "Wiedergabe")
        } else if !an, let a = aktivitaet {
            ProcessInfo.processInfo.endActivity(a)
            aktivitaet = nil
        }
    }

    @MainActor static var ruheGesperrt: Bool { aktivitaet != nil }

    /// Fuer `diagnose_lesen` unter `mac`
    @MainActor static func stand() -> [String: Any] {
        let w = fenster
        return ["ruhe_gesperrt": ruheGesperrt, "fenster_bekannt": w != nil,
                "fenster_gemerkt": UserDefaults.standard.string(forKey: schluessel) != nil,
                "vollbild": w?.styleMask.contains(.fullScreen) ?? false,
                "rahmen": w.map { NSStringFromRect($0.frame) } ?? "",
                // Befund 556e014-4: Anzeigetakt lieferte 0 Abtastungen (verdeckt, Bildschirm aus oder gesperrt?)
                "fenster_sichtbar": w.map { $0.occlusionState.contains(.visible) } ?? false,
                "bildschirm": w?.screen?.localizedName ?? "",
                "app_aktiv": NSApp.isActive,
                // Auftrag Engine 24, Punkt 2: Grund, aus dem die Glaettung ruht (nil: sichtbar)
                "anzeige_verborgen": AnzeigeWaechter.grund ?? ""]
    }
}

/// Unsichtbar im Hintergrund der Hauptansicht: meldet das Fenster, sobald es da ist
struct FensterMerker: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Ansicht() }
    func updateNSView(_ v: NSView, context: Context) {}

    final class Ansicht: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let w = window { MainActor.assumeIsolated { MacAlltag.fensterMerken(w) } }
        }
    }
}
#endif

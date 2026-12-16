import CineviaEngine
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Sieht jemand das Bild? (Auftrag Engine 24, Punkt 2.) Meldet der Engine `anzeigeVerborgen`; die Glaettung ruht dann
/// (kein Prozessor-Aufruf, Quellbilder zu ihrer Zeit) und laeuft beim Sichtbarwerden ohne Neustart wieder an.
///
/// - Mac: Fenster verdeckt (`occlusionState`), im Dock, App ausgeblendet, Bildschirm schlaeft, Sitzung gesperrt oder
///   gewechselt. Befund 556e014-4: verdeckt verwarf der Renderer 5-8 Bilder je Sekunde, der Prozessor rechnete umsonst.
/// - iPhone/iPad: Szene nicht aktiv (Kontrollzentrum, App-Umschalter, gesperrt) oder im Hintergrund.
/// - Apple TV: App im Hintergrund (inaktiv heisst dort meist: ein Overlay liegt ueber dem weiter sichtbaren Bild).
///
/// Verbergen wirkt erst nach `verzoegerungS` (ein kurzer Blick in Mission Control oder den App-Umschalter soll keinen
/// kalten Anlauf kosten), Sichtbarwerden sofort.
@MainActor
enum AnzeigeWaechter {
    static let verzoegerungS = 1.0
    private static weak var engine: PlaybackEngine?
    private static var szeneGrund: String?
    private static var ausstehend: Task<Void, Never>?
    #if os(macOS)
    private static var bildschirmSchlaeft = false
    private static var sitzungInaktiv = false
    private static var beobachter: [NSObjectProtocol] = []
    #endif

    static func verbinden(_ e: PlaybackEngine) {
        engine = e
        #if os(macOS)
        let ws = NSWorkspace.shared.notificationCenter
        let paare: [(NotificationCenter, Notification.Name, @MainActor @Sendable () -> Void)] = [
            (ws, NSWorkspace.screensDidSleepNotification, { bildschirmSchlaeft = true }),
            (ws, NSWorkspace.screensDidWakeNotification, { bildschirmSchlaeft = false }),
            (ws, NSWorkspace.sessionDidResignActiveNotification, { sitzungInaktiv = true }),
            (ws, NSWorkspace.sessionDidBecomeActiveNotification, { sitzungInaktiv = false }),
            (.default, NSApplication.didHideNotification, {}),
            (.default, NSApplication.didUnhideNotification, {}),
        ]
        for (zentrale, name, tun) in paare {
            beobachter.append(zentrale.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { tun(); pruefen() }
            })
        }
        #endif
    }

    #if os(macOS)
    /// Vom Fenster der Hauptansicht (`MacAlltag.fensterMerken`): Sichtbarkeit beobachten
    static func fensterBeobachten(_ w: NSWindow) {
        for n in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                  NSWindow.didDeminiaturizeNotification] {
            beobachter.append(NotificationCenter.default.addObserver(forName: n, object: w, queue: .main) { _ in
                MainActor.assumeIsolated { pruefen() }
            })
        }
        pruefen()
    }

    /// Grund am Mac, nil: sichtbar (oder noch kein Fenster)
    static func macGrund() -> String? {
        if bildschirmSchlaeft { return "Bildschirm aus" }
        if sitzungInaktiv { return "Sitzung gesperrt oder gewechselt" }
        if NSApp.isHidden { return "App ausgeblendet" }
        guard let w = MacAlltag.fenster else { return nil }
        if w.isMiniaturized { return "Fenster im Dock" }
        if !w.occlusionState.contains(.visible) { return "Fenster verdeckt" }
        return nil
    }
    #endif

    /// Von der Szene (iOS, tvOS; am Mac ohne Wirkung, dort gilt das Fenster)
    static func szene(_ phase: ScenePhase) {
        #if os(iOS)
        szeneGrund = switch phase {
        case .active: nil
        case .inactive: "Szene inaktiv"
        default: "App im Hintergrund"
        }
        #elseif os(tvOS)
        szeneGrund = phase == .background ? "App im Hintergrund" : nil
        #endif
        pruefen()
    }

    /// Grund jetzt (fuer Diagnose und Engine)
    static var grund: String? {
        #if os(macOS)
        macGrund()
        #else
        szeneGrund
        #endif
    }

    static func pruefen() {
        guard let e = engine else { return }
        let g = grund
        ausstehend?.cancel()
        ausstehend = nil
        if g == nil {
            if e.anzeigeVerborgen != nil { e.anzeigeVerborgen = nil }
            return
        }
        guard e.anzeigeVerborgen == nil else {
            if e.anzeigeVerborgen != g { e.anzeigeVerborgen = g }
            return
        }
        ausstehend = Task { @MainActor in
            try? await Task.sleep(for: .seconds(verzoegerungS))
            guard !Task.isCancelled, let jetzt = grund, let e = engine else { return }
            e.anzeigeVerborgen = jetzt
        }
    }
}

import CineviaEngine
import FilmhortProtokoll
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Wann ging die App in den Hintergrund, und warum? (Befund 11, Punkt 4: am Apple TV war die Steuerung nach dem Ende eines
/// Geraetelaufs mehrmals "Connection refused", die Konsole zeigte keinen Wechsel.)
///
/// Haelt Szenenwechsel und Mitteilungen des Systems (aktiv, inaktiv, Hintergrund, Vordergrund, Speicherwarnung, Ende) mit
/// Uhrzeit fest: als Konsolenzeile `LEBENSLAUF …`, in `diagnose_lesen` (`lebenslauf`) und in den UserDefaults, damit der
/// naechste Start zeigt, wie der vorige endete (im Hintergrund schliesst die App den Steuerungs-Listener, danach ist
/// sie ueber die Steuerung nicht mehr zu fragen; beendet das System sie dort, bleibt nur dieser Stand).
///
/// Den Grund (Home, Bildschirmschoner, Ruhezustand) nennt das System nicht. Jedes Ereignis traegt daher den Zusammenhang:
/// laeuft eine Wiedergabe, ist der Bildschirmschoner gesperrt, wie lange liegt der letzte Fokuswechsel zurueck (am
/// Apple TV kommt er von der Fernbedienung oder der Steuerung). `vermutung` leitet daraus ab: lange kein Fokuswechsel und
/// keine Wiedergabe -> Bildschirmschoner oder Ruhezustand; kurz zuvor ein Fokuswechsel -> Home oder App-Umschalter.
///
/// `-wach an` (iOS, tvOS, nur Debug und Release-Test): Bildschirmschoner und Ruhezustand gesperrt, solange die App vorn
/// ist; fuer Geraetelaeufe, die nach dem Skriptende noch lesen wollen. Die Sperre wird bei jedem Aktivwerden neu gesetzt:
/// einmal in `App.init` (vor dem Start von UIKit) hielt sie am Apple TV nicht (Befund 14: alle Eintraege "Schoner
/// erlaubt", Schoner nach 156 s). `sperre_neu_gesetzt` zaehlt, wie oft sie dabei aus war.
@MainActor
enum Lebenslauf {
    struct Ereignis: Codable, Equatable {
        var zeit: Date
        var ereignis: String
        var wiedergabe: String
        var schonerGesperrt: Bool
        var fokusVorS: Int?
        var vermutung: String?
        /// Fussabdruck des Prozesses in MB (`phys_footprint`, das zaehlt die Speichergrenze von tvOS/iOS), damit eine
        /// Speicherwarnung und das Ende danach eine Zahl haben (Befund Apple TV 20: Warnung ohne Wiedergabe)
        var speicherMB: Double?
    }

    static let grenze = 30
    /// Ab so vielen Sekunden ohne Fokuswechsel gilt ein Wechsel in den Hintergrund ohne Wiedergabe als Bildschirmschoner
    static let ruheS = 120
    private static let schluessel = "app.lebenslauf"
    private(set) static var ereignisse: [Ereignis] = []
    /// Wie der vorige Lauf endete (aus den UserDefaults beim Start)
    private(set) static var voriger: [Ereignis] = []
    private static var letzterFokus = Date()
    private static var warAktiv = false
    private static weak var engine: PlaybackEngine?
    private static var beobachter: [NSObjectProtocol] = []
    /// Wie oft `-wach an` die Sperre beim Aktivwerden aus vorfand und neu setzte
    private(set) static var sperreNeuGesetzt = 0

    static var wach: Bool {
        #if (DEBUG || TESTBETRIEB) && !os(macOS)
        Startargumente.wert("-wach") == "an"
        #else
        false
        #endif
    }

    static func starten(_ e: PlaybackEngine) {
        engine = e
        if let d = UserDefaults.standard.data(forKey: schluessel), let v = try? JSONDecoder().decode([Ereignis].self, from: d) {
            voriger = v
            if let l = v.last { Startargumente.log("LEBENSLAUF voriger Lauf endete: \(text(l))") }
        }
        #if canImport(UIKit)
        let paare: [(Notification.Name, String)] = [
            (UIApplication.willResignActiveNotification, "wird inaktiv"),
            (UIApplication.didEnterBackgroundNotification, "im Hintergrund"),
            (UIApplication.willEnterForegroundNotification, "kommt nach vorn"),
            (UIApplication.didBecomeActiveNotification, "aktiv"),
            (UIApplication.didReceiveMemoryWarningNotification, "Speicherwarnung"),
            (UIApplication.willTerminateNotification, "wird beendet"),
        ]
        for (n, name) in paare {
            beobachter.append(NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { merke(name) }
            })
        }
        #endif
        merke("gestartet")
    }

    /// Fokuswechsel (Fernbedienung, Tastatur, Steuerung): Mass fuer "jemand bedient gerade"
    static func fokus() { letzterFokus = Date() }

    static func szene(_ phase: ScenePhase) {
        let name = switch phase {
        case .active: "Szene aktiv"
        case .inactive: "Szene inaktiv"
        case .background: "Szene im Hintergrund"
        @unknown default: "Szene \(phase)"
        }
        merke(name)
    }

    /// `-wach an`: Sperre setzen, wenn sie aus ist (beim Start und bei jedem Aktivwerden)
    static func wachHalten(_ anlass: String) {
        #if canImport(UIKit)
        guard wach, !UIApplication.shared.isIdleTimerDisabled else { return }
        UIApplication.shared.isIdleTimerDisabled = true
        sperreNeuGesetzt += 1
        Startargumente.log("LEBENSLAUF Schoner-Sperre (-wach an) war aus, neu gesetzt bei \(anlass) (\(sperreNeuGesetzt). Mal), jetzt "
                           + (UIApplication.shared.isIdleTimerDisabled ? "gesperrt" : "weiter erlaubt"))
        #endif
    }

    static func merke(_ name: String) {
        // Vor dem Eintrag, damit er den Stand nach dem Setzen nennt
        if ["gestartet", "aktiv", "Szene aktiv", "kommt nach vorn"].contains(name) { wachHalten(name) }
        let w: String
        if let e = engine {
            w = e.state == .playing ? "spielt" : e.state == .paused ? "pausiert" : "keine"
        } else {
            w = "keine"
        }
        #if canImport(UIKit)
        let gesperrt = UIApplication.shared.isIdleTimerDisabled || w == "spielt"
        #else
        let gesperrt = w == "spielt"
        #endif
        let vor = Int(Date().timeIntervalSince(letzterFokus).rounded())
        var e = Ereignis(zeit: Date(), ereignis: name, wiedergabe: w, schonerGesperrt: gesperrt, fokusVorS: vor)
        e.speicherMB = BildratenWandler.fussabdruckMB
        if name == "aktiv" || name == "Szene aktiv" { warAktiv = true }
        // Beim Start ist die Szene kurz inaktiv, bevor sie aktiv wird: dort keine Vermutung
        if warAktiv, name.contains("Hintergrund") || name.contains("inaktiv") {
            if !gesperrt && vor >= ruheS {
                e.vermutung = "Bildschirmschoner oder Ruhezustand (\(vor) s ohne Fokuswechsel, keine Wiedergabe)"
            } else if vor < 10 {
                e.vermutung = "Home, App-Umschalter oder Kontrollzentrum (Fokuswechsel vor \(vor) s)"
            } else {
                e.vermutung = "unklar (Fokuswechsel vor \(vor) s, Wiedergabe \(w))"
            }
        }
        ereignisse.append(e)
        if ereignisse.count > grenze { ereignisse.removeFirst(ereignisse.count - grenze) }
        Startargumente.log("LEBENSLAUF \(text(e))")
        if let d = try? JSONEncoder().encode(ereignisse) { UserDefaults.standard.set(d, forKey: schluessel) }
    }

    static func text(_ e: Ereignis) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        var s = "\(f.string(from: e.zeit)) \(e.ereignis), Wiedergabe \(e.wiedergabe), Schoner \(e.schonerGesperrt ? "gesperrt" : "erlaubt")"
        if let v = e.fokusVorS { s += ", Fokuswechsel vor \(v) s" }
        if let m = e.speicherMB, m > 0 { s += ", Speicher \(Int(m.rounded())) MB" }
        if let v = e.vermutung { s += " -> \(v)" }
        return s
    }

    static func json() -> JSONWert {
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        func j(_ e: Ereignis) -> JSONWert {
            .objekt(["zeit": .text(f.string(from: e.zeit)), "ereignis": .text(e.ereignis), "wiedergabe": .text(e.wiedergabe),
                     "schoner_gesperrt": .bool(e.schonerGesperrt), "fokus_vor_s": e.fokusVorS.map { .ganz($0) } ?? .null,
                     "speicher_mb": e.speicherMB.map { .zahl($0) } ?? .null,
                     "vermutung": e.vermutung.map { .text($0) } ?? .null])
        }
        return .objekt(["ereignisse": .liste(ereignisse.map(j)), "voriger_lauf": .liste(voriger.suffix(8).map(j)),
                        "wach": .bool(wach), "ruhe_ab_s": .ganz(ruheS), "sperre_neu_gesetzt": .ganz(sperreNeuGesetzt),
                        "schoner_gesperrt_jetzt": .bool(schonerJetzt)])
    }

    /// Steht die Sperre gerade (UIKit), unabhaengig von einer Wiedergabe
    static var schonerJetzt: Bool {
        #if canImport(UIKit)
        UIApplication.shared.isIdleTimerDisabled
        #else
        false
        #endif
    }
}

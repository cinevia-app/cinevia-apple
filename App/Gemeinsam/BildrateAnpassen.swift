import CineviaEngine
import FilmhortProtokoll
import Foundation
import QuartzCore
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Einstellung "Bildrate anpassen" (Standard an, docs/offen.md 0s (1)): die Anzeige faehrt waehrend der Wiedergabe ein
/// ganzes Vielfaches der Inhaltsrate, damit jedes Bild gleich viele Takte steht (25 Bilder/s an 120 Hz sind 4,8 Takte
/// je Bild: Muster 5 5 5 5 4, das Bild zuckt).
///
/// - tvOS: `preferredDisplayCriteria` aus dem Videoformat (Bildrate und HDR, `Anzeigemodus`); der Fernseher schaltet
///   nur, wenn im System "Bildrate anpassen" an ist. Mit der Einstellung aus setzt die App keine Kriterien.
/// - macOS mit variabler Rate: ein Display-Link mit `preferredFrameRateRange` auf das Vielfache (`Kadenz.anzeigerate`:
///   25 → 100 Hz, 24 → 120, 23,976 → 119,88, 50 → 100) haelt die Anzeige dort, solange die Wiedergabe-Ansicht steht.
///   Alle Display-Links der App (HUD, Messung) bekommen denselben Bereich, damit sie die Anzeige nicht auf 120 Hz
///   ziehen. Ohne variable Rate (60-Hz-Anzeige) geht es nur, wenn die feste Rate schon ein Vielfaches ist; das steht
///   dann in der Diagnose.
/// - iPadOS/iOS (Befund iPad 9: Wunsch 100 Hz, die Anzeige blieb bei 119,93 Hz): ProMotion faehrt nur feste Stufen
///   (iPad Pro 120, 60, 40, 30, 24 Hz; iPhone dazu 80 und 48), 100 und 50 Hz gibt es nicht, und eine App kann keine
///   Rate erzwingen. Die App wuenscht deshalb die hoechste Stufe, die ein Vielfaches der Ausgaberate ist
///   (`Kadenz.panelrate`: 59,94 und 60 → 120, 24 → 120); die Glaettung rechnet 25 Bilder/s dort auf 60 statt 50
///   (`BildratenWandler.Ausgaberaster`). Ohne passende Stufe (25 Bilder/s ohne Glaettung) die hoechste: 4,8 Takte je
///   Bild an 120 Hz sind der kleinste Fehler, den das Panel bietet.
/// - macOS zusaetzlich (Lauf AL am MacBook Pro, 10.11.2026: Ziel 100 Hz, die Anzeige blieb bei 120 Hz): in einem
///   Fenster legt macOS die Rate des Panels nicht nach dem Display-Link fest (der Bereich drosselt nur dessen Aufrufe;
///   variable Rate gibt es fuer Vollbild-Apps). Im Vollbild schaltet die App deshalb den Anzeigemodus auf eine feste
///   Rate mit ganzem Vielfachen (ProMotion-Displays bieten 47,95, 48, 50, 59,94 und 60 Hz in derselben Aufloesung:
///   25 Bilder/s → 50 Hz), solange die Wiedergabe im Vollbild laeuft (`CGDisplaySetDisplayMode` gilt nur fuer diese
///   App und faellt beim Beenden von selbst zurueck). Aus mit `app.anzeige_umschalten` (Einstellung, Steuerung).
extension Notification.Name {
    /// Der Anzeigemodus wurde umgeschaltet (Mac: `CGDisplaySetDisplayMode` hin oder zurueck). Das Display ist kurz dunkel;
    /// das Sicherheitsnetz der Glaettung beginnt einen neuen Anlauf (`PlaybackEngine.anzeigeUmgeschaltet`).
    static let filmhortAnzeigemodusUmgeschaltet = Notification.Name("filmhort.anzeigemodusUmgeschaltet")
}

@MainActor final class BildrateAnpassen {
    static let geteilt = BildrateAnpassen()

    nonisolated static let schluessel = "app.bildrate_anpassen"
    /// Mac: im Vollbild den Anzeigemodus umschalten (Standard an)
    nonisolated static let schluesselUmschalten = "app.anzeige_umschalten"
    nonisolated static var umschaltenErlaubt: Bool {
        UserDefaults.standard.object(forKey: schluesselUmschalten) == nil ? true : UserDefaults.standard.bool(forKey: schluesselUmschalten)
    }
    /// Einstellung (UserDefaults, Standard an; `-app.bildrate_anpassen NO` als Startargument)
    nonisolated static var eingeschaltet: Bool {
        UserDefaults.standard.object(forKey: schluessel) == nil ? true : UserDefaults.standard.bool(forKey: schluessel)
    }

    /// Ausgaberate der laufenden Wiedergabe (Inhalt oder Zielrate der Glaettung; nil: keine Wiedergabe-Ansicht)
    private(set) var inhalt: Double?
    /// Gewuenschte Rate der Anzeige (nil: nichts gewuenscht)
    private(set) var ziel: Double?
    private(set) var grund = "keine Wiedergabe"
    private var halter: CADisplayLink?
    private weak var ansicht: AnyObject?
    private var links: [WeakLink] = []
    private var ereignisse: [String] = []
    private let beginn = Date()

    private struct WeakLink { weak var link: CADisplayLink? }

    /// Bereich fuer Display-Links, solange eine Rate gewuenscht ist
    var bereich: CAFrameRateRange? {
        ziel.map { CAFrameRateRange(minimum: Float($0), maximum: Float($0), preferred: Float($0)) }
    }

    /// Display-Link der App anmelden: bekommt den Bereich jetzt und bei jeder Aenderung
    func anwenden(auf link: CADisplayLink) {
        links.removeAll { $0.link == nil }
        links.append(WeakLink(link: link))
        if let b = bereich { link.preferredFrameRateRange = b }
    }

    /// Hoechste Rate und ob die Anzeige variabel taktet (ProMotion)
    private func anzeige(_ fenster: AnyObject?) -> (maxHz: Double, variabel: Bool) {
        #if canImport(UIKit)
        let screen = (fenster as? UIView)?.window?.windowScene?.screen ?? UIScreen.main
        let m = Double(screen.maximumFramesPerSecond)
        return (m, m > 60)
        #else
        let screen = (fenster as? NSView)?.window?.screen ?? NSScreen.main
        let m = Double(screen?.maximumFramesPerSecond ?? 60)
        let variabel = (screen.map { $0.maximumRefreshInterval > $0.minimumRefreshInterval + 0.0005 }) ?? false
        return (m, variabel)
        #endif
    }

    #if os(iOS)
    /// Stufen des Panels: ProMotion am iPad bzw. iPhone, sonst die feste Rate
    private func panel(_ fenster: AnyObject?) -> [Double] {
        let screen = (fenster as? UIView)?.window?.windowScene?.screen ?? UIScreen.main
        let m = Double(screen.maximumFramesPerSecond)
        guard m > 60 else { return [m] }
        return UIDevice.current.userInterfaceIdiom == .phone ? Kadenz.panelIPhone : Kadenz.panelIPad
    }
    #endif

    /// Wiedergabe-Ansicht mit Inhaltsrate (`nil`: Ansicht weg oder Rate unbekannt). `ansicht`: die Video-View (fuer
    /// den richtigen Bildschirm und den Display-Link auf dem Mac).
    func wiedergabe(inhalt neu: Double?, ansicht: AnyObject?) {
        self.ansicht = neu == nil ? nil : (ansicht ?? self.ansicht)
        let rate = neu.flatMap { $0 > 1 ? $0 : nil }
        let an = Self.eingeschaltet
        var z: Double?
        var g: String
        if rate == nil {
            g = "keine Wiedergabe"
        } else if !an {
            g = "Einstellung aus"
        } else {
            #if os(tvOS)
            // tvOS: das System schaltet den Fernseher ueber die Anzeigekriterien (Anzeigemodus)
            z = rate
            g = "Anzeigekriterien (System: Bildrate anpassen)"
            #elseif os(iOS)
            let p = panel(ansicht)
            let stufen = p.map { String(format: "%.0f", $0) }.joined(separator: ", ")
            if let r = Kadenz.panelrate(inhalt: rate!, panel: p) {
                z = r
                g = "Vielfaches (Anzeige kann \(stufen) Hz)"
            } else {
                z = p.max()
                g = String(format: "kein Vielfaches von %.3f unter \(stufen) Hz: hoechste Stufe", rate!)
            }
            #else
            let a = anzeige(ansicht)
            if a.variabel {
                z = Kadenz.anzeigerate(inhalt: rate!, maxHz: a.maxHz)
                g = z == nil ? "kein Vielfaches bis \(Int(a.maxHz)) Hz" : "Vielfaches (variable Anzeige bis \(Int(a.maxHz)) Hz)"
            } else {
                z = Kadenz.anzeigerate(inhalt: rate!, maxHz: a.maxHz, feste: [a.maxHz])
                g = z == nil ? String(format: "Anzeige fest %.0f Hz, kein Vielfaches von %.3f", a.maxHz, rate!) : "feste Anzeige passt schon"
            }
            #endif
        }
        guard z != ziel || rate != inhalt || g != grund else { return }
        inhalt = rate
        ziel = z
        grund = g
        ereignis(String(format: "Inhalt %@, Ziel %@ (%@)", rate.map { String(format: "%.3f", $0) } ?? "-",
                        z.map { String(format: "%.3f Hz", $0) } ?? "keins", g))
        #if !os(tvOS)
        halten(ansicht)
        #endif
        #if os(macOS)
        modusAnpassen(rate: an ? rate : nil, ansicht: self.ansicht)
        #endif
        let b = bereich ?? .default
        for l in links { l.link?.preferredFrameRateRange = b }
    }

    /// Einstellung umgeschaltet: laufende Wiedergabe neu bewerten (tvOS: aus loescht die Kriterien sofort, an setzt sie
    /// mit der naechsten Aktualisierung der Video-Ebene)
    func einstellungGeaendert() {
        #if os(tvOS)
        if !Self.eingeschaltet { Anzeigemodus.geteilt.kriterienFreigeben(grund: "Einstellung Bildrate anpassen aus", verzoegert: false) }
        #endif
        let i = inhalt
        inhalt = nil
        wiedergabe(inhalt: i, ansicht: ansicht)
    }

    #if !os(tvOS)
    /// Display-Link, der die Anzeige auf dem Ziel haelt (tut sonst nichts)
    private func halten(_ ansicht: AnyObject?) {
        halter?.invalidate()
        halter = nil
        guard let b = bereich else { return }
        let ziel = Leer()
        #if canImport(UIKit)
        let l = CADisplayLink(target: ziel, selector: #selector(Leer.takt(_:)))
        #else
        guard let l = (ansicht as? NSView)?.displayLink(target: ziel, selector: #selector(Leer.takt(_:)))
            ?? NSScreen.main?.displayLink(target: ziel, selector: #selector(Leer.takt(_:))) else { return }
        #endif
        l.preferredFrameRateRange = b
        l.add(to: .main, forMode: .common)
        halter = l
    }

    private final class Leer: NSObject {
        @objc func takt(_ l: CADisplayLink) {}
    }
    #endif

    #if os(macOS)
    /// Vom Umschalten: Display und Modus davor (zum Zurueckschalten)
    private var umgeschaltet: (display: CGDirectDisplayID, vorher: CGDisplayMode, jetzt: CGDisplayMode)?
    private var modusGrund = "nicht noetig"
    private var beobachtet = false

    /// Vollbild an oder aus: neu bewerten
    private func vollbildBeobachten() {
        guard !beobachtet else { return }
        beobachtet = true
        for n in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { BildrateAnpassen.geteilt.einstellungGeaendert() }
            }
        }
    }

    /// Im Vollbild auf einen Modus mit ganzem Vielfachen schalten, sonst (oder ohne Wiedergabe) zurueck
    private func modusAnpassen(rate: Double?, ansicht: AnyObject?) {
        vollbildBeobachten()
        let fenster = (ansicht as? NSView)?.window
        guard let rate, Self.umschaltenErlaubt, let fenster, fenster.styleMask.contains(.fullScreen),
              let nummer = fenster.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            modusGrund = rate == nil ? "keine Wiedergabe" : !Self.umschaltenErlaubt ? "Einstellung aus"
                : fenster?.styleMask.contains(.fullScreen) == true ? "Bildschirm unbekannt" : "nur im Vollbild"
            zurueckschalten()
            return
        }
        let id = CGDirectDisplayID(nummer.uint32Value)
        // Schon umgeschaltet auf diesem Display: passt der Modus noch zur Rate?
        if let u = umgeschaltet, u.display == id, Kadenz.anzeigerate(inhalt: rate, maxHz: u.jetzt.refreshRate, feste: [u.jetzt.refreshRate]) != nil {
            return
        }
        // Rate hat sich geaendert (Glaettung an/aus, Winkel, Fassung): vom urspruenglichen Modus aus neu waehlen, ohne erst
        // zurueckzuschalten (das Panel schaltete sonst zweimal); passt der urspruengliche, zurueck auf ihn
        let bisher = umgeschaltet?.display == id ? umgeschaltet : nil
        if bisher == nil { zurueckschalten() }
        guard let aktuell = bisher?.vorher ?? CGDisplayCopyDisplayMode(id) else { modusGrund = "Modus nicht lesbar"; return }
        if aktuell.refreshRate > 0, Kadenz.anzeigerate(inhalt: rate, maxHz: aktuell.refreshRate, feste: [aktuell.refreshRate]) != nil {
            zurueckschalten()
            modusGrund = String(format: "Modus %.2f Hz passt schon", aktuell.refreshRate)
            return
        }
        let optionen = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        let modi = (CGDisplayCopyAllDisplayModes(id, optionen) as? [CGDisplayMode] ?? []).filter {
            $0.width == aktuell.width && $0.height == aktuell.height && $0.pixelWidth == aktuell.pixelWidth
                && $0.pixelHeight == aktuell.pixelHeight && $0.refreshRate > 0 && $0.isUsableForDesktopGUI()
        }
        let raten = modi.map(\.refreshRate)
        guard let hz = Kadenz.anzeigerate(inhalt: rate, maxHz: raten.max() ?? 0, feste: raten),
              let modus = modi.first(where: { $0.refreshRate == hz }) else {
            modusGrund = "kein Modus mit Vielfachem (Raten: " + Set(raten).sorted().map { String(format: "%.2f", $0) }.joined(separator: ", ") + ")"
            ereignis("Modus: " + modusGrund)
            zurueckschalten()
            return
        }
        let e = CGDisplaySetDisplayMode(id, modus, nil)
        guard e == .success else {
            modusGrund = "Umschalten abgelehnt (\(e.rawValue))"
            ereignis("Modus: " + modusGrund)
            zurueckschalten()
            return
        }
        umgeschaltet = (id, aktuell, modus)
        NotificationCenter.default.post(name: .filmhortAnzeigemodusUmgeschaltet, object: nil)
        if let b = bisher {
            modusGrund = String(format: "umgeschaltet %.2f → %.2f Hz (Vollbild, Ausgabe %.3f/s, vorher %.2f Hz)",
                                aktuell.refreshRate, hz, rate, b.jetzt.refreshRate)
        } else {
            modusGrund = String(format: "umgeschaltet %.2f → %.2f Hz (Vollbild)", aktuell.refreshRate, hz)
        }
        ereignis("Modus " + modusGrund)
    }

    private func zurueckschalten() {
        guard let u = umgeschaltet else { return }
        umgeschaltet = nil
        let e = CGDisplaySetDisplayMode(u.display, u.vorher, nil)
        if e == .success { NotificationCenter.default.post(name: .filmhortAnzeigemodusUmgeschaltet, object: nil) }
        ereignis(String(format: "Modus zurueck auf %.2f Hz (%@)", u.vorher.refreshRate, e == .success ? "ok" : "Fehler \(e.rawValue)"))
    }

    private func modusStand() -> JSONWert {
        var o: [String: JSONWert] = ["erlaubt": .bool(Self.umschaltenErlaubt), "grund": .text(modusGrund),
                                     "umgeschaltet": .bool(umgeschaltet != nil)]
        if let u = umgeschaltet {
            o["vorher_hz"] = .zahl((u.vorher.refreshRate * 1000).rounded() / 1000)
            o["jetzt_hz"] = .zahl((u.jetzt.refreshRate * 1000).rounded() / 1000)
        }
        return .objekt(o)
    }
    #endif

    private func ereignis(_ t: String) {
        Startargumente.log("BILDRATE " + t)
        ereignisse.append(String(format: "%.1f s ", Date().timeIntervalSince(beginn)) + t)
        if ereignisse.count > 12 { ereignisse.removeFirst(ereignisse.count - 12) }
    }

    /// Stand fuer `diagnose_lesen` (unter "bildrate_anpassen") und die Einstellungen
    func stand(gemessenHz: Double?) -> JSONWert {
        var o: [String: JSONWert] = ["einstellung": .bool(Self.eingeschaltet), "grund": .text(grund),
                                     "ereignisse": .liste(ereignisse.map { .text($0) })]
        if let i = inhalt { o["inhalt_bilder_s"] = .zahl((i * 1000).rounded() / 1000) }
        if let z = ziel { o["ziel_hz"] = .zahl((z * 1000).rounded() / 1000) }
        #if !os(tvOS)
        o["link_haelt"] = .bool(halter != nil)
        #endif
        #if os(iOS)
        // Stufen des Panels (ProMotion faehrt nur diese; die Glaettung rechnet 25 Bilder/s deshalb auf 60/s)
        o["panel_hz"] = .liste(panel(ansicht).map { .zahl($0) })
        #endif
        #if os(macOS)
        o["modus"] = modusStand()
        #endif
        if let hz = gemessenHz {
            o["anzeige_hz"] = .zahl((hz * 100).rounded() / 100)
            if let i = inhalt {
                o["takte_je_bild"] = .zahl((Kadenz.takteJeBild(hz: hz, inhalt: i) * 100).rounded() / 100)
                // gemessen auf 0,5 % genau: 120 statt 119,88 gilt als passend
                let q = hz / i
                o["passt"] = .bool(q >= 1 && abs(q - q.rounded()) < q * 0.005)
            }
        }
        return .objekt(o)
    }

    /// Eine Zeile fuer die Einstellungen (Oberflaeche, ohne den deutschen Grund der Diagnose)
    func zeile(gemessenHz: Double?) -> String {
        func k(_ x: Double) -> String { String(format: "%.3f", x).replacingOccurrences(of: ".", with: ",") }
        var t: [String] = []
        if let i = inhalt { t.append(String(localized: "Inhalt \(k(i)) Bilder/s")) }
        if let z = ziel { t.append(String(localized: "Anzeige gewünscht \(k(z)) Hz")) }
        if let hz = gemessenHz { t.append(String(localized: "gemessen \(k(hz)) Hz")) }
        return t.joined(separator: " · ")
    }
}

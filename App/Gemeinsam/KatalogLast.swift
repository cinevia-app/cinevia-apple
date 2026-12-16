#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif
import Darwin
import FilmhortProtokoll
import FilmhortSteuerung
import Foundation

/// Zahlen fuer grosse Kataloge (Auftrag Engine 25, Punkt 3: 10.000 Titel): Start bis zur ersten Kachel, Katalog von
/// Platte und Server, Poster (geladen, aus dem Speicher verdraengt, uebersprungen, Warteschlange), Rollen. Unter
/// `diagnose_lesen.mediathek_last`; geprueft mit `werkzeuge/katalog-last-pruefen.py`.
@MainActor
enum KatalogLast {
    /// Millisekunden vom Start des Prozesses (Kernel, also mit dyld und App-Start) bis zur ersten sichtbaren Kachel
    private(set) static var ersteKachelMs: Double?
    /// Woher die erste Kachel kam: "Platte" (Zwischenspeicher) oder "Server"
    private(set) static var ersteKachelAus: String?
    private(set) static var kachelnErschienen = 0

    /// Startzeit des Prozesses laut Kernel (`kinfo_proc.p_starttime`)
    nonisolated static let prozessStart: Date? = {
        var info = kinfo_proc()
        var groesse = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &groesse, nil, 0) == 0 else { return nil }
        let t = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: TimeInterval(t.tv_sec) + TimeInterval(t.tv_usec) / 1_000_000)
    }()

    /// Eine Kachel des Rasters erscheint (onAppear)
    static func kachelErschienen(liste: TitelListe) {
        kachelnErschienen += 1
        guard ersteKachelMs == nil else { return }
        ersteKachelMs = prozessStart.map { (Date().timeIntervalSince($0) * 10_000).rounded() / 10 }
        ersteKachelAus = liste.messung == nil && liste.messungPlatte != nil ? "Platte" : "Server"
        Startargumente.log("KATALOG erste Kachel nach \(ersteKachelMs.map { String(format: "%.0f ms", $0) } ?? "?") (\(ersteKachelAus!))")
    }

    // MARK: Rollen (Steuerung ansicht_navigieren rollen)

    struct Rollauftrag: Equatable {
        var punkteJeS: Double
        var sekunden: Double
        var nr: Int
    }

    /// Ergebnis des letzten Rollauftrags
    struct Rollstand {
        var nr = 0
        var laeuft = false
        var sekunden = 0.0
        var punkte = 0.0
        var amEnde = false
        /// Warum der Auftrag endete: zeit, am_ende, abgebrochen (Aufgabe der Ansicht beendet), keine_rollansicht
        var grund: String?
        /// Zum Schluss: Stelle, groesste Stelle und Hoehe des Inhalts der gerollten Ansicht (Mac-Abbruch, Engine 30)
        var ende: String?
    }

    static var rollstand = Rollstand()

    #if os(macOS) || os(iOS)
    /// Gleichmaessig rollen, bis die Zeit um ist oder das Ende erreicht. Rollt die groesste Rollansicht des Fensters
    /// (das Raster) ueber AppKit/UIKit direkt, wie eine Hand: SwiftUI rechnet dabei keinen Rumpf neu, nur die
    /// Kacheln, die erscheinen. Fluessigkeit misst wie beim Rollen von Hand.
    static func rollen(_ a: Rollauftrag) async {
        guard let r = Rollziel.finden() else {
            rollstand.laeuft = false
            rollstand.grund = "keine_rollansicht"
            Startargumente.log("KATALOG rollen: keine Rollansicht")
            return
        }
        let uhr = ContinuousClock(), beginn = uhr.now
        let y0 = r.y
        var amEnde = false
        // Laengste Luecke zwischen zwei Schritten: steht der Hauptthread (Engine 30: diagnose_lesen am Mac 1,3 s), laeuft
        // die Zeit des Auftrags ab, ohne dass gerollt wird; dann steht hier, wie lange
        var luecke = 0.0, vorher = 0.0
        Fluessigkeit.geteilt.rollen(true)
        while !Task.isCancelled {
            let t = (uhr.now - beginn) / .seconds(1)
            luecke = max(luecke, t - vorher)
            vorher = t
            if t >= a.sekunden { break }
            let y = min(max(r.oben, y0 + a.punkteJeS * t), r.hoechstens)
            r.y = y
            rollstand.sekunden = t
            rollstand.punkte = abs(y - y0)
            if (a.punkteJeS > 0 && y >= r.hoechstens - 1) || (a.punkteJeS < 0 && y <= r.oben) {
                amEnde = true
                break
            }
            try? await Task.sleep(for: .milliseconds(8))
        }
        Fluessigkeit.geteilt.rollen(false)
        let grund = Task.isCancelled ? "abgebrochen" : amEnde ? "am_ende" : "zeit"
        let ende = String(format: "y %.0f von %.0f, Inhalt %.0f, laengste Luecke %.0f ms, %@", r.y, r.hoechstens, r.inhalt,
                          luecke * 1000, r.beschreibung)
        Startargumente.log("KATALOG rollen \(a.nr) Ende: \(grund) nach \(String(format: "%.2f", rollstand.sekunden)) s, \(ende)")
        if rollstand.nr == a.nr {
            rollstand.laeuft = false
            rollstand.amEnde = amEnde
            rollstand.grund = grund
            rollstand.ende = ende
        }
    }

    /// Die Rollansicht mit dem hoechsten Inhalt im vorderen Fenster
    @MainActor
    final class Rollziel {
        #if os(macOS)
        let ansicht: NSScrollView
        init(_ a: NSScrollView) { ansicht = a }

        static func finden() -> Rollziel? {
            let fenster = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible }
            var beste: NSScrollView?
            func suche(_ v: NSView) {
                if let s = v as? NSScrollView, (s.documentView?.frame.height ?? 0) > (beste?.documentView?.frame.height ?? 0) { beste = s }
                for u in v.subviews { suche(u) }
            }
            if let c = fenster?.contentView { suche(c) }
            return beste.map(Rollziel.init)
        }

        var inhalt: CGFloat { ansicht.documentView?.frame.height ?? 0 }
        var beschreibung: String { "\(type(of: ansicht)) \(ObjectIdentifier(ansicht).hashValue & 0xffff)" + (ansicht.window == nil ? " ohne Fenster" : "") }
        var oben: CGFloat { -ansicht.contentInsets.top }
        var hoechstens: CGFloat { max(oben, (ansicht.documentView?.frame.height ?? 0) - ansicht.contentView.bounds.height) }
        var y: CGFloat {
            get { ansicht.contentView.bounds.origin.y }
            set {
                ansicht.contentView.scroll(to: NSPoint(x: ansicht.contentView.bounds.origin.x, y: newValue))
                ansicht.reflectScrolledClipView(ansicht.contentView)
            }
        }
        #else
        let ansicht: UIScrollView
        init(_ a: UIScrollView) { ansicht = a }

        static func finden() -> Rollziel? {
            let fenster = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            var beste: UIScrollView?
            func suche(_ v: UIView) {
                if let s = v as? UIScrollView, s.contentSize.height > (beste?.contentSize.height ?? 0) { beste = s }
                for u in v.subviews { suche(u) }
            }
            for f in fenster where f.isKeyWindow { suche(f) }
            return beste.map(Rollziel.init)
        }

        var inhalt: CGFloat { ansicht.contentSize.height }
        var beschreibung: String { "\(type(of: ansicht)) \(ObjectIdentifier(ansicht).hashValue & 0xffff)" + (ansicht.window == nil ? " ohne Fenster" : "") }
        var oben: CGFloat { -ansicht.adjustedContentInset.top }
        var hoechstens: CGFloat {
            max(oben, ansicht.contentSize.height - ansicht.bounds.height + ansicht.adjustedContentInset.bottom)
        }
        var y: CGFloat {
            get { ansicht.contentOffset.y }
            set { ansicht.setContentOffset(CGPoint(x: ansicht.contentOffset.x, y: newValue), animated: false) }
        }
        #endif
    }
    #endif

    static func json(liste: TitelListe, poster: PosterLager?) -> JSONWert {
        func r(_ x: Double?) -> JSONWert { x.map { .zahl(($0 * 10).rounded() / 10) } ?? .null }
        func messung(_ m: KatalogMessung?) -> JSONWert {
            guard let m else { return .null }
            return .objekt(["quelle": .text(m.quelle), "titel": .ganz(m.titel), "seiten": .ganz(m.seiten),
                            "laden_ms": r(m.ladenMs), "gruppieren_ms": r(m.gruppierenMs), "platte_ms": r(m.platteMs)])
        }
        var o: [String: JSONWert] = [
            "erste_kachel_ms": r(ersteKachelMs), "erste_kachel_aus": ersteKachelAus.map { .text($0) } ?? .null,
            "kacheln_erschienen": .ganz(kachelnErschienen), "eintraege": .ganz(liste.gruppiert.count),
            "katalog_server": messung(liste.messung), "katalog_platte": messung(liste.messungPlatte),
            "rollen": .objekt(["nr": .ganz(rollstand.nr), "laeuft": .bool(rollstand.laeuft), "sekunden": r(rollstand.sekunden),
                               "punkte": r(rollstand.punkte), "am_ende": .bool(rollstand.amEnde),
                               "grund": rollstand.grund.map { .text($0) } ?? .null, "ende": rollstand.ende.map { .text($0) } ?? .null]),
        ]
        if let p = poster {
            o["poster"] = .objekt(["geholt": .ganz(p.geholt), "von_platte": .ganz(p.vonPlatte), "bestaetigt": .ganz(p.bestaetigt),
                                   "ohne_bild": .ganz(p.ohneBild), "fehler": .ganz(p.fehler), "verdraengt": .ganz(p.verdraengt),
                                   "uebersprungen": .ganz(p.uebersprungen), "wartend": .ganz(p.wartend),
                                   "wartend_max": .ganz(p.wartendMax), "im_speicher_mb": r(Double(p.belegt) / 1_048_576),
                                   "grenze_mb": .ganz(p.art.speicherGrenze >> 20), "wartezeit_ms_max": r(p.wartezeitMsMax),
                                   "angefordert": .ganz(p.angefordert)])
        }
        return .objekt(o)
    }
}

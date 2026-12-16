import AVFoundation
import CineviaEngine
import FilmhortProtokoll
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Lage der Videoebene auf dem Bildschirm (Befund Apple TV 13: falsches Bildformat, schwarzer Balken nur links). Ein
/// einseitiger Balken heisst: die Ebene liegt verschoben oder ist breiter als das Fenster, oder das Bild traegt eine
/// saubere Apertur mit Versatz. Hier in Punkten des Fensters: Fenster, Frame der Ebene, sichtbares Videorechteck (wie
/// `resizeAspect` es aus der Anzeigegroesse des gezeigten Bildes legt) und die Raender links, rechts, oben, unten.
@MainActor final class VideoLage {
    static let geteilt = VideoLage()

    /// Was die Ansicht der Ebene misst (je Plattform in VideoEbene.swift), alles in Punkten des Fensters, Ursprung oben links
    struct Messung {
        var fenster: CGSize
        /// Frame der Ebene im Fenster
        var ebene: CGRect
        /// Haengt die Ebene noch an dieser Ansicht (eine zweite Ansicht oder das Bild im Bild kann sie umhaengen)
        var angehaengt: Bool
        var schwerkraft: String
    }

    private final class Eintrag { weak var ansicht: AnyObject?; let messen: () -> Messung?
        init(_ a: AnyObject, _ m: @escaping () -> Messung?) { ansicht = a; messen = m } }
    private var eintraege: [Eintrag] = []
    /// Wie oft sich der Frame der Ebene seit dem Start geaendert hat (Layout), und der letzte
    private(set) var frameWechsel = 0
    private var letzterFrame: CGRect?

    func anmelden(_ ansicht: AnyObject, messen: @escaping () -> Messung?) {
        eintraege.removeAll { $0.ansicht == nil || $0.ansicht === ansicht }
        eintraege.append(Eintrag(ansicht, messen))
    }

    func abmelden(_ ansicht: AnyObject) { eintraege.removeAll { $0.ansicht == nil || $0.ansicht === ansicht } }

    /// Ebene neu legen (Bildraender pruefen: Versatz oder Groesse geaendert)
    func neuLegen() {
        for e in eintraege {
            #if os(macOS)
            (e.ansicht as? NSView)?.needsLayout = true
            #else
            (e.ansicht as? UIView)?.setNeedsLayout()
            #endif
        }
    }

    /// Aus layout(): Frame-Wechsel zaehlen (ein Wechsel mitten in der Wiedergabe ist verdaechtig)
    func frameGesetzt(_ r: CGRect) {
        if let l = letzterFrame, l != r { frameWechsel += 1 }
        letzterFrame = r
    }

    /// Aktuelle Messung (die zuletzt angemeldete lebende Ansicht, an der die Ebene haengt)
    func messung() -> (Messung, ansichten: Int)? {
        eintraege.removeAll { $0.ansicht == nil }
        let alle = eintraege.compactMap { $0.messen() }
        guard let m = alle.last(where: \.angehaengt) ?? alle.last else { return nil }
        return (m, alle.count)
    }

    /// Sichtbares Videorechteck und Raender. `anzeige`: Anzeigegroesse des gezeigten Bildes (PAR und Apertur
    /// eingerechnet); ohne sie die Ebene selbst.
    struct Lage: Equatable {
        var fenster: CGSize
        var ebene: CGRect
        var video: CGRect
        var links, rechts, oben, unten: Double
        /// Was vom Videobild ausserhalb des Fensters liegt (Punkte je Seite); 0 = nichts abgeschnitten
        var abgeschnitten = Abgeschnitten()
        /// Links gleich rechts und oben gleich unten bis auf `toleranz` Punkte
        var mittig: Bool
        static let toleranz = 2.0
    }

    struct Abgeschnitten: Equatable {
        var links = 0.0, rechts = 0.0, oben = 0.0, unten = 0.0
        /// Unter einem halben Punkt (Rundung)
        var keins: Bool { max(links, rechts, oben, unten) < 0.5 }
    }

    static func lage(_ m: Messung, anzeige: CGSize?) -> Lage {
        var video = m.ebene
        if let a = anzeige, a.width > 0, a.height > 0, m.schwerkraft == AVLayerVideoGravity.resizeAspect.rawValue {
            video = AVMakeRect(aspectRatio: a, insideRect: m.ebene)
        }
        // Was ausserhalb des Fensters liegt, sieht man nicht: Raender zum sichtbaren Teil
        let sichtbar = video.intersection(CGRect(origin: .zero, size: m.fenster))
        let s = sichtbar.isNull ? .zero : sichtbar
        func r(_ x: CGFloat) -> Double { (Double(x) * 10).rounded() / 10 }
        let links = r(s.minX), rechts = r(m.fenster.width - s.maxX), oben = r(s.minY), unten = r(m.fenster.height - s.maxY)
        let ab = Abgeschnitten(links: r(max(0, -video.minX)), rechts: r(max(0, video.maxX - m.fenster.width)),
                               oben: r(max(0, -video.minY)), unten: r(max(0, video.maxY - m.fenster.height)))
        return Lage(fenster: m.fenster, ebene: m.ebene, video: video, links: links, rechts: rechts, oben: oben, unten: unten,
                    abgeschnitten: ab, mittig: abs(links - rechts) <= Lage.toleranz && abs(oben - unten) <= Lage.toleranz)
    }

    static func json(_ r: CGRect) -> JSONWert {
        func z(_ x: CGFloat) -> JSONWert { .zahl((Double(x) * 10).rounded() / 10) }
        return .objekt(["x": z(r.minX), "y": z(r.minY), "breite": z(r.width), "hoehe": z(r.height)])
    }

    /// Fuer diagnose_lesen ("geometrie") und das HUD
    func stand(gezeigt: BildGeometrie?, arten: [BildGeometrie]?) -> JSONWert {
        var o: [String: JSONWert] = [:]
        if let g = gezeigt {
            o["gezeigt"] = (try? JSONWert.aus(g)) ?? .null
            o["gezeigt_kurz"] = .text(g.kurz)
        }
        if let arten {
            o["arten"] = .liste(arten.map { (try? JSONWert.aus($0)) ?? .null })
            o["arten_kurz"] = .liste(arten.map { .text($0.kurz) })
            // Zwischenbilder mit anderer Anzeigegroesse als die Originale: der Renderer skaliert sie anders
            if let q = arten.first(where: { $0.art == "quelle" }), let z = arten.first(where: { $0.art == "zwischen" }) {
                o["zwischen_wie_quelle"] = .bool(abs(q.anzeigeBreite - z.anzeigeBreite) < 0.5 && abs(q.anzeigeHoehe - z.anzeigeHoehe) < 0.5
                                                   && q.apertur == z.apertur)
            }
            o["wechsel_innerhalb_art"] = .ganz(arten.reduce(0) { $0 + $1.wechsel })
        }
        guard let (m, n) = messung() else {
            o["ebene"] = .text("keine Videoebene im Fenster")
            return .objekt(o)
        }
        let a = gezeigt.map { CGSize(width: $0.anzeigeBreite, height: $0.anzeigeHoehe) }
        let l = Self.lage(m, anzeige: a)
        o["bildschirm_pt"] = .text("\(Int(m.fenster.width))x\(Int(m.fenster.height))")
        o["ebene_frame"] = Self.json(m.ebene)
        o["video_rechteck"] = Self.json(l.video)
        o["video_rechteck_quelle"] = .text(a == nil ? "Ebene (kein gezeigtes Bild)" : "resizeAspect aus der Anzeigegroesse des gezeigten Bildes")
        o["raender"] = .objekt(["links": .zahl(l.links), "rechts": .zahl(l.rechts), "oben": .zahl(l.oben), "unten": .zahl(l.unten)])
        o["mittig"] = .bool(l.mittig)
        o["abgeschnitten"] = .objekt(["links": .zahl(l.abgeschnitten.links), "rechts": .zahl(l.abgeschnitten.rechts),
                                      "oben": .zahl(l.abgeschnitten.oben), "unten": .zahl(l.abgeschnitten.unten)])
        o["bildraender_pruefung"] = .bool(BildraenderPruefung.geteilt.aktiv)
        // Overscan-Ausgleich je Geraet (Auftrag Engine 36): was die Ebene gerade nutzt
        o["bild_ausgleich"] = BildraenderPruefung.json(BildraenderPruefung.geteilt.wirksam)
        o["ebene_angehaengt"] = .bool(m.angehaengt)
        o["ansichten_mit_ebene"] = .ganz(n)
        o["schwerkraft"] = .text(m.schwerkraft)
        o["frame_wechsel"] = .ganz(frameWechsel)
        return .objekt(o)
    }

    /// Eine Zeile fuer das HUD: "Ebene 1920x1080 @ 0,0 · Video 1920x1080 · Raender 0/0/0/0"
    func hudZeile(gezeigt: BildGeometrie?) -> String? {
        guard let (m, n) = messung() else { return nil }
        let l = Self.lage(m, anzeige: gezeigt.map { CGSize(width: $0.anzeigeBreite, height: $0.anzeigeHoehe) })
        func f(_ x: CGFloat) -> String { String(Int(x.rounded())) }
        func g(_ x: Double) -> String { x == x.rounded() ? String(Int(x)) : String(format: "%.1f", x) }
        var s = "Fenster \(f(m.fenster.width))×\(f(m.fenster.height)) · Ebene \(f(m.ebene.width))×\(f(m.ebene.height)) @ \(f(m.ebene.minX)),\(f(m.ebene.minY))"
            + " · Video \(f(l.video.width))×\(f(l.video.height)) · Ränder l\(g(l.links)) r\(g(l.rechts)) o\(g(l.oben)) u\(g(l.unten))"
        if !l.mittig { s += " · NICHT MITTIG" }
        if !m.angehaengt { s += " · Ebene woanders" }
        if n > 1 { s += " · \(n) Ansichten" }
        return s
    }
}

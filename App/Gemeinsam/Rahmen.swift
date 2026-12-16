import FilmhortProtokoll
import FilmhortSteuerung
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AppKit)
import AppKit
#endif

// Wo liegt was im Fenster (Auftrag Engine 47, Build 12): `ansicht_lesen` nennt den Rahmen des Elements mit Fokus
// (`fokus_rahmen`) und, wo die Ansicht ihn meldet, je Element `rahmen`. Damit kann ein Cockpit den Fokus ins Bild
// zeichnen und Klicks im Bild einem Element zuordnen; `fokus_bewegen` findet darueber den Nachbarn in einer Richtung.

/// Rahmen der Elemente im Fenster (Punkte, Ursprung oben links). Jedes Element mit Kennung legt eine leere,
/// unsichtbare Marke (UIView/NSView) hinter sich; das Lager haelt sie schwach und fragt ihre Lage erst beim Lesen ab.
/// So stimmt der Rahmen auch in Listen, die UIKit rollt (dort meldet SwiftUI eine geaenderte Lage nicht), und beim
/// Rollen wird nichts gerechnet.
@MainActor
final class RahmenLager {
    static let geteilt = RahmenLager()
    private var marken: [String: [Schwach]] = [:]
    private var seitAufraeumen = 0

    private struct Schwach { weak var marke: RahmenMarke.Flaeche? }

    func melde(_ id: String, _ marke: RahmenMarke.Flaeche) {
        var l = (marken[id] ?? []).filter { $0.marke != nil && $0.marke !== marke }
        l.append(Schwach(marke: marke))
        marken[id] = l
        seitAufraeumen += 1
        if seitAufraeumen > 500 {
            seitAufraeumen = 0
            marken = marken.compactMapValues { l in
                let rest = l.filter { $0.marke != nil }
                return rest.isEmpty ? nil : rest
            }
        }
    }

    /// Rahmen des Elements im Fenster von `ansicht_bild`, wenn es dort liegt (mindestens 2 Punkte sichtbar). Gibt es die
    /// Kennung mehrfach (Seite unter einer Karte), gilt die Marke in der obersten gezeigten Ansicht.
    func rahmen(_ id: String) -> CGRect? {
        var bester: CGRect?
        for m in marken[id] ?? [] {
            guard let v = m.marke, let (r, oben) = v.imFenster() else { continue }
            if oben { return r }
            bester = bester ?? r
        }
        return bester
    }

    #if os(tvOS)
    /// Bittet das Element selbst um den Fokus (sein eigener FocusState), fuer Ansichten ohne Fokusabgleich. Ob tvOS
    /// den Fokus gibt, zeigt erst die Fokus-Engine.
    func fokussiere(_ id: String) {
        var ersatz: (() -> Void)?
        for m in marken[id] ?? [] {
            guard let v = m.marke, let (_, oben) = v.imFenster() else { continue }
            if oben { v.nimmFokus?(); return }
            ersatz = ersatz ?? v.nimmFokus
        }
        ersatz?()
    }
    #endif

    /// Alle Kennungen mit Rahmen in der obersten gezeigten Ansicht, auch solche, die `ansicht_lesen` nicht auffuehrt.
    func alleOben() -> [(String, Ansicht.Rahmen)] {
        var aus: [(String, Ansicht.Rahmen)] = []
        for (id, l) in marken {
            for m in l {
                guard let v = m.marke, let (r, oben) = v.imFenster(), oben else { continue }
                aus.append((id, Ansicht.Rahmen(x: r.minX, y: r.minY, breite: r.width, hoehe: r.height)))
                break
            }
        }
        return aus
    }

    func sichtbar(_ id: String) -> Ansicht.Rahmen? {
        rahmen(id).map { Ansicht.Rahmen(x: $0.minX, y: $0.minY, breite: $0.width, hoehe: $0.height) }
    }
}

/// Leere Marke hinter einem Element: nimmt dessen Groesse an, zeichnet nichts, nimmt keine Eingaben und keinen Fokus.
struct RahmenMarke {
    let id: String
    var nimmFokus: (() -> Void)?

    #if os(macOS)
    final class Flaeche: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override var acceptsFirstResponder: Bool { false }

        /// Rahmen im Inhalt des Fensters (Ursprung oben links) und ob die Marke in der obersten Ansicht liegt.
        func imFenster() -> (CGRect, Bool)? {
            guard let w = window, w.isVisible, let inhalt = w.contentView, !isHiddenOrHasHiddenAncestor,
                  bounds.width > 0, bounds.height > 0 else { return nil }
            let r = convert(bounds, to: nil), i = inhalt.convert(inhalt.bounds, to: nil)
            let k = CGRect(x: r.minX - i.minX, y: i.maxY - r.maxY, width: r.width, height: r.height)
            let s = k.intersection(CGRect(origin: .zero, size: i.size))
            guard !s.isNull, s.width >= 2, s.height >= 2 else { return nil }
            return (k, w.attachedSheet == nil)
        }
    }
    #else
    final class Flaeche: UIView {
        var nimmFokus: (() -> Void)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            backgroundColor = .clear
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("nur im Code") }

        /// Rahmen im Fenster und ob die Marke in der obersten gezeigten Ansicht liegt.
        func imFenster() -> (CGRect, Bool)? {
            guard let w = window, bounds.width > 0, bounds.height > 0 else { return nil }
            var v: UIView? = self
            while let x = v {
                if x.isHidden || x.alpha < 0.01 { return nil }
                v = x.superview
            }
            let r = convert(bounds, to: w)
            let s = r.intersection(w.bounds)
            guard !s.isNull, s.width >= 2, s.height >= 2 else { return nil }
            var vc = w.rootViewController
            while let oben = vc?.presentedViewController, !oben.isBeingDismissed { vc = oben }
            return (r, vc?.viewIfLoaded.map { isDescendant(of: $0) } ?? true)
        }
    }
    #endif
}

#if os(macOS)
extension RahmenMarke: NSViewRepresentable {
    func makeNSView(context: Context) -> Flaeche {
        let v = Flaeche()
        RahmenLager.geteilt.melde(id, v)
        return v
    }

    func updateNSView(_ v: Flaeche, context: Context) { RahmenLager.geteilt.melde(id, v) }
}
#else
extension RahmenMarke: UIViewRepresentable {
    func makeUIView(context: Context) -> Flaeche {
        let v = Flaeche()
        v.nimmFokus = nimmFokus
        RahmenLager.geteilt.melde(id, v)
        return v
    }

    func updateUIView(_ v: Flaeche, context: Context) {
        v.nimmFokus = nimmFokus
        RahmenLager.geteilt.melde(id, v)
    }
}
#endif

private struct RahmenMelder: ViewModifier {
    let id: String
    #if os(tvOS)
    /// Eigener Fokus je Element, nur zum Setzen durch `fokus_bewegen` (gelesen wird der Fokus aus der Fokus-Engine).
    /// Keine Beobachtung der Oberflaeche: der Wunsch kommt ueber die Marke, sonst rechnete jeder Schritt alles neu.
    @FocusState private var hatFokus: Bool
    #endif

    func body(content: Content) -> some View {
        #if os(tvOS)
        content.focused($hatFokus)
            .background { RahmenMarke(id: id, nimmFokus: { hatFokus = true }).accessibilityHidden(true).allowsHitTesting(false) }
        #else
        content.background { RahmenMarke(id: id).accessibilityHidden(true).allowsHitTesting(false) }
        #endif
    }
}

extension View {
    /// Meldet den Rahmen dieses Elements unter seiner Kennung aus `ansicht_lesen`.
    func rahmenMelden(_ id: String) -> some View { modifier(RahmenMelder(id: id)) }

    /// Kennung fuer Bedienungshilfen und UI-Tests, dazu der Rahmen fuer `ansicht_lesen`.
    func kennung(_ id: String) -> some View { accessibilityIdentifier(id).rahmenMelden(id) }
}

extension AppFassade {
    /// Das Fenster, das `ansicht_bild` zeigt: Groesse in Punkten.
    func fensterGroesse() -> CGSize {
        #if os(macOS)
        return NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil })?.contentView?.bounds.size ?? .zero
        #else
        return hauptfenster()?.bounds.size ?? .zero
        #endif
    }

    #if !os(macOS)
    func hauptfenster() -> UIWindow? {
        let szene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        return szene?.windows.first(where: \.isKeyWindow) ?? szene?.windows.first
    }
    #endif

    /// Rahmen und Fenstergroesse in die Ansicht eintragen (am Ende von `ansicht()`).
    func mitRahmen(_ ansicht: Ansicht) -> Ansicht {
        var v = ansicht
        let fenster = fensterGroesse()
        guard fenster.width > 0, fenster.height > 0 else { return v }
        v.fensterBreite = Double(fenster.width)
        v.fensterHoehe = Double(fenster.height)
        for i in v.elemente.indices { v.elemente[i].rahmen = RahmenLager.geteilt.sichtbar(v.elemente[i].id) }
        // Der Rahmen der Marke ist genau; die Fokus-Engine (tvOS) nennt auch Elemente ohne Kennung, in Rastern aber um den
        // Sicherheitsrand versetzt (im Simulator 80 Punkte), darum nur als Ersatz
        if let id = v.fokus ?? v.auswahl { v.fokusRahmen = v.elemente.first { $0.id == id }?.rahmen }
        #if os(tvOS)
        if v.fokusRahmen == nil, let f = hauptfenster(), let r = FokusEngine.fokussiert(in: f) {
            v.fokusRahmen = Ansicht.Rahmen(x: r.minX, y: r.minY, breite: r.width, hoehe: r.height)
            // Ansichten ohne eigenen Fokusabgleich (Einstellungen, Karten): das Element, das sich mit dem Rahmen der
            // Fokus-Engine am meisten deckt, ist das mit Fokus; der gemerkte Fokus der vorigen Seite gilt hier nicht
            var bestes: (String, Double)?
            let bekannt = v.elemente.compactMap { e in e.rahmen.map { (e.id, $0) } }
            for (id, m) in bekannt + RahmenLager.geteilt.alleOben().map({ ($0.0, $0.1) }) {
                let b = min(m.x + m.breite, r.maxX) - max(m.x, r.minX), h = min(m.y + m.hoehe, r.maxY) - max(m.y, r.minY)
                guard b > 0, h > 0 else { continue }
                let anteil = b * h / max(1, min(m.breite * m.hoehe, r.width * r.height))
                // Bei gleicher Deckung gewinnt das zuerst genannte: die Elemente der Ansicht vor den uebrigen Kennungen
                if anteil > 0.5, bestes == nil || anteil > bestes!.1 { bestes = (id, anteil) }
            }
            v.fokus = bestes?.0 ?? (v.elemente.contains { $0.id == v.fokus } ? v.fokus : nil)
        }
        #endif
        return v
    }

    /// Der Nachbar in der Richtung unter den Elementen der Ansicht, die einen Rahmen im Fenster melden; liegt dort keiner
    /// (die Liste muesste erst rollen), das naechste bzw. vorige Element nach der Reihenfolge. Dann der Fokuswunsch:
    /// tvOS ueber den FocusState der Ansicht (die Fokus-Engine entscheidet, die Antwort sagt es ehrlich), Mac und iPad
    /// wie `ansicht_navigieren` mit `fokus` und `auswahl`.
    func bewegeFokus(_ richtung: String) async throws -> JSONWert {
        guard ["links", "rechts", "hoch", "runter"].contains(richtung) else {
            throw SteuerFehler("ungueltige_anfrage", "richtung: links, rechts, hoch oder runter.", status: 400)
        }
        oberflaeche.eingabe()
        let v = ansicht()
        let vorher = v.fokus ?? v.auswahl
        var o: [String: JSONWert] = ["richtung": .text(richtung), "vorher": vorher.map(JSONWert.text) ?? .null]
        func fertig(_ weg: String, _ hinweis: String?) -> JSONWert {
            let n = ansicht()
            let jetzt = n.fokus ?? n.auswahl
            o["weg"] = .text(weg)
            o["fokus"] = jetzt.map(JSONWert.text) ?? .null
            o["bewegt"] = .bool(jetzt != vorher)
            if let hinweis { o["hinweis"] = .text(hinweis) }
            if let r = n.fokusRahmen, let j = try? JSONWert.aus(r) { o["fokus_rahmen"] = j }
            return .objekt(o)
        }
        let waehlbar = v.elemente.filter { $0.aktiv && $0.art != "text" }
        guard !waehlbar.isEmpty else { return fertig("reihenfolge", "Keine Elemente.") }
        var mitRahmen = waehlbar.compactMap { e in e.rahmen.map { (e.id, $0) } }
        #if os(tvOS)
        // Dazu Kennungen im Fenster, die ansicht_lesen nicht auffuehrt (weitere Zeilen der Einstellungen): ohne die
        // bliebe der Fokus dort stehen. Nicht waehlbare Elemente der Ansicht (Texte) bleiben draussen.
        let gelistet = Set(v.elemente.map(\.id))
        mitRahmen += RahmenLager.geteilt.alleOben().filter { !gelistet.contains($0.0) }
        #endif
        // Ausgang: der Rahmen des Elements mit Fokus; auf tvOS sonst der Rahmen aus der Fokus-Engine (Element ohne Kennung)
        var ausgang = v.elemente.first { $0.id == vorher }?.rahmen ?? mitRahmen.first { $0.0 == vorher }?.1
        #if os(tvOS)
        if ausgang == nil { ausgang = v.fokusRahmen }
        #endif
        var ziele: [String] = []
        var weg = "rahmen"
        var hinweis: String?
        if let ausgang {
            // Der beste Nachbar zuerst, dann die naechstbesten (tvOS nimmt nicht jedes Element an)
            var rest = mitRahmen.filter { $0.0 != vorher }
            while ziele.count < 3, let n = ausgang.nachbar(richtung, unter: rest) {
                ziele.append(n)
                rest.removeAll { $0.0 == n }
            }
        } else if let erstes = mitRahmen.min(by: { ($0.1.y, $0.1.x) < ($1.1.y, $1.1.x) }) {
            ziele = [erstes.0]
            hinweis = "Es gab keinen Fokus mit bekanntem Rahmen; erstes Element im Fenster."
        }
        // Nach der Reihenfolge der Elemente (die Liste rollt dorthin), nur Elemente ausserhalb des Fensters; je Gruppe
        // (Kennung bis zum Doppelpunkt) das naechste: nimmt tvOS eine Gruppe nicht an, kommt die naechste dran
        func nachReihenfolge() -> [String] {
            let vor = richtung == "rechts" || richtung == "runter"
            let imFenster = Set(mitRahmen.map(\.0))
            var i = waehlbar.firstIndex { $0.id == vorher }
            // Fokus auf einem Element, das die Ansicht nicht auffuehrt (etwa kapitelliste:<datei>): seine Stelle ueber die
            // Rahmen der aufgefuehrten (das letzte darueber); ohne Rahmen nicht von vorn raten (sonst kam `zurueck` dran)
            if i == nil, let a = ausgang {
                guard let j = waehlbar.lastIndex(where: { $0.rahmen.map { $0.y <= a.y } ?? false }) else { return [] }
                i = j
            }
            guard let i else { return [] }
            let folge = vor ? Array(waehlbar[(i + 1)...]) : Array(waehlbar[..<(waehlbar[i].id == vorher ? i : i + 1)].reversed())
            var gruppen = Set<String>()
            return folge.filter { !imFenster.contains($0.id) && gruppen.insert(String($0.id.prefix { $0 != ":" })).inserted }
                .prefix(3).map(\.id)
        }
        if ziele.isEmpty {
            ziele = nachReihenfolge()
            guard !ziele.isEmpty else { return fertig("rahmen", "Kein Element in Richtung \(richtung).") }
            weg = "reihenfolge"
            hinweis = "Im Fenster liegt nichts in Richtung \(richtung); naechstes Element nach der Reihenfolge."
        }
        #if os(tvOS)
        // Nimmt tvOS keinen Nachbarn im Fenster an (Textzeilen mit Kennung, gerollte Liste), weiter nach der Reihenfolge
        if weg == "rahmen" { ziele += nachReihenfolge().filter { !ziele.contains($0) } }
        var abgelehnt: [String] = []
        for id in ziele {
            // Zwei Wege: der Fokusabgleich der Ansicht (rollt auch hin), und das Element selbst
            oberflaeche.fokusZiel = id
            RahmenLager.geteilt.fokussiere(id)
            var da = false
            for i in 0..<(weg == "reihenfolge" ? 24 : 12) {
                da = oberflaeche.fokus == id || ansicht().fokus == id
                if da { break }
                try? await Task.sleep(for: .milliseconds(50))
                if i == 5 { RahmenLager.geteilt.fokussiere(id) }
            }
            if da { break }
            abgelehnt.append(id)
        }
        if !abgelehnt.isEmpty {
            hinweis = [hinweis, "tvOS hat den Fokus auf \(abgelehnt.joined(separator: ", ")) nicht angenommen"
                       + (abgelehnt.count == ziele.count ? " (echte Pfeiltasten gibt es nur von aussen, im Cockpit ueber --pyatv)." : ".")]
                .compactMap { $0 }.joined(separator: " ")
        }
        // Rollt die Liste noch, wandert der Rahmen: warten, bis er steht (hoechstens 0,8 s)
        var letzter: CGRect?
        for _ in 0..<16 {
            let r = ansicht().fokusRahmen.map { CGRect(x: $0.x, y: $0.y, width: $0.breite, height: $0.hoehe) }
            if r != nil, r == letzter { break }
            letzter = r
            try? await Task.sleep(for: .milliseconds(50))
        }
        return fertig(abgelehnt.count == ziele.count ? weg : "fokuswunsch", hinweis)
        #else
        _ = try await navigiere(Navigation(auswahl: ziele[0], fokus: ziele[0]))
        return fertig(weg, hinweis)
        #endif
    }
}

#if os(tvOS)
/// Die Fokus-Engine von tvOS: Rahmen des Elements mit Fokus, auch wenn es keine Kennung traegt (Dialoge des Systems,
/// Ansichten ohne Marke). Versuch 24.11.2026 im Simulator: `UIFocusSystem.requestFocusUpdate(to:)` auf ein einzelnes
/// Fokus-Element nimmt tvOS nicht an (nur Umgebungen, die den Fokus schon enthalten); der Wechsel geht darum ueber
/// den FocusState der Ansicht (`fokusZiel`).
@MainActor
enum FokusEngine {
    static func fokussiert(in fenster: UIWindow) -> CGRect? {
        guard let item = UIFocusSystem.focusSystem(for: fenster)?.focusedItem else { return nil }
        if let v = item as? UIView { return v.convert(v.bounds, to: fenster) }
        guard let raum = item.parentFocusEnvironment?.focusItemContainer?.coordinateSpace else { return nil }
        return raum.convert(item.frame, to: fenster.coordinateSpace)
    }
}
#endif

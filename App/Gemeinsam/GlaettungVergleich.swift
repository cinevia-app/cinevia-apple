import CineviaEngine
import Foundation

/// A/B-Vergleich der Glaettung fuer die Sichtpruefung (Auftrag Engine 27, Punkt 3; docs/geraetetest.md "Sichtpruefung").
/// Nur im Testbetrieb (Debug, Release-Test): Mac Taste G, iPad Dreifachtipp aufs Bild, Apple TV Play/Pause 2 s halten,
/// Steuerung `glaettung_umschalten`. Schaltet ohne Neustart zwischen Zwischenbildern und Quellbildern um (die Anzeige
/// bleibt, wie sie ist) und blendet Zustand und Zahlen 3 s lang ein. Texte bewusst nicht uebersetzt: Werkzeug fuer
/// Tests, nicht fuer Kunden.
@MainActor
enum GlaettungVergleichEingabe {
    static let einblendungS = 3.0
    /// Apple TV: so lange Play/Pause halten (kuerzer, ab 0,8 s, schaltet wie bisher die Diagnose-Einblendung)
    static let haltenS = 2.0
    /// Von der App beim Start gesetzt (Engine und Oberflaeche), fuer Gesten ausserhalb von SwiftUI (VideoEbene, tvOS)
    static var ausloesen: ((_ geste: String) -> Void)?

    /// Umschalten und einblenden; liefert den eingeblendeten Text
    @discardableResult
    static func umschalten(_ engine: PlaybackEngine, _ o: Oberflaeche, geste: String) -> String {
        let v = engine.glaettungVergleichUmschalten()
        let t = text(v, problem: engine.glaettungProblem)
        o.zeigeHinweis(t, dauer: einblendungS)
        Startargumente.log("GLAETTUNG_VERGLEICH \(geste): \(t)")
        return t
    }

    static func zahl(_ x: Double, stellen: Int = 1) -> String {
        x.formatted(.number.precision(.fractionLength(0...stellen)).locale(Locale(identifier: "de_DE")))
    }

    /// "Zwischenbilder AUS (Vergleich) · Quelle 23,976/s" bzw.
    /// "Zwischenbilder AN · niedrigeLatenz · 1280x720 statt 1920x1080 · 5,2 ms je Paar · 59,94/s"
    static func text(_ v: PlaybackEngine.GlaettungVergleich?, problem: String?) -> String {
        guard let v else { return "Glättung läuft nicht" + (problem.map { " (\($0))" } ?? "") + ": nichts zu vergleichen" }
        var teile: [String] = []
        if v.aus {
            teile.append("Zwischenbilder AUS (Vergleich)")
            if let q = v.quelleBilderS { teile.append("Quelle \(zahl(q, stellen: 3))/s") }
        } else {
            teile.append("Zwischenbilder AN")
            teile.append(v.modus)
            teile.append(v.arbeitsgroesse ?? "volle Größe")
            teile.append(v.prozessorMs > 0 ? "\(zahl(v.prozessorMs)) ms je Paar" : "noch kein Aufruf")
            if let a = v.ausgabeBilderS { teile.append("\(zahl(a, stellen: 2))/s") }
        }
        if v.ruht { teile.append("ruht" + (v.problem.map { ": \($0)" } ?? "")) }
        return teile.joined(separator: " · ")
    }
}

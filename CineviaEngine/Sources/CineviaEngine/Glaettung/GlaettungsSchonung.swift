import Foundation

/// Ruhe ohne Rueckfall (Auftrag Engine 24, Punkt 2): Gruende, aus denen der laufende Wandler ruht, ohne dass das
/// Sicherheitsnetz einen Rueckfall zaehlt, und aus denen er ohne Neustart wieder anlaeuft, sobald alle weg sind.
///
/// - **Anzeige:** Fenster verdeckt, Bildschirm aus oder App im Hintergrund (Mac: `occlusionState`, Bildschirm schlaeft;
///   iPad/iPhone: Szene nicht aktiv; Apple TV: App im Hintergrund). Niemand sieht die Zwischenbilder, der Renderer
///   verwirft ohnehin (Befund 556e014-4: 5-8 je Sekunde); der Prozessor wuerde nur Strom und Waerme kosten.
/// - **Thermik:** `ProcessInfo.thermalState` serious oder critical -> Ruhe, nominal oder fair -> Wiederanlauf. Das
///   System drosselt ab serious selbst; der Prozessor (GPU/ANE, 25-30 ms je 41,7 ms) ist dann der groesste Posten,
///   den die App abgeben kann. Kein Pendeln: zwischen fair und serious liegt keine Stufe, das System selbst wechselt
///   den Zustand nur traege.
/// - **Strom:** wie bisher `GlaettungsStrom` (iPhone/iPad).
///
/// Die Ruhe selbst ist die des Wandlers (`BildratenWandler.ruhe`): Quellbilder zu ihrer Zeit, kein Prozessor-Aufruf,
/// die Anzeigerate bleibt (kein HDMI-Wechsel).
public struct GlaettungsSchonung: Sendable, Equatable, Codable {
    /// Grund der Anzeige ("Fenster verdeckt", "App im Hintergrund" ...), nil: sichtbar oder unbekannt
    public var anzeige: String?
    /// nominal, fair, serious, critical
    public var thermik: String
    /// Grund aus `GlaettungsStrom.grund`, nil: Strom spielt keine Rolle
    public var strom: String?

    public init(anzeige: String? = nil, thermik: String = "nominal", strom: String? = nil) {
        self.anzeige = anzeige; self.thermik = thermik; self.strom = strom
    }

    /// Thermik, ab der der Wandler ruht
    public static func thermikZuHeiss(_ t: String) -> Bool { t == "serious" || t == "critical" }

    /// Alle Gruende jetzt, in fester Reihenfolge (Anzeige, Thermik, Strom); leer: nichts haelt die Glaettung an
    public var gruende: [String] {
        var g: [String] = []
        if let a = anzeige { g.append(a) }
        if Self.thermikZuHeiss(thermik) { g.append("Thermik \(thermik)") }
        if let s = strom { g.append(s) }
        return g
    }

    /// Ein Satz fuer Problem, HUD und Protokoll, nil: kein Grund
    public var grund: String? { gruende.isEmpty ? nil : gruende.joined(separator: ", ") }

    /// Was die Engine tut (ohne Geraet testbar). `ruht`: Wandler ruht schon aus einem dieser Gruende; `wandler`:
    /// Glaettung laeuft (oder ruht); `ausWegenStrom`: die Wahl dieser Datei war "aus" wegen Strom (dann erst neu
    /// waehlen, wenn kein Grund mehr besteht, sonst ruhte der neue Wandler sofort)
    public func schritt(ruht: Bool, wandler: Bool, ausWegenStrom: Bool) -> GlaettungsStrom.Schritt {
        GlaettungsStrom.schritt(grund: grund, ruht: ruht, wandler: wandler, ausWegenStrom: ausWegenStrom)
    }

    /// Zum Pruefen: `GLAETTUNG_THERMIK` (nominal, fair, serious, critical) statt des Geraets
    public static func thermikJetzt() -> String {
        if let t = ProcessInfo.processInfo.environment["GLAETTUNG_THERMIK"], !t.isEmpty { return t }
        return GlaettungsLast.Messer.thermik()
    }
}

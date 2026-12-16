@testable import CineviaEngine
import Testing

/// Latenzgrenze des Wandlers (Befund 36bca63: in 7,5 Minuten von 140 auf 800 ms zurueckgefallen, der Renderer verwarf
/// 28 Bilder/s). Simuliert: ein Paar je 41,7 ms Quelle (23,976), der Prozessor braucht 43 ms, also etwas zu langsam.
@Suite("Latenzgrenze der Glaettung")
struct LatenzgrenzeTests {
    /// Vorsprung der ersten Zwischenzeit zum Takt nach `paare` Paaren; Rueckgabe Vorsprung-Minimum und Anteil uebersprungen
    static func lauf(prozessorMs: Double, grenzeAn: Bool, paare: Int = 24 * 600) -> (minimum: Double, ende: Double, anteil: Double) {
        let quelleMs = 1001.0 / 24, bildMs = 1001.0 / 60
        var a = BildratenWandler.Aufholen()
        var vorsprung = 140.0   // wie zu Beginn am MacBook Pro
        var minimum = vorsprung, uebersprungen = 0
        for _ in 0..<paare {
            let u = grenzeAn && a.ueberspringen(vorsprungMs: vorsprung, prozessorMs: prozessorMs, bildMs: bildMs)
            if u { uebersprungen += 1 }
            // ein Paar kostet die Prozessorzeit (uebersprungen: fast nichts), der Takt laeuft eine Quellbilddauer weiter;
            // der Vorsprung kann nicht ueber die Warteschlangen hinaus wachsen (16 Ausgabebilder)
            vorsprung = min(16 * bildMs, vorsprung + quelleMs - (u ? 1 : prozessorMs))
            minimum = min(minimum, vorsprung)
        }
        return (minimum, vorsprung, Double(uebersprungen) / Double(paare))
    }

    @Test func ohneGrenzeFaelltDerWandlerZurueck() {
        let r = Self.lauf(prozessorMs: 43, grenzeAn: false)
        #expect(r.ende < -1000, "10 Minuten ohne Grenze: \(r.ende) ms")
    }

    @Test func mitGrenzeBleibtDerVorsprungUndWenigWirdUebersprungen() {
        let r = Self.lauf(prozessorMs: 43, grenzeAn: true)
        // der Vorsprung faellt nie unter die Prozessorzeit: jedes Zwischenbild kommt vor seinem Takt
        #expect(r.minimum > 40, "kleinster Vorsprung \(r.minimum) ms")
        #expect(r.anteil < 0.05, "uebersprungen \(r.anteil * 100) %")
    }

    @Test func schnellGenugUeberspringtNichts() {
        let r = Self.lauf(prozessorMs: 30, grenzeAn: true)
        #expect(r.anteil == 0)
    }

    @Test func vielZuLangsamUeberspringtJedesZweite() {
        // 80 ms je Paar (fast doppelt zu langsam): rund die Haelfte der Paare ohne Zwischenbilder, aber kein Rueckstand
        let r = Self.lauf(prozessorMs: 80, grenzeAn: true)
        #expect(r.minimum > 0 && r.anteil > 0.3 && r.anteil < 0.7, "\(r)")
    }
}

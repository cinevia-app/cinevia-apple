import Foundation
import Testing
@testable import CineviaEngine

/// Energie messen und schonen (Auftrag Engine 26, Punkt 4): Verbrauch je Minute aus dem Akkuverlauf, Thermik ueber die
/// Zeit, und die Regel "Reichweite statt Schwelle"
@Suite("Strom: Verlauf, Verbrauch, Reichweite")
struct StromVerlaufTests {
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// `minuten` Wiedergabe ab `ab` (Minuten), eine Probe alle 30 s; der Akku faellt alle `stufeMin` Minuten um 1 %
    static func fuelle(_ v: inout StromVerlauf, ab: Double, minuten: Double, akku: Double, stufeMin: Double?, netz: Bool = false,
                       glatt: Bool, thermik: (Double) -> String = { _ in "nominal" }) -> Double {
        var a = akku
        var naechste = stufeMin
        var t = 0.0
        while t <= minuten {
            if let s = stufeMin, let n = naechste, t >= n { a -= 0.01; naechste = n + s }
            v.merke(StromProbe(zeit: t0.addingTimeInterval((ab + t) * 60), akku: (a * 100).rounded() / 100, amNetz: netz,
                               thermik: thermik(t), glatt: glatt))
            t += 0.5
        }
        return a
    }

    @Test("Verbrauch je Abschnitt: von der ersten bis zur letzten Akkustufe, mit und ohne Glaettung getrennt")
    func verbrauch() {
        var v = StromVerlauf()
        // 20 min mit Glaettung, 1 % je 4 min (0,25 %/min); danach 30 min ohne, 1 % je 6 min (0,167 %/min)
        let a = Self.fuelle(&v, ab: 0, minuten: 20, akku: 0.80, stufeMin: 4, glatt: true)
        _ = Self.fuelle(&v, ab: 20.5, minuten: 30, akku: a, stufeMin: 6, glatt: false)
        let ab = v.abschnitte
        #expect(ab.count == 2)
        #expect(ab[0].glatt && !ab[1].glatt)
        #expect(abs((ab[0].prozentJeMinute ?? 0) - 0.25) < 0.005, "\(String(describing: ab[0].prozentJeMinute))")
        #expect(abs((ab[1].prozentJeMinute ?? 0) - 1.0 / 6) < 0.005, "\(String(describing: ab[1].prozentJeMinute))")
        // gemessen wird zwischen den Stufen: 4 … 20 min bzw. 6 … 30 min
        #expect(abs(ab[0].messMinuten - 16) < 0.01 && abs(ab[1].messMinuten - 24) < 0.01)
        #expect(abs((v.verbrauch(glatt: true)?.prozentJeMinute ?? 0) - 0.25) < 0.005)
        #expect(abs((v.verbrauch(glatt: false)?.minuten ?? 0) - 24) < 0.01)
    }

    @Test("Am Netz, zu kurz oder nur eine Stufe: keine Zahl; eine Luecke trennt Abschnitte")
    func keineZahl() {
        var v = StromVerlauf()
        // am Netz: der Akku steigt, kein Verbrauch
        _ = Self.fuelle(&v, ab: 0, minuten: 20, akku: 0.50, stufeMin: nil, netz: true, glatt: true)
        // ohne Netz, aber nur 4 min zwischen zwei Stufen (unter 5 min)
        _ = Self.fuelle(&v, ab: 21, minuten: 7, akku: 0.50, stufeMin: 2.5, glatt: true)
        // Pause von 10 min, dann eine einzige Stufe
        _ = Self.fuelle(&v, ab: 40, minuten: 9, akku: 0.47, stufeMin: 5, glatt: true)
        let ab = v.abschnitte
        #expect(ab.count == 3)
        #expect(ab.allSatisfy { $0.prozentJeMinute == nil })
        #expect(ab[0].amNetz == true)
        #expect(v.verbrauch(glatt: true) == nil)
    }

    @Test("Proben: hoechstens alle 30 s, ein Wechsel sofort; Thermik ueber die Zeit")
    func probenUndThermik() {
        var v = StromVerlauf()
        func p(_ s: Double, _ thermik: String = "nominal", glatt: Bool = true, akku: Double = 0.7) -> StromProbe {
            StromProbe(zeit: Self.t0.addingTimeInterval(s), akku: akku, amNetz: false, thermik: thermik, glatt: glatt)
        }
        v.merke(p(0)); v.merke(p(5)); v.merke(p(10))
        #expect(v.proben.count == 1)
        v.merke(p(30))
        #expect(v.proben.count == 2)
        v.merke(p(35, "fair"))                 // Thermik wechselt: sofort
        v.merke(p(40, "fair", glatt: false))   // Glaettung ruht: sofort
        v.merke(p(45, "fair", glatt: false, akku: 0.69))   // Akkustufe: sofort
        #expect(v.proben.count == 5)
        var w = StromVerlauf()
        _ = Self.fuelle(&w, ab: 0, minuten: 30, akku: 0.9, stufeMin: 5, glatt: true) { $0 < 12 ? "nominal" : $0 < 25 ? "fair" : "serious" }
        #expect(w.thermikWechsel.map(\.thermik) == ["nominal", "fair", "serious"])
        let m = w.thermikMinuten(glatt: true)
        #expect(abs((m["nominal"] ?? 0) - 12) < 0.6 && abs((m["fair"] ?? 0) - 13) < 0.6 && abs((m["serious"] ?? 0) - 5) < 0.6, "\(m)")
        #expect(w.thermikMinuten(glatt: false).isEmpty)
    }

    @Test("Gelernter Verbrauch: Mittel nach Minuten, gilt erst mit 15 min je Lage und wenn Glaettung mehr kostet")
    func gelernt() {
        let jetzt = Self.t0
        var v = StromVerbrauch()
        #expect(!v.gilt)
        v = v.mit(messung: (0.30, 10), glatt: true, jetzt: jetzt)
        v = v.mit(messung: (0.18, 20), glatt: false, jetzt: jetzt)
        #expect(!v.gilt, "mit Glaettung erst 10 min")
        v = v.mit(messung: (0.36, 10), glatt: true, jetzt: jetzt)
        #expect(abs((v.mit?.prozentJeMinute ?? 0) - 0.33) < 0.001 && v.mit?.minuten == 20)
        #expect(v.gilt)
        #expect(abs((v.mehr ?? 0) - 0.15) < 0.001)
        // keine oder unsinnige Messung aendert nichts
        #expect(v.mit(messung: nil, glatt: true, jetzt: jetzt) == v)
        #expect(v.mit(messung: (0, 30), glatt: true, jetzt: jetzt) == v)
        // Altes zaehlt hoechstens 120 min: eine neue Stunde bewegt die Zahl noch
        var alt = StromVerbrauch(mit: .init(prozentJeMinute: 0.30, minuten: 600, vom: jetzt))
        alt = alt.mit(messung: (0.48, 60), glatt: true, jetzt: jetzt)
        #expect(abs((alt.mit?.prozentJeMinute ?? 0) - 0.36) < 0.001)
        // Glaettung kostet nicht mehr (etwa: mit Glaettung nachts dunkel, ohne am Tag hell gemessen): keine Regel
        let gleich = StromVerbrauch(mit: .init(prozentJeMinute: 0.2, minuten: 60, vom: jetzt), ohne: .init(prozentJeMinute: 0.25, minuten: 60, vom: jetzt))
        #expect(!gleich.gilt)
    }

    @Test("Reichweite statt Schwelle: ruhen, wenn der Akku mit Glaettung nicht bis zum Ende reicht")
    func reichweite() {
        let jetzt = Self.t0
        let v = StromVerbrauch(mit: .init(prozentJeMinute: 0.4, minuten: 60, vom: jetzt), ohne: .init(prozentJeMinute: 0.2, minuten: 60, vom: jetzt))
        // 50 %: bis 20 % mit Glaettung 75 min, danach bis 5 % ohne 75 min
        #expect(StromReichweite.minutenMitGlaettung(akku: 0.5, verbrauch: v) == 150)
        #expect(StromReichweite.minutenOhneGlaettung(akku: 0.5, verbrauch: v) == 225)
        func g(_ akku: Double?, rest: Double, netz: Bool? = false, ruht: Bool = false, _ w: StromVerbrauch? = v) -> String? {
            StromReichweite.grund(akku: akku, amNetz: netz, verbrauch: w, restMinuten: rest, ruht: ruht)
        }
        // 120 min Rest (mit Aufschlag 132): reicht
        #expect(g(0.5, rest: 120) == nil)
        // 140 min Rest (154): reicht nicht
        #expect(g(0.5, rest: 140)?.contains("reicht mit Glaettung nicht bis zum Ende") == true)
        // an der Grenze: 135 min (148,5) reicht; ruht sie schon, braucht es 3 min Luft
        #expect(g(0.5, rest: 135) == nil)
        #expect(g(0.5, rest: 135, ruht: true) != nil)
        #expect(g(0.5, rest: 130, ruht: true) == nil)
        // voller Akku und ein gewoehnlicher Film: nie
        #expect(g(1.0, rest: 180) == nil)
        // am Netz, ohne Akkustand, ohne Messung, fast am Ende: keine Regel
        #expect(g(0.5, rest: 140, netz: true) == nil)
        #expect(g(0.5, rest: 140, netz: nil) == nil)
        #expect(g(nil, rest: 140) == nil)
        #expect(g(0.5, rest: 140, nil) == nil)
        #expect(g(0.5, rest: 140, StromVerbrauch(mit: v.mit)) == nil)
        #expect(g(0.21, rest: 0.5) == nil)
        // Im Lauf: ruht sie, faellt der Akku langsamer als die Restdauer; spaeter laeuft sie wieder an und bleibt an
        var akku = 0.5, rest = 140.0, ruht = false, wechsel = 0
        while rest > 1, akku > 0.2 {
            let jetztRuht = g(akku, rest: rest, ruht: ruht) != nil
            if jetztRuht != ruht { wechsel += 1; ruht = jetztRuht }
            akku -= (ruht ? 0.2 : 0.4) / 100
            rest -= 1
        }
        #expect(wechsel == 2, "einmal ruhen, einmal wieder an: \(wechsel)")
        #expect(!ruht && rest < 100)
    }
}

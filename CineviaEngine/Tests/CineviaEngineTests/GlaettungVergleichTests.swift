import CoreMedia
import Foundation
import Testing
@testable import CineviaEngine

/// A/B-Vergleich der Sichtpruefung (Auftrag Engine 27, Punkt 3): Zwischenbilder aus und wieder an, ohne Neustart, ohne
/// die Anzeigerate zu aendern, unabhaengig von der Ruhe. Mit der Prozessor-Attrappe aus `HaengerTests` (VM ohne Prozessor).
@Suite("Glaettung A/B-Vergleich", .serialized)
struct GlaettungVergleichTests {
    struct Lauf {
        var aufrufeVorher = 0, aufrufeAus = 0, aufrufeDanach = 0, zwischenVorher = 0, ausgabe = 0
        var umschaltenMs = 0.0, zurueckMs = 0.0, rateGleich = false, vergleichNichtRuhe = false, monoton = false
        var s1 = BildratenWandler.Statistik(), s2 = BildratenWandler.Statistik()
        /// Vor jedem Umschalten wartet der Test, bis kein Paar mehr offen ist (`warteRuhig`). Frueher 2 s, ohne
        /// Pruefung, und die dabei abgeholten Bilder gingen verloren; jetzt 20 s, gesammelt, und das Ergebnis zaehlt
        var warteFertig = [false, false]
    }

    /// Wartet (hoechstens 20 s), bis kein Paar mehr offen ist, zweimal hintereinander im Abstand von 10 ms (das
    /// Vorwaermen kann nach dem ersten Blick noch ein Paar anstossen), und sammelt die Ausgabe dabei ein.
    /// `NebenlaeufigkeitTests.warte` verwirft, was es abholt: wie viele Bilder in dieses Fenster fielen, hing an der Uhr,
    /// und die Summe schwankte (267 in 1w (5), 273 und 283 hier)
    static func warteRuhig(_ w: BildratenWandler, _ ausgabe: inout [CMSampleBuffer]) async throws -> Bool {
        let bis = Zeitmessung.uhr() + 20
        var ruhig = 0
        while ruhig < 2, Zeitmessung.uhr() < bis {
            while let o = w.dequeue() { ausgabe.append(o) }
            let s = w.statistik
            ruhig = s.inArbeit == 0 && s.wartendPaare == 0 ? ruhig + 1 : 0
            try await Task.sleep(for: .milliseconds(10))
        }
        while let o = w.dequeue() { ausgabe.append(o) }
        return ruhig >= 2
    }

    /// `ersterAufrufS`: das Vorwaermen (erster Aufruf) dauert so lange, wie auf dem ausgelasteten Runner
    /// `pauseImVergleichS`: so lange steht der Test im Vergleich, bevor er wieder einschaltet (Runner ohne Kern)
    static func lauf(ersterAufrufS: Double = 0, pauseImVergleichS: Double = 0) async throws -> Lauf {
        let bilder = try HaengerTests.h264(anzahl: 144)
        let attrappe = HaengerTests.Attrappe(haengeBeim: ersterAufrufS > 0 ? 1 : nil, haengtS: ersterAufrufS)
        let w = try HaengerTests.wandler(bilder, attrappe)
        let rateVorher = w.zielrate
        var l = Lauf()
        var ausgabe: [CMSampleBuffer] = []
        // Erstes Drittel mit Zwischenbildern
        try await HaengerTests.fahre(w, bilder.prefix(48), ausgabe: &ausgabe)
        l.warteFertig[0] = try await Self.warteRuhig(w, &ausgabe)
        l.aufrufeVorher = attrappe.anzahl
        l.zwischenVorher = w.statistik.zwischenbilder
        // Zweites Drittel: Vergleich aus
        l.umschaltenMs = HaengerTests.ms { w.vergleichAus = true }
        l.vergleichNichtRuhe = w.vergleichAus && !w.ruhe
        l.rateGleich = w.zielrate == rateVorher
        try await HaengerTests.fahre(w, bilder[48..<96], ausgabe: &ausgabe)
        l.warteFertig[1] = try await Self.warteRuhig(w, &ausgabe)
        l.aufrufeAus = attrappe.anzahl - l.aufrufeVorher
        l.s1 = w.statistik
        if pauseImVergleichS > 0 { try await Task.sleep(for: .seconds(pauseImVergleichS)) }
        // Drittes Drittel: wieder an, derselbe Wandler
        l.zurueckMs = HaengerTests.ms { w.vergleichAus = false }
        try await HaengerTests.fahre(w, bilder[96...], ausgabe: &ausgabe)
        try await HaengerTests.abschliessen(w, ausgabe: &ausgabe)
        l.s2 = w.statistik
        l.aufrufeDanach = attrappe.anzahl - l.aufrufeVorher - l.aufrufeAus
        l.ausgabe = ausgabe.count
        l.monoton = HaengerTests.monoton(ausgabe)
        return l
    }

    @Test func ausUndWiederAnOhneNeustart() async throws {
        try await Self.pruefen(ersterAufrufS: 0)
    }

    /// Wie auf dem ausgelasteten Runner: das Vorwaermen kommt erst nach 150 ms zurueck, der Anlauf reicht mehr
    /// Quellbilder durch (Befund 1w (5): 267 statt >= 270 Bilder)
    @Test func langsamesVorwaermen() async throws {
        let q = try await Self.pruefen(ersterAufrufS: 0.15)
        #expect(q >= 3, "Anlauf mit \(q) Quellbildern")
    }

    /// Steht der Vergleich laenger als `kaltNachS` (1 s) ohne Prozessor-Aufruf (auf dem ausgelasteten Runner koennen
    /// dafuer 48 Bilder reichen), ist der Prozessor danach kalt, und der Wandler laeuft mit einem Anlauf wieder an. Das
    /// kostet keine Bilder: der Kaltanlauf erklaert Befund 1w (5) (267) nicht; siehe `warteRuhig`
    @Test func kaltanlaufNachLangemVergleich() async throws {
        let l = try await Self.lauf(pauseImVergleichS: BildratenWandler.kaltNachS + 0.2)
        let s2 = l.s2
        print("VERGLEICH mit Pause: \(l.ausgabe) Bilder, Zwischenbilder \(l.s1.zwischenbilder) -> \(s2.zwischenbilder), Anlauf \(s2.anlauf.modus) "
              + "\(s2.anlauf.quellbilder) Quellbilder, Luecke \(s2.anlauf.nachLueckeS ?? -1) s, " + RasterSechzigTests.uhrText(s2))
        #expect(s2.kaltAnlaeufe == 1, "ein Kaltanlauf nach der Pause")
        #expect(s2.anlauf.modus == "nach_luecke" && (s2.anlauf.nachLueckeS ?? 0) >= BildratenWandler.kaltNachS)
        #expect(s2.zwischenbilder > l.s1.zwischenbilder + 40, "danach wieder Zwischenbilder")
        #expect(l.monoton && s2.vergleichUmschaltungen == 2)
        #expect(l.ausgabe >= 270, "ausgegeben \(l.ausgabe)")
    }

    @discardableResult
    static func pruefen(ersterAufrufS: Double) async throws -> Int {
        Zeitmessung.beobachten()
        // Wie `RasterSechzigTests`: wiederholt (bis zu dreimal) nur, wenn die Uhr des Wandlers eingegriffen hat
        // (Kaltanlauf oder Notlauf geben Quellbilder statt Zwischenbildern aus)
        var l = try await Self.lauf(ersterAufrufS: ersterAufrufS)
        var versuch = 1
        while RasterSechzigTests.uhrGriffEin(l.s2), versuch < 3 {
            print("VERGLEICH Lauf \(versuch): Uhr griff ein (\(RasterSechzigTests.uhrText(l.s2))), \(l.ausgabe) Bilder, naechster Lauf")
            l = try await Self.lauf(ersterAufrufS: ersterAufrufS)
            versuch += 1
        }
        let s1 = l.s1, s2 = l.s2
        print(String(format: "VERGLEICH: Aufrufe vorher %d, im Vergleich %d, danach %d; Vergleichsbilder %d, Ruhebilder %d, Zwischenbilder %d -> %d -> %d, Umschaltungen %d, %d Bilder, umschalten %.2f/%.2f ms, Anlauf %d Quellbilder, Lauf %d",
                     l.aufrufeVorher, l.aufrufeAus, l.aufrufeDanach, s1.vergleichBilder, s1.ruheBilder,
                     l.zwischenVorher, s1.zwischenbilder, s2.zwischenbilder, s2.vergleichUmschaltungen, l.ausgabe, l.umschaltenMs, l.zurueckMs, s1.anlauf.quellbilder, versuch)
              + ", " + RasterSechzigTests.uhrText(s2))
        // Was nicht von der Uhr abhaengt, gilt immer
        #expect(l.warteFertig == [true, true], "vor dem Umschalten alle Paare fertig: \(l.warteFertig)")
        #expect(l.vergleichNichtRuhe, "Vergleich ist nicht die Ruhe")
        #expect(l.rateGleich, "die Anzeigerate bleibt")
        #expect(l.aufrufeAus <= 1, "im Vergleich kein Prozessor-Aufruf (hoechstens der eine, der schon lief)")
        #expect(s1.vergleichBilder >= 40, "die Quellbilder laufen weiter")
        #expect(s1.ruheBilder == 0, "zaehlt nicht als Ruhe (die Automatik wertet deren Anteil)")
        #expect(s2.vergleichUmschaltungen == 2 && !s2.vergleichAus)
        #expect(l.monoton, "Folge bleibt aufsteigend ueber beide Umschaltungen")
        // Umschalten nimmt nur den Lock: 50 ms. Auf einem ausgelasteten Rechner wartet der Thread auf einen Kern; dann
        // 500 ms (die Aufrufgrenze des Wandlers), haengen waere weit darueber
        let grenzeMs = Zeitmessung.ausgelastet ? 500.0 : 50
        #expect(l.umschaltenMs < grenzeMs && l.zurueckMs < grenzeMs, "\(l.umschaltenMs)/\(l.zurueckMs) ms, Grenze \(grenzeMs), \(Zeitmessung.lastText)")
        if RasterSechzigTests.uhrGriffEin(s2) {
            #expect(Zeitmessung.ausgelastet, "die Uhr griff in drei Laeufen ein, ohne dass der Rechner ausgelastet ist: \(RasterSechzigTests.uhrText(s2))")
            print("VERGLEICH als Messung gefuehrt: in drei Laeufen griff die Uhr ein (\(Zeitmessung.lastText))")
            return s1.anlauf.quellbilder
        }
        #expect(l.aufrufeVorher > 20, "vorher mit Zwischenbildern")
        #expect(s2.zwischenbilder > s1.zwischenbilder + 40, "danach wieder Zwischenbilder, ohne neuen Wandler")
        // 144 Quellbilder: 48 im Vergleich zu ihrer Zeit, 96 auf 59,94 (je 2,5) -> rund 48 + 240
        #expect(l.ausgabe >= 270, "ausgegeben \(l.ausgabe)")
        return s1.anlauf.quellbilder
    }

    /// Schonung oder Rueckfall nehmen die Ruhe zurueck; der Vergleich bleibt aus, bis jemand ihn umschaltet
    @Test func ruheEndeHebtDenVergleichNichtAuf() async throws {
        let bilder = try HaengerTests.h264(anzahl: 72)
        let attrappe = HaengerTests.Attrappe(haengeBeim: nil)
        let w = try HaengerTests.wandler(bilder, attrappe)
        var ausgabe: [CMSampleBuffer] = []
        w.vergleichAus = true
        w.ruhe = true
        try await HaengerTests.fahre(w, bilder.prefix(24), ausgabe: &ausgabe)
        w.ruhe = false
        let vorher = attrappe.anzahl
        try await HaengerTests.fahre(w, bilder[24...], ausgabe: &ausgabe)
        try await HaengerTests.abschliessen(w, ausgabe: &ausgabe)
        let s = w.statistik
        print("VERGLEICH nach Ruhe: Aufrufe \(attrappe.anzahl - vorher), Ruhebilder \(s.ruheBilder), Vergleichsbilder \(s.vergleichBilder)")
        #expect(attrappe.anzahl - vorher == 0, "Vergleich aus bleibt aus, auch wenn die Ruhe endet")
        #expect(s.ruheBilder > 0 && s.vergleichBilder > 0)
        #expect(HaengerTests.monoton(ausgabe))
    }
}

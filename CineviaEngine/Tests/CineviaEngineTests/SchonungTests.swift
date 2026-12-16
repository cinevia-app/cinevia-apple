import CoreMedia
import Foundation
import Testing
@testable import CineviaEngine

/// Auftrag Engine 24, Punkt 2: Ruhe ohne Rueckfall, wenn niemand das Bild sieht (Fenster verdeckt, Bildschirm aus,
/// Hintergrund), das Geraet zu heiss ist (Thermik serious/critical) oder Strom fehlt; Wiederanlauf ohne Neustart.
@Suite("Schonung: verdeckt, Thermik, Strom", .serialized)
struct SchonungTests {
    typealias S = GlaettungsSchonung

    @Test func gruendeInFesterReihenfolge() {
        #expect(S().gruende.isEmpty)
        #expect(S().grund == nil)
        #expect(S(thermik: "fair").grund == nil, "fair: das System drosselt noch nicht")
        #expect(S(thermik: "serious").gruende == ["Thermik serious"])
        #expect(S(thermik: "critical").gruende == ["Thermik critical"])
        #expect(S(anzeige: "Fenster verdeckt", thermik: "serious", strom: "Stromsparmodus").grund
                == "Fenster verdeckt, Thermik serious, Stromsparmodus")
    }

    /// Ablauf wie in der Engine: jede Sekunde (und bei jeder Meldung der Anzeige) ein Schritt
    @Test func verdecktRuhtSichtbarLaeuftAn() {
        var ruht = false
        func schritt(_ s: S) -> GlaettungsStrom.Schritt {
            let r = s.schritt(ruht: ruht, wandler: true, ausWegenStrom: false)
            if r == .ruhen { ruht = true }
            if r == .wiederanlauf { ruht = false }
            return r
        }
        #expect(schritt(S()) == .keiner)
        #expect(schritt(S(anzeige: "Fenster verdeckt")) == .ruhen)
        #expect(schritt(S(anzeige: "Fenster verdeckt")) == .keiner, "kein zweites Ruhen")
        // Grund wechselt (verdeckt -> heiss), Ruhe bleibt ohne Wiederanlauf dazwischen
        #expect(schritt(S(anzeige: "Fenster verdeckt", thermik: "serious")) == .keiner)
        #expect(schritt(S(thermik: "serious")) == .keiner)
        #expect(schritt(S(thermik: "critical")) == .keiner)
        #expect(schritt(S(thermik: "fair")) == .wiederanlauf, "fair: Wiederanlauf")
        #expect(ruht == false)
        #expect(schritt(S(anzeige: "App im Hintergrund")) == .ruhen)
        #expect(schritt(S()) == .wiederanlauf)
        #expect(schritt(S(thermik: "nominal")) == .keiner)
    }

    @Test func ohneWandlerNurNeuWaehlenWennKeinGrundMehr() {
        // Wahl war "aus" wegen Strom; Strom wieder gut, aber verdeckt: noch nicht neu waehlen (der neue Wandler ruhte sofort)
        #expect(S(anzeige: "Fenster verdeckt").schritt(ruht: false, wandler: false, ausWegenStrom: true) == .keiner)
        #expect(S().schritt(ruht: false, wandler: false, ausWegenStrom: true) == .neuWaehlen)
        #expect(S().schritt(ruht: false, wandler: false, ausWegenStrom: false) == .keiner)
        #expect(S(thermik: "serious").schritt(ruht: false, wandler: false, ausWegenStrom: false) == .keiner)
    }

    @Test func textNenntWozu() {
        #expect(PlaybackEngine.schonungText(S(strom: "Stromsparmodus"), "Stromsparmodus") == "Stromsparmodus: Glaettung ruht (Akku schonen)")
        #expect(PlaybackEngine.schonungText(S(thermik: "serious"), "Thermik serious") == "Thermik serious: Glaettung ruht (Geraet kuehlen)")
        #expect(PlaybackEngine.schonungText(S(anzeige: "Fenster verdeckt"), "Fenster verdeckt")
                == "Fenster verdeckt: Glaettung ruht (nicht sichtbar)")
    }

    @Test func thermikAusUmgebungOderGeraet() {
        let t = S.thermikJetzt()
        #expect(["nominal", "fair", "serious", "critical", "?"].contains(t), "\(t)")
    }

    /// Mit der Prozessor-Attrappe: in der Ruhe kein Aufruf, Quellbilder laufen weiter; danach derselbe Wandler ohne Reset
    /// wieder mit Zwischenbildern
    @Test func ruheOhneAufrufUndWiederanlaufOhneNeustart() async throws {
        let bilder = try HaengerTests.h264(anzahl: 120)
        let attrappe = HaengerTests.Attrappe(haengeBeim: nil)
        let w = try HaengerTests.wandler(bilder, attrappe)
        var ausgabe: [CMSampleBuffer] = []
        // Bis der Prozessor 10 Aufrufe hatte, in Sechsergruppen (hoechstens 48 Bilder). Frueher fest 24 Bilder: unter Last
        // (pruefung-52, nachweis3-engine-3, Last 37) reichte der Anlauf laenger Quellbilder durch, bis das Vorwaermen
        // zurueck war, und es blieben weniger als 10 Aufrufe
        var gefahren = 0
        while gefahren < 48 {
            try await HaengerTests.fahre(w, bilder[gefahren..<gefahren + 6], ausgabe: &ausgabe)
            gefahren += 6
            if gefahren >= 24 {
                _ = try await NebenlaeufigkeitTests.warte(w, 1) { attrappe.anzahl >= 10 }
                if attrappe.anzahl >= 10 { break }
            }
        }
        // Laufende Aufrufe auslaufen lassen, dann Ruhe (wie die Engine beim Verdecken)
        try await Task.sleep(for: .milliseconds(200))
        while let o = w.dequeue() { ausgabe.append(o) }
        let vorher = attrappe.anzahl
        w.ruhe = true
        try await HaengerTests.fahre(w, bilder[gefahren..<gefahren + 36], ausgabe: &ausgabe)
        try await Task.sleep(for: .milliseconds(200))
        while let o = w.dequeue() { ausgabe.append(o) }
        let inDerRuhe = attrappe.anzahl - vorher
        let ruheBilder = w.statistik.ruheBilder
        // Sichtbar: Wiederanlauf ohne Reset und ohne neuen Wandler
        w.ruhe = false
        try await HaengerTests.fahre(w, bilder[(gefahren + 36)...], ausgabe: &ausgabe)
        try await HaengerTests.abschliessen(w, ausgabe: &ausgabe)
        let danach = attrappe.anzahl - vorher - inDerRuhe
        print("SCHONUNG: vorher \(vorher) Aufrufe, in der Ruhe \(inDerRuhe) (\(ruheBilder) Quellbilder), danach \(danach), "
              + "ausgegeben \(ausgabe.count)")
        #expect(vorher >= 10, "vor der Ruhe rechnete der Prozessor")
        #expect(inDerRuhe <= 2, "in der Ruhe kein Prozessor-Aufruf (hoechstens ein schon geplanter)")
        #expect(ruheBilder >= 30, "Quellbilder zu ihrer Zeit")
        #expect(danach >= 20, "nach dem Wiederanlauf rechnet derselbe Wandler wieder")
        #expect(HaengerTests.monoton(ausgabe))
    }
}

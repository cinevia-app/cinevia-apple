@testable import CineviaEngine
import Foundation
import Testing

/// Befund testmac 11.11.2026: `ms_laufend` 103,3 ms aus einer kranken Nacht (Fenster verdeckt, Ton kaputt) hielt die
/// Automatik dauerhaft auf aus, die Probe sagt 30,9 ms. Kranke Laeufe zaehlen nicht, die Messung altert, und ein
/// Messlauf heilt die Automatik.
@Suite("Laufende Messung der Glaettung: krank, Alter, Messlauf")
struct GlaettungsMesslaufTests {
    typealias E = GlaettungsProbeErgebnis.Eintrag
    static let t0 = Date(timeIntervalSince1970: 1_794_000_000)
    static let boot = Date(timeIntervalSince1970: 1_793_990_000)
    static let film = GlaettungsQuelle(breite: 1920, hoehe: 1080, fps: 23.976)

    /// testmac: nur hoheQualitaet 1080p geprobt (30,9 ms), laufende Messung 103,3 ms
    static func testmac(laufend: Double? = 103.3, datum: Date? = nil, boot: Date? = nil) -> GlaettungsProbeErgebnis {
        var e = E(modus: "hoheQualitaet", klasse: "1080p", lauffaehig: true, echtzeit24: true, msMittel: 30.9, msMax: 40,
                  aufrufe: 30, pixelformat: "RGhA", zehnBit: true)
        e.msLaufend = laufend
        e.msLaufendDatum = datum
        e.msLaufendBoot = boot
        return GlaettungsProbeErgebnis(geraet: "Mac16,1", system: "27.1", eintraege: [e])
    }

    static func automatik(_ p: GlaettungsProbeErgebnis, jetzt: Date) -> GlaettungsAutomatik {
        var a = GlaettungsAutomatik(plattform: .macOS, probe: p)
        a.jetzt = jetzt
        return a
    }

    @Test func gesunderLauf() {
        var m = GlaettungsMesslauf()
        for _ in 0 ..< 100 { m.sekunde(lastUrsache: nil) }
        m.sekunde(lastUrsache: "Fremdlast: System zu 95 % ausgelastet")
        #expect(m.krank(ueberfaellig: 0, notlaufPaare: 0, ruheBilder: 100, ausgegeben: 1000) == nil)
    }

    @Test func krankeLaeufe() {
        var m = GlaettungsMesslauf()
        m.merken("Anzeige: Fenster verdeckt")
        m.merken("Anzeige: Fenster verdeckt")
        #expect(m.krank(ueberfaellig: 0, notlaufPaare: 0, ruheBilder: 0, ausgegeben: 1000) == "Anzeige: Fenster verdeckt")
        m = GlaettungsMesslauf()
        m.merken("Ton-Problem: antwortet_nicht")
        #expect(m.krank(ueberfaellig: 0, notlaufPaare: 0, ruheBilder: 0, ausgegeben: 1000)?.hasPrefix("Ton-Problem") == true)
        m = GlaettungsMesslauf()
        #expect(m.krank(ueberfaellig: 1, notlaufPaare: 12, ruheBilder: 0, ausgegeben: 1000)?.hasPrefix("Notlauf") == true)
        #expect(m.krank(ueberfaellig: 0, notlaufPaare: 0, ruheBilder: 300, ausgegeben: 1000) == "Ruhe-Anteil 30 %")
        for i in 0 ..< 100 { m.sekunde(lastUrsache: i < 20 ? "Fremdlast: System zu 100 % ausgelastet, davon andere Programme 96 %" : nil) }
        #expect(m.krank(ueberfaellig: 0, notlaufPaare: 0, ruheBilder: 0, ausgegeben: 1000)?.hasPrefix("Last in 20 von 100 s") == true)
    }

    /// Ohne Datum (vor der Regel gemerkt, wie auf testmac) verworfen; frisch und gleicher Start bleibt
    @Test func altern() {
        var p = Self.testmac()
        #expect(p.laufendeAltern(jetzt: Self.t0, boot: Self.boot) == ["hoheQualitaet 1080p 103.3 ms: ohne Datum"])
        #expect(p.eintraege[0].msLaufend == nil && p.eintraege[0].msLaufendVerworfen == "103.3 ms: ohne Datum")
        #expect(Self.automatik(p, jetzt: Self.t0).wahl(Self.film).modus == .hoheQualitaet)

        p = Self.testmac(laufend: 33, datum: Self.t0, boot: Self.boot)
        #expect(p.laufendeAltern(jetzt: Self.t0 + 3600, boot: Self.boot + 20).isEmpty)
        #expect(p.eintraege[0].msLaufend == 33)
        // Neustart des Geraets
        #expect(p.laufendeAltern(jetzt: Self.t0 + 3600, boot: Self.t0 + 1800).first?.hasSuffix("Geraet neu gestartet") == true)
        // Aelter als 7 Tage
        p = Self.testmac(laufend: 33, datum: Self.t0, boot: Self.boot)
        #expect(p.laufendeAltern(jetzt: Self.t0 + 8 * 86400, boot: Self.boot).first?.hasSuffix("aelter als 7 Tage") == true)
    }

    /// Sperrt nur die laufende Messung den Modus, versucht die Automatik nach 12 Stunden einen Messlauf mit der Probe
    @Test func messlaufHeilt() {
        let p = Self.testmac(laufend: 103.3, datum: Self.t0, boot: Self.boot)
        let frisch = Self.automatik(p, jetzt: Self.t0 + 3600).wahl(Self.film)
        #expect(frisch.modus == .aus && frisch.grund.contains("103.3 ms je Paar, Grenze 37.5 ms"), "\(frisch.grund)")
        let spaeter = Self.automatik(p, jetzt: Self.t0 + 13 * 3600).wahl(Self.film)
        #expect(spaeter.modus == .hoheQualitaet && spaeter.grund.contains("Messlauf: laufende Messung 103.3 ms"), "\(spaeter.grund)")
        #expect(spaeter.grund.hasPrefix("hoheQualitaet 1080p: 30.9 ms je Paar"), "\(spaeter.grund)")
        // Eine Wiedergabe mit dem Modus vor kurzem (auch eine kranke): noch kein neuer Messlauf
        var q = p
        q.eintraege[0].msLaufendGeprueft = Self.t0 + 12 * 3600
        #expect(Self.automatik(q, jetzt: Self.t0 + 13 * 3600).wahl(Self.film).modus == .aus)
        // Probe selbst ueber der Grenze: kein Messlauf
        q = p
        q.eintraege[0].msMittel = 40
        #expect(Self.automatik(q, jetzt: Self.t0 + 13 * 3600).wahl(Self.film).modus == .aus)
    }

    /// Alte gespeicherte Proben (ohne die neuen Felder) lassen sich lesen
    @Test func alteProbeLesbar() throws {
        let alt = #"{"geraet":"Mac16,1","system":"27.1","version":3,"datum":0,"dauerS":20,"vollstaendig":true,"eintraege":[{"modus":"hoheQualitaet","klasse":"1080p","lauffaehig":true,"echtzeit24":true,"msMittel":30.9,"aufrufe":30,"fehler":0,"zehnBit":true,"msLaufend":103.3}]}"#
        let p = try JSONDecoder().decode(GlaettungsProbeErgebnis.self, from: Data(alt.utf8))
        #expect(p.eintraege[0].msLaufend == 103.3 && p.eintraege[0].msLaufendDatum == nil)
    }

    @Test func geraetStart() {
        let b = try? #require(GlaettungsMesslauf.geraetStart)
        #expect(b.map { $0 < Date() && $0 > Date(timeIntervalSince1970: 1_600_000_000) } == true)
    }
}

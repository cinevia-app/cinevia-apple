@testable import CineviaEngine
import Testing

/// Startmessung (Auftrag Engine 20, Punkt 3): Zeiten aus `systemUptime`, hier mit festen Zeitpunkten.
@Suite("Start und Spulen messen")
struct WiedergabestartTests {
    /// Oeffnen an der Weiterschauen-Stelle: ein Aufsetzen, gezeigt = Takt + (PTS - Taktzeit), wenn das Bild vorher da war
    @Test func oeffnenMitStelle() {
        let m = StartMesser()
        m.beginne("oeffnen", ziel: 1234.5, jetzt: 100)
        m.bereit(jetzt: 100.08)
        m.aufsetzen("Start", ziel: 1234.5, jetzt: 100.08)
        m.wandler(0.03, weg: "glaettung niedrigeLatenz")
        m.spulen(0.01)
        m.vorrat(jetzt: 100.2)
        m.taktLaeuft(zeit: 1234.5, jetzt: 100.21)
        var anlauf = BildratenWandler.Anlauf()
        anlauf.modus = "quelle"
        anlauf.resetUptime = 100.1
        anlauf.erstesZwischenbildMs = 300          // bei 100,4 beim Renderer
        anlauf.erstesZwischenbildPTS = 1234.8      // faellig bei 100,21 + 0,3 = 100,51
        m.aktualisieren(erstesSichtbar: (100.15, 1234.52), anlauf: anlauf, jetzt: 100.6)
        let s = m.alle.last!
        #expect(s.aufsetzen.count == 1)
        #expect(s.bereitMs == 80)
        #expect(s.erstesBildMs == 150)
        #expect(s.spielenMs == 210)
        #expect(abs(s.gezeigtMs! - 230) < 0.2)     // Takt 210 ms + 20 ms bis PTS 1234,52
        #expect(abs(s.paarEingereihtMs! - 400) < 0.2)
        #expect(abs(s.paarMs! - 510) < 0.2)
        #expect(s.kurz.contains("Bild 230 ms") && s.kurz.contains("glatt 510 ms"))
    }

    /// Kommt das Bild erst nach seiner Zeit beim Renderer an, gilt der Zeitpunkt des Einreihens
    @Test func spaetesBild() {
        let m = StartMesser()
        m.beginne("spulen", ziel: 60, jetzt: 10)
        m.aufsetzen("Sprung", ziel: 60, jetzt: 10)
        m.wandler(0, weg: "normal")
        m.taktLaeuft(zeit: 60, jetzt: 10.1)
        m.aktualisieren(erstesSichtbar: (10.3, 60.0), anlauf: nil, jetzt: 10.4)
        #expect(abs(m.alle.last!.gezeigtMs! - 300) < 0.2)
    }

    /// Ein Sprung, bevor das erste Bild gezeigt ist, gehoert zum Start (zweites Aufsetzen); danach beginnt ein neuer
    @Test func spulenImStart() {
        let m = StartMesser()
        m.beginne("oeffnen", ziel: 0, jetzt: 0)
        m.aufsetzen("Sprung", ziel: 0, jetzt: 0.05)
        m.vorrat(jetzt: 0.2)
        m.spulenAngefordert(ziel: 300, jetzt: 0.25)
        m.aufsetzen("Sprung", ziel: 300, jetzt: 0.25)
        m.wandler(0, weg: "normal")
        m.taktLaeuft(zeit: 300, jetzt: 0.4)
        m.aktualisieren(erstesSichtbar: (0.35, 300), anlauf: nil, jetzt: 0.45)
        #expect(m.alle.count == 1)
        #expect(m.alle[0].aufsetzen.count == 2)
        #expect(m.alle[0].kurz.contains("2× aufgesetzt"))
        // Bild gezeigt: der Start ist fertig, Spulen beginnt einen neuen
        m.spulenAngefordert(ziel: 500, jetzt: 5)
        #expect(m.alle.count == 2)
        #expect(m.alle.last!.art == "spulen")
    }

    /// Mit Glaettung ist der Start erst fertig, wenn das erste Zwischenbild gezeigt ist (ausser der Prozessor scheitert)
    @Test func glaettungWartetAufZwischenbild() {
        let m = StartMesser()
        m.beginne("oeffnen", ziel: 0, jetzt: 0)
        m.aufsetzen("Sprung", ziel: 0, jetzt: 0)
        m.wandler(0.03, weg: "glaettung hoheQualitaet")
        m.taktLaeuft(zeit: 0, jetzt: 0.3)
        var anlauf = BildratenWandler.Anlauf()
        anlauf.resetUptime = 0
        m.aktualisieren(erstesSichtbar: (0.25, 0), anlauf: anlauf, jetzt: 0.35)
        m.spulenAngefordert(ziel: 10, jetzt: 0.4)
        #expect(m.alle.count == 1, "noch kein Zwischenbild: Spulen gehoert zum Start")
        anlauf.ersterAufrufFehler = "-19740"
        m.aktualisieren(erstesSichtbar: (0.25, 0), anlauf: anlauf, jetzt: 0.35)
        m.spulenAngefordert(ziel: 20, jetzt: 0.5)
        #expect(m.alle.count == 2, "Prozessor scheitert: fertig mit dem ersten Bild")
    }

    @Test func startStelleHinterDemEndeBeginntBeiNull() {
        #expect(PlaybackEngine.startStelle(ab: 2310, dauer: 10.015) == 0)
        #expect(PlaybackEngine.startStelle(ab: 9.5, dauer: 10.015) == 0)
        #expect(PlaybackEngine.startStelle(ab: 5, dauer: 10.015) == 5)
        #expect(PlaybackEngine.startStelle(ab: 120, dauer: 0) == 120)
        #expect(PlaybackEngine.startStelle(ab: nil, dauer: 100) == 0)
        #expect(PlaybackEngine.startStelle(ab: -3, dauer: 100) == 0)
    }
}

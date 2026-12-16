@testable import CineviaEngine
import Testing

/// Anlauf des Wandlers nach dem Reset (Auftrag Engine 21, Punkt 2): Befund 74f4bb5 am Mac, Weiterschauen ab 3000 s mit
/// warmem Decoder: in den 34 ms des Vorwaermens liefen 21 Quellbilder durch (Takt stand im Vorrat), das erste Zwischenbild
/// kam 876 ms Material spaeter (1648 ms nach dem Oeffnen). Jetzt warten die Paare nach den Bildern fuer den Preroll.
@Suite("Anlauf: Quellbilder bis zum ersten Zwischenbild")
struct AnlaufTests {
    @Test func entscheidung() {
        let w = BildratenWandler.anlaufWarten
        // Vorwaermen laeuft nicht (noch nicht gestartet oder fertig): nie warten
        #expect(!w(false, 10, false, nil, 200, true))
        // Preroll braucht 4 Bilder: die ersten 4 gehen immer hinaus
        #expect(!w(true, 0, false, nil, 200, true))
        #expect(!w(true, 3, false, nil, 200, true))
        // Takt steht (Vorrat) oder fehlt: danach warten
        #expect(w(true, 4, false, nil, 200, true))
        // Takt laeuft: warten, solange das Ausgegebene 200 ms vor dem Takt reicht, sonst das naechste Quellbild
        #expect(w(true, 6, true, 250, 200, true))
        #expect(!w(true, 6, true, 150, 200, true))
        #expect(!w(true, 6, true, nil, 200, true))
        // 0 schaltet das Warten ab (Verhalten bis Engine 20)
        #expect(!w(true, 10, false, nil, 0, true))
    }

    /// Nachgestellter Anlauf: Paare kommen im Abstand `zulaufMs` vom Decoder, das Vorwaermen beginnt mit dem ersten Paar
    /// und dauert `vorwaermenMs`, der Takt laeuft ab `taktAbMs` (nil: steht). Zaehlt die Quellbilder bis zum Ende des
    /// Vorwaermens wie `verarbeiten` (Paare warten, ein Nachsehen alle 10 ms).
    private func quellbilder(zulaufMs: Double, vorwaermenMs: Double, taktAbMs: Double?, bildMs: Double = 1001.0 / 24) -> Int {
        var n = 0, eingetroffen = 0
        var t = 0.0
        while t < vorwaermenMs {
            while Double(eingetroffen) * zulaufMs <= t { eingetroffen += 1 }
            let laeuft = taktAbMs.map { t >= $0 } ?? false
            // Ende des letzten ausgegebenen Quellbilds minus Takt (der Takt beginnt beim ersten Bild)
            let vorsprung = laeuft ? Double(n) * bildMs - (t - taktAbMs!) : nil
            if n < eingetroffen, !BildratenWandler.anlaufWarten(vorwaermenLaeuft: true, quellbilder: n, taktLaeuft: laeuft,
                                                                 vorsprungMs: vorsprung, vorlaufMs: 200) {
                n += 1
                continue
            }
            t += n < eingetroffen ? 10 : min(10, Double(eingetroffen) * zulaufMs - t + 0.001)
        }
        return n
    }

    @Test func weiterschauenWarmerDecoder() {
        // 74f4bb5 ab 3000 s: 21 Paare in 34 ms, Takt stand bis zum Vorrat. Jetzt 4, erstes Zwischenbild 167 ms nach dem Start
        let n = quellbilder(zulaufMs: 34.0 / 21, vorwaermenMs: 34, taktAbMs: nil)
        #expect(n == 4)
    }

    @Test func oeffnenKalterDecoder() {
        // 74f4bb5 ab 0 s: der Decoder ist neu, 2-3 Paare in 33 ms (unter dem Preroll); daran aendert sich nichts
        #expect(quellbilder(zulaufMs: 16, vorwaermenMs: 33, taktAbMs: nil) == 3)
    }

    @Test func kaltesVorwaermenBeiLaufendemTakt() {
        // Vorwaermen nach Ruhe 485 ms, Takt laeuft ab 100 ms: die Quellbilder gehen zu ihrer Zeit hinaus (Vorlauf
        // 200 ms), das Bild steht nicht; bis 485 ms sind (485 - 100 + 200) / 41,7 rund 14-15 Bilder faellig
        let n = quellbilder(zulaufMs: 2, vorwaermenMs: 485, taktAbMs: 100)
        #expect(n >= 14 && n <= 16)
    }
}

/// Kalter Prozessor nach einer Luecke (Befund f657137: nach 15 s Pause 376 ms beim ersten Aufruf, als fortlaufend
/// eingereicht, danach 5 uebersprungene Bilder)
@Suite("Anlauf nach einer Luecke")
struct AnlaufNachLueckeTests {
    @Test func kalt() {
        #expect(!BildratenWandler.kalt(lueckeS: nil, grenzeS: 1))       // noch kein Aufruf: der Reset-Anlauf gilt
        #expect(!BildratenWandler.kalt(lueckeS: 0.042, grenzeS: 1))     // im Fluss alle 42 ms
        #expect(!BildratenWandler.kalt(lueckeS: 0.5, grenzeS: 1))       // ein paar Schnitte hintereinander
        #expect(BildratenWandler.kalt(lueckeS: 15, grenzeS: 1))         // Pause 15 s
        #expect(!BildratenWandler.kalt(lueckeS: 15, grenzeS: 0))        // GLAETTUNG_KALT_S=0: aus
    }

    @Test func ohnePrerollKeineMindestzahl() {
        // Nach der Pause reicht die Ausgabe 400 ms voraus: warten, bis sie unter 200 ms faellt, dann Quellbilder
        #expect(BildratenWandler.anlaufWarten(vorwaermenLaeuft: true, quellbilder: 0, taktLaeuft: true, vorsprungMs: 400,
                                              vorlaufMs: 200, preroll: false))
        #expect(!BildratenWandler.anlaufWarten(vorwaermenLaeuft: true, quellbilder: 0, taktLaeuft: true, vorsprungMs: 150,
                                               vorlaufMs: 200, preroll: false))
        // Pause dauert noch (Takt steht): warten
        #expect(BildratenWandler.anlaufWarten(vorwaermenLaeuft: true, quellbilder: 0, taktLaeuft: false, vorsprungMs: nil,
                                              vorlaufMs: 200, preroll: false))
    }
}

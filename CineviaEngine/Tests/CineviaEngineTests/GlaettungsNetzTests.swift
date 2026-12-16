@testable import CineviaEngine
import Foundation
import CoreMedia
import Testing

/// Sicherheitsnetz der Glaettung (Befund des Owners, Build 8051163: "92 von 232 Bildern zu spaet" schon im Anlauf).
/// Simuliert werden die Zaehler des Feeders bei 59,94 Ausgabebildern je Sekunde, geprueft alle 0,1 s wie im Takt.
@Suite("Sicherheitsnetz der Glaettung")
struct GlaettungsNetzTests {
    /// Laesst das Netz `dauer` Sekunden laufen; `spaetAnteil(t)` sagt, welcher Anteil der Bilder um t zu spaet kommt.
    /// Rueckgabe: Zeitpunkt der Abschaltung oder nil.
    static func lauf(_ netz: inout GlaettungsNetz, ab t0: Double = 0, dauer: Double, spaet: inout Double, aus: inout Double,
                     spaetAnteil: (Double) -> Double) -> Double? {
        var t = t0
        while t < t0 + dauer {
            t += 0.1
            aus += 5.994
            spaet += 5.994 * spaetAnteil(t)
            if netz.pruefe(spaet: Int(spaet), ausgegeben: Int(aus), jetzt: t) { return t }
        }
        return nil
    }

    @Test func anlaufWieImBefundZaehltNicht() {
        var n = GlaettungsNetz(), s = 0.0, a = 0.0
        n.anlauf("aufgesetzt", jetzt: 0)
        // erste 3,9 s: 92 von 232 zu spaet (Anlauf, Anzeigemodus), danach puenktlich
        let ab = Self.lauf(&n, dauer: 120, spaet: &s, aus: &a) { $0 < 3.9 ? 0.4 : 0 }
        #expect(ab == nil, "abgeschaltet bei \(ab ?? -1) s: \(n.stand)")
        #expect(n.stand.urteil == "beobachtet")
        #expect(n.stand.spaetImAnlauf > 50, "\(n.stand.spaetImAnlauf) im Anlauf")
        #expect(n.stand.grund == nil)
    }

    @Test func geraetZuLangsamSchaltetNachDemAnlaufAb() throws {
        var n = GlaettungsNetz(), s = 0.0, a = 0.0
        n.modus = .abschalten
        n.anlauf("aufgesetzt", jetzt: 0)
        let ab = Self.lauf(&n, dauer: 60, spaet: &s, aus: &a) { _ in 0.5 }
        let t = try #require(ab)
        #expect(t > GlaettungsNetz.anlaufS && t < GlaettungsNetz.anlaufS + GlaettungsNetz.fensterS, "nach \(t) s")
        // Auftrag Engine 18: Rueckfall auf die Originalrate (ruht), kein Abschalten fuer die Datei
        #expect(n.stand.urteil == "ruht" && n.stand.rueckfaelle == 1)
        #expect(n.stand.grund?.contains("Geraet kommt nicht nach") == true && n.stand.grund?.contains("aufgesetzt") == true
                && n.stand.grund?.contains("Originalrate") == true, "\(n.stand.grund ?? "-")")
        // in Ruhe kein zweites Urteil
        let nochmal = n.pruefe(spaet: 10_000, ausgegeben: 10_001, jetzt: 100)
        #expect(!nochmal)
    }

    @Test func vereinzelteAusreisserSchaltenNieAb() {
        // ein zu spaetes Bild je 5 s ueber 20 Minuten: frueher (90 seit dem Start) nach 7,5 Minuten abgeschaltet
        var n = GlaettungsNetz(), s = 0.0, a = 0.0
        n.anlauf("aufgesetzt", jetzt: 0)
        let ab = Self.lauf(&n, dauer: 1200, spaet: &s, aus: &a) { $0.truncatingRemainder(dividingBy: 5) < 0.1 ? 1 / 5.994 : 0 }
        #expect(ab == nil, "abgeschaltet bei \(ab ?? -1) s")
        #expect(Int(s) >= 200)
    }

    @Test func anzeigemodusBeginntNeuenAnlauf() {
        var n = GlaettungsNetz(), s = 0.0, a = 0.0
        n.anlauf("aufgesetzt", jetzt: 0)
        #expect(Self.lauf(&n, dauer: 30, spaet: &s, aus: &a) { _ in 0 } == nil)
        #expect(n.stand.urteil == "beobachtet")
        // Umschalten des Anzeigemodus: 2 s dunkel, alles zu spaet
        n.anlauf("anzeigemodus", jetzt: 30)
        #expect(n.stand.urteil == "anlauf" && n.stand.anlaufGrund == "anzeigemodus")
        let ab = Self.lauf(&n, ab: 30, dauer: 30, spaet: &s, aus: &a) { $0 < 32 ? 1 : 0 }
        #expect(ab == nil, "abgeschaltet bei \(ab ?? -1) s: \(n.stand)")
        #expect(n.stand.spaetImAnlauf >= 100)
    }

    @Test func kurzerEinbruchUnterDerGrenze() {
        // 1 s lang alles zu spaet (60 Bilder): unter der Grenze von 90, kein Abschalten
        var n = GlaettungsNetz(), s = 0.0, a = 0.0
        n.anlauf("aufgesetzt", jetzt: 0)
        let ab = Self.lauf(&n, dauer: 60, spaet: &s, aus: &a) { $0 > 20 && $0 < 21 ? 1 : 0 }
        #expect(ab == nil)
        #expect(n.stand.hoechsterAnteil > 0.1 && n.stand.hoechsterAnteil < GlaettungsNetz.grenzeAnteil, "\(n.stand.hoechsterAnteil)")
    }

    /// Befund 36bca63, Anfang: beim Einreihen 90 von 92 Bildern 148 ms nach ihrer PTS (Pipeline-Latenz), der Renderer
    /// verwirft nichts und zeigt 60/s. Das Mass ist jetzt der Renderer: kein Urteil gegen die Glaettung.
    @Test func pipelineLatenzOhneVerworfeneBleibtAn() {
        var n = GlaettungsNetz()
        #expect(n.modus == .abschalten)
        n.anlauf("spielen", jetzt: 0)
        var t = 0.0, aus = 0
        var abgeschaltet = false
        while t < 120 {
            t += 0.1; aus += 6
            let m = GlaettungsNetz.Messung(ausgegeben: aus, spaetAlle: aus, spaetDeutlich: aus, spaetMsSumme: Double(aus) * 148,
                                           spaetMsMax: 243, verworfen: 0)
            if n.pruefe(m, jetzt: t) { abgeschaltet = true }
        }
        #expect(!abgeschaltet)
        #expect(n.stand.urteil == "beobachtet" && n.stand.rendererZaehler, "\(n.stand)")
        #expect(n.stand.verspaetungMsMittel == 148, "Pipeline-Latenz bleibt als Zahl: \(n.stand.verspaetungMsMittel)")
    }

    /// Befund 36bca63 nach 7,5 Minuten: der Renderer verwirft 28,5 von 60 Bildern je Sekunde. Das Netz schaltet ab.
    @Test func rendererVerwirftSchaltetAb() throws {
        var n = GlaettungsNetz()
        n.anlauf("spielen", jetzt: 0)
        var t = 0.0, aus = 0, verworfen = 0.0
        var ab: Double?
        while t < 60, ab == nil {
            t += 0.1; aus += 6
            if t > 20 { verworfen += 2.85 }
            let m = GlaettungsNetz.Messung(ausgegeben: aus, spaetAlle: aus, spaetDeutlich: aus, spaetMsSumme: Double(aus) * 795,
                                           spaetMsMax: 900, verworfen: Int(verworfen))
            if n.pruefe(m, jetzt: t) { ab = t }
        }
        let t0 = try #require(ab)
        // Seit dem zweiten Befund urteilt das Kadenz-Fenster (10 s, 10 %) vor dem alten 6-s-Fenster (25 %); Ursache: alles
        // kommt deutlich zu spaet beim Renderer an
        #expect(t0 > 20 && t0 < 24, "abgeschaltet nach \(t0) s")
        #expect(n.stand.grund?.contains("Kadenz bricht") == true, "\(n.stand.grund ?? "-")")
    }

    /// Ohne Renderer-Zaehler (aeltere Systeme) kein Urteil, auch wenn alles spaet eingereiht wird
    @Test func ohneRendererZaehlerKeinUrteil() {
        var n = GlaettungsNetz()
        n.anlauf("aufgesetzt", jetzt: 0)
        var t = 0.0, aus = 0
        var abgeschaltet = false
        while t < 30 {
            t += 0.1; aus += 6
            if n.pruefe(GlaettungsNetz.Messung(ausgegeben: aus, spaetAlle: aus, spaetDeutlich: aus, spaetMsSumme: Double(aus) * 1500,
                                               spaetMsMax: 1600, verworfen: nil), jetzt: t) { abgeschaltet = true }
        }
        #expect(!abgeschaltet)
        #expect(!n.stand.rendererZaehler && n.stand.urteil != "abgeschaltet")
    }

    /// Modus melden: verwirft der Renderer, bleibt die Glaettung an und das Netz meldet
    @Test func meldenStattAbschalten() {
        var n = GlaettungsNetz()
        n.modus = .melden
        n.anlauf("anzeigemodus", jetzt: 0)
        var t = 0.0, aus = 0
        var abgeschaltet = false
        while t < 30 {
            t += 0.1; aus += 6
            if n.pruefe(GlaettungsNetz.Messung(ausgegeben: aus, verworfen: aus / 2), jetzt: t) { abgeschaltet = true }
        }
        #expect(!abgeschaltet)
        #expect(n.stand.urteil == "wuerde_abschalten" && n.stand.meldungen >= 3, "\(n.stand)")
        #expect(n.stand.grund?.contains("nur gemeldet") == true)
    }

    /// Der Anlauf endet erst, wenn der Wandler geliefert hat (Wandler-Einrichtung dauert beim ersten Mal Sekunden)
    @Test func anlaufWartetAufAusgabe() {
        var n = GlaettungsNetz()
        n.modus = .abschalten
        n.anlauf("aufgesetzt", jetzt: 0)
        // 5 s ohne Ausgabe, dann alles deutlich zu spaet, aber erst nach 60 Bildern gewertet
        for i in 1...50 { _ = n.pruefe(spaet: 0, ausgegeben: 0, jetzt: Double(i) * 0.1) }
        #expect(n.stand.urteil == "anlauf")
        var aus = 0, t = 5.0
        while aus < 54 { t += 0.1; aus += 6; _ = n.pruefe(spaet: aus, ausgegeben: aus, jetzt: t) }
        #expect(n.stand.urteil == "anlauf", "noch keine 60 Bilder: \(n.stand)")
    }

    /// Ruhe: verworfene Bilder des Renderers alle 0,5 s; `unruhig(t)` sagt, ob um t Bilder verworfen werden (5 je 0,5 s).
    /// Rueckgabe: Zeitpunkt des Wiederanlaufs oder nil.
    static func ruhe(_ n: inout GlaettungsNetz, ab t0: Double, dauer: Double, verworfen v: inout Int,
                     unruhig: (Double) -> Bool) -> Double? {
        var t = t0
        while t < t0 + dauer {
            t += 0.5
            if unruhig(t) { v += 5 }
            if n.pruefeRuhe(verworfen: v, jetzt: t) { return t }
        }
        return nil
    }

    /// Rueckfall, 2 Minuten ruhig, Wiederanlauf mit neuem Anlauf. Befund 206b016: in der Ruhe verwarf der Renderer
    /// laufend (5 Bilder je 0,5 s), `ruhig_s` blieb 8 Minuten bei 0. Verworfene Bilder zaehlen in der Ruhe nicht mehr,
    /// nur die Last des Geraets: Wiederanlauf nach 2 Minuten, obwohl der Renderer die ganze Zeit verwirft.
    @Test func ruheUndWiederanlauf() throws {
        var n = GlaettungsNetz(), v = 1000
        n.modus = .abschalten
        n.ruhen("Test", jetzt: 0, verworfen: v)
        #expect(n.stand.urteil == "ruht" && n.stand.wiederanlaufInS == GlaettungsNetz.ruhigS)
        // Anzeigemodus schaltet um: kein Anlauf in Ruhe
        n.anlauf("anzeigemodus", jetzt: 1)
        #expect(n.stand.urteil == "ruht")
        n.last(GlaettungsLast(systemProzent: 6.2, eigeneProzent: 2.8, kerne: 12))
        let t = try #require(Self.ruhe(&n, ab: 0, dauer: 400, verworfen: &v) { _ in true })
        #expect(abs(t - GlaettungsNetz.ruhigS) <= 1, "Wiederanlauf bei \(t) s")
        #expect(n.stand.urteil == "anlauf" && n.stand.anlaufGrund == "wiederanlauf" && n.stand.wiederanlaeufe == 1)
        #expect(n.stand.grund == nil && n.stand.letzterRueckfall == "Test")
    }

    /// Einzelne verworfene Bilder (unter der Toleranz) unterbrechen die Ruhe nicht
    @Test func ruheVertraegtEinzelneBilder() throws {
        var n = GlaettungsNetz(), v = 0, t = 0.0
        n.ruhen("Test", jetzt: 0, verworfen: 0)
        var wieder: Double?
        while t < 200, wieder == nil {
            t += 0.5
            if Int(t * 2) % 40 == 0 { v += 1 }   // ein Bild je 20 s
            if n.pruefeRuhe(verworfen: v, jetzt: t) { wieder = t }
        }
        let w = try #require(wieder)
        #expect(abs(w - GlaettungsNetz.ruhigS) <= 0.5, "\(w)")
    }

    /// Nach dem dritten Rueckfall bleibt es bei der Originalrate (kein Pendeln ueber einen ganzen Film)
    @Test func dritterRueckfallEndgueltig() {
        var n = GlaettungsNetz(), v = 0
        n.modus = .abschalten
        for i in 0..<GlaettungsNetz.maxRueckfaelle {
            n.ruhen("Rueckfall \(i + 1)", jetzt: Double(i) * 1000, verworfen: v)
            if i < GlaettungsNetz.maxRueckfaelle - 1 {
                let w = Self.ruhe(&n, ab: Double(i) * 1000, dauer: 300, verworfen: &v) { _ in false }
                #expect(w != nil)
            }
        }
        #expect(n.stand.urteil == "abgeschaltet" && n.stand.rueckfaelle == 3 && n.stand.wiederanlaeufe == 2, "\(n.stand)")
        #expect(n.stand.grund?.contains("bis zum Ende") == true)
        let r = n.pruefeRuhe(verworfen: 0, jetzt: 99_999), p = n.pruefe(spaet: 10_000, ausgegeben: 10_001, jetzt: 99_999)
        #expect(!r && !p)
    }

    /// Laeuft das Netz mit Messungen alle 0,1 s: je Sekunde `verworfen(t)` und `ohneZwischenbild(t)` Bilder von 59,94
    static func kadenzLauf(_ n: inout GlaettungsNetz, dauer: Double, verworfen: (Double) -> Double,
                           ohneZwischenbild: (Double) -> Double) -> Double? {
        var t = 0.0, aus = 0.0, v = 0.0, u = 0.0
        while t < dauer {
            t += 0.1; aus += 5.994; v += verworfen(t) / 10; u += ohneZwischenbild(t) / 10
            if n.pruefe(GlaettungsNetz.Messung(ausgegeben: Int(aus), verworfen: Int(v), uebersprungen: Int(u)), jetzt: t) { return t }
        }
        return nil
    }

    /// Zweiter Befund 68af257 (Fremdlast): 6 verworfen/s und rund 30 Paare je 15 s ohne Zwischenbild je Sekunde
    /// (422-506 Paare in 15 s, je Paar 2-3 Bilder): Anteil verworfen 10 %, das alte 25-%-Urteil griff nie. Jetzt nach
    /// Anlauf und einem Kadenz-Fenster.
    @Test func fremdlastBrichtKadenz() throws {
        var n = GlaettungsNetz()
        n.modus = .abschalten
        n.anlauf("aufgesetzt", jetzt: 0)
        n.last(GlaettungsLast(systemProzent: 100, eigeneProzent: 4, kerne: 16))
        let t = try #require(Self.kadenzLauf(&n, dauer: 60, verworfen: { _ in 6 }, ohneZwischenbild: { _ in 30 * 2.5 / 15 }))
        #expect(t < GlaettungsNetz.anlaufS + GlaettungsNetz.kadenzFensterS + 1.5, "Urteil nach \(t) s")
        #expect(n.stand.urteil == "ruht" && n.stand.grund?.contains("Kadenz bricht") == true, "\(n.stand.grund ?? "-")")
        #expect(n.stand.grund?.contains("Fremdlast") == true, "\(n.stand.grund ?? "-")")
    }

    /// Befund 1 (10 Minuten ruhig, 0 verworfen, 0 ohne Zwischenbild) und eine Kadenz knapp unter der Grenze: kein Urteil
    @Test func ruhigerLaufUndKnappUnterDerGrenze() {
        var n = GlaettungsNetz()
        n.modus = .abschalten
        n.anlauf("aufgesetzt", jetzt: 0)
        #expect(Self.kadenzLauf(&n, dauer: 600, verworfen: { _ in 0 }, ohneZwischenbild: { _ in 0 }) == nil)
        var m = GlaettungsNetz()
        m.modus = .abschalten
        m.anlauf("aufgesetzt", jetzt: 0)
        // 5 von 60 je Sekunde (8 %)
        #expect(Self.kadenzLauf(&m, dauer: 120, verworfen: { _ in 2 }, ohneZwischenbild: { _ in 3 }) == nil, "\(m.stand)")
        #expect(m.stand.kadenzHoechsterAnteil > 0.05 && m.stand.kadenzHoechsterAnteil < GlaettungsNetz.kadenzAnteil)
    }

    /// Befund 1 bei 853 s: Schub mit 93 verworfenen in 6 s (Prozessor max 126 ms, 12 Paare ohne Zwischenbild)
    @Test func schubWieImBefund() throws {
        var n = GlaettungsNetz()
        n.modus = .abschalten
        n.anlauf("aufgesetzt", jetzt: 0)
        let t = try #require(Self.kadenzLauf(&n, dauer: 120, verworfen: { $0 > 60 && $0 < 66 ? 15.5 : 0 },
                                             ohneZwischenbild: { $0 > 60 && $0 < 70 ? 3 : 0 }))
        #expect(t > 60 && t < 64, "Urteil bei \(t) s")
    }

    /// Befund 206b016: ein Stoss von 12 % in 3 s (22 von 176; Spotlight und eine VM nach dem Neustart), sonst ruhig mit
    /// 0-2 verworfenen je 3 s. Das Fenster von 10 s faengt ihn auf (3-4 %), die Glaettung bleibt an. Haelt er an, urteilt
    /// es nach etwa 10 s.
    @Test func kurzerStossReisstNichtAb() throws {
        var n = GlaettungsNetz()
        n.modus = .abschalten
        n.anlauf("aufgesetzt", jetzt: 0)
        #expect(Self.kadenzLauf(&n, dauer: 400, verworfen: { t in t > 340 && t < 343 ? 7.3 : (Int(t) % 3 == 0 ? 0.6 : 0) },
                                ohneZwischenbild: { _ in 0 }) == nil, "\(n.stand.grund ?? "-")")
        #expect(n.stand.kadenzHoechsterAnteil < GlaettungsNetz.kadenzAnteil, "\(n.stand.kadenzHoechsterAnteil)")
        // Kurz nach einem Neustart der Wiedergabe (19 von 164 in 3 s, zweiter Teil des Befunds): ebenso
        var m = GlaettungsNetz()
        m.modus = .abschalten
        m.anlauf("aufgesetzt", jetzt: 0)
        #expect(Self.kadenzLauf(&m, dauer: 60, verworfen: { t in t > 4 && t < 7 ? 6.3 : 0 }, ohneZwischenbild: { _ in 0 }) == nil)
        // Anhaltend 12 % mit Ursache (Fremdlast): Urteil nach rund 10 s
        var a = GlaettungsNetz()
        a.modus = .abschalten
        a.anlauf("aufgesetzt", jetzt: 0)
        a.last(GlaettungsLast(systemProzent: 95, eigeneProzent: 10, kerne: 12))
        let t = try #require(Self.kadenzLauf(&a, dauer: 120, verworfen: { t in t > 30 ? 7.3 : 0 }, ohneZwischenbild: { _ in 0 }))
        #expect(t > 37 && t < 42, "Urteil bei \(t) s")
        // Ebenso mit Bildern ohne Zwischenbild (Latenzgrenze, 1,5/s) als Ursache
        var b = GlaettungsNetz()
        b.modus = .abschalten
        b.anlauf("aufgesetzt", jetzt: 0)
        let tb = try #require(Self.kadenzLauf(&b, dauer: 120, verworfen: { t in t > 30 ? 6 : 0 }, ohneZwischenbild: { t in t > 30 ? 1.5 : 0 }))
        #expect(tb > 37 && tb < 42, "Urteil bei \(tb) s")
    }

    /// Befund 671e162 (testmac, ruhiges Geraet, 1000 s ohne Befund): "60 von 599 Bildern in 10 s" allein vom Renderer
    /// verworfen, 0 ohne Zwischenbild, Vorsprung ueber 330 ms. Ohne Ursache kein Rueckfall, auch nicht anhaltend bei 12 %;
    /// gezaehlt wird es in `kadenzOhneUrsache`. Ab 25 % in 6 s urteilt weiter das Renderer-Fenster.
    @Test func verworfenOhneUrsacheReisstNichtAb() throws {
        var n = GlaettungsNetz()
        n.modus = .abschalten
        n.anlauf("aufgesetzt", jetzt: 0)
        n.last(GlaettungsLast(systemProzent: 22, eigeneProzent: 6, kerne: 12))
        // Der Abschnitt aus dem Befund (6/s fuer 10 s), danach 1,5/s wie am Ende des Exports, dann anhaltend 12 %
        #expect(Self.kadenzLauf(&n, dauer: 300, verworfen: { t in t > 100 && t < 110 ? 6 : (t > 200 ? 7.3 : 1.5) },
                                ohneZwischenbild: { t in t > 150 && t < 151 ? 5 : 0 }) == nil, "\(n.stand.grund ?? "-")")
        #expect(n.stand.urteil == "beobachtet" && n.stand.rueckfaelle == 0)
        #expect(n.stand.kadenzOhneUrsache >= 1 && n.stand.kadenzOhneUrsacheHoechsterAnteil >= GlaettungsNetz.kadenzAnteil, "\(n.stand)")
        #expect(n.stand.kadenzHoechsterAnteil < GlaettungsNetz.kadenzAnteil, "\(n.stand.kadenzHoechsterAnteil)")
        // Renderer allein ueber 25 %: das Renderer-Fenster greift weiter
        var m = GlaettungsNetz()
        m.modus = .abschalten
        m.anlauf("aufgesetzt", jetzt: 0)
        let t = try #require(Self.kadenzLauf(&m, dauer: 60, verworfen: { t in t > 20 ? 20 : 0 }, ohneZwischenbild: { _ in 0 }))
        #expect(t > 20 && t < 28 && m.stand.grund?.contains("Renderer verwarf") == true, "\(t) \(m.stand.grund ?? "-")")
    }

    /// Wiederanlauf erst, wenn auch das Geraet ruhig ist (Fremdlast haelt die Ruhe)
    @Test func wiederanlaufWartetAufRuhigesGeraet() {
        var n = GlaettungsNetz(), v = 0
        n.ruhen("Test", jetzt: 0, verworfen: 0)
        n.last(GlaettungsLast(systemProzent: 98, eigeneProzent: 3, kerne: 16))
        #expect(Self.ruhe(&n, ab: 0, dauer: 300, verworfen: &v) { _ in false } == nil)
        n.last(GlaettungsLast(systemProzent: 30, eigeneProzent: 3, kerne: 16))
        let w = Self.ruhe(&n, ab: 300, dauer: 300, verworfen: &v) { _ in false }
        #expect(w.map { abs($0 - 300 - GlaettungsNetz.ruhigS) <= 1 } == true, "\(w ?? -1)")
    }

    /// Befund 206b016: in der Ruhe trugen die Quellbilder die Rasterdauer (16,7 ms) bei 41,7 ms Abstand; der Renderer
    /// zeigte sie vorzeitig und verwarf. Jetzt traegt jedes Bild den Abstand zum Folgebild.
    @Test func ruheDauerIstQuellabstand() {
        let r = CMTime(value: 1001, timescale: 60000)   // Raster 59,94
        let a = CMTime(value: 1001 * 100, timescale: 24000), b = CMTime(value: 1001 * 101, timescale: 24000)
        let d = BildratenWandler.ruheDauer(a: a, b: b, letzte: r)
        #expect(abs(d.seconds - 1001.0 / 24000) < 1e-9, "\(d.seconds)")
        // Ohne Folgebild die zuletzt gesehene, bei unsinnigem Abstand (Sprung, Luecke ab 1 s) auch
        #expect(BildratenWandler.ruheDauer(a: a, b: nil, letzte: d) == d)
        #expect(BildratenWandler.ruheDauer(a: a, b: a, letzte: d) == d)
        #expect(BildratenWandler.ruheDauer(a: a, b: CMTimeAdd(a, CMTime(value: 5, timescale: 1)), letzte: d) == d)
    }

    @Test func lastUrsache() {
        #expect(GlaettungsLast(systemProzent: 100, eigeneProzent: 4, kerne: 16).ursache?.contains("Fremdlast") == true)
        #expect(GlaettungsLast(systemProzent: 90, eigeneProzent: 60, kerne: 4).ursache?.contains("App 60") == true)
        #expect(GlaettungsLast(systemProzent: 40, eigeneProzent: 4, kerne: 16, thermik: "serious").ursache?.contains("Thermik") == true)
        #expect(GlaettungsLast(systemProzent: 40, eigeneProzent: 4, kerne: 16).ruhig)
        var m = GlaettungsLast.Messer()
        _ = m.messen()
        Thread.sleep(forTimeInterval: 0.3)
        var l = m.messen()
        // Beim Release-Bau daneben einmal nil nach 0,3 s (die Zaehler des Systems standen): bis zu zehnmal nachmessen
        for _ in 0..<10 where l == nil { Thread.sleep(forTimeInterval: 0.3); l = m.messen() }
        #expect(l != nil && (l?.systemProzent ?? -1) >= 0 && (l?.kerne ?? 0) > 0)
    }
}

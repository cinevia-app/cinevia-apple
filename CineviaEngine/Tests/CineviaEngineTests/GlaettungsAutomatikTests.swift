@testable import CineviaEngine
import CoreVideo
import Foundation
import Testing

/// Automatik der Glaettung (Auftrag Engine 18): Wahl je Plattform, Probe, Groesse, Bildrate, HDR und Dolby Vision.
/// Die Zahlen der Probe sind die aus Spike 7 (M5 Max) und angenommene fuer das Apple TV.
@Suite("Automatik der Glaettung")
struct GlaettungsAutomatikTests {
    typealias E = GlaettungsProbeErgebnis.Eintrag

    /// "RGhA" -> OSType
    static func wert(_ s: String) -> OSType { s.utf8.reduce(0) { $0 << 8 | OSType($1) } }

    static func eintrag(_ m: Glaettung, _ k: Bildklasse, ms: Double?, format: String, grund: String? = nil) -> E {
        E(modus: m.rawValue, klasse: k.rawValue, lauffaehig: ms != nil, echtzeit24: (ms ?? 999) <= 37.5, msMittel: ms,
          msMax: ms.map { $0 * 1.5 }, aufrufe: ms == nil ? 0 : 30, pixelformat: format,
          zehnBit: GlaettungsEchtzeitProbe.zehnBit(Self.wert(format)), grund: grund)
    }

    /// Mac wie in Spike 7: hoheQualitaet 1080p 17 ms, 2160p 50 ms; niedrigeLatenz 1080p 36 ms, 2160p ueber der Grenze
    static let mac = GlaettungsProbeErgebnis(geraet: "Mac16,1", system: "27.1", eintraege: [
        eintrag(.hoheQualitaet, .p1080, ms: 17, format: "RGhA"),
        eintrag(.hoheQualitaet, .p2160, ms: 50.4, format: "RGhA"),
        eintrag(.niedrigeLatenz, .p1080, ms: 36.1, format: "420v"),
        eintrag(.niedrigeLatenz, .p2160, ms: nil, format: "420v", grund: "hoechstens 2073600 Bildpunkte"),
    ])
    /// Apple TV angenommen: niedrigeLatenz 1080p 30 ms, 2160p ueber der Grenze
    static let tv = GlaettungsProbeErgebnis(geraet: "AppleTV14,1", system: "27.1", eintraege: [
        eintrag(.niedrigeLatenz, .p1080, ms: 30, format: "420v"),
        eintrag(.niedrigeLatenz, .p2160, ms: nil, format: "420v", grund: "hoechstens 2073600 Bildpunkte"),
    ])

    static let film1080 = GlaettungsQuelle(breite: 1920, hoehe: 1080, fps: 23.976)
    static let film1080HDR = GlaettungsQuelle(breite: 1920, hoehe: 1080, fps: 23.976, hdr: true)
    static let film2160HDR = GlaettungsQuelle(breite: 3840, hoehe: 2160, fps: 23.976, hdr: true)
    static let breitbild = GlaettungsQuelle(breite: 1920, hoehe: 800, fps: 23.976)
    static let dvd = GlaettungsQuelle(breite: 720, hoehe: 576, fps: 25)

    @Test func macWaehltHoheQualitaetFuer1080p() {
        let a = GlaettungsAutomatik(plattform: .macOS, probe: Self.mac)
        for q in [Self.film1080, Self.film1080HDR, Self.breitbild, Self.dvd] {
            let w = a.wahl(q)
            #expect(w.modus == .hoheQualitaet && w.automatisch, "\(q): \(w.grund)")
        }
        #expect(a.wahl(Self.film1080HDR).grund.contains("10 Bit"))
    }

    @Test func mac2160pZuLangsamOhneGlaettung() {
        let w = GlaettungsAutomatik(plattform: .macOS, probe: Self.mac).wahl(Self.film2160HDR)
        #expect(w.modus == .aus, "\(w.grund)")
        #expect(w.grund.contains("50.4 ms") && w.grund.contains("Bildpunkte"), "\(w.grund)")
    }

    /// iPad wie Mac; ist hoheQualitaet zu langsam, nimmt SDR niedrigeLatenz, HDR nicht (8 Bit)
    @Test func iPadFaelltAufNiedrigeLatenzZurueckNurOhneHDR() {
        var p = Self.mac
        p.eintraege[0] = Self.eintrag(.hoheQualitaet, .p1080, ms: 45, format: "RGhA")
        p.eintraege[2] = Self.eintrag(.niedrigeLatenz, .p1080, ms: 20, format: "420v")
        let a = GlaettungsAutomatik(plattform: .iOS, probe: p)
        #expect(a.wahl(Self.film1080).modus == .niedrigeLatenz)
        let hdr = a.wahl(Self.film1080HDR)
        #expect(hdr.modus == .aus && hdr.grund.contains("8 Bit"), "\(hdr.grund)")
    }

    @Test func appleTVNurNiedrigeLatenzUndOhneHDR() {
        let a = GlaettungsAutomatik(plattform: .tvOS, probe: Self.tv)
        #expect(a.reihenfolge == [.niedrigeLatenz])
        #expect(a.wahl(Self.film1080).modus == .niedrigeLatenz)
        #expect(a.wahl(Self.film1080HDR).modus == .aus)
        #expect(a.wahl(Self.film2160HDR).modus == .aus)
        // Meldet die Probe ein 10-Bit-Format, darf HDR10 mit
        var p = Self.tv
        p.eintraege[0] = Self.eintrag(.niedrigeLatenz, .p1080, ms: 30, format: "x420")
        #expect(GlaettungsAutomatik(plattform: .tvOS, probe: p).wahl(Self.film1080HDR).modus == .niedrigeLatenz)
    }

    @Test func doblyVisionUndSchnelleQuellenNie() {
        let a = GlaettungsAutomatik(plattform: .macOS, probe: Self.mac)
        let dv = a.wahl(GlaettungsQuelle(breite: 1920, hoehe: 1080, fps: 23.976, dolbyVision: true))
        #expect(dv.modus == .aus && dv.grund.contains("Dolby Vision"))
        let f50 = a.wahl(GlaettungsQuelle(breite: 1920, hoehe: 1080, fps: 50))
        #expect(f50.modus == .aus && f50.grund.contains("50.00"))
    }

    @Test func ohneProbeOhneGlaettung() {
        let a = GlaettungsAutomatik(plattform: .macOS, probe: nil, probeLaeuft: true)
        let w = a.wahl(Self.film1080)
        #expect(w.modus == .aus && w.grund.contains("laeuft"))
        #expect(GlaettungsAutomatik(plattform: .macOS, probe: nil).wahl(Self.film1080).grund.contains("keine"))
    }

    /// Grenze haengt an der Bildrate der Quelle: 36 ms reicht fuer 24p (37,5), nicht ganz fuer 25p (36,0) knapp, 30p nicht
    @Test func grenzeJeBildrate() {
        var p = Self.tv
        p.eintraege[0] = Self.eintrag(.niedrigeLatenz, .p1080, ms: 36.5, format: "420v")
        let a = GlaettungsAutomatik(plattform: .tvOS, probe: p)
        #expect(a.wahl(GlaettungsQuelle(breite: 1920, hoehe: 1080, fps: 23.976)).modus == .niedrigeLatenz)
        #expect(a.wahl(GlaettungsQuelle(breite: 1920, hoehe: 1080, fps: 25)).modus == .aus)
        #expect(a.wahl(GlaettungsQuelle(breite: 1920, hoehe: 1080, fps: 29.97)).modus == .aus)
    }

    @Test func bildklasse() {
        #expect(Bildklasse.von(breite: 1920, hoehe: 1080) == .p1080)
        #expect(Bildklasse.von(breite: 1920, hoehe: 800) == .p1080)
        #expect(Bildklasse.von(breite: 2048, hoehe: 858) == .p2160)
        #expect(Bildklasse.von(breite: 3840, hoehe: 1600) == .p2160)
        #expect(Bildklasse.von(breite: 1280, hoehe: 720) == .p720)
        #expect(Bildklasse.von(breite: 720, hoehe: 576) == .p720)
        #expect(Bildklasse.von(breite: 1440, hoehe: 1080) == .p1080)
    }

    /// 720p (Befund iPad 377e001): eigene Zeile, wenn lauffaehig; sonst die 1080p-Zeile wie vor Probe 2
    @Test func eigeneZeileFuer720p() {
        let film720 = GlaettungsQuelle(breite: 1280, hoehe: 720, fps: 23.976)
        // iPad M1: hoheQualitaet 1080p 67,3 ms, niedrigeLatenz 1080p scheitert
        var p = GlaettungsProbeErgebnis(geraet: "iPad13,8", system: "26.6", eintraege: [
            Self.eintrag(.hoheQualitaet, .p1080, ms: 67.3, format: "RGhA"),
            Self.eintrag(.niedrigeLatenz, .p1080, ms: nil, format: "420v", grund: "Prozessor scheitert (30 von 30 Aufrufen: -19730 x30)"),
        ])
        let a = GlaettungsAutomatik(plattform: .iOS, probe: p)
        #expect(a.wahl(film720).modus == .aus)
        p.eintraege.append(Self.eintrag(.niedrigeLatenz, .p720, ms: 9, format: "420v"))
        p.eintraege.append(Self.eintrag(.hoheQualitaet, .p720, ms: 41, format: "RGhA"))
        let b = GlaettungsAutomatik(plattform: .iOS, probe: p)
        let w = b.wahl(film720)
        #expect(w.modus == .niedrigeLatenz && w.grund.contains("720p"), "\(w.grund)")
        // 1080p: niedrigeLatenz in Arbeitsgroesse 720p (Befund iPad 7, `ArbeitsgroesseTests`)
        #expect(b.wahl(Self.film1080).modus == .niedrigeLatenz && b.arbeitsgroesse(fuer: .niedrigeLatenz, Self.film1080) == .p720)
        // Mac mit alter Probe (ohne 720p): 720p nimmt die 1080p-Zeile
        #expect(GlaettungsAutomatik(plattform: .macOS, probe: Self.mac).wahl(film720).modus == .hoheQualitaet)
    }

    /// Gemerkte Probe gilt nur fuer dasselbe Geraet, dasselbe System und dieselbe Probe; unvollstaendige nie
    @Test func probeGilt() throws {
        var p = Self.mac
        #expect(p.gilt(geraet: "Mac16,1", system: "27.1"))
        #expect(!p.gilt(geraet: "Mac16,1", system: "27.2"))
        #expect(!p.gilt(geraet: "Mac15,3", system: "27.1"))
        p.vollstaendig = false
        #expect(!p.gilt(geraet: "Mac16,1", system: "27.1"))
        // Codable (UserDefaults)
        let d = try JSONEncoder().encode(Self.mac)
        #expect(try JSONDecoder().decode(GlaettungsProbeErgebnis.self, from: d) == Self.mac)
    }

    @Test func wunsch() {
        #expect(GlaettungsWunsch.automatisch.fest == nil)
        #expect(GlaettungsWunsch.hoheQualitaet.fest == .hoheQualitaet)
        #expect(GlaettungsWunsch.aus.fest == .aus)
    }

    /// Testbild der Probe und Halbfloat-Wandlung (ohne Prozessor)
    @Test func testbildUndHalb() throws {
        #expect(GlaettungsEchtzeitProbe.halb(1) == 0x3C00)
        #expect(GlaettungsEchtzeitProbe.halb(0.5) == 0x3800)
        #expect(GlaettungsEchtzeitProbe.halb(0) == 0)
        let a = try #require(GlaettungsEchtzeitProbe.bild(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, 64, 32, verschiebung: 0, attribute: [:]))
        let b = try #require(GlaettungsEchtzeitProbe.bild(kCVPixelFormatType_64RGBAHalf, 64, 32, verschiebung: 8, attribute: [:]))
        #expect(CVPixelBufferGetWidth(a) == 64 && CVPixelBufferGetPixelFormatType(b) == kCVPixelFormatType_64RGBAHalf)
        #expect(GlaettungsEchtzeitProbe.zehnBit(kCVPixelFormatType_64RGBAHalf))
        #expect(!GlaettungsEchtzeitProbe.zehnBit(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange))
    }

    /// Befund 68af257: hoheQualitaet am Mac 35 von 41,7 ms (84 %) ohne Reserve. Ist niedrigeLatenz schneller, nimmt die
    /// Automatik sie; ist sie nicht schneller, bleibt hoheQualitaet (ein Wechsel braechte nichts)
    @Test func reserveSiebzigProzent() {
        var p = Self.mac
        p.eintraege[0] = Self.eintrag(.hoheQualitaet, .p1080, ms: 35, format: "RGhA")
        p.eintraege[2] = Self.eintrag(.niedrigeLatenz, .p1080, ms: 22, format: "420v")
        let w = GlaettungsAutomatik(plattform: .macOS, probe: p).wahl(Self.film1080)
        #expect(w.modus == .niedrigeLatenz && w.grund.contains("statt hoheQualitaet"), "\(w.grund)")
        p.eintraege[2] = Self.eintrag(.niedrigeLatenz, .p1080, ms: 36, format: "420v")
        let w2 = GlaettungsAutomatik(plattform: .macOS, probe: p).wahl(Self.film1080)
        #expect(w2.modus == .hoheQualitaet && w2.grund.contains("ohne Reserve"), "\(w2.grund)")
        // HDR: niedrigeLatenz haelt keine 10 Bit, also hoheQualitaet trotz fehlender Reserve
        p.eintraege[2] = Self.eintrag(.niedrigeLatenz, .p1080, ms: 22, format: "420v")
        #expect(GlaettungsAutomatik(plattform: .macOS, probe: p).wahl(Self.film1080HDR).modus == .hoheQualitaet)
    }

    /// Laufende Messung (msLaufend) zaehlt, wenn sie hoeher ist als die Probe
    @Test func laufendeMessungZaehlt() {
        var p = Self.mac
        p.eintraege[2] = Self.eintrag(.niedrigeLatenz, .p1080, ms: 22, format: "420v")
        #expect(GlaettungsAutomatik(plattform: .macOS, probe: p).wahl(Self.film1080).modus == .hoheQualitaet)
        p.eintraege[0].msLaufend = 35
        #expect(GlaettungsAutomatik(plattform: .macOS, probe: p).wahl(Self.film1080).modus == .niedrigeLatenz)
    }

    /// Ersatz waehrend der Wiedergabe: nur ein Modus, der laut Probe schneller ist als der laufende jetzt
    @Test func ersatzBeimSchub() {
        var p = Self.mac
        p.eintraege[2] = Self.eintrag(.niedrigeLatenz, .p1080, ms: 30, format: "420v")
        let a = GlaettungsAutomatik(plattform: .macOS, probe: p)
        #expect(a.ersatz(fuer: .hoheQualitaet, Self.film1080, laufendMs: 58) == .niedrigeLatenz)
        #expect(a.ersatz(fuer: .hoheQualitaet, Self.film1080, laufendMs: 25) == nil)
        #expect(a.ersatz(fuer: .hoheQualitaet, Self.film1080HDR, laufendMs: 58) == nil)
        #expect(a.ersatz(fuer: .niedrigeLatenz, Self.film1080, laufendMs: 58) == .hoheQualitaet)
        #expect(GlaettungsAutomatik(plattform: .tvOS, probe: Self.tv).ersatz(fuer: .niedrigeLatenz, Self.film1080, laufendMs: 60) == nil)
    }

    /// Punkt 4: iPhone/iPad im Stromsparmodus oder unter 20 % ohne Netz keine Glaettung; Mac und Apple TV unveraendert
    @Test func stromAufIPhoneUndIPad() {
        var a = GlaettungsAutomatik(plattform: .iOS, probe: Self.mac)
        #expect(a.wahl(Self.film1080).modus == .hoheQualitaet)
        a.strom = GlaettungsStrom(stromsparen: true, akku: 0.8, amNetz: true)
        var w = a.wahl(Self.film1080)
        #expect(w.modus == .aus && w.wegenStrom == true && w.grund.hasPrefix("Stromsparmodus"), "\(w.grund)")
        a.strom = GlaettungsStrom(akku: 0.15, amNetz: false)
        w = a.wahl(Self.film1080)
        #expect(w.modus == .aus && w.wegenStrom == true && w.grund.contains("Akku 15 %"), "\(w.grund)")
        // Am Netz, bei 20 % oder unbekannt (Simulator): wie ohne Strom
        for s in [GlaettungsStrom(akku: 0.15, amNetz: true), GlaettungsStrom(akku: 0.20, amNetz: false), GlaettungsStrom(akku: nil, amNetz: nil),
                  GlaettungsStrom(akku: 0.1, amNetz: nil)] {
            a.strom = s
            #expect(a.wahl(Self.film1080).modus == .hoheQualitaet, "\(s)")
        }
        // Dolby Vision und schnelle Quellen behalten ihren Grund
        a.strom = GlaettungsStrom(stromsparen: true)
        #expect(a.wahl(GlaettungsQuelle(breite: 1920, hoehe: 1080, fps: 59.94)).wegenStrom == nil)
    }

    @Test func stromAmMacUndAppleTVOhneWirkung() {
        let leer = GlaettungsStrom(stromsparen: true, akku: 0.05, amNetz: false)
        var m = GlaettungsAutomatik(plattform: .macOS, probe: Self.mac)
        m.strom = leer
        #expect(m.wahl(Self.film1080).modus == .hoheQualitaet)
        var t = GlaettungsAutomatik(plattform: .tvOS, probe: Self.tv)
        t.strom = leer
        #expect(t.wahl(Self.film1080).modus == .niedrigeLatenz)
        #expect(leer.grund(.macOS) == nil && leer.grund(.tvOS) == nil && leer.grund(.iOS) == "Stromsparmodus")
    }

    @Test func stromWaehrendDerWiedergabe() {
        let s = GlaettungsStrom.schritt
        // Glaettung laeuft, Stromsparmodus an: ruhen (ohne Neustart); wieder aus: Wiederanlauf
        #expect(s("Stromsparmodus", false, true, false) == .ruhen)
        #expect(s("Stromsparmodus", true, true, false) == .keiner)
        #expect(s(nil, true, true, false) == .wiederanlauf)
        #expect(s(nil, false, true, false) == .keiner)
        // Datei ohne Glaettung wegen Strom: am Netz neu waehlen; aus anderem Grund nie
        #expect(s(nil, false, false, true) == .neuWaehlen)
        #expect(s("Akku 15 %", false, false, true) == .keiner)
        #expect(s(nil, false, false, false) == .keiner)
    }

    @Test func stromAusDerUmgebung() {
        #expect(GlaettungsStrom.ausUmgebung("stromsparen") == GlaettungsStrom(stromsparen: true))
        #expect(GlaettungsStrom.ausUmgebung("akku=0.15,netz=0") == GlaettungsStrom(akku: 0.15, amNetz: false))
    }
}

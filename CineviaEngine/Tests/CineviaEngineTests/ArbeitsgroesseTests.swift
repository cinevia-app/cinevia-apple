import CoreMedia
import CoreVideo
import Foundation
import Testing
import VideoToolbox
@testable import CineviaEngine

/// Befund iPad 7 (iPad M1, Probe 2): niedrigeLatenz 1080p scheitert an der Groessengrenze des Prozessors (-19730, auch mit
/// den Gitterphasen 0,25/0,75), 720p laeuft in 22,5 ms. Weg: niedrigeLatenz mit interner Arbeitsgroesse 720p, die
/// Originalbilder bleiben 1080p.
@Suite("Arbeitsgroesse der Glaettung (niedrigeLatenz 720p fuer 1080p)", .serialized)
struct ArbeitsgroesseTests {
    typealias E = GlaettungsProbeErgebnis.Eintrag
    static let film1080 = GlaettungsQuelle(breite: 1920, hoehe: 1080, fps: 23.976)

    /// Probe des iPad M1 aus Befund 7
    static let ipad = GlaettungsProbeErgebnis(geraet: "iPad13,8", system: "26.6", eintraege: [
        E(modus: "hoheQualitaet", klasse: "1080p", lauffaehig: true, echtzeit24: false, msMittel: 51.6, aufrufe: 30, pixelformat: "RGhA", zehnBit: true),
        E(modus: "hoheQualitaet", klasse: "2160p", lauffaehig: true, echtzeit24: false, msMittel: 200.4, aufrufe: 30, pixelformat: "RGhA", zehnBit: true),
        E(modus: "hoheQualitaet", klasse: "720p", lauffaehig: true, echtzeit24: false, msMittel: 83.1, aufrufe: 30, pixelformat: "RGhA", zehnBit: true),
        E(modus: "hoheQualitaet", klasse: "540p", lauffaehig: true, echtzeit24: false, msMittel: 58.7, aufrufe: 30, pixelformat: "RGhA", zehnBit: true),
        E(modus: "niedrigeLatenz", klasse: "1080p", lauffaehig: false, grund: "Prozessor scheitert (30 von 30 Aufrufen: -19730 x30)"),
        E(modus: "niedrigeLatenz", klasse: "2160p", lauffaehig: false, grund: "hoechstens 1080p"),
        E(modus: "niedrigeLatenz", klasse: "720p", lauffaehig: true, echtzeit24: true, msMittel: 22.5, aufrufe: 30, pixelformat: "420v", zehnBit: false),
    ])

    @Test func ipadWaehltNiedrigeLatenzIn720p() {
        let a = GlaettungsAutomatik(plattform: .iOS, probe: Self.ipad)
        let w = a.wahl(Self.film1080)
        #expect(w.modus == .niedrigeLatenz, "\(w.grund)")
        #expect(w.grund.hasPrefix("niedrigeLatenz 1080p in Arbeitsgroesse 720p: 22.5 ms je Paar"), "\(w.grund)")
        #expect(w.grund.contains("statt hoheQualitaet: hoheQualitaet 1080p: 51.6 ms"), "\(w.grund)")
        #expect(a.arbeitsgroesse(fuer: .niedrigeLatenz, Self.film1080) == .p720)
        #expect(a.arbeitsgroesse(fuer: .hoheQualitaet, Self.film1080) == nil)
        // 720p- und DVD-Quellen: die eigene Zeile, ohne Verkleinern
        let dvd = GlaettungsQuelle(breite: 720, hoehe: 576, fps: 25)
        #expect(a.wahl(dvd).modus == .niedrigeLatenz)
        #expect(a.arbeitsgroesse(fuer: .niedrigeLatenz, dvd) == nil)
        // HDR: niedrigeLatenz hat nur 8 Bit, auch in 720p
        #expect(a.wahl(GlaettungsQuelle(breite: 1920, hoehe: 1080, fps: 23.976, hdr: true)).modus == .aus)
        // 2160p nicht auf 720p
        #expect(a.wahl(GlaettungsQuelle(breite: 3840, hoehe: 2160, fps: 23.976)).modus == .aus)
    }

    /// Laeuft niedrigeLatenz in 1080p (Mac), bleibt es bei der Quellgroesse; ohne eigene 720p-Zeile (alte Probe) keine
    /// Arbeitsgroesse; eine laufende Messung ueber der Grenze sperrt auch die Arbeitsgroesse
    @Test func nurWennVollNichtGeht() {
        var p = Self.ipad
        p.eintraege[4] = E(modus: "niedrigeLatenz", klasse: "1080p", lauffaehig: true, echtzeit24: true, msMittel: 18, aufrufe: 30, pixelformat: "420v")
        #expect(GlaettungsAutomatik(plattform: .iOS, probe: p).arbeitsgroesse(fuer: .niedrigeLatenz, Self.film1080) == nil)
        p = Self.ipad
        p.eintraege.remove(at: 6)
        #expect(GlaettungsAutomatik(plattform: .iOS, probe: p).wahl(Self.film1080).modus == .aus)
        p = Self.ipad
        p.eintraege[6].msLaufend = 45
        p.eintraege[6].msLaufendDatum = Date()
        p.eintraege[6].msLaufendBoot = GlaettungsMesslauf.geraetStart
        #expect(GlaettungsAutomatik(plattform: .iOS, probe: p).wahl(Self.film1080).modus == .aus)
    }

    @Test func arbeitsmass() {
        #expect(BildratenWandler.arbeitsmass(breite: 1920, hoehe: 1080, klasse: .p720)! == (1280, 720))
        // Scope 2,40:1 behaelt das Verhaeltnis, gerade Zahlen
        #expect(BildratenWandler.arbeitsmass(breite: 1920, hoehe: 800, klasse: .p720)! == (1280, 534))
        #expect(BildratenWandler.arbeitsmass(breite: 1440, hoehe: 1080, klasse: .p720)! == (960, 720))
        #expect(BildratenWandler.arbeitsmass(breite: 1280, hoehe: 720, klasse: .p720) == nil)
        #expect(BildratenWandler.arbeitsmass(breite: 720, hoehe: 576, klasse: .p720) == nil)
    }

    /// Wandler mit Attrappe statt Prozessor: der Prozessor bekommt das Paar in 720p, alle Ausgabebilder sind 1080p
    /// (Zwischenbilder vergroessert, Originale unveraendert)
    @Test func wandlerVerkleinertUndVergroessert() async throws {
        final class Groessen: @unchecked Sendable {
            let lock = NSLock()
            var eingang: Set<String> = []
            var ziele: Set<String> = []
            var aufrufe = 0
        }
        let g = Groessen()
        @Sendable func mass(_ p: CVPixelBuffer) -> String { "\(CVPixelBufferGetWidth(p))x\(CVPixelBufferGetHeight(p))" }
        let attrappe: BildratenWandler.ProzessorAttrappe = { a, b, ziele, fertig in
            g.lock.withLock {
                g.aufrufe += 1
                g.eingang.formUnion([mass(a), mass(b)])
                g.ziele.formUnion(ziele.map(mass))
            }
            // Zwischenbild grau fuellen (420v), damit die Vergroesserung etwas zu tun hat
            for z in ziele {
                CVPixelBufferLockBaseAddress(z, [])
                memset(CVPixelBufferGetBaseAddressOfPlane(z, 0), 100, CVPixelBufferGetBytesPerRowOfPlane(z, 0) * CVPixelBufferGetHeight(z))
                memset(CVPixelBufferGetBaseAddressOfPlane(z, 1), 128, CVPixelBufferGetBytesPerRowOfPlane(z, 1) * CVPixelBufferGetHeight(z) / 2)
                CVPixelBufferUnlockBaseAddress(z, [])
            }
            fertig(nil)
        }
        let bilder = try HaengerTests.h264(anzahl: 48, w: 1920, h: 1080)
        let fd = try #require(CMSampleBufferGetFormatDescription(bilder[0]))
        let format = VideoFormat(formatDescription: fd, codecType: kCMVideoCodecType_H264, configuration: nil, colourSource: .none,
                                 masteringSource: .none, lightLevelSource: .none,
                                 dimensions: CMVideoFormatDescriptionGetDimensions(fd), frameRate: 24000.0 / 1001)
        let w = try BildratenWandler(format: format, modus: .niedrigeLatenz, arbeitsgroesse: .p720, attrappe: attrappe)
        #expect(w.arbeitsgroesse == .p720)
        var ausgabe: [CMSampleBuffer] = []
        try await HaengerTests.fahre(w, bilder, ausgabe: &ausgabe)
        try await HaengerTests.abschliessen(w, ausgabe: &ausgabe)
        let s = w.statistik
        let aus = Set(ausgabe.compactMap { CMSampleBufferGetImageBuffer($0).map(mass) })
        print("ARBEITSGROESSE: \(g.aufrufe) Aufrufe, Eingang \(g.eingang), Ziele \(g.ziele), Ausgabe \(aus) in \(ausgabe.count) Bildern, "
              + "\(s.zwischenbilder) Zwischenbilder, \(s.arbeitsgroesse ?? "-")")
        #expect(g.aufrufe > 10)
        #expect(g.eingang == ["1280x720"], "Paar fuer den Prozessor verkleinert")
        #expect(g.ziele == ["1280x720"])
        #expect(aus == ["1920x1080"], "alle Ausgabebilder in Quellgroesse")
        #expect(s.zwischenbilder > 40)
        #expect(s.arbeitsgroesse == "1280x720 statt 1920x1080")
        #expect(HaengerTests.monoton(ausgabe))
        // Ohne Arbeitsgroesse (oder bei hoheQualitaet) bleibt alles wie bisher
        let ohne = try BildratenWandler(format: format, modus: .niedrigeLatenz, attrappe: attrappe)
        #expect(ohne.arbeitsgroesse == nil && ohne.statistik.arbeitsgroesse == nil)
        w.invalidate(); ohne.invalidate()
    }
}

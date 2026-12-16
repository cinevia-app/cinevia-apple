import CoreMedia
import CoreVideo
import Foundation
import Testing
import VideoToolbox
@testable import CineviaEngine

/// Auftrag Engine 33, Punkt 2: 2160p-Quellen mit Glaettung in Arbeitsgroesse 1080p bzw. 720p. Die Probe misst dafuer eigene
/// Zeilen ("2160p@1080p", "2160p@720p") mit Verkleinern und Hochskalieren; die Automatik waehlt daraus wie bei 1080p, der
/// Wandler zeigt die Originale in voller Groesse und skaliert die Zwischenbilder hoch; der Speicherrahmen haelt 4K knapp.
@Suite("4K-Quellen in Arbeitsgroesse", .serialized)
struct VierKArbeitsgroesseTests {
    typealias E = GlaettungsProbeErgebnis.Eintrag
    static let uhd24 = GlaettungsQuelle(breite: 3840, hoehe: 2160, fps: 23.976)

    /// Apple TV 4K (A15) nach Befund 11 (1080p 81,2 ms, 2160p nicht lauffaehig, 720p 21,8 ms), dazu die neuen Zeilen mit
    /// einer angenommenen Skalierung von 5 ms je Paar
    static let appleTV = GlaettungsProbeErgebnis(geraet: "AppleTV14,1", system: "27.2", eintraege: [
        E(modus: "niedrigeLatenz", klasse: "1080p", lauffaehig: true, echtzeit24: false, msMittel: 81.2, aufrufe: 24, pixelformat: "420v"),
        E(modus: "niedrigeLatenz", klasse: "2160p", lauffaehig: false, grund: "hoechstens 2073600 Bildpunkte"),
        E(modus: "niedrigeLatenz", klasse: "720p", lauffaehig: true, echtzeit24: true, msMittel: 21.8, aufrufe: 24, pixelformat: "420v"),
        E(modus: "niedrigeLatenz", klasse: "2160p@1080p", pixelformat: "420v", grund: "nicht gemessen: 1080p schon ohne Skalierung 81.2 ms je Paar"),
        E(modus: "niedrigeLatenz", klasse: "2160p@720p", lauffaehig: true, echtzeit24: true, msMittel: 26.8, aufrufe: 24, pixelformat: "420v"),
    ])

    /// Mac (Befund 206b016: hoheQualitaet 1080p 30,9 ms, 2160p 80,5 ms) mit den neuen Zeilen
    static let mac = GlaettungsProbeErgebnis(geraet: "Mac15,7", system: "27.2", eintraege: [
        E(modus: "hoheQualitaet", klasse: "1080p", lauffaehig: true, echtzeit24: true, msMittel: 30.9, aufrufe: 24, pixelformat: "RGhA", zehnBit: true),
        E(modus: "hoheQualitaet", klasse: "2160p", lauffaehig: true, echtzeit24: false, msMittel: 80.5, aufrufe: 24, pixelformat: "RGhA", zehnBit: true),
        E(modus: "hoheQualitaet", klasse: "720p", lauffaehig: true, echtzeit24: true, msMittel: 14.0, aufrufe: 24, pixelformat: "RGhA", zehnBit: true),
        E(modus: "hoheQualitaet", klasse: "2160p@1080p", lauffaehig: true, echtzeit24: true, msMittel: 34.0, aufrufe: 24, pixelformat: "RGhA", zehnBit: true),
        E(modus: "hoheQualitaet", klasse: "2160p@720p", lauffaehig: true, echtzeit24: true, msMittel: 18.5, aufrufe: 24, pixelformat: "RGhA", zehnBit: true),
        E(modus: "niedrigeLatenz", klasse: "1080p", lauffaehig: false, grund: "Prozessor scheitert"),
        E(modus: "niedrigeLatenz", klasse: "2160p", lauffaehig: false, grund: "hoechstens 2073600 Bildpunkte"),
        E(modus: "niedrigeLatenz", klasse: "720p", lauffaehig: false, grund: "Prozessor scheitert"),
    ])

    @Test func appleTVWaehlt720pFuer4K() {
        let a = GlaettungsAutomatik(plattform: .tvOS, probe: Self.appleTV)
        for fps in [23.976, 24.0] {
            let q = GlaettungsQuelle(breite: 3840, hoehe: 2160, fps: fps)
            let w = a.wahl(q)
            #expect(w.modus == .niedrigeLatenz, "\(w.grund)")
            #expect(w.grund.hasPrefix("niedrigeLatenz 2160p in Arbeitsgroesse 720p (Zwischenbilder hochskaliert"), "\(w.grund)")
            #expect(a.arbeitsgroesse(fuer: .niedrigeLatenz, q) == .p720)
        }
        // Scope (3840x1600) liegt auch in 2160p
        #expect(a.arbeitsgroesse(fuer: .niedrigeLatenz, GlaettungsQuelle(breite: 3840, hoehe: 1600, fps: 23.976)) == .p720)
        // HDR: niedrigeLatenz haelt nur 8 Bit, auch in Arbeitsgroesse (wie bei 1080p)
        let hdr = a.wahl(GlaettungsQuelle(breite: 3840, hoehe: 2160, fps: 23.976, hdr: true))
        #expect(hdr.modus == .aus, "\(hdr.grund)")
        #expect(hdr.grund.contains("nur 8 Bit"), "\(hdr.grund)")
        // Testbetrieb: HDR mit 8-Bit-Zwischenbildern nur in Arbeitsgroesse aus 2160p (1080p-HDR bleibt aus)
        GlaettungsAutomatik.hdrAchtBitInArbeitsgroesse = true
        defer { GlaettungsAutomatik.hdrAchtBitInArbeitsgroesse = false }
        let test = a.wahl(GlaettungsQuelle(breite: 3840, hoehe: 2160, fps: 23.976, hdr: true))
        #expect(test.modus == .niedrigeLatenz && test.grund.contains("Zwischenbilder 8 Bit, Originale 10 Bit"), "\(test.grund)")
        #expect(a.wahl(GlaettungsQuelle(breite: 1920, hoehe: 1080, fps: 23.976, hdr: true)).modus == .aus)
        // Dolby Vision nie, 50p nie
        #expect(a.wahl(GlaettungsQuelle(breite: 3840, hoehe: 2160, fps: 23.976, dolbyVision: true)).modus == .aus)
        #expect(a.wahl(GlaettungsQuelle(breite: 3840, hoehe: 2160, fps: 50)).modus == .aus)
        // 1080p unveraendert: 720p-Zeile ohne Skalierung
        #expect(a.arbeitsgroesse(fuer: .niedrigeLatenz, GlaettungsQuelle(breite: 1920, hoehe: 1080, fps: 23.976)) == .p720)
    }

    /// Ohne die neuen Zeilen (Probe Version 3) keine Glaettung fuer 4K, mit Grund; zu langsame Zeile ebenso
    @Test func ohneZeileKeine4KGlaettung() {
        var p = Self.appleTV
        p.eintraege.removeAll { $0.klasse.contains("@") }
        let w = GlaettungsAutomatik(plattform: .tvOS, probe: p).wahl(Self.uhd24)
        #expect(w.modus == .aus)
        #expect(w.grund.contains("2160p@720p nicht geprobt"), "\(w.grund)")
        p = Self.appleTV
        p.eintraege[4].msMittel = 39
        let l = GlaettungsAutomatik(plattform: .tvOS, probe: p).wahl(Self.uhd24)
        #expect(l.modus == .aus)
        #expect(l.grund.contains("niedrigeLatenz 2160p@720p: 39.0 ms je Paar, Grenze 37.5 ms"), "\(l.grund)")
        #expect(l.grund.contains("2160p@1080p: nicht gemessen"), "\(l.grund)")
    }

    /// Mac: hoheQualitaet in Arbeitsgroesse; 1080p ueber der Reserve (34 ms > 29,2 ms), 720p mit Reserve -> 720p.
    /// HDR geht (RGhA haelt 10 Bit). Laufende Messung der Zeile 2160p@720p ueber der Grenze -> 1080p in Echtzeit.
    @Test func macHoheQualitaetInArbeitsgroesse() {
        let a = GlaettungsAutomatik(plattform: .macOS, probe: Self.mac)
        let w = a.wahl(Self.uhd24)
        #expect(w.modus == .hoheQualitaet, "\(w.grund)")
        #expect(a.arbeitsgroesse(fuer: .hoheQualitaet, Self.uhd24) == .p720)
        let hdr = a.wahl(GlaettungsQuelle(breite: 3840, hoehe: 2160, fps: 23.976, hdr: true))
        #expect(hdr.modus == .hoheQualitaet, "\(hdr.grund)")
        #expect(hdr.grund.contains("HDR mit 10 Bit"))
        var p = Self.mac
        p.eintraege[3].msMittel = 26
        #expect(GlaettungsAutomatik(plattform: .macOS, probe: p).arbeitsgroesse(fuer: .hoheQualitaet, Self.uhd24) == .p1080,
                "1080p mit Reserve geht vor")
        p = Self.mac
        p.eintraege[4].msLaufend = 40
        p.eintraege[4].msLaufendDatum = Date()
        p.eintraege[4].msLaufendBoot = GlaettungsMesslauf.geraetStart
        #expect(GlaettungsAutomatik(plattform: .macOS, probe: p).arbeitsgroesse(fuer: .hoheQualitaet, Self.uhd24) == .p1080)
        // 1080p-Quellen behalten hoheQualitaet in voller Groesse (keine Arbeitsgroesse fuer hoheQualitaet aus 1080p)
        #expect(a.arbeitsgroesse(fuer: .hoheQualitaet, GlaettungsQuelle(breite: 1920, hoehe: 1080, fps: 23.976)) == nil)
    }

    @Test func zeilen() {
        #expect(Bildklasse.p2160.zeile(arbeit: .p720) == "2160p@720p")
        #expect(Bildklasse.p2160.zeile(arbeit: nil) == "2160p")
        #expect(Bildklasse.p1080.zeile(arbeit: .p720) == "720p")
        #expect(Self.appleTV.eintrag(.niedrigeLatenz, zeile: "2160p@720p")?.msMittel == 26.8)
        #expect(Self.appleTV.eintrag(.niedrigeLatenz, zeile: "720p")?.msMittel == 21.8)
        #expect(BildratenWandler.arbeitsmass(breite: 3840, hoehe: 2160, klasse: .p1080)! == (1920, 1080))
        #expect(BildratenWandler.arbeitsmass(breite: 3840, hoehe: 2160, klasse: .p720)! == (1280, 720))
        #expect(BildratenWandler.arbeitsmass(breite: 3840, hoehe: 1600, klasse: .p720)! == (1280, 534))
        // Probe-Ergebnis ohne msSkalierung (Version 3) laesst sich weiter lesen
        let alt = #"{"modus":"niedrigeLatenz","klasse":"720p","lauffaehig":true,"echtzeit24":true,"aufrufe":24,"fehler":0,"zehnBit":false}"#
        #expect((try? JSONDecoder().decode(E.self, from: Data(alt.utf8)))?.msSkalierung == nil)
    }

    /// Speicherrahmen: 1080p bleibt bei 16 Bildern und 400 ms, 4K wird knapper, HDR noch knapper
    @Test func speicherRahmen() {
        let mb = { (w: Int, h: Int, f: OSType) in Double(w * h) * BildratenWandler.bytesJePunkt(f) / 1_048_576 }
        let hd = BildratenWandler.speicherRahmen(bildMB: mb(1920, 1080, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange), rate: 59.94, vorlaufS: 0.4)
        #expect(hd.ausgabe == 16 && hd.vorlaufS == 0.4)
        let uhd = BildratenWandler.speicherRahmen(bildMB: mb(3840, 2160, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange), rate: 59.94, vorlaufS: 0.4)
        let hdr = BildratenWandler.speicherRahmen(bildMB: mb(3840, 2160, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange), rate: 59.94, vorlaufS: 0.4)
        print("RAHMEN 4K 420v: \(uhd), 4K x420: \(hdr)")
        #expect(uhd.ausgabe == 9 && abs(uhd.vorlaufS - 0.3) < 0.01)
        #expect(hdr.ausgabe == 6 && hdr.vorlaufS == 0.2)
        // Zusammen hoechstens rund der Rahmen (beim Mindestvorlauf darueber)
        #expect((Double(uhd.ausgabe) + uhd.vorlaufS * 59.94) * mb(3840, 2160, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) < 330)
    }

    /// Synthetische 2160p-Datei durch den Wandler (Attrappe statt Prozessor): Paar in 1280x720 bzw. 1920x1080 (beide Modi),
    /// alle Ausgabebilder 3840x2160, Speicherrahmen gesetzt, Zeit je Paar mit Skalierung gemessen, Speicher gezaehlt
    @Test(arguments: [(Glaettung.niedrigeLatenz, Bildklasse.p720), (.hoheQualitaet, .p1080)])
    func wandler4K(_ modus: Glaettung, _ arbeit: Bildklasse) async throws {
        final class Groessen: @unchecked Sendable {
            let lock = NSLock()
            var eingang: Set<String> = []
            var aufrufe = 0
        }
        let g = Groessen()
        @Sendable func mass(_ p: CVPixelBuffer) -> String { "\(CVPixelBufferGetWidth(p))x\(CVPixelBufferGetHeight(p))" }
        let attrappe: BildratenWandler.ProzessorAttrappe = { a, b, ziele, fertig in
            g.lock.withLock { g.aufrufe += 1; g.eingang.formUnion([mass(a), mass(b)]) }
            for z in ziele { BildratenWandler.kopieren(b, z) }
            fertig(nil)
        }
        let bilder = try HaengerTests.h264(anzahl: 48, w: 3840, h: 2160)
        let fd = try #require(CMSampleBufferGetFormatDescription(bilder[0]))
        let format = VideoFormat(formatDescription: fd, codecType: kCMVideoCodecType_H264, configuration: nil, colourSource: .none,
                                 masteringSource: .none, lightLevelSource: .none,
                                 dimensions: CMVideoFormatDescriptionGetDimensions(fd), frameRate: 24000.0 / 1001)
        let grund = BildratenWandler.speicherMB()
        let w = try BildratenWandler(format: format, modus: modus, arbeitsgroesse: arbeit, attrappe: attrappe)
        #expect(w.arbeitsgroesse == arbeit)
        // Ausgabe nicht sammeln (4K: 12 MB je Bild), nur Groessen und Hoechststand des Speichers
        var aus: Set<String> = [], formate: Set<String> = [], n = 0, spitze = 0.0, spitzeSt: BildratenWandler.Statistik?
        func abholen() {
            while let o = w.dequeue() {
                n += 1
                if let pb = CMSampleBufferGetImageBuffer(o) {
                    aus.insert(mass(pb)); formate.insert(DecoderProbe.fourCC(CVPixelBufferGetPixelFormatType(pb)))
                }
            }
        }
        for sb in bilder {
            let bis = Date().addingTimeInterval(30)
            while !w.isReadyForMoreMediaData {
                abholen()
                try #require(Date() < bis, "Wandler nimmt seit 30 s nichts an")
                try await Task.sleep(for: .milliseconds(1))
            }
            w.submit(sb)
            abholen()
            let mb = BildratenWandler.speicherMB() - grund
            if mb > spitze { spitze = mb; spitzeSt = w.statistik }
        }
        w.finish()
        let bis = Date().addingTimeInterval(30)
        while !w.isDrained { abholen(); try #require(Date() < bis); try await Task.sleep(for: .milliseconds(2)) }
        abholen()
        let s = w.statistik
        let halter = (spitzeSt?.speicher.halter ?? []).map { "\($0.name) \($0.anzahl) \(String(format: "%.0f", $0.mb)) MB" }
        print("VIERK \(modus.rawValue) \(arbeit.rawValue): \(g.aufrufe) Aufrufe, Eingang \(g.eingang), Ausgabe \(aus) \(formate) in \(n) Bildern, "
              + "\(s.zwischenbilder) Zwischenbilder, \(s.arbeitsgroesse ?? "-"), \(s.hochskalierung ?? "-"), Rahmen \(s.ausgabeGrenze)/\(s.vorlaufMs) ms "
              + "(\(s.bildMB) MB je Bild), Eingang \(s.eingangMsMittel) ms, Hochskalieren \(s.kompaktMsMittel) ms, je Paar mit Skalierung "
              + "\(s.msJePaarMitSkalierung ?? -1) ms, Speicher Spitze \(String(format: "%.0f", spitze)) MB ueber dem Grund, Halter \(halter)")
        let (pw, ph) = try #require(BildratenWandler.arbeitsmass(breite: 3840, hoehe: 2160, klasse: arbeit))
        #expect(g.aufrufe > 10)
        #expect(g.eingang == ["\(pw)x\(ph)"], "Paar in Arbeitsgroesse")
        #expect(aus == ["3840x2160"], "Originale und Zwischenbilder in voller Groesse")
        #expect(formate == ["420v"], "Zwischenbilder im Format der Originale")
        #expect(s.zwischenbilder > 40)
        #expect(s.quelle == "3840x2160")
        #expect(s.hochskalierung?.hasPrefix("\(pw)x\(ph) -> 3840x2160") == true)
        #expect(s.ausgabeGrenze == 9 && s.vorlaufMs == 300)
        #expect((s.msJePaarMitSkalierung ?? 0) >= s.prozessorMsMittel)
        #expect(s.kompaktBilder >= s.zwischenbilder, "jedes Zwischenbild hochskaliert")
        #expect(s.prozessorFehler == 0)
        w.invalidate()
    }
}

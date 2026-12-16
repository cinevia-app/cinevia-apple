import CoreMedia
import CoreVideo
import Foundation
import Testing
import VideoToolbox
@testable import CineviaEngine

/// HDR auf dem kompakten Weg (Auftrag Engine 22, Punkt 3): x420 (10 Bit 4:2:0) als Decoder-Format und vor der
/// Warteschlange statt RGhA, Farbe und Dynamik unveraendert.
@Suite("HDR auf dem kompakten Weg", .serialized)
struct HDRKompaktTests {
    static let x420 = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange

    static func hdrAngaben(_ pb: CVPixelBuffer) {
        CVBufferSetAttachment(pb, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
    }

    /// x420 mit festen 10-Bit-Codes (Videobereich), Angaben BT.2020/PQ
    static func x420Bild(y: UInt16, cb: UInt16, cr: UInt16, w: Int = 1920, h: Int = 1080) throws -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, x420, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
        let p = try #require(pb)
        CVPixelBufferLockBaseAddress(p, [])
        // x420: 10 Bit in den oberen Bits eines 16-Bit-Worts
        let yz = CVPixelBufferGetBytesPerRowOfPlane(p, 0), cz = CVPixelBufferGetBytesPerRowOfPlane(p, 1)
        for zeile in 0..<h {
            let z = (CVPixelBufferGetBaseAddressOfPlane(p, 0)! + zeile * yz).assumingMemoryBound(to: UInt16.self)
            for x in 0..<w { z[x] = y << 6 }
        }
        for zeile in 0..<(h / 2) {
            let z = (CVPixelBufferGetBaseAddressOfPlane(p, 1)! + zeile * cz).assumingMemoryBound(to: UInt16.self)
            for x in 0..<(w / 2) { z[2 * x] = cb << 6; z[2 * x + 1] = cr << 6 }
        }
        CVPixelBufferUnlockBaseAddress(p, [])
        hdrAngaben(p)
        return p
    }

    /// R'G'B' (PQ-kodiert) aus 10-Bit-Codes nach BT.2020 NCL, Videobereich
    static func erwartet(y: UInt16, cb: UInt16, cr: UInt16) -> (Double, Double, Double) {
        let yy = (Double(y) - 64) / 876, u = (Double(cb) - 512) / 896, v = (Double(cr) - 512) / 896
        return (yy + 1.4746 * v, yy - 0.16455 * u - 0.57135 * v, yy + 1.8814 * u)
    }

    /// Formatbeschreibung HEVC 10 Bit HDR (BT.2020, Mastering und CLL wie Testdaten/hevc10_hdr10_…)
    static func hdrFormat(transfer: CFString = kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ, bits: Int = 10) throws -> VideoFormat {
        let ext: [String: Any] = [
            kCMFormatDescriptionExtension_TransferFunction as String: transfer,
            kCMFormatDescriptionExtension_ColorPrimaries as String: kCMFormatDescriptionColorPrimaries_ITU_R_2020,
            kCMFormatDescriptionExtension_YCbCrMatrix as String: kCMFormatDescriptionYCbCrMatrix_ITU_R_2020,
            kCMFormatDescriptionExtension_BitsPerComponent as String: bits,
            kCMFormatDescriptionExtension_MasteringDisplayColorVolume as String: Data(repeating: 1, count: 24),
            kCMFormatDescriptionExtension_ContentLightLevelInfo as String: Data([0x03, 0xe8, 0x01, 0x90])]
        var f: CMFormatDescription?
        CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_HEVC, width: 1920, height: 1080,
                                       extensions: ext as CFDictionary, formatDescriptionOut: &f)
        let fd = try #require(f)
        return VideoFormat(formatDescription: fd, codecType: kCMVideoCodecType_HEVC, configuration: nil, colourSource: .container,
                           masteringSource: .container, lightLevelSource: .container,
                           dimensions: CMVideoFormatDescriptionGetDimensions(fd), frameRate: 23.976)
    }

    static let farben: [(UInt16, UInt16, UInt16)] = [(500, 512, 512), (700, 400, 600), (300, 600, 450), (900, 512, 512),
                                                     (64, 512, 512), (940, 512, 512)]

    /// Eingang: x420 -> RGhA behaelt die PQ-Kodierung (keine Linearisierung, keine Tonabbildung)
    @Test func eingangX420NachRGhA() throws {
        let e = try #require(KompaktEingang(zielAttribute: KompaktEingangTests.rghaAttribute, quellFormat: Self.x420))
        var groesste = 0.0
        for (y, cb, cr) in Self.farben {
            let q = try Self.x420Bild(y: y, cb: cb, cr: cr)
            let z = try #require(e.fuerProzessor(q))
            #expect(CVPixelBufferGetPixelFormatType(z) == kCVPixelFormatType_64RGBAHalf)
            let (r, g, b) = KompaktEingangTests.rgb(z)
            let (er, eg, eb) = Self.erwartet(y: y, cb: cb, cr: cr)
            groesste = max(groesste, abs(r - er), abs(g - eg), abs(b - eb))
            print(String(format: "HDR EINGANG x420 %d/%d/%d -> RGhA %.4f %.4f %.4f, erwartet %.4f %.4f %.4f", y, cb, cr, r, g, b, er, eg, eb))
            let tf = CVBufferCopyAttachment(z, kCVImageBufferTransferFunctionKey, nil) as? String
            #expect(tf == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String), "PQ bleibt am RGhA-Puffer")
        }
        // Ein 10-Bit-Schritt ist 1/876 = 0,00114; Half-Float hat bei 1,0 eine Aufloesung von 0,001
        print(String(format: "HDR EINGANG groesste Abweichung %.5f", groesste))
        #expect(groesste < 0.002)
        #expect(e.zustand.format == "x420" && e.zustand.fehler == 0)
    }

    /// RGhA-Bild (PQ-kodierte Werte) mit den Angaben einer HDR10-Quelle
    static func rghaHDR(r: Float, g: Float, b: Float) throws -> CVPixelBuffer {
        let p = try KompaktAusgabeTests.rgha(1920, 1080, r: r, g: g, b: b)
        hdrAngaben(p)
        CVBufferSetAttachment(p, kCVImageBufferMasteringDisplayColorVolumeKey, Data(repeating: 1, count: 24) as CFData, .shouldPropagate)
        CVBufferSetAttachment(p, kCVImageBufferContentLightLevelInfoKey, Data([0x03, 0xe8, 0x01, 0x90]) as CFData, .shouldPropagate)
        return p
    }

    /// Ausgabe: RGhA -> x420 vor der Warteschlange und zurueck; Abweichung in der Groessenordnung eines 10-Bit-Schritts,
    /// Farbangaben (BT.2020, PQ) und HDR-Angaben (Mastering, CLL) am x420-Puffer
    @Test func ausgabeRGhANachX420UndZurueck() throws {
        let format = try Self.hdrFormat()
        #expect(KompaktAusgabe.grund(fuer: format, quellFormat: kCVPixelFormatType_64RGBAHalf) == nil, "HDR10 kompakt")
        #expect(KompaktAusgabe.zielFormat(fuer: format) == Self.x420)
        let k = try #require(KompaktAusgabe(breite: 1920, hoehe: 1080, formatDescription: format.formatDescription,
                                            zielFormat: KompaktAusgabe.zielFormat(fuer: format)))
        let e = try #require(KompaktEingang(zielAttribute: KompaktEingangTests.rghaAttribute, quellFormat: Self.x420))
        var groesste = 0.0
        for (r0, g0, b0) in [(Float(0.5), Float(0.5), Float(0.5)), (0.75, 0.58, 0.40), (0.20, 0.35, 0.62), (0.95, 0.10, 0.10), (0.0, 0.0, 0.0)] {
            let q = try Self.rghaHDR(r: r0, g: g0, b: b0)
            let x = try #require(k.wandle(q))
            #expect(CVPixelBufferGetPixelFormatType(x) == Self.x420)
            #expect(CVBufferCopyAttachment(x, kCVImageBufferTransferFunctionKey, nil) as? String == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String))
            #expect(CVBufferCopyAttachment(x, kCVImageBufferColorPrimariesKey, nil) as? String == (kCVImageBufferColorPrimaries_ITU_R_2020 as String))
            #expect(CVBufferCopyAttachment(x, kCVImageBufferYCbCrMatrixKey, nil) as? String == (kCVImageBufferYCbCrMatrix_ITU_R_2020 as String))
            #expect(CVBufferCopyAttachment(x, kCVImageBufferMasteringDisplayColorVolumeKey, nil) != nil, "Mastering wandert mit")
            #expect(CVBufferCopyAttachment(x, kCVImageBufferContentLightLevelInfoKey, nil) != nil, "CLL wandert mit")
            let z = try #require(e.fuerProzessor(x))
            let (r, g, b) = KompaktEingangTests.rgb(z)
            groesste = max(groesste, abs(r - Double(r0)), abs(g - Double(g0)), abs(b - Double(b0)))
            print(String(format: "HDR AUSGABE RGhA %.3f %.3f %.3f -> x420 -> RGhA %.4f %.4f %.4f", r0, g0, b0, r, g, b))
        }
        print(String(format: "HDR AUSGABE groesste Abweichung %.5f", groesste))
        // Hin und zurueck zwei Quantisierungen (10 Bit) und Chroma-Unterabtastung (einfarbig: ohne Wirkung)
        #expect(groesste < 0.004)
        #expect(k.zustand.format == "x420" && k.zustand.fehler == 0)
    }

    @Test func welchesMaterialKompakt() throws {
        let rgha = kCVPixelFormatType_64RGBAHalf
        #expect(KompaktEingang.grund(fuer: try Self.hdrFormat(), quellFormat: rgha) == nil, "HDR10 kompakt")
        #expect(KompaktEingang.grund(fuer: try Self.hdrFormat(transfer: kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG),
                                     quellFormat: rgha) == nil, "HLG kompakt")
        #expect(KompaktEingang.decoderFormat(fuer: try Self.hdrFormat()) == Self.x420)
        #expect(KompaktEingang.grund(fuer: try Self.hdrFormat(bits: 12), quellFormat: rgha) != nil, "12 Bit bleibt RGhA")
        #expect(KompaktAusgabe.grund(fuer: try Self.hdrFormat(bits: 12), quellFormat: rgha) != nil)
    }

    /// Echtes HDR10-Material (Testdaten): Decoder direkt nach RGhA gegen Decoder x420 und Wandlung; dieselben Werte
    @Test(.enabled(if: Testdaten.vorhanden, "Testdaten/ fehlt"))
    func echtesHDR10DecoderGegenKompakt() async throws {
        let d = try await MatroskaDemuxer.open(try FileByteSource(url: Testdaten.url("hevc10_hdr10_ac3_aac_eac3.mkv")))
        let spur = try #require(await d.tracks.first { $0.video != nil })
        let format = try VideoFormatFactory.make(for: spur)
        #expect(KompaktEingang.decoderFormat(fuer: format) == Self.x420)
        var proben: [CMSampleBuffer] = []
        while proben.count < 12, let p = try await d.nextPacket() {
            guard p.track == spur.number else { continue }
            proben.append(try SampleBufferFactory.video(p, format: format.formatDescription, frameDuration: spur.defaultDuration))
        }
        final class Sammler: @unchecked Sendable { var bilder: [Double: CVPixelBuffer] = [:]; let lock = NSLock() }
        func dekodiere(_ fmt: OSType) throws -> [Double: CVPixelBuffer] {
            var s: VTDecompressionSession?
            let attrs: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: fmt,
                                        kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary]
            VTDecompressionSessionCreate(allocator: nil, formatDescription: format.formatDescription, decoderSpecification: nil,
                                         imageBufferAttributes: attrs as CFDictionary, outputCallback: nil, decompressionSessionOut: &s)
            let session = try #require(s)
            let sammler = Sammler()
            for sb in proben {
                VTDecompressionSessionDecodeFrame(session, sampleBuffer: sb, flags: [], infoFlagsOut: nil) { st, _, pb, pts, _ in
                    if st == noErr, let pb { sammler.lock.withLock { sammler.bilder[pts.seconds] = pb } }
                }
            }
            VTDecompressionSessionWaitForAsynchronousFrames(session)
            VTDecompressionSessionInvalidate(session)
            return sammler.lock.withLock { sammler.bilder }
        }
        let direkt = try dekodiere(kCVPixelFormatType_64RGBAHalf)
        let kompakt = try dekodiere(Self.x420)
        let e = try #require(KompaktEingang(zielAttribute: KompaktEingangTests.rghaAttribute, quellFormat: Self.x420))
        var summe = 0.0, n = 0.0, groesste = 0.0, verglichen = 0
        for (pts, a) in direkt.sorted(by: { $0.key < $1.key }) {
            guard let x = kompakt[pts] else { continue }
            #expect(CVPixelBufferGetPixelFormatType(x) == Self.x420)
            let b = try #require(e.fuerProzessor(x))
            CVPixelBufferLockBaseAddress(a, .readOnly); CVPixelBufferLockBaseAddress(b, .readOnly)
            let za = CVPixelBufferGetBytesPerRow(a), zb = CVPixelBufferGetBytesPerRow(b)
            for y in stride(from: 1, to: 1080, by: 7) {
                let pa = (CVPixelBufferGetBaseAddress(a)! + y * za).assumingMemoryBound(to: Float16.self)
                let pb = (CVPixelBufferGetBaseAddress(b)! + y * zb).assumingMemoryBound(to: Float16.self)
                for x in stride(from: 1, to: 1920, by: 7) {
                    for c in 0..<3 {
                        let dif = abs(Double(pa[x * 4 + c]) - Double(pb[x * 4 + c]))
                        summe += dif; n += 1; groesste = max(groesste, dif)
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(a, .readOnly); CVPixelBufferUnlockBaseAddress(b, .readOnly)
            verglichen += 1
        }
        print(String(format: "HDR ECHT: %d Bilder verglichen, Abweichung im Mittel %.5f, groesste %.4f", verglichen, summe / max(n, 1), groesste))
        #expect(verglichen >= 8)
        #expect(summe / max(n, 1) < 0.002, "im Mittel unter einem 10-Bit-Schritt")
        // Einzelne Punkte an Kanten: Chroma-Interpolation von Decoder und Wandlung kann verschieden sein
        #expect(groesste < 0.1)
    }

    /// Der ganze Weg mit HDR10 (Testdaten, Prozessor-Attrappe): Decoder x420, RGhA nur fuer den Aufruf, Ausgabe x420 mit PQ
    @Test(.enabled(if: Testdaten.vorhanden, "Testdaten/ fehlt"))
    func wandlerMitHDR10() async throws {
        Zeitmessung.beobachten()
        let d = try await MatroskaDemuxer.open(try FileByteSource(url: Testdaten.url("hevc10_hdr10_ac3_aac_eac3.mkv")))
        let spur = try #require(await d.tracks.first { $0.video != nil })
        let format = try VideoFormatFactory.make(for: spur)
        var proben: [CMSampleBuffer] = []
        while proben.count < 72, let p = try await d.nextPacket() {
            guard p.track == spur.number else { continue }
            proben.append(try SampleBufferFactory.video(p, format: format.formatDescription, frameDuration: spur.defaultDuration))
        }
        let attrappe = HaengerTests.Attrappe(haengeBeim: nil)
        let w = try BildratenWandler(format: format, modus: .hoheQualitaet, attrappe: attrappe.prozessor)
        var ausgabe: [CMSampleBuffer] = []
        try await HaengerTests.fahre(w, proben, ausgabe: &ausgabe)
        let fluss = w.statistik
        try await HaengerTests.abschliessen(w, ausgabe: &ausgabe)
        let s = w.statistik
        let formate = Set(ausgabe.compactMap { CMSampleBufferGetImageBuffer($0) }.map { DecoderProbe.fourCC(CVPixelBufferGetPixelFormatType($0)) })
        let pq = ausgabe.compactMap { CMSampleBufferGetImageBuffer($0) }.allSatisfy {
            CVBufferCopyAttachment($0, kCVImageBufferTransferFunctionKey, nil) as? String == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
        }
        print("HDR WANDLER: Decoder \(s.decoderFormat), Eingang \(s.eingangAktiv) (\(s.eingangBilder) Bilder), Ausgabe \(s.kompaktFormat ?? "-") " +
              "aktiv \(s.kompaktAktiv), \(ausgabe.count) Bilder in \(formate.sorted()), alle PQ \(pq), Aufrufe \(attrappe.anzahl); " +
              "Halter im Fluss " + fluss.speicher.halter.map { "\($0.name) \($0.anzahl)/\($0.mb) (\($0.formate))" }.joined(separator: ", "))
        #expect(s.decoderFormat == "x420")
        #expect(s.eingangAktiv && s.eingangBilder > 0 && s.eingangFehler == 0)
        // Die kompakte Ausgabe schaltet sich selbst ab, wenn sie im Mittel zu langsam ist (`KompaktAusgabe.grenzeMs`, gegen
        // die Uhr). Auf einem ausgelasteten Rechner ist das richtig und wird nur ausgegeben (1q (8), 1x: Last 7 bis 160)
        let zuLangsam = !s.kompaktAktiv && (s.kompaktGrund ?? "").hasPrefix("zu langsam")
        if zuLangsam && Zeitmessung.ausgelastet {
            print("HDR WANDLER als Messung: \(s.kompaktGrund ?? "-"), \(Zeitmessung.lastText)")
            #expect(s.kompaktFehler == 0)
        } else {
            #expect(s.kompaktAktiv && s.kompaktFormat == "x420" && s.kompaktFehler == 0, "\(s.kompaktGrund ?? "-"), \(Zeitmessung.lastText)")
            #expect(formate == ["x420"], "alles vor der Warteschlange 10 Bit 4:2:0")
        }
        #expect(pq, "PQ an jedem Ausgabebild")
        #expect(ausgabe.count >= 170, "72 Quellbilder zu 59,94")
        #expect(HaengerTests.monoton(ausgabe))
    }
}

import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import CineviaEngine

/// Hard-Telecine: Logik mit erfundenen Halbbildern, dazu der ganze Weg mit den Dateien aus werkzeuge/testdateien-ntsc.sh
/// (nur macOS, VideoToolbox dekodiert MPEG-2 nur dort).
@Suite("Hard-Telecine")
struct TelecineTests {
    /// Bild 16×40: senkrechter Balken (Breite 4) an `x`, oberes Halbbild aus Filmbild `o`, unteres aus `u`
    static func bild(oben o: Int, unten u: Int) -> [UInt8] {
        var b = [UInt8](repeating: 30, count: 16 * 40)
        for y in 0..<40 {
            let x0 = (y & 1 == 0 ? o : u) * 3
            for x in x0..<min(16, x0 + 4) { b[y * 16 + x] = 220 }
        }
        return b
    }

    static func mitEbene<T>(_ b: [UInt8], _ f: (Telecine.Ebene) -> T) -> T {
        b.withUnsafeBufferPointer { f(Telecine.Ebene(basis: $0.baseAddress!, zeilenabstand: 16, breite: 16, hoehe: 40)) }
    }

    @Test func kammUndWahl() {
        // Folge AA BB BC CD DD (Filmbilder 0-3)
        let folge = [(0, 0), (1, 1), (1, 2), (2, 3), (3, 3)].map { Self.bild(oben: $0.0, unten: $0.1) }
        let kaemme = folge.map { b in Self.mitEbene(b) { Telecine.kamm(oben: $0, unten: $0) } }
        #expect(kaemme[0] == 0 && kaemme[1] == 0 && kaemme[4] == 0)
        #expect(kaemme[2] > 0 && kaemme[3] > 0, "BC und CD kaemmen: \(kaemme)")
        // BC: oberes B passt zum unteren Halbbild von BB (vorheriges)
        let wahl = Self.mitEbene(folge[2]) { e in
            Self.mitEbene(folge[1]) { v in
                Self.mitEbene(folge[3]) { n in
                    Telecine.waehle(eigen: Telecine.kamm(oben: e, unten: e), vorheriges: Telecine.kamm(oben: e, unten: v),
                                    naechstes: Telecine.kamm(oben: e, unten: n), mindest: 0)
                }
            }
        }
        #expect(wahl == .vorheriges)
        // glattes Bild bleibt beim eigenen Halbbild
        #expect(Telecine.waehle(eigen: 0, vorheriges: 0, naechstes: 0, mindest: 0) == .eigen)
    }

    @Test func erkennungRastetEinUndAus() {
        var e = Telecine.Erkennung()
        let telecine = [9000, 4000, 30, 4100, 3900], video = [4000, 4100, 3900, 4200, 4050], still = [5, 3, 4, 6, 2]
        #expect(e.zyklus(differenzen: telecine, kaemme: 2, bewegung: 100) == nil)   // erst einer
        #expect(e.zyklus(differenzen: telecine, kaemme: 2, bewegung: 100) == 2)     // eingerastet, Doppelbild an 2
        #expect(e.zyklus(differenzen: still, kaemme: 0, bewegung: 100) == 4)        // Standbild aendert nichts
        #expect(e.eingerastet)
        _ = e.zyklus(differenzen: video, kaemme: 0, bewegung: 100)
        _ = e.zyklus(differenzen: video, kaemme: 0, bewegung: 100)
        #expect(e.eingerastet)
        #expect(e.zyklus(differenzen: video, kaemme: 0, bewegung: 100) == nil)      // nach drei ohne: aus
        #expect(!e.eingerastet && e.telecineZyklen == 2)
    }

    #if os(macOS)
    struct Lauf {
        var statistik: UmkehrTelecine.Statistik
        var zeiten: [Double]
        /// Ausgabebilder mit deutlichem Kamm (ueber 1/60 der Stichproben; testsrc2 hat progressiv etwa 1/140 aus feinen
        /// Kanten, gekaemmte Bilder etwa 1/23)
        var gekaemmt: Int
        var eingabe: Int
        var kaemme: [Int]
        /// Unterschied jedes Ausgabebildes zu seinem Vorgaenger
        var differenzen: [Int]
    }

    static func lauf(_ name: String) async throws -> Lauf {
        let d = try await ProgramStreamDemuxer.open(try FileByteSource(url: Testdaten.url(name)))
        let t = try #require(await d.tracks.first { $0.kind == .video })
        let vf = try VideoFormatFactory.make(for: t)
        let weg = try UmkehrTelecine(format: vf)
        var zeiten: [Double] = [], gekaemmt = 0, eingabe = 0, kaemme: [Int] = [], differenzen: [Int] = []
        var vorher: CVPixelBuffer?
        func abholen() {
            while let sb = weg.dequeue() {
                zeiten.append(sb.presentationTimeStamp.seconds)
                if let pb = sb.imageBuffer {
                    CVPixelBufferLockBaseAddress(pb, .readOnly)
                    let p = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!.assumingMemoryBound(to: UInt8.self)
                    let e = Telecine.Ebene(basis: UnsafePointer(p), zeilenabstand: CVPixelBufferGetBytesPerRowOfPlane(pb, 0),
                                           breite: CVPixelBufferGetWidthOfPlane(pb, 0), hoehe: CVPixelBufferGetHeightOfPlane(pb, 0))
                    let k = Telecine.kamm(oben: e, unten: e)
                    kaemme.append(k)
                    if k * 60 > (e.breite / 4) * e.hoehe { gekaemmt += 1 }
                    if let v = vorher {
                        CVPixelBufferLockBaseAddress(v, .readOnly)
                        let q = CVPixelBufferGetBaseAddressOfPlane(v, 0)!.assumingMemoryBound(to: UInt8.self)
                        let f = Telecine.Ebene(basis: UnsafePointer(q), zeilenabstand: CVPixelBufferGetBytesPerRowOfPlane(v, 0),
                                               breite: e.breite, hoehe: e.hoehe)
                        differenzen.append(Telecine.differenz((e, e), (f, f)))
                        CVPixelBufferUnlockBaseAddress(v, .readOnly)
                    }
                    vorher = pb
                    CVPixelBufferUnlockBaseAddress(pb, .readOnly)
                }
            }
        }
        while let p = try await d.nextPacket() {
            guard p.track == t.number else { continue }
            eingabe += p.frames.count
            weg.submit(try SampleBufferFactory.video(p, format: vf.formatDescription, frameDuration: t.defaultDuration))
            while !weg.isReadyForMoreMediaData { abholen(); try await Task.sleep(for: .milliseconds(2)) }
            abholen()
        }
        weg.finish()
        abholen()
        return Lauf(statistik: weg.statistik, zeiten: zeiten, gekaemmt: gekaemmt, eingabe: eingabe, kaemme: kaemme, differenzen: differenzen)
    }

    static func abstaende(_ z: [Double]) -> [Double] { zip(z.dropFirst(), z).map { $0 - $1 } }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: Testdaten.url("ntsc_hardtelecine.vob").path)))
    func hardTelecineAls24p() async throws {
        let l = try await Self.lauf("ntsc_hardtelecine.vob")
        let a = Self.abstaende(l.zeiten)
        let film = a.filter { abs($0 - 1001.0 / 24000) < 0.002 }.count
        print("KAEMME hart: Median \(l.kaemme.sorted()[l.kaemme.count / 2]), nach dem Einrasten hoechstens \(l.kaemme.dropFirst(10).max() ?? 0)")
        print("TELECINE hart: \(l.eingabe) Bilder hinein, \(l.zeiten.count) heraus, 24p-Abstaende \(film) von \(a.count), gekaemmt \(l.gekaemmt), \(l.statistik)")
        #expect(l.statistik.eingerastet)
        #expect(l.statistik.decoderFehler == 0)
        #expect(abs(Double(l.zeiten.count) - Double(l.eingabe) * 0.8) < 12, "etwa vier von fuenf Bildern")
        #expect(Double(film) > Double(a.count) * 0.95, "Abstaende 1001/24000 s")
        #expect(a.allSatisfy { $0 > 0 }, "Zeiten steigen")
        // Kein Doppelbild nach dem Einrasten: jedes Bild unterscheidet sich vom vorigen etwa gleich stark
        let d = l.differenzen.dropFirst(10).sorted()
        print("DIFFERENZ hart: kleinste \(d.first ?? 0), Median \(d[d.count / 2])")
        #expect((d.first ?? 0) * 4 > d[d.count / 2], "kein Doppelbild in der Ausgabe")
        #expect(l.gekaemmt <= 4, "Kaemme nur vor dem Einrasten (zwei Zyklen, je zwei)")
        #expect(abs((l.zeiten.last! - l.zeiten.first!) - Double(l.eingabe - 1) * 1001 / 30000) < 0.2, "gleiche Laufzeit")
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: Testdaten.url("ntsc_halbbilder.vob").path)))
    func zeilensprungVideoBleibt() async throws {
        for name in ["ntsc_halbbilder.vob", "ntsc_2997.vob"] {
            let l = try await Self.lauf(name)
            print("KAEMME \(name): Median \(l.kaemme.sorted()[l.kaemme.count / 2]), hoechstens \(l.kaemme.max() ?? 0)")
            print("TELECINE \(name): \(l.eingabe) hinein, \(l.zeiten.count) heraus, \(l.statistik)")
            #expect(!l.statistik.eingerastet && l.statistik.weggelassen == 0, "\(name)")
            #expect(l.zeiten.count == l.eingabe, "\(name): alle Bilder")
            #expect(Self.abstaende(l.zeiten).allSatisfy { abs($0 - 1001.0 / 30000) < 0.002 }, "\(name): 29,97")
        }
    }
    #endif
}

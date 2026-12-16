import CoreMedia
import CoreVideo
@testable import CineviaEngine
import Testing

/// Schnitterkennung der Glaettung (Befund des Owners: Mischbilder an Schnitten). Synthetische Folgen: zwei Flaechen mit
/// Verlauf und einem bewegten Quadrat, Schnitte dazwischen, schnelle Bewegung, ein Blitz, eine Ueberblendung. Der Wandler
/// selbst braucht den Frame-Prozessor (nicht im VM, nicht im Simulator); geprueft wird, was er je Paar entscheidet und
/// was er dann an jeder Rasterzeit zeigt.
@Suite("Schnitterkennung der Glaettung")
struct SchnittTests {
    static let breite = 320, hoehe = 180

    /// Flaeche mit waagrechtem Verlauf (`grund` bis `grund + 0,3`) und einem hellen Quadrat an `x`
    static func bild(grund: Float, quadrat x: Int, seite: Int = 40, hell: Float = 0.95) -> Bildsignatur {
        Bildsignatur.aus(breite: breite, hoehe: hoehe) { px, py in
            if px >= x && px < x + seite && py >= 70 && py < 70 + seite { return hell }
            return grund + 0.3 * Float(px) / Float(breite)
        }
    }

    static func urteile(_ folge: [Bildsignatur]) -> [Schnitterkennung.Urteil] {
        var e = Schnitterkennung()
        return zip(folge, folge.dropFirst()).map { e.bewerte($0, $1) }
    }

    @Test func zweiSchnitteMitBewegungDazwischen() {
        // Einstellung A (dunkel, Quadrat nach rechts), Schnitt zu B (hell, nach links), Schnitt zu C (dunkel, grosses Quadrat)
        var folge: [Bildsignatur] = []
        for i in 0..<24 { folge.append(Self.bild(grund: 0.1, quadrat: 20 + i * 6)) }
        for i in 0..<24 { folge.append(Self.bild(grund: 0.55, quadrat: 260 - i * 6, hell: 0.05)) }
        for i in 0..<24 { folge.append(Self.bild(grund: 0.15, quadrat: 40 + i * 4, seite: 90)) }
        let u = Self.urteile(folge)
        // Paar i ist (i, i+1): die Schnitte liegen zwischen 23/24 und 47/48
        let wiederholt = u.indices.filter { u[$0].wiederholen }
        #expect(u[23] == .schnitt, "Schnitt A->B: \(u[23])")
        #expect(u[47] == .schnitt, "Schnitt B->C: \(u[47])")
        // sonst nur hoechstens ein Paar Nachlauf direkt nach einem Schnitt
        let uebrig = wiederholt.filter { $0 != 23 && $0 != 47 }
        #expect(uebrig.allSatisfy { [24, 48].contains($0) && u[$0] == .nachlauf }, "sonst wiederholt: \(uebrig.map { "\($0) \(u[$0])" })")
    }

    @Test func schnelleBewegungIstKeinSchnitt() {
        // grosses Quadrat, 30 Punkte je Bild (fast ein Zehntel der Breite): Werte hoch, aber gleichmaessig
        let folge = (0..<40).map { Self.bild(grund: 0.2, quadrat: ($0 * 30) % 260, seite: 80) }
        let u = Self.urteile(folge)
        #expect(u.filter(\.wiederholen).isEmpty, "schnelle Bewegung wiederholt:\(u.enumerated().filter { $0.1.wiederholen }.map { "\($0.0) \($0.1)" })")
    }

    @Test func blitzWirdWiederholtUndDanachInterpoliert() {
        // ein Bild um 0,2 heller (Blitz, Muendungsfeuer); davor und danach dieselbe ruhige Einstellung
        var folge = (0..<12).map { Self.bild(grund: 0.2, quadrat: 100 + $0 * 2) }
        folge[6] = Self.bild(grund: 0.4, quadrat: 112, hell: 1)
        let u = Self.urteile(folge)
        #expect(u[5].wiederholen, "in den Blitz: \(u[5])")
        #expect(u[6].wiederholen, "aus dem Blitz: \(u[6])")
        #expect(u[7] == .interpolieren && u[8] == .interpolieren, "danach wieder: \(u[7]) \(u[8])")
        #expect(u.enumerated().filter { $0.1.wiederholen }.map(\.0) == [5, 6], "\(u)")
    }

    @Test func ueberblendungBleibtInterpoliert() {
        // 24 Bilder von A nach B ueberblendet: jedes Paar aendert wenig, die Blende rechnet der Prozessor weich
        let a = Self.bild(grund: 0.1, quadrat: 40), b = Self.bild(grund: 0.55, quadrat: 220, hell: 0.05)
        var folge = (0..<8).map { _ in a }
        for i in 1...24 {
            let t = Float(i) / 24
            folge.append(Bildsignatur(bloecke: zip(a.bloecke, b.bloecke).map { $0 * (1 - t) + $1 * t },
                                      histogramm: zip(a.histogramm, b.histogramm).map { $0 * (1 - t) + $1 * t }))
        }
        folge += (0..<8).map { _ in b }
        let u = Self.urteile(folge)
        #expect(u.allSatisfy { $0 == .interpolieren }, "\(u.enumerated().filter { $0.1.wiederholen }.map { "\($0.0) \($0.1)" })")
    }

    @Test func nachDemSpulenOhneVorgeschichte() {
        var e = Schnitterkennung()
        let a = Self.bild(grund: 0.1, quadrat: 40), b = Self.bild(grund: 0.6, quadrat: 200, hell: 0.05)
        for _ in 0..<5 { _ = e.bewerte(a, a) }
        #expect(e.bewerte(a, b) == .schnitt)
        e.zuruecksetzen()
        #expect(!e.imSchnitt)
        #expect(e.median == e.schwellen.medianMin)
        // ohne Signatur (Format nicht lesbar): wie bisher interpolieren
        #expect(e.bewerte(nil, b) == .interpolieren)
    }

    /// An einem Schnitt zeigt jede Rasterzeit vor b das alte Bild; die Zeiten sind dieselben wie ohne Schnitt
    @Test func planAmSchnittWiederholtMitGleichemRaster() {
        let quelle = CMTime(value: 1001, timescale: 24000), aus = CMTime(value: 1001, timescale: 60000)
        let a = CMTimeMultiply(quelle, multiplier: 100), b = CMTimeMultiply(quelle, multiplier: 101)
        let zeiten = BildratenWandler.rasterzeiten(a: a, b: b, ausgabeDauer: aus)
        #expect(zeiten.count >= 2 && zeiten.count <= 3, "\(zeiten.count) Rasterzeiten je 23,976-Bild bei 59,94")
        let normal = BildratenWandler.plan(zeiten, wiederholen: false)
        let schnitt = BildratenWandler.plan(zeiten, wiederholen: true)
        #expect(normal.contains { if case .zwischen = $0.1 { return true } else { return false } }, "ohne Schnitt Zwischenbilder: \(normal)")
        #expect(schnitt.allSatisfy { $0.1 == .quelleA }, "am Schnitt nur das alte Bild: \(schnitt)")
        #expect(schnitt.map(\.0) == normal.map(\.0), "Raster unveraendert")
        // aufeinanderfolgende Intervalle ergeben ein lueckenloses Raster mit gleichen Abstaenden
        var alle: [CMTime] = []
        for k in 100..<124 {
            let z = BildratenWandler.rasterzeiten(a: CMTimeMultiply(quelle, multiplier: Int32(k)),
                                                  b: CMTimeMultiply(quelle, multiplier: Int32(k + 1)), ausgabeDauer: aus)
            alle += BildratenWandler.plan(z, wiederholen: k % 5 == 0).map(\.0)
        }
        let abstaende = zip(alle, alle.dropFirst()).map { CMTimeSubtract($1, $0) }
        #expect(abstaende.allSatisfy { CMTimeCompare($0, aus) == 0 }, "gleichmaessig: \(Set(abstaende.map(\.seconds)))")
    }

    // MARK: Signatur aus echten Puffern

    static func puffer(_ typ: OSType, breite: Int = 64, hoehe: Int = 36, fuellen: (UnsafeMutableRawPointer, Int, Int, Int) -> Void) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, breite, hoehe, typ, nil, &pb)
        guard let pb else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        if CVPixelBufferIsPlanar(pb), let p = CVPixelBufferGetBaseAddressOfPlane(pb, 0) {
            fuellen(p, CVPixelBufferGetBytesPerRowOfPlane(pb, 0), breite, hoehe)
        } else if let p = CVPixelBufferGetBaseAddress(pb) {
            fuellen(p, CVPixelBufferGetBytesPerRow(pb), breite, hoehe)
        }
        return pb
    }

    @Test func signaturAus8Und10BitUndBGRA() throws {
        // linke Haelfte dunkel, rechte hell
        let acht = try #require(Self.puffer(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) { p, zeile, b, h in
            for y in 0..<h { for x in 0..<b { p.storeBytes(of: UInt8(x < b / 2 ? 32 : 224), toByteOffset: y * zeile + x, as: UInt8.self) } }
        })
        let zehn = try #require(Self.puffer(kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange) { p, zeile, b, h in
            for y in 0..<h { for x in 0..<b { p.storeBytes(of: UInt16(x < b / 2 ? 32 : 224) << 8, toByteOffset: y * zeile + x * 2, as: UInt16.self) } }
        })
        let bgra = try #require(Self.puffer(kCVPixelFormatType_32BGRA) { p, zeile, b, h in
            for y in 0..<h { for x in 0..<b { for k in 0..<4 { p.storeBytes(of: UInt8(x < b / 2 ? 32 : 224), toByteOffset: y * zeile + x * 4 + k, as: UInt8.self) } } }
        })
        // RGhA (hoheQualitaet): Half-Float je Kanal, 32/255 und 224/255 als binary16
        func halb(_ f: Float) -> UInt16 {
            let bits = f.bitPattern
            let e = Int((bits >> 23) & 0xff) - 127 + 15
            return UInt16(e << 10) | UInt16((bits >> 13) & 0x3ff)
        }
        let rgha = try #require(Self.puffer(kCVPixelFormatType_64RGBAHalf) { p, zeile, b, h in
            for y in 0..<h { for x in 0..<b { for k in 0..<4 {
                p.storeBytes(of: halb(x < b / 2 ? 32 / 255 : 224 / 255), toByteOffset: y * zeile + x * 8 + k * 2, as: UInt16.self)
            } } }
        })
        for (name, pb) in [("8 Bit", acht), ("10 Bit", zehn), ("BGRA", bgra), ("RGhA", rgha)] {
            let s = try #require(Bildsignatur.aus(pb), "\(name) lesbar")
            #expect(abs(s.bloecke[0] - 32 / 255) < 0.01, "\(name) links \(s.bloecke[0])")
            #expect(abs(s.bloecke[Bildsignatur.spalten - 1] - 224 / 255) < 0.01, "\(name) rechts \(s.bloecke[Bildsignatur.spalten - 1])")
            #expect(abs(s.mittel - 128 / 255) < 0.01, "\(name) Mittel \(s.mittel)")
            #expect(abs(s.histogramm.reduce(0, +) - 1) < 0.001)
        }
        // gleiche Bilder: Unterschied 0; links/rechts getauscht: Bloecke maximal, Histogramm gleich
        let s8 = try #require(Bildsignatur.aus(acht)), s10 = try #require(Bildsignatur.aus(zehn))
        #expect(Bildvergleich(s8, s10).wert < 0.01)
        var gespiegelt = s8
        gespiegelt.bloecke = (0..<Bildsignatur.zeilen).flatMap { z in s8.bloecke[(z * Bildsignatur.spalten)..<((z + 1) * Bildsignatur.spalten)].reversed() }
        let v = Bildvergleich(s8, gespiegelt)
        #expect(v.histogramm < 0.001 && v.bloecke > 0.6, "\(v)")
    }
}

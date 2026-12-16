import CryptoKit
import Foundation
import FilmhortKern
import Testing
@testable import CineviaEngine

/// Winkel (Auftrag Engine-Sitzung 16) mit den Pruefmedien des Servers (`pruefen/testmedien`, erzeugt im Server-Repo mit
/// `pruefen/werkzeuge/dvd_winkel.py` und `bdmv_winkel.py`), nach Testdaten/winkel/ kopiert:
/// - dvd-pal-winkel: 250 Bilder, ab Bild 150 (6 s) ein Winkelblock mit zwei Winkeln, je zwei VOBUs eine ILVU,
///   die ILVUs der Winkel abwechselnd im VOB
/// - bdmv-winkel: zwei PlayItems, das zweite mit zwei Winkeln (Clips 00001 und 00002), 240 Bilder
enum WinkelMedien {
    static let ordner = Testdaten.ordner.appendingPathComponent("winkel")
    static var vorhanden: Bool { FileManager.default.fileExists(atPath: ordner.appendingPathComponent("dvd-pal-winkel/VIDEO_TS/VTS_01_1.VOB").path) }

    /// Videopakete: Anzahl, Prueffsumme der Pakete ab `ab` Sekunden, letzte Zeit
    static func video(_ d: any MediaDemuxer, ab: Double) async throws -> (anzahl: Int, summe: String, ende: Double) {
        let v = try #require(await d.tracks.first { $0.kind == .video }).number
        var n = 0, h = SHA256(), ende = 0.0
        while let p = try await d.nextPacket() {
            guard p.track == v else { continue }
            n += 1
            ende = max(ende, p.timestamp.seconds)
            if p.timestamp.seconds >= ab { for f in p.frames { h.update(data: f) } }
        }
        return (n, h.finalize().map { String(format: "%02x", $0) }.joined(), ende)
    }
}

@Suite("Winkel", .enabled(if: WinkelMedien.vorhanden, "Testdaten/winkel fehlt (Pruefmedien des Servers kopieren)"))
struct WinkelTests {
    @Test func dvdZweiWinkel() async throws {
        let p = LocalFileProvider(root: WinkelMedien.ordner.appendingPathComponent("dvd-pal-winkel"))
        let w1 = try await MediaOpener.openFolder(p, winkel: 1)
        #expect(await w1.info.winkel == 2)
        #expect(await w1.info.gespielterWinkel == 1)
        let a = try await WinkelMedien.video(w1, ab: 6.2)
        // Vorher las die Engine die ganze Zelle mit den ILVUs von Winkel 2 (350 Bilder)
        #expect(a.anzahl == 250)
        #expect(abs(a.ende - 9.96) < 0.1)
        let w2 = try await MediaOpener.openFolder(p, winkel: 2)
        #expect(await w2.info.gespielterWinkel == 2)
        let b = try await WinkelMedien.video(w2, ab: 6.2)
        #expect(b.anzahl == 250)
        #expect(abs(b.ende - 9.96) < 0.1)
        #expect(a.summe != b.summe, "Winkel 2 zeigt andere Bilder")
        // Ausserhalb des Bereichs: der letzte Winkel
        #expect(await (try MediaOpener.openFolder(p, winkel: 7)).info.gespielterWinkel == 2)
    }

    @Test func dvdSpulenInDenWinkelblock() async throws {
        let p = LocalFileProvider(root: WinkelMedien.ordner.appendingPathComponent("dvd-pal-winkel"))
        let d = try await MediaOpener.openFolder(p, winkel: 2)
        // Ohne Zeitkarte: Bisektion auf Ziel − 1 s, Landung am Anfang einer ILVU davor (die Engine dekodiert unsichtbar
        // bis zur Zielzeit); die Zeit muss aus Winkel 2 stammen (vorher: Zeitleiste um den anderen Winkel verschoben)
        let landed = try await d.seek(to: Nanoseconds.from(seconds: 8), track: nil)
        #expect(landed.seconds >= 6 && landed.seconds <= 8, "gelandet bei \(landed.seconds)")
        let v = try #require(await d.tracks.first { $0.kind == .video }).number
        var erste: Double?
        while let pk = try await d.nextPacket() { if pk.track == v { erste = pk.timestamp.seconds; break } }
        #expect(abs((erste ?? 0) - landed.seconds) < 0.5)
    }

    @Test func blurayZweiWinkel() async throws {
        let p = LocalFileProvider(root: WinkelMedien.ordner.appendingPathComponent("bdmv-winkel"))
        let w1 = try await MediaOpener.openDisc(p, winkel: 1)
        #expect(await w1.info.winkel == 2)
        let a = try await WinkelMedien.video(w1, ab: 6.1)
        #expect(a.anzahl == 240)
        let w2 = try await MediaOpener.openDisc(p, winkel: 2)
        #expect(w2.winkel == 2)
        let b = try await WinkelMedien.video(w2, ab: 6.1)
        #expect(b.anzahl == 240)
        #expect(a.summe != b.summe, "Winkel 2 spielt Clip 00002")
    }

    @Test func zellenJeWinkel() {
        func z(_ block: Int, _ w: Bool) -> DVDWinkel.Lage {
            DVDWinkel.Lage(winkelblock: w, block: DVDZelle.Block(rawValue: block)!)
        }
        let zellen = [z(0, false), z(1, true), z(2, true), z(3, true), z(0, false)]
        #expect(DVDWinkel.anzahl(zellen) == 3)
        #expect(DVDWinkel.gespielt(zellen, winkel: 1) == [0, 1, 4])
        #expect(DVDWinkel.gespielt(zellen, winkel: 3) == [0, 3, 4])
        #expect(DVDWinkel.gespielt(zellen, winkel: 9) == [0, 3, 4])
    }
}

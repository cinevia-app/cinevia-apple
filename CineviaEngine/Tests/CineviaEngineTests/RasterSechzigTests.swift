import CoreMedia
import Foundation
import Testing
@testable import CineviaEngine

/// Befund iPad 9: 25 Bilder/s gehen auf iPhone und iPad auf 60/s statt 50/s (das Panel kennt nur Teiler von 120 Hz).
/// Der Wandler mit Attrappe statt Prozessor: gleichmaessiges 60er-Raster, 2 bis 3 Zwischenbilder je Paar, Quellbilder
/// nur an den Stellen, an denen das Raster sie trifft.
@Suite("Raster 25 auf 60", .serialized)
struct RasterSechzigTests {
    struct Lauf {
        var ausgabe = 0, aufrufe = 0, zieleJeAufruf: [Int: Int] = [:], zielrate = 0.0, zeitenErstes = -1.0, zeitenLetztes = -1.0
        var vorAnlauf: [Double] = [], nachAnlauf: [Double] = [], luecken: [(Double, Double)] = [], monoton = false
        var s = BildratenWandler.Statistik()
        var freiRate = 0.0
    }

    /// Hat die Uhr in den Lauf eingegriffen? Der Wandler misst selbst gegen die Uhr: eine Luecke ab `kaltNachS` (1 s)
    /// zwischen zwei Aufrufen startet einen neuen Anlauf mit Quellbildern zu ihrer eigenen Zeit, ein Aufruf ueber
    /// `aufrufGrenzeS` (500 ms) geht in den Notlauf. Beides ist richtig, wenn der Thread des Tests auf einem ausgelasteten
    /// Runner (CI 34090, Last bis 64) so lange keinen Kern bekommt, und dann gilt das Raster an diesen Stellen nicht.
    static func uhrGriffEin(_ s: BildratenWandler.Statistik) -> Bool {
        s.kaltAnlaeufe > 0 || s.ueberfaelligeAufrufe > 0 || s.notlaufPaare > 0 || s.uebersprungenePaare > 0
    }

    static func uhrText(_ s: BildratenWandler.Statistik) -> String {
        "Kaltanlaeufe \(s.kaltAnlaeufe), ueberfaellige Aufrufe \(s.ueberfaelligeAufrufe), Notlauf \(s.notlaufPaare), "
            + "uebersprungen \(s.uebersprungenePaare), \(Zeitmessung.lastText)"
    }

    /// `ersterAufrufMs`: der erste Aufruf (das Vorwaermen) dauert so lange, wie auf dem ausgelasteten Runner
    static func lauf(ersterAufrufMs: Int = 0) async throws -> Lauf {
        final class Zaehler: @unchecked Sendable {
            let lock = NSLock()
            var aufrufe = 0
            var zieleJeAufruf: [Int: Int] = [:]
        }
        let z = Zaehler()
        let attrappe: BildratenWandler.ProzessorAttrappe = { _, _, ziele, fertig in
            let erster = z.lock.withLock { () -> Bool in z.aufrufe += 1; z.zieleJeAufruf[ziele.count, default: 0] += 1; return z.aufrufe == 1 }
            if erster, ersterAufrufMs > 0 { usleep(useconds_t(ersterAufrufMs * 1000)) }
            for p in ziele {
                CVPixelBufferLockBaseAddress(p, [])
                memset(CVPixelBufferGetBaseAddressOfPlane(p, 0), 90, CVPixelBufferGetBytesPerRowOfPlane(p, 0) * CVPixelBufferGetHeight(p))
                memset(CVPixelBufferGetBaseAddressOfPlane(p, 1), 128, CVPixelBufferGetBytesPerRowOfPlane(p, 1) * CVPixelBufferGetHeight(p) / 2)
                CVPixelBufferUnlockBaseAddress(p, [])
            }
            fertig(nil)
        }
        // 2 Sekunden 25p (576p wie die DVD-Umwandlung)
        let bilder = try HaengerTests.h264(anzahl: 50, w: 1024, h: 576, bilddauer: CMTime(value: 1, timescale: 25))
        let fd = try #require(CMSampleBufferGetFormatDescription(bilder[0]))
        let format = VideoFormat(formatDescription: fd, codecType: kCMVideoCodecType_H264, configuration: nil, colourSource: .none,
                                 masteringSource: .none, lightLevelSource: .none,
                                 dimensions: CMVideoFormatDescriptionGetDimensions(fd), frameRate: 25)
        let w = try BildratenWandler(format: format, modus: .niedrigeLatenz, attrappe: attrappe, raster: .sechzig)
        var l = Lauf()
        l.zielrate = w.zielrate ?? 0
        var ausgabe: [CMSampleBuffer] = []
        try await HaengerTests.fahre(w, bilder, ausgabe: &ausgabe)
        try await HaengerTests.abschliessen(w, ausgabe: &ausgabe)
        let zeiten = ausgabe.map(\.presentationTimeStamp.seconds)
        l.ausgabe = ausgabe.count
        l.zeitenErstes = zeiten.first ?? -1
        l.zeitenLetztes = zeiten.last ?? -1
        l.s = w.statistik
        z.lock.withLock { l.aufrufe = z.aufrufe; l.zieleJeAufruf = z.zieleJeAufruf }
        // Der Anlauf reicht Quellbilder mit ihrer eigenen Zeit durch, bis das Vorwaermen fertig ist (wie bei 24p); danach
        // liegt jedes Bild auf dem 60er-Raster. Wie viele es sind, haengt davon ab, wann der Vorwaerm-Aufruf auf seiner
        // Queue zurueckkommt (lokal 1 oder 2, auf dem ausgelasteten Runner mehr): frueher schnitt der Test fest bei
        // 0,08 s ab, und ein drittes Anlaufbild bei 0,08 s lag nicht auf dem Raster (CI 34090). Massgeblich ist die
        // Zahl, die der Wandler meldet
        let q = l.s.anlauf.quellbilder
        l.vorAnlauf = Array(zeiten.prefix(q))
        l.nachAnlauf = Array(zeiten.dropFirst(q))
        l.luecken = zip(l.nachAnlauf, l.nachAnlauf.dropFirst()).filter { abs($1 - $0 - 1.0 / 60) >= 0.0005 }
        l.monoton = HaengerTests.monoton(ausgabe)
        // Dasselbe mit freiem Raster bleibt bei 50/s (Apple TV, Mac im Vollbild)
        let frei = try BildratenWandler(format: format, modus: .niedrigeLatenz, attrappe: attrappe, raster: .frei)
        l.freiRate = frei.zielrate ?? 0
        w.invalidate(); frei.invalidate()
        return l
    }

    @Test func wandlerFuenfundzwanzigAufSechzig() async throws {
        try await Self.pruefen(ersterAufrufMs: 0)
    }

    /// Der Fall aus CI 34090 nachgestellt: das Vorwaermen kommt erst nach 150 ms zurueck, der Anlauf reicht bis zu
    /// `anlaufMindestQuellbilder` (4) Quellbilder durch, eines davon bei 0,08 s
    @Test func langsamesVorwaermen() async throws {
        let q = try await Self.pruefen(ersterAufrufMs: 150)
        #expect(q >= 3, "Anlauf mit \(q) Quellbildern")
    }

    @discardableResult
    static func pruefen(ersterAufrufMs: Int) async throws -> Int {
        Zeitmessung.beobachten()
        // Bis zu drei Laeufe: wiederholt wird nur, wenn die Statistik des Wandlers zeigt, dass seine Uhr eingegriffen
        // hat (siehe `uhrGriffEin`); jeder Lauf wird ausgegeben
        var l = try await Self.lauf(ersterAufrufMs: ersterAufrufMs)
        var versuch = 1
        while Self.uhrGriffEin(l.s), versuch < 3 {
            print("RASTER60 Lauf \(versuch): Uhr griff ein (\(Self.uhrText(l.s))), naechster Lauf")
            l = try await Self.lauf(ersterAufrufMs: ersterAufrufMs)
            versuch += 1
        }
        let s = l.s
        print("RASTER60: \(l.ausgabe) Bilder von \(l.zeitenErstes) bis \(l.zeitenLetztes) s, \(l.aufrufe) Aufrufe, Ziele je Aufruf \(l.zieleJeAufruf), "
              + "\(s.zwischenbilder) Zwischenbilder, erster Aufruf +\(ersterAufrufMs) ms, Lauf \(versuch); Anlauf \(s.anlauf.quellbilder) Quellbilder, davor \(l.vorAnlauf)")
        print("RASTER60 nach dem Anlauf \(l.nachAnlauf.count) Bilder, Luecken: \(l.luecken), Schnitte \(s.schnitteErkannt), durchgereicht \(s.durchgereicht), "
              + "wiederholt \(s.wiederholt), \(Self.uhrText(s))")
        #expect(abs(l.zielrate - 60) < 0.001)
        #expect(abs(l.freiRate - 50) < 0.001)
        #expect(l.monoton)
        if Self.uhrGriffEin(s) {
            // Dreimal hintereinander griff die Uhr ein: auf einem ausgelasteten Rechner eine Messung (ausgegeben oben),
            // ohne Last ein Fehler (dann haengt der Wandler selbst)
            #expect(Zeitmessung.ausgelastet, "die Uhr griff in drei Laeufen ein, ohne dass der Rechner ausgelastet ist: \(Self.uhrText(s))")
            print("RASTER60 als Messung gefuehrt: in drei Laeufen griff die Uhr ein (\(Zeitmessung.lastText))")
            return l.s.anlauf.quellbilder
        }
        // Nach dem Anlauf jedes Bild 1/60 s nach dem vorigen, auf dem Raster, bis 59/30 s (das letzte Quellbild 1,96 s
        // plus seine Dauer); das erste Rasterbild folgt dem letzten Anlaufbild binnen dessen Dauer (1/25 s) plus 1/60 s.
        // Mit 2 Anlaufbildern sind es 114 Bilder (wie frueher), mit einem 116
        let q = s.anlauf.quellbilder
        #expect((1...4).contains(q), "Anlauf mit \(q) Quellbildern")
        #expect(l.vorAnlauf.enumerated().allSatisfy { abs($1 - Double($0) / 25) < 1e-6 }, "Anlaufbilder zu ihrer Zeit: \(l.vorAnlauf)")
        if let erstes = l.nachAnlauf.first, let letztesQuell = l.vorAnlauf.last {
            #expect(erstes > letztesQuell && erstes <= letztesQuell + 1.0 / 25 + 1.0 / 60 + 1e-6, "erstes Rasterbild \(erstes)")
        }
        #expect(abs((l.nachAnlauf.last ?? 0) - 59.0 / 30) < 1e-6, "letztes \(l.nachAnlauf.last ?? -1)")
        // Rasterbilder von hoechstens (q-1)/25 + 1/25 + 1/60 s bis 59/30 s, also mindestens 114 - 2,5 je Anlaufbild ueber 2
        let mindestens = Int((59.0 / 30 - Double(q) / 25 - 1.0 / 60) * 60 + 1e-6) + 1
        #expect(l.nachAnlauf.count >= mindestens, "\(l.nachAnlauf.count) Bilder nach \(q) Anlaufbildern, mindestens \(mindestens)")
        if q == 2 { #expect(l.nachAnlauf.count == 114, "\(l.nachAnlauf.count)") }
        #expect(l.luecken.isEmpty, "\(l.luecken.prefix(5))")
        #expect(l.nachAnlauf.allSatisfy { abs(($0 * 60).rounded() - $0 * 60) < 1e-6 }, "nicht auf dem Raster")
        // je Aufruf 2 oder 3 Zwischenbilder (nie 1 wie bei 25 -> 50)
        #expect(Set(l.zieleJeAufruf.keys).isSubset(of: [2, 3]), "\(l.zieleJeAufruf)")
        #expect(l.zieleJeAufruf[3, default: 0] > 0 && l.zieleJeAufruf[2, default: 0] > 0)
        // 12 Ausgabebilder je 5 Quellbilder, eines davon ein Quellbild: der Rest ist gerechnet oder (die einfarbigen
        // Testbilder springen in der Helligkeit, die Schnitterkennung haelt dort das alte Bild) wiederholt
        // (bei 114 Bildern nach dem Anlauf mindestens 100, je Bild mehr im Anlauf eines weniger)
        #expect(s.zwischenbilder + s.wiederholt >= l.nachAnlauf.count - 14, "\(s.zwischenbilder) + \(s.wiederholt)")
        #expect(s.uebersprungenePaare == 0)
        return q
    }
}

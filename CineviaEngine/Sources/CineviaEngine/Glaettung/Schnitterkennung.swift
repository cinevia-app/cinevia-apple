import Bildmerkmale
import CoreVideo
import Foundation

// Schnitterkennung fuer die Bewegungsglaettung (Befund des Owners, Blade Runner 2049 mit hoheQualitaet: an Schnitten
// Mischbilder aus dem letzten Bild der alten und dem ersten der neuen Einstellung). Der Frame-Prozessor rechnet zu jedem
// Bildpaar Zwischenbilder, auch wenn die beiden nichts miteinander zu tun haben. Vor jedem Paar vergleicht der Wandler
// deshalb zwei kleine Signaturen der Quellbilder; an einem Schnitt rechnet er nichts, sondern zeigt das alte Bild bis zum
// Schnitt (Zeitstempel bleiben im Raster, docs/spike-7-glaettung.md "Schnitte").

/// Kleine Signatur eines dekodierten Bildes: mittlere Helligkeit je Block (32 x 18) und ein Helligkeits-Histogramm
/// (32 Faecher). Gelesen wird nur die Luma-Ebene, 16 Punkte je Block (rund 9000 Lesezugriffe je Bild).
public struct Bildsignatur: Sendable, Equatable {
    public static let spalten = 32, zeilen = 18, faecher = 32
    /// Helligkeit je Block, 0...1, zeilenweise
    public var bloecke: [Float]
    /// Anteil der Punkte je Fach, Summe 1
    public var histogramm: [Float]
    /// Mittlere Helligkeit 0...1
    public var mittel: Float

    public init(bloecke: [Float], histogramm: [Float]) {
        self.bloecke = bloecke
        self.histogramm = histogramm
        mittel = bloecke.isEmpty ? 0 : bloecke.reduce(0, +) / Float(bloecke.count)
    }

    /// Aus Helligkeitswerten 0...1 (Tests, synthetische Folgen): `wert(x, y)` fuer x in 0..<breite, y in 0..<hoehe
    public static func aus(breite: Int, hoehe: Int, wert: (Int, Int) -> Float) -> Bildsignatur {
        abtasten(breite: breite, hoehe: hoehe, wert: wert)
    }

    /// Aus einem dekodierten Bild: Luma (Ebene 0) bei biplanarem/planarem YUV mit 8 oder 16 Bit je Wert, sonst BGRA
    /// (8 Bit) oder RGhA (Half-Float, hoheQualitaet), dort als gewichtete Summe. nil bei anderen Formaten (dann keine Schnitterkennung fuer dieses Bild). Die Abtastung
    /// rechnet das Modul `Bildmerkmale` (auch im Debug-Build mit -O).
    public static func aus(_ pb: CVPixelBuffer) -> Bildsignatur? {
        guard CVPixelBufferLockBaseAddress(pb, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let b: Int, h: Int, zeile: Int, art: Bildmerkmale.Wertart
        let basis: UnsafeMutableRawPointer?
        if CVPixelBufferIsPlanar(pb), CVPixelBufferGetPlaneCount(pb) >= 1 {
            b = CVPixelBufferGetWidthOfPlane(pb, 0); h = CVPixelBufferGetHeightOfPlane(pb, 0)
            zeile = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
            basis = CVPixelBufferGetBaseAddressOfPlane(pb, 0)
            // Bytes je Wert aus der Zeilenlaenge: 10-Bit-Formate (x420, xf20, p010 ...) legen jeden Wert in 16 Bit
            art = zeile >= b * 2 ? .sechzehn : .acht
        } else {
            switch CVPixelBufferGetPixelFormatType(pb) {
            case kCVPixelFormatType_32BGRA: art = .bgra
            // hoheQualitaet dekodiert nach RGhA (Befund 20c9adf: ohne_signatur 131, alle Bilder; die Schnitterkennung wirkte
            // in diesem Modus nicht)
            case kCVPixelFormatType_64RGBAHalf: art = .rgbaHalb
            default: return nil
            }
            b = CVPixelBufferGetWidth(pb); h = CVPixelBufferGetHeight(pb); zeile = CVPixelBufferGetBytesPerRow(pb)
            basis = CVPixelBufferGetBaseAddress(pb)
        }
        guard b >= spalten, h >= zeilen, let basis else { return nil }
        var bloecke = [Float](repeating: 0, count: spalten * zeilen)
        var hist = [Float](repeating: 0, count: faecher)
        bloecke.withUnsafeMutableBufferPointer { bl in
            hist.withUnsafeMutableBufferPointer { hi in
                Bildmerkmale.luma(basis: basis, zeilenAbstand: zeile, breite: b, hoehe: h, art: art,
                                  spalten: spalten, zeilen: zeilen, je: 4, faecher: faecher,
                                  bloecke: bl.baseAddress!, histogramm: hi.baseAddress!)
            }
        }
        return Bildsignatur(bloecke: bloecke, histogramm: hist)
    }

    private static func abtasten(breite: Int, hoehe: Int, wert: (Int, Int) -> Float) -> Bildsignatur {
        var bloecke = [Float](repeating: 0, count: spalten * zeilen)
        var hist = [Float](repeating: 0, count: faecher)
        let je = 4  // 4 x 4 Punkte je Block
        var n: Float = 0
        for by in 0..<zeilen {
            for bx in 0..<spalten {
                var summe: Float = 0
                for sy in 0..<je {
                    let y = min(hoehe - 1, (by * je + sy) * hoehe / (zeilen * je) + hoehe / (zeilen * je * 2))
                    for sx in 0..<je {
                        let x = min(breite - 1, (bx * je + sx) * breite / (spalten * je) + breite / (spalten * je * 2))
                        let v = min(1, max(0, wert(x, y)))
                        summe += v
                        hist[min(faecher - 1, Int(v * Float(faecher)))] += 1
                        n += 1
                    }
                }
                bloecke[by * spalten + bx] = summe / Float(je * je)
            }
        }
        return Bildsignatur(bloecke: bloecke, histogramm: hist.map { $0 / max(n, 1) })
    }
}

/// Unterschied zweier Signaturen
public struct Bildvergleich: Sendable, Equatable {
    /// Histogramm-Abstand 0...1 (halbe L1-Summe): 0 gleiche Verteilung, 1 nichts gemeinsam
    public var histogramm: Float
    /// Mittlerer Betrag der Blockdifferenz 0...1 (Bewegung und Schnitt)
    public var bloecke: Float
    /// Sprung der mittleren Helligkeit 0...1 (Blitz, Licht an, harte Blende auf Schwarz)
    public var helligkeit: Float
    /// Zusammengefasster Wert 0...1: der groessere von Histogramm-Abstand und dreifacher Blockdifferenz
    public var wert: Float { max(histogramm, min(1, bloecke * 3)) }

    public init(_ a: Bildsignatur, _ b: Bildsignatur) {
        (histogramm, bloecke) = Bildmerkmale.abstaende(bloeckeA: a.bloecke, bloeckeB: b.bloecke,
                                                        histogrammA: a.histogramm, histogrammB: b.histogramm)
        helligkeit = abs(a.mittel - b.mittel)
    }
}

/// Entscheidet je Bildpaar (in Darstellungsreihenfolge): interpolieren oder das alte Bild wiederholen. Der Wert eines
/// Paares zaehlt gegen den Median der letzten acht Paare (schnelle Bewegung hebt den Median, ein Schnitt ist ein
/// Ausreisser), dazu eine feste Untergrenze. Hysterese: in den Zustand Schnitt fuehrt `hoch`, darin halten (Blitze,
/// Stroboskop, harte Bildfolgen) reicht `niedrig`, hoechstens `maxNachlauf` Paare; darunter wird wieder interpoliert.
/// Ein Schnitt beginnt eine neue Grundlinie: die Paare danach zaehlen gegen die neue Einstellung (Mad Max bei 4511 s:
/// mit der alten Grundlinie hielt ein schneller Zoom nach dem Schnitt 20 Paare lang das Bild an).
public struct Schnitterkennung: Sendable {
    public enum Urteil: String, Sendable {
        /// Zwischenbilder rechnen
        case interpolieren
        /// Schnitt erkannt: altes Bild bis zum Schnitt
        case schnitt
        /// harter Sprung der Helligkeit (Blitz, Licht): wie ein Schnitt
        case helligkeitssprung
        /// noch im Schnitt-Zustand (Hysterese): wiederholen
        case nachlauf

        public var wiederholen: Bool { self != .interpolieren }
    }

    public struct Schwellen: Sendable {
        /// Wert, ab dem ein Paar ein Schnitt ist (mit `faktorHoch` ueber dem Median). Blade Runner 2049 im Nebel: Schnitte
        /// mit 0,19 und 0,25 bei einem Median von 0,006 (99 % der Paare unter 0,02), Mad Max einer mit 0,15; 0,30 verpasste sie.
        public var hoch: Float = 0.12
        public var faktorHoch: Float = 4
        /// Wert, ab dem ein Paar im Schnitt-Zustand bleibt (mit `faktorNiedrig` ueber dem Median)
        public var niedrig: Float = 0.10
        public var faktorNiedrig: Float = 2.5
        /// Histogramm-Abstand, ab dem immer ein Schnitt vorliegt (die Bilder haben kaum Helligkeiten gemeinsam)
        public var histogrammSicher: Float = 0.55
        /// Helligkeitssprung, ab dem wiederholt wird (mit `faktorNiedrig` ueber dem Median)
        public var helligkeit: Float = 0.12
        /// Untergrenze des Medians (ruhige Einstellungen haben Werte nahe 0)
        public var medianMin: Float = 0.02
        /// So viele Paare darf der Nachlauf hoechstens dauern (ein Blitz sind ein bis drei Bilder)
        public var maxNachlauf = 3
        /// So viele Werte braucht die Grundlinie, bevor ein Wert relativ zu ihr ein Schnitt sein kann (direkt nach einem
        /// Schnitt gilt sonst jede schnelle Bewegung als neuer Schnitt, gegen die Untergrenze gemessen)
        public var minBasis = 2
        public init() {}
    }

    public var schwellen = Schwellen()
    public private(set) var imSchnitt = false
    private var verlauf: [Float] = []
    private var nachlaufFolge = 0
    public private(set) var letzterVergleich: Bildvergleich?

    public init(schwellen: Schwellen = Schwellen()) { self.schwellen = schwellen }

    /// Median der letzten Werte ohne Schnitt (mindestens `medianMin`)
    public var median: Float {
        guard !verlauf.isEmpty else { return schwellen.medianMin }
        let s = verlauf.sorted()
        return max(schwellen.medianMin, s[s.count / 2])
    }

    /// Nach dem Spulen: ohne Vorgeschichte neu beginnen
    public mutating func zuruecksetzen() {
        imSchnitt = false
        verlauf = []
        nachlaufFolge = 0
        letzterVergleich = nil
    }

    /// Urteil fuer das Paar (a, b). Ohne Signaturen (Format nicht lesbar): interpolieren wie bisher.
    public mutating func bewerte(_ a: Bildsignatur?, _ b: Bildsignatur?) -> Urteil {
        guard let a, let b else { return .interpolieren }
        let v = Bildvergleich(a, b)
        letzterVergleich = v
        let w = v.wert, m = median
        let urteil: Urteil
        let relativ = verlauf.count >= schwellen.minBasis && w >= schwellen.hoch && w >= schwellen.faktorHoch * m
        if v.histogramm >= schwellen.histogrammSicher || relativ {
            urteil = .schnitt
        } else if v.helligkeit >= schwellen.helligkeit && w >= schwellen.faktorNiedrig * m {
            urteil = .helligkeitssprung
        } else if imSchnitt, nachlaufFolge < schwellen.maxNachlauf, w >= schwellen.niedrig, w >= schwellen.faktorNiedrig * m {
            urteil = .nachlauf
        } else {
            urteil = .interpolieren
        }
        switch urteil {
        case .schnitt, .helligkeitssprung:
            // neue Einstellung: neue Grundlinie, der Wert des Schnitts selbst zaehlt nicht
            verlauf = []
            nachlaufFolge = 0
        case .nachlauf, .interpolieren:
            if urteil == .nachlauf { nachlaufFolge += 1 }
            verlauf.append(w)
            if verlauf.count > 8 { verlauf.removeFirst(verlauf.count - 8) }
        }
        imSchnitt = urteil.wiederholen
        return urteil
    }
}

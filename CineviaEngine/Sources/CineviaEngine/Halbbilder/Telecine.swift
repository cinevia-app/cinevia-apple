import Foundation

/// Hard-Telecine (NTSC): ein 23,976-Film, dessen 3:2-Pulldown schon in die 29,97 Zeilensprung-Bilder kodiert ist. Aus
/// den Filmbildern A B C D werden die Halbbilder At Ab | Bt Bb Bt | Cb Ct | Db Dt Db, als Videobilder (oben, unten):
/// AA, BB, BC, CD, DD. Zwei von fuenf Bildern sind "Kaemme" aus zwei Filmbildern, eines ist doppelt.
///
/// Umkehr (inverse telecine) in zwei Schritten, wie fieldmatch + decimate:
/// 1. **Halbbildabgleich:** zum oberen Halbbild jedes Bildes das untere Halbbild waehlen, das am wenigsten Kamm ergibt:
///    das eigene, das des vorigen oder des naechsten Bildes. Aus BC wird BB (vorheriges), aus CD wird CC.
/// 2. **Weglassen:** je fuenf abgeglichene Bilder ist eines (fast) gleich seinem Vorgaenger; es faellt weg, die vier
///    uebrigen laufen im 24p-Raster (1001/24000 s).
///
/// Eingerastet wird erst nach zwei Zyklen mit deutlichem Doppelbild, ausgerastet nach drei ohne. Echtes
/// Zeilensprung-Video (jedes Halbbild ein eigener Zeitpunkt) hat kein Doppelbild und bleibt unveraendert bei 29,97.
public enum Telecine {
    /// Eine Bildebene (Luma, 8 Bit) mit Zeilenabstand
    public struct Ebene {
        public let basis: UnsafePointer<UInt8>
        public let zeilenabstand: Int
        public let breite: Int
        public let hoehe: Int

        public init(basis: UnsafePointer<UInt8>, zeilenabstand: Int, breite: Int, hoehe: Int) {
            self.basis = basis; self.zeilenabstand = zeilenabstand; self.breite = breite; self.hoehe = hoehe
        }

        @inline(__always) func zeile(_ y: Int) -> UnsafePointer<UInt8> { basis + y * zeilenabstand }
    }

    /// Welches untere Halbbild zum oberen gehoert
    public enum Wahl: String, Sendable, Codable {
        case eigen, vorheriges, naechstes
    }

    /// Spaltenabstand der Stichprobe (jede vierte Spalte reicht fuer die Entscheidung)
    static let spaltenschritt = 4

    /// Kammmass eines aus zwei Halbbildern zusammengesetzten Bildes (gerade Zeilen aus `oben`, ungerade aus `unten`):
    /// Zahl der Stichproben, an denen ein Punkt sich von beiden senkrechten Nachbarn (aus dem anderen Halbbild) in
    /// dieselbe Richtung um mehr als `schwelle` unterscheidet, die Nachbarn im eigenen Halbbild (zwei Zeilen weiter)
    /// aber nicht. So zaehlt Bewegung zwischen den Halbbildern, feine waagrechte Linien im Bild kaum.
    public static func kamm(oben: Ebene, unten: Ebene, schwelle: Int = 14) -> Int {
        let h = min(oben.hoehe, unten.hoehe), w = min(oben.breite, unten.breite)
        guard h >= 5 else { return 0 }
        let t2 = schwelle * schwelle
        var n = 0
        for y in 2..<(h - 2) {
            let eigen = y & 1 == 0 ? oben : unten, fremd = y & 1 == 0 ? unten : oben
            let m = eigen.zeile(y), a = fremd.zeile(y - 1), c = fremd.zeile(y + 1)
            let a2 = eigen.zeile(y - 2), c2 = eigen.zeile(y + 2)
            var x = 0
            while x < w {
                let b = Int(m[x])
                let d1 = b - Int(a[x]), d2 = b - Int(c[x])
                if d1 * d2 > t2 {
                    // Im eigenen Halbbild glatt? Dann ist es Kamm, keine Bildkante
                    let e1 = b - Int(a2[x]), e2 = b - Int(c2[x])
                    if abs(e1) + abs(e2) < abs(d1) + abs(d2) { n += 1 }
                }
                x += spaltenschritt
            }
        }
        return n
    }

    /// Unterschied zweier zusammengesetzter Bilder (Summe der Betraege, Stichprobe jede vierte Spalte, jede Zeile)
    public static func differenz(_ a: (oben: Ebene, unten: Ebene), _ b: (oben: Ebene, unten: Ebene)) -> Int {
        let h = min(a.oben.hoehe, b.oben.hoehe), w = min(a.oben.breite, b.oben.breite)
        var s = 0
        for y in 0..<h {
            let p = (y & 1 == 0 ? a.oben : a.unten).zeile(y), q = (y & 1 == 0 ? b.oben : b.unten).zeile(y)
            var x = 0
            while x < w {
                s += abs(Int(p[x]) - Int(q[x]))
                x += spaltenschritt
            }
        }
        return s
    }

    /// Halbbildwahl aus den drei Kammmassen. Das eigene Halbbild bleibt, solange es nicht deutlich kaemmt; ein fremdes
    /// nur, wenn es weniger als die Haelfte des eigenen ergibt.
    public static func waehle(eigen: Int, vorheriges: Int?, naechstes: Int?, mindest: Int) -> Wahl {
        guard eigen > mindest else { return .eigen }
        var beste = (Wahl.eigen, eigen)
        if let v = vorheriges, v * 2 < eigen, v < beste.1 { beste = (.vorheriges, v) }
        if let n = naechstes, n * 2 < eigen, n < beste.1 { beste = (.naechstes, n) }
        return beste.0
    }

    /// Zustand der Erkennung ueber die Zyklen
    public struct Erkennung: Sendable {
        public private(set) var eingerastet = false
        public private(set) var zyklen = 0
        public private(set) var telecineZyklen = 0
        private var folgeJa = 0, folgeNein = 0

        public init() {}

        /// Ein Zyklus aus fuenf abgeglichenen Bildern: `differenzen[i]` = Unterschied zu seinem Vorgaenger.
        /// `kaemme`: wie viele Bilder ohne Abgleich deutlich gekaemmt waren (Hard-Telecine: zwei von fuenf).
        /// Ergebnis: welches Bild wegfaellt (nil = alle fuenf behalten, Zeiten wie in der Quelle).
        public mutating func zyklus(differenzen: [Int], kaemme: Int, bewegung: Int) -> Int? {
            guard differenzen.count == 5 else { return nil }
            zyklen += 1
            let sortiert = differenzen.enumerated().sorted { $0.element < $1.element }
            let klein = sortiert[0], zweit = sortiert[1].element
            // Ohne Bewegung (Standbild, Schwarz) sagt der Zyklus nichts: Zustand bleibt
            guard zweit > bewegung else { return eingerastet ? klein.offset : nil }
            // Doppelbild: das kleinste weit unter dem zweitkleinsten
            let ja = klein.element * 4 < zweit && kaemme >= 1 && kaemme <= 3
            if ja { telecineZyklen += 1; folgeJa += 1; folgeNein = 0 } else { folgeNein += 1; folgeJa = 0 }
            if !eingerastet, folgeJa >= 2 { eingerastet = true }
            if eingerastet, folgeNein >= 3 { eingerastet = false }
            return eingerastet ? klein.offset : nil
        }

        public mutating func zuruecksetzen() {
            eingerastet = false; folgeJa = 0; folgeNein = 0
        }
    }
}

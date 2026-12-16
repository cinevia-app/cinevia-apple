import Foundation

/// Kadenz: wie Bilder eines Inhalts (etwa 25 Bilder/s) auf den Takt einer Anzeige (etwa 120 Hz) fallen.
///
/// Drei Teile:
/// - `Kadenz.simuliere`: Takt-Attrappe. Eine Anzeige mit `hz` zeigt an jedem Takt das neueste Bild, das faellig und
///   fertig ist. Bilder, die nie an einem Takt stehen, gelten als verworfen (wie `numberOfDroppedFrames` des Renderers).
///   Damit laesst sich ohne Geraet pruefen, welche Zeitstempel, Toleranzen und Bereitzeiten Bilder verwerfen.
/// - `Kadenz.Statistik`: aus gemessenen Zeitpunkten der Bildwechsel (HUD: Wechsel des gezeigten Puffers je Takt) die
///   Abstaende, ihre Streuung und das Muster in Takten ("5 5 5 5 4" bei 25 Bildern/s an 120 Hz).
/// - `Kadenz.anzeigerate`: welche Bildrate die Anzeige fuer einen Inhalt fahren sollte (ganzes Vielfaches, ProMotion
///   und tvOS "Bildrate anpassen").
public enum Kadenz {
    /// Ein Bild fuer die Attrappe: Darstellungszeit und wann es fertig beim Renderer liegt (beides in Sekunden)
    public struct Bild: Sendable, Equatable {
        public var pts: Double
        public var bereit: Double
        public init(pts: Double, bereit: Double = -.infinity) { self.pts = pts; self.bereit = bereit }
    }

    /// Wie die Anzeige die Darstellungszeit auf ihren Takt legt
    public enum Rundung: String, Sendable, CaseIterable {
        /// am ersten Takt ab der Darstellungszeit (Bild nie zu frueh)
        case danach
        /// am naechstgelegenen Takt (Bild bis zu einem halben Takt zu frueh)
        case naechster
    }

    public struct Ergebnis: Sendable, Equatable {
        public var gezeigt = 0
        public var verworfen = 0
        /// Takte, an denen ein neues Bild erschien
        public var wechsel: [Double] = []
        public var statistik: Statistik
    }

    /// Takt-Attrappe: zeigt `bilder` (nach PTS sortiert) auf einer Anzeige mit `hz` ab `phase` (Sekunden) bis zum letzten
    /// Bild plus einem Bildabstand. `vorlauf`: so lange vor dem Takt muss ein Bild bereit sein (Komposition), sonst
    /// kommt es erst am naechsten Takt (oder gar nicht, wenn dort schon ein neueres faellig ist).
    /// `nurJederNte`: die Anzeige uebernimmt nur an jedem n-ten Takt ein neues Bild (Komposition mit geringerer Rate).
    public static func simuliere(_ bilder: [Bild], hz: Double, phase: Double = 0, rundung: Rundung = .danach,
                                 vorlauf: Double = 0, nurJederNte: Int = 1) -> Ergebnis {
        let b = bilder.sorted { $0.pts < $1.pts }
        guard hz > 0, let erstes = b.first, let letztes = b.last else { return Ergebnis(statistik: Statistik([], hz: hz)) }
        let periode = 1 / hz
        let toleranz = rundung == .naechster ? periode / 2 : 1e-9
        var k = Int(((erstes.pts - phase) / periode).rounded(.down)) - 1
        let ende = letztes.pts + periode * 8
        var naechstes = 0
        var gezeigt = Set<Int>()
        var aktuell: Int?
        var wechsel: [Double] = []
        let n = max(1, nurJederNte)
        while true {
            let t = phase + Double(k) * periode
            if t > ende { break }
            if k % n == 0 {
                // neuestes faelliges und bereites Bild
                var wahl: Int?
                var i = naechstes
                while i < b.count, b[i].pts <= t + toleranz {
                    if b[i].bereit <= t - vorlauf { wahl = i }
                    i += 1
                }
                if let w = wahl, w != aktuell, (aktuell ?? -1) < w {
                    aktuell = w
                    gezeigt.insert(w)
                    wechsel.append(t)
                    naechstes = w + 1
                }
            }
            k += 1
        }
        var e = Ergebnis(statistik: Statistik(wechsel, hz: hz))
        e.gezeigt = gezeigt.count
        e.verworfen = b.count - gezeigt.count
        e.wechsel = wechsel
        return e
    }

    /// Bilder im festen Raster: `anzahl` Bilder mit `rate` ab `start`, bereit `vorrat` Sekunden vor ihrer Zeit
    public static func raster(rate: Double, anzahl: Int, start: Double = 0, vorrat: Double = 1) -> [Bild] {
        (0..<anzahl).map { i in let t = start + Double(i) / rate; return Bild(pts: t, bereit: t - vorrat) }
    }

    /// Zahlen zu den Zeitpunkten, an denen ein neues Bild erschien
    public struct Statistik: Sendable, Equatable, Codable {
        /// Abstaende der Bildwechsel in ms
        public var anzahl: Int
        public var mittelMs: Double
        public var streuungMs: Double
        public var kleinsterMs: Double
        public var groessterMs: Double
        /// Bildwechsel je Sekunde
        public var bilderJeSekunde: Double
        /// Abstaende in Takten der Anzeige, haeufigste zuerst ("5:4 4:1" = viermal 5 Takte, einmal 4)
        public var muster: String
        /// Takte je Bild, wie sie aufeinander folgen (die letzten hoechstens zwoelf), etwa "5 5 5 5 4"
        public var folge: String

        public init(_ zeiten: [Double], hz: Double?) {
            let a = zip(zeiten.dropFirst(), zeiten).map { ($0 - $1) * 1000 }
            anzahl = a.count
            guard !a.isEmpty else {
                mittelMs = 0; streuungMs = 0; kleinsterMs = 0; groessterMs = 0; bilderJeSekunde = 0; muster = ""; folge = ""
                return
            }
            let m = a.reduce(0, +) / Double(a.count)
            mittelMs = m
            streuungMs = (a.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(a.count)).squareRoot()
            kleinsterMs = a.min()!
            groessterMs = a.max()!
            bilderJeSekunde = m > 0 ? 1000 / m : 0
            if let hz, hz > 0 {
                let takte = a.map { max(1, Int(($0 * hz / 1000).rounded())) }
                var h: [Int: Int] = [:]
                for t in takte { h[t, default: 0] += 1 }
                muster = h.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key > $1.key }
                    .map { "\($0.key):\($0.value)" }.joined(separator: " ")
                folge = takte.suffix(12).map(String.init).joined(separator: " ")
            } else {
                muster = ""; folge = ""
            }
        }

        /// Gleichmaessig: jedes Bild gleich viele Takte (Streuung unter einem Viertel Takt)
        public func gleichmaessig(hz: Double) -> Bool { anzahl > 0 && streuungMs < 250 / hz }
    }

    // MARK: - Anzeigerate

    /// Bildrate der Anzeige fuer einen Inhalt: das groesste ganze Vielfache der Inhaltsrate, das die Anzeige kann
    /// (`maxHz`, bei ProMotion 120), mindestens `minHz`. Ohne passendes Vielfaches nil (dann bleibt die Anzeige, wie sie
    /// ist). 25 → 100 an 120 Hz, 50 an 60 Hz; 23,976 → 119,88; 24 → 120; 29,97 → 119,88; 50 → 100; 59,94 → 119,88.
    /// `feste`: Raten, die die Anzeige fest fahren kann (etwa 60 Hz ohne ProMotion); dann nur ein Vielfaches daraus.
    public static func anzeigerate(inhalt: Double, maxHz: Double, minHz: Double = 23, feste: [Double]? = nil) -> Double? {
        guard inhalt > 1, maxHz > 0 else { return nil }
        if let feste {
            // Vielfaches unter den festen Raten, hoechste zuerst (Abweichung unter 0,02 %)
            return feste.sorted(by: >).first { r in
                let k = (r / inhalt).rounded()
                return k >= 1 && abs(r - k * inhalt) / r < 0.0002
            }
        }
        var k = (maxHz * 1.0005 / inhalt).rounded(.down)
        while k >= 1 {
            let r = k * inhalt
            if r >= minHz { return r }
            k -= 1
        }
        return nil
    }

    /// Raten, die ein ProMotion-Panel faehrt (Apple, "Optimizing iPhone and iPad apps to support ProMotion displays"):
    /// iPad Pro 120, 60, 40, 30, 24 Hz; iPhone dazu 80 und 48 Hz (und Raten unter 24 Hz, die fuer Video nicht zaehlen).
    /// 100 Hz und 50 Hz gibt es nicht, und eine App kann keine Rate erzwingen: sie nennt einen Wunsch, das System nimmt
    /// die naechste Rate des Panels (Befund iPad 9: Wunsch 100 Hz, Anzeige 119,93 Hz).
    public static let panelIPad: [Double] = [120, 60, 40, 30, 24]
    public static let panelIPhone: [Double] = [120, 80, 60, 48, 40, 30, 24]

    /// Rate eines Panels mit festen Stufen fuer einen Inhalt: die hoechste Stufe, die ein ganzes Vielfaches ist. Die
    /// NTSC-Raten (23,976, 29,97, 59,94) gelten auf den glatten Stufen als passend (Abweichung 0,1 %: ein Takt mehr je
    /// 1000 Bilder; Befund iPad 8: 59,94/s auf 119,93 Hz, Kadenz 2:2 zu 99 %). Ohne passende Stufe nil.
    public static func panelrate(inhalt: Double, panel: [Double], toleranz: Double = 0.0015) -> Double? {
        guard inhalt > 1 else { return nil }
        return panel.sorted(by: >).first { r in
            let k = (r / inhalt).rounded()
            return k >= 1 && abs(r - k * inhalt) / r < toleranz
        }
    }

    /// Takte je Bild bei Anzeige `hz` und Inhalt `inhalt` (4,8 bei 120/25): ganzzahlig heisst gleichmaessig
    public static func takteJeBild(hz: Double, inhalt: Double) -> Double { inhalt > 0 ? hz / inhalt : 0 }

    /// Gleichmaessig darstellbar: jedes Bild gleich viele Takte (Abweichung unter 0,02 %)
    public static func passt(hz: Double, inhalt: Double) -> Bool {
        let q = takteJeBild(hz: hz, inhalt: inhalt)
        return q >= 1 && abs(q - q.rounded()) < q * 0.0002
    }
}

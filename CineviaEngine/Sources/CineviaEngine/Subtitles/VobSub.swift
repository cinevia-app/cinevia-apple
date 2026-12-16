import Foundation

/// DVD-Untertitel (Subpicture, "VobSub"): ein SPU-Paket je Untertitel, aus dem VOB (Private Stream 1, 0x20-0x3F) oder
/// aus Matroska (`S_VOBSUB`, CodecPrivate wie die .idx-Datei).
///
/// Aufbau eines SPU (DVD-Video, Subpicture Unit): 2 Byte Groesse, 2 Byte Lage der ersten Steuerfolge, dazwischen die
/// Bildpunkte als RLE mit 2 Bit je Punkt, oberes und unteres Halbbild getrennt. Steuerfolgen: 2 Byte Verzoegerung
/// (Einheiten zu 1024/90000 s), 2 Byte Lage der naechsten, dann Befehle:
/// 00 erzwungen anzeigen, 01 anzeigen, 02 ausblenden, 03 Farben (4 × 4 Bit Index in die Palette), 04 Deckkraft
/// (4 × 4 Bit), 05 Bereich (x1, x2, y1, y2 zu je 12 Bit), 06 Lage der Halbbilder, 07 Farbwechsel (CHG_COLCON), FF Ende.
///
/// 07 (Farbwechsel, etwa Karaoke oder eine hervorgehobene Zeile): 2 Byte Laenge (mit sich selbst), dann Zeilengruppen
/// zu 4 Byte (4 Bit frei, 12 Bit erste Zeile, 4 Bit Zahl der Spaltenwechsel, 12 Bit letzte Zeile), je Gruppe die
/// Spaltenwechsel zu 6 Byte (2 Byte erste Spalte, 2 Byte Farben, 2 Byte Deckkraft wie 03/04); Ende 0F FF FF FF. Ein
/// Spaltenwechsel gilt bis zum naechsten bzw. bis zum Zeilenende, ausserhalb der Gruppen gelten 03/04. Zeilen und
/// Spalten sind Bildschirmkoordinaten wie bei 05.
///
/// Ergebnis sind dieselben Bildsaetze wie bei PGS: einer beim Anzeigen, ein weiterer bei jeder spaeteren Steuerfolge,
/// die Farben, Deckkraft oder Farbwechsel aendert (Karaoke laeuft so ueber mehrere Folgen), ein leerer beim Ausblenden. Anzeige,
/// Zwischenspeicher und Skalierung (Leinwand = Bildgroesse der DVD, anamorph wie das Video) sind damit gemeinsam.
public enum VobSub {
    public struct Setup: Sendable, Equatable {
        public var width = 720
        public var height = 576
        /// 16 Farben als RGB
        public var palette: [UInt32] = (0..<16).map { UInt32($0 * 0x111111 & 0xFFFFFF) }
    }

    public enum Fehler: Error, CustomStringConvertible, Sendable {
        case kurz, steuerfolge
        public var description: String {
            switch self {
            case .kurz: "VobSub: Paket zu kurz"
            case .steuerfolge: "VobSub: Steuerfolge ausserhalb des Pakets"
            }
        }
    }

    /// CodecPrivate im .idx-Format: "size: 720x576", "palette: rrggbb, …"
    public static func setup(_ codecPrivate: Data?) -> Setup {
        var s = Setup()
        guard let cp = codecPrivate, let text = String(data: cp, encoding: .utf8) else { return s }
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            switch parts[0].lowercased() {
            case "size":
                let wh = parts[1].split(separator: "x").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                if wh.count == 2, wh[0] > 0, wh[1] > 0 { s.width = wh[0]; s.height = wh[1] }
            case "palette":
                let colours = parts[1].split(separator: ",").compactMap { UInt32($0.trimmingCharacters(in: .whitespaces), radix: 16) }
                if colours.count == 16 { s.palette = colours }
            default: break
            }
        }
        return s
    }

    /// Farben und Deckkraft fuer einen Teil des Bildes (je 4 Werte fuer die Punktwerte 0-3)
    struct Faerbung: Equatable, Sendable {
        var colours: [Int]
        var alphas: [Int]
    }

    /// Eine Zeilengruppe aus Befehl 07
    struct Farbwechsel: Equatable, Sendable {
        var y1: Int, y2: Int
        /// ab Spalte x (aufsteigend)
        var spalten: [(x: Int, faerbung: Faerbung)]

        static func == (a: Self, b: Self) -> Bool {
            a.y1 == b.y1 && a.y2 == b.y2 && a.spalten.map(\.x) == b.spalten.map(\.x) && a.spalten.map(\.faerbung) == b.spalten.map(\.faerbung)
        }
    }

    /// Nibbles in der Reihenfolge Betonung 2, Betonung 1, Muster, Hintergrund -> Werte fuer die Punkte 3, 2, 1, 0
    static func nibbles(_ hi: UInt8, _ lo: UInt8) -> [Int] { [Int(lo & 0x0F), Int(lo >> 4), Int(hi & 0x0F), Int(hi >> 4)] }

    /// Befehl 07 ab `start` (dort die Laenge); nil, wenn er nicht ins Paket passt
    static func farbwechsel(_ b: [UInt8], ab start: Int, ende size: Int) -> (gruppen: [Farbwechsel], laenge: Int)? {
        guard start + 2 <= size else { return nil }
        let laenge = Int(b[start]) << 8 | Int(b[start + 1])
        guard laenge >= 2, start + laenge <= size else { return nil }
        let ende = start + laenge
        var p = start + 2
        var gruppen: [Farbwechsel] = []
        while p + 4 <= ende {
            let w = UInt32(b[p]) << 24 | UInt32(b[p + 1]) << 16 | UInt32(b[p + 2]) << 8 | UInt32(b[p + 3])
            p += 4
            if w == 0x0FFF_FFFF { break }
            let y1 = Int(w >> 16) & 0x0FFF, n = Int(w >> 12) & 0x0F, y2 = Int(w) & 0x0FFF
            var spalten: [(x: Int, faerbung: Faerbung)] = []
            for _ in 0..<n where p + 6 <= ende {
                spalten.append(((Int(b[p]) << 8 | Int(b[p + 1])) & 0x0FFF,
                                Faerbung(colours: nibbles(b[p + 2], b[p + 3]), alphas: nibbles(b[p + 4], b[p + 5]))))
                p += 6
            }
            gruppen.append(Farbwechsel(y1: y1, y2: y2, spalten: spalten.sorted { $0.x < $1.x }))
        }
        return (gruppen, laenge)
    }

    public static func decode(_ data: Data, time: Nanoseconds, setup: Setup) throws -> [PGSDisplaySet] {
        let b = [UInt8](data)
        guard b.count >= 4 else { throw Fehler.kurz }
        let size = min(b.count, Int(b[0]) << 8 | Int(b[1]))
        var ctrl = Int(b[2]) << 8 | Int(b[3])
        guard ctrl + 4 <= size else { throw Fehler.steuerfolge }

        var faerbung = Faerbung(colours: [0, 1, 2, 3], alphas: [0, 15, 15, 15])
        var wechsel: [Farbwechsel] = []
        var area: (x1: Int, x2: Int, y1: Int, y2: Int)?
        var fields: (top: Int, bottom: Int)?
        var start: Nanoseconds?, stop: Nanoseconds?
        var forced = false
        var seen = Set<Int>()
        /// Zustaende zum Zeichnen: beim Anzeigen und nach jeder spaeteren Aenderung der Farben
        var zustaende: [(zeit: Nanoseconds, faerbung: Faerbung, wechsel: [Farbwechsel])] = []
        while ctrl + 4 <= size, seen.insert(ctrl).inserted {
            let delay = Nanoseconds(Int(b[ctrl]) << 8 | Int(b[ctrl + 1])) * 1024 * 1_000_000_000 / 90_000
            let next = Int(b[ctrl + 2]) << 8 | Int(b[ctrl + 3])
            var i = ctrl + 4
            var gezeigt = false
            let vorher = (faerbung, wechsel)
            commands: while i < size {
                let cmd = b[i]
                i += 1
                switch cmd {
                case 0x00: forced = true; if start == nil { start = time + delay; gezeigt = true }
                case 0x01: if start == nil { start = time + delay; gezeigt = true }
                case 0x02: stop = time + delay
                case 0x03:
                    guard i + 2 <= size else { break commands }
                    faerbung.colours = nibbles(b[i], b[i + 1])
                    i += 2
                case 0x04:
                    guard i + 2 <= size else { break commands }
                    faerbung.alphas = nibbles(b[i], b[i + 1])
                    i += 2
                case 0x05:
                    guard i + 6 <= size else { break commands }
                    area = (Int(b[i]) << 4 | Int(b[i + 1]) >> 4, (Int(b[i + 1]) & 0x0F) << 8 | Int(b[i + 2]),
                            Int(b[i + 3]) << 4 | Int(b[i + 4]) >> 4, (Int(b[i + 4]) & 0x0F) << 8 | Int(b[i + 5]))
                    i += 6
                case 0x06:
                    guard i + 4 <= size else { break commands }
                    fields = (Int(b[i]) << 8 | Int(b[i + 1]), Int(b[i + 2]) << 8 | Int(b[i + 3]))
                    i += 4
                case 0x07:
                    guard let f = farbwechsel(b, ab: i, ende: size) else { break commands }
                    wechsel = f.gruppen
                    i += f.laenge
                default:
                    break commands   // 0xFF Ende der Folge (oder unbekannt)
                }
            }
            if gezeigt {
                zustaende.append((start!, faerbung, wechsel))
            } else if start != nil, stop == nil, (faerbung, wechsel) != vorher {
                zustaende.append((time + delay, faerbung, wechsel))
            }
            if next == ctrl { break }
            ctrl = next
        }

        var sets: [PGSDisplaySet] = []
        if start != nil, let area, let fields, area.x2 >= area.x1, area.y2 >= area.y1 {
            let w = area.x2 - area.x1 + 1, h = area.y2 - area.y1 + 1
            var indices = [UInt8](repeating: 0, count: w * h)
            var bad = 0
            bad += decodeField(b, from: fields.top, end: size, width: w, rows: stride(from: 0, to: h, by: 2), into: &indices)
            bad += decodeField(b, from: fields.bottom, end: size, width: w, rows: stride(from: 1, to: h, by: 2), into: &indices)
            for z in zustaende {
                let rgba = zeichne(indices, breite: w, hoehe: h, x0: area.x1, y0: area.y1, faerbung: z.faerbung, wechsel: z.wechsel,
                                   palette: setup.palette)
                let bitmap = PGSBitmap(objectID: 0, x: area.x1, y: area.y1, width: w, height: h, isForced: forced, rgba: Data(rgba),
                                       rleBadLines: bad, rleLines: h)
                sets.append(PGSDisplaySet(time: z.zeit, videoWidth: setup.width, videoHeight: setup.height, compositionNumber: 0,
                                          compositionState: forced ? 0x80 : 0, bitmaps: [bitmap]))
            }
        }
        if let stop, stop > (start ?? Nanoseconds.min) {
            sets.append(PGSDisplaySet(time: stop, videoWidth: setup.width, videoHeight: setup.height, compositionNumber: 0,
                                      compositionState: 0, bitmaps: []))
        }
        return sets
    }

    /// Punktwerte -> RGBA (vormultipliziert), je Zeile und Spalte mit der Faerbung aus 07, sonst 03/04
    static func zeichne(_ indices: [UInt8], breite w: Int, hoehe h: Int, x0: Int, y0: Int, faerbung: Faerbung,
                        wechsel: [Farbwechsel], palette: [UInt32]) -> [UInt8] {
        func lut(_ f: Faerbung) -> [[UInt8]] {
            (0..<4).map { k in
                let rgb = palette[f.colours[k] & 15], a = f.alphas[k] * 17
                return [UInt8(Int((rgb >> 16) & 0xFF) * a / 255), UInt8(Int((rgb >> 8) & 0xFF) * a / 255),
                        UInt8(Int(rgb & 0xFF) * a / 255), UInt8(a)]
            }
        }
        let grund = lut(faerbung)
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        for row in 0..<h {
            let y = y0 + row
            // Spaltenwechsel dieser Zeile als (ab Spalte im Bild, LUT)
            var stuecke: [(ab: Int, lut: [[UInt8]])] = [(0, grund)]
            if let g = wechsel.first(where: { $0.y1 <= y && y <= $0.y2 }) {
                for s in g.spalten { stuecke.append((max(0, s.x - x0), lut(s.faerbung))) }
            }
            var k = 0
            for col in 0..<w {
                while k + 1 < stuecke.count, stuecke[k + 1].ab <= col { k += 1 }
                let n = row * w + col
                let c = stuecke[k].lut[Int(indices[n])]
                guard c[3] > 0 else { continue }
                rgba[n * 4] = c[0]; rgba[n * 4 + 1] = c[1]; rgba[n * 4 + 2] = c[2]; rgba[n * 4 + 3] = c[3]
            }
        }
        return rgba
    }

    /// RLE eines Halbbilds: Laengen-/Farbcodes aus 1-4 Nibbles, Zeilenende auf Bytegrenze; Lauflaenge 0 = Rest der Zeile.
    /// Gibt die Zahl der Zeilen zurueck, die nicht aufgingen.
    static func decodeField(_ b: [UInt8], from start: Int, end: Int, width: Int, rows: StrideTo<Int>,
                            into out: inout [UInt8]) -> Int {
        var nib = start * 2
        let nibEnd = end * 2
        func next() -> Int {
            guard nib < nibEnd else { return 0 }
            let v = nib & 1 == 0 ? b[nib >> 1] >> 4 : b[nib >> 1] & 0x0F
            nib += 1
            return Int(v)
        }
        var bad = 0
        for row in rows {
            var x = 0
            while x < width {
                guard nib < nibEnd else { return bad + 1 }
                var v = next()
                if v < 0x4 {
                    v = v << 4 | next()
                    if v < 0x10 {
                        v = v << 4 | next()
                        if v < 0x40 { v = v << 4 | next() }
                    }
                }
                let colour = UInt8(v & 3)
                var run = v >> 2
                if run == 0 { run = width - x }
                if x + run > width { bad += 1; run = width - x }
                if colour != 0 {
                    let base = row * width + x
                    for k in 0..<run { out[base + k] = colour }
                }
                x += run
            }
            if nib & 1 == 1 { nib += 1 }
        }
        return bad
    }
}

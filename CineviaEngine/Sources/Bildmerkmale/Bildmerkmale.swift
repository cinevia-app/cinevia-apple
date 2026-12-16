/// Rechenkern der Bildsignatur fuer die Schnitterkennung der Glaettung (`Bildsignatur` in der Engine). Eigenes Modul,
/// auch im Debug-Build mit -O wie der Deinterlacer: die Pixelschleife lief ohne Optimierung 1,3 ms je 4K-Bild im
/// Dekoder-Callback (Befund des Owners, Debug-Build 8051163: Glaettung schaltete sich ab).
///
/// Gelesen wird nur Luma an einem festen Gitter (`spalten * je` mal `zeilen * je` Punkte, nicht das ganze Bild): das
/// verkleinerte Bild entsteht durch Punktabtastung, die Blockmittel und das Histogramm daraus. Das ganze Bild zu
/// verkleinern (vImage, Metal) liest 8 Mio. Werte je 4K-Bild statt 9216 und waere teurer.
public enum Bildmerkmale {
    public enum Wertart: Sendable {
        /// ein Byte je Luma-Wert (8 Bit, Ebene 0)
        case acht
        /// 16 Bit je Wert, Wert in den oberen Bits (10-Bit-Formate x420, p010 ...)
        case sechzehn
        /// BGRA mit 8 Bit, Luma als gewichtete Summe
        case bgra
        /// RGBA mit 16-Bit-Half-Float je Kanal (`RGhA`, Quellformat des Prozessors in hoheQualitaet), Luma als gewichtete
        /// Summe der kodierten Werte (0...1, darueber gekappt)
        case rgbaHalb
    }

    /// Half-Float (IEEE 754 binary16) als Float, ohne `Float16` (fehlt auf Intel-Macs). Negative und NaN als 0.
    @inline(__always) static func halb(_ h: UInt16) -> Float {
        let e = UInt32(h >> 10) & 0x1f, m = UInt32(h & 0x3ff)
        if h & 0x8000 != 0 || e == 31 { return h & 0x8000 != 0 ? 0 : (m == 0 ? 1 : 0) }
        if e == 0 { return Float(m) / 16_777_216 }  // subnormal: m * 2^-24
        return Float(bitPattern: ((e + 112) << 23) | (m << 13))
    }

    /// Tastet `spalten * je` mal `zeilen * je` Punkte ab und schreibt die Blockmittel (0...1, zeilenweise, `spalten * zeilen`
    /// Werte) und das Histogramm (Anteile, `faecher` Werte, `faecher` eine Zweierpotenz bis 256) nach `bloecke` und
    /// `histogramm`. Gitter: Punkt k einer Achse mit n Punkten liegt bei `k * laenge / n + laenge / (2 n)`.
    public static func luma(basis: UnsafeRawPointer, zeilenAbstand: Int, breite: Int, hoehe: Int, art: Wertart,
                            spalten: Int, zeilen: Int, je: Int, faecher: Int,
                            bloecke: UnsafeMutablePointer<Float>, histogramm: UnsafeMutablePointer<Float>) {
        let nx = spalten * je, ny = zeilen * je
        var xs = [Int](repeating: 0, count: nx)
        for k in 0..<nx { xs[k] = min(breite - 1, k * breite / nx + breite / (nx * 2)) }
        var summen = [UInt32](repeating: 0, count: spalten * zeilen)
        var faecherZahl = [UInt32](repeating: 0, count: faecher)
        // Fach aus dem 8- oder 16-Bit-Wert: obere Bits
        var stufen = 0
        while (1 << stufen) < faecher { stufen += 1 }
        let schiebe8 = 8 - stufen, schiebe16 = 16 - stufen
        xs.withUnsafeBufferPointer { xs in
            summen.withUnsafeMutableBufferPointer { summen in
                faecherZahl.withUnsafeMutableBufferPointer { fz in
                    for k in 0..<ny {
                        let y = min(hoehe - 1, k * hoehe / ny + hoehe / (ny * 2))
                        let zeile = basis + y * zeilenAbstand
                        let block = (k / je) * spalten
                        switch art {
                        case .acht:
                            let p = zeile.assumingMemoryBound(to: UInt8.self)
                            for i in 0..<nx {
                                let v = UInt32(p[xs[i]])
                                summen[block + i / je] &+= v << 8 | v
                                fz[Int(v) >> schiebe8] &+= 1
                            }
                        case .sechzehn:
                            let p = zeile.assumingMemoryBound(to: UInt16.self)
                            for i in 0..<nx {
                                let v = UInt32(p[xs[i]])
                                summen[block + i / je] &+= v
                                fz[Int(v) >> schiebe16] &+= 1
                            }
                        case .rgbaHalb:
                            let p = zeile.assumingMemoryBound(to: UInt16.self)
                            for i in 0..<nx {
                                let o = xs[i] * 4
                                let y = 0.2126 * halb(p[o]) + 0.7152 * halb(p[o + 1]) + 0.0722 * halb(p[o + 2])
                                let l = UInt32(min(1, max(0, y)) * 65535 + 0.5)
                                summen[block + i / je] &+= l
                                fz[Int(l) >> schiebe16] &+= 1
                            }
                        case .bgra:
                            let p = zeile.assumingMemoryBound(to: UInt8.self)
                            for i in 0..<nx {
                                let o = xs[i] * 4
                                // 0,0722 B + 0,7152 G + 0,2126 R in 1/65536 (Summe 65536), auf 16 Bit (Weiss 65535)
                                let g = 4732 &* UInt32(p[o]) &+ 46871 &* UInt32(p[o + 1]) &+ 13933 &* UInt32(p[o + 2])
                                let l = (g &* 257) >> 16
                                summen[block + i / je] &+= l
                                fz[Int(l) >> schiebe16] &+= 1
                            }
                        }
                    }
                }
            }
        }
        // Summen sind 16-Bit-Werte (8 Bit als v * 257)
        let teiler = Float(je * je) * 65535
        for i in 0..<(spalten * zeilen) { bloecke[i] = Float(summen[i]) / teiler }
        let n = Float(nx * ny)
        for i in 0..<faecher { histogramm[i] = Float(faecherZahl[i]) / n }
    }

    /// Halbe L1-Summe der Histogramme und mittlerer Betrag der Blockdifferenz zweier Signaturen (Arrays gleicher Laenge)
    public static func abstaende(bloeckeA: [Float], bloeckeB: [Float], histogrammA: [Float], histogrammB: [Float])
        -> (histogramm: Float, bloecke: Float) {
        var h: Float = 0
        let nh = min(histogrammA.count, histogrammB.count)
        histogrammA.withUnsafeBufferPointer { x in
            histogrammB.withUnsafeBufferPointer { y in
                for i in 0..<nh { h += abs(x[i] - y[i]) }
            }
        }
        var d: Float = 0
        let nb = min(bloeckeA.count, bloeckeB.count)
        bloeckeA.withUnsafeBufferPointer { x in
            bloeckeB.withUnsafeBufferPointer { y in
                for i in 0..<nb { d += abs(x[i] - y[i]) }
            }
        }
        return (h / 2, nb == 0 ? 0 : d / Float(nb))
    }
}

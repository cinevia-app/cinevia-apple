/// Rechenkern des Deinterlacings (`Zeilensprung` in der Engine): je Ausgabebild ein Halbbild als Vollbild. Eigenes Modul,
/// auch im Debug-Build mit -O: ohne Optimierung braucht die Schleife je Punkt ein Vielfaches (50 Bilder/s mit 720x576).
public enum Halbbildrechnung {
    /// Ein Halbbild einer Ebene (8 Bit je Wert; bei der Farbebene Cb und Cr abwechselnd) als Vollbild in `ziel`.
    ///
    /// Zeilen der Paritaet `paritaet` (0: gerade Zeilen, oberes Halbbild) kommen aus `aktuell`. Die anderen Zeilen
    /// bewegungsadaptiv: Wo sich die Zeile und ihre beiden Nachbarzeilen gegenueber dem Bild davor (`vorher`) um
    /// hoechstens `schwelle` aendern, ist das Bild ruhig und die Zeile kommt aus dem anderen Halbbild (weben, volle Aufloesung).
    /// Wo es sich bewegt, aus dem Mittel der Nachbarzeilen des eigenen Halbbilds (Feldverdopplung, kein Kamm).
    /// Ohne `vorher` oder mit `schwelle` < 0 ueberall Mittel (reine Feldverdopplung).
    /// Rueckgabe: Zahl der gemittelten Werte (bewegte Punkte).
    public static func halbbild(ziel: UnsafeMutablePointer<UInt8>, zielAbstand: Int,
                                aktuell: UnsafePointer<UInt8>, aktuellAbstand: Int,
                                vorher: UnsafePointer<UInt8>?, vorherAbstand: Int,
                                bytesJeZeile n: Int, hoehe: Int, paritaet: Int, schwelle: Int) -> Int {
        guard hoehe >= 2, n > 0 else { return 0 }
        var bewegt = 0
        let p = paritaet & 1
        for y in 0..<hoehe {
            let z = ziel + y * zielAbstand
            let eigen = aktuell + y * aktuellAbstand
            if y & 1 == p {
                z.update(from: eigen, count: n)
                continue
            }
            // Nachbarzeilen im eigenen Halbbild (am Rand die eine vorhandene)
            let yo = y - 1 >= 0 ? y - 1 : y + 1
            let yu = y + 1 < hoehe ? y + 1 : y - 1
            let a = aktuell + yo * aktuellAbstand, c = aktuell + yu * aktuellAbstand
            if let vorher, schwelle >= 0 {
                let v = vorher + y * vorherAbstand
                let va = vorher + yo * vorherAbstand, vc = vorher + yu * vorherAbstand
                for x in 0..<n {
                    // ruhig: die fehlende Zeile und beide Nachbarzeilen gleich wie im Bild davor
                    let o = Int(eigen[x]), d = o - Int(v[x])
                    let da = Int(a[x]) - Int(va[x]), dc = Int(c[x]) - Int(vc[x])
                    if d <= schwelle && d >= -schwelle && da <= schwelle && da >= -schwelle && dc <= schwelle && dc >= -schwelle {
                        z[x] = UInt8(truncatingIfNeeded: o)
                    } else {
                        z[x] = UInt8(truncatingIfNeeded: (Int(a[x]) + Int(c[x]) + 1) >> 1)
                        bewegt += 1
                    }
                }
            } else {
                for x in 0..<n { z[x] = UInt8(truncatingIfNeeded: (Int(a[x]) + Int(c[x]) + 1) >> 1) }
                bewegt += n
            }
        }
        return bewegt
    }
}

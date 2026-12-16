import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// Farben fuer Text mit Bedeutung. Das System-Orange (#FF9500) und -Rot (#FF3B30) erreichen auf weissem Grund nur
// 2,2:1 bzw. 3,6:1 und damit nicht die 4,5:1, die WCAG 2.2 (AA) fuer normalen Text verlangt. Auf hellem Grund deshalb
// dunklere Toene, auf dunklem (tvOS, Dunkelmodus, Wiedergabe) die hellen. Werte und Messung: docs/barrierefreiheit.md.

extension Color {
    /// Hinweise: nicht erreichbar, nicht abspielbar, Ablauf bald. Hell #A84300 (6,1:1 auf Weiss, 5,4:1 auf Grau F2F2F7), dunkel #FFB340 (11,8:1 auf Schwarz).
    static let warnung = Color.dynamisch(hell: (0xA8, 0x43, 0x00), dunkel: (0xFF, 0xB3, 0x40))
    /// Fehler. Hell #C0161D (6,2:1 auf Weiss, 5,6:1 auf Grau), dunkel #FF6961 (7,5:1 auf Schwarz, 6,0:1 auf 1C1C1E).
    static let fehler = Color.dynamisch(hell: (0xC0, 0x16, 0x1D), dunkel: (0xFF, 0x69, 0x61))

    /// Akzent (Knoepfe, Links, Auswahl) auf iOS: das System-Blau #007AFF erreicht auf Weiss nur 4,0:1 und auf dem
    /// Grau gruppierter Listen 3,6:1. Hell #0062CC (5,8:1 bzw. 5,2:1), dunkel #409CFF (7,4:1 auf Schwarz, 6,0:1 auf 1C1C1E).
    static let akzent = Color.dynamisch(hell: (0x00, 0x62, 0xCC), dunkel: (0x40, 0x9C, 0xFF))
    /// Gruen fuer "erledigt": 5,1:1 auf Weiss, 9,6:1 auf Schwarz
    static let erfolg = Color.dynamisch(hell: (0x1B, 0x7A, 0x34), dunkel: (0x4C, 0xD9, 0x64))

    static func dynamisch(hell: (Int, Int, Int), dunkel: (Int, Int, Int)) -> Color {
        func farbe(_ w: (Int, Int, Int)) -> (CGFloat, CGFloat, CGFloat) { (CGFloat(w.0) / 255, CGFloat(w.1) / 255, CGFloat(w.2) / 255) }
        let h = farbe(hell), d = farbe(dunkel)
        #if os(macOS)
        return Color(nsColor: NSColor(name: nil) { a in
            let c = a.bestMatch(from: [.darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua]) != nil ? d : h
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
        })
        #else
        return Color(uiColor: UIColor { t in
            let c = t.userInterfaceStyle == .dark ? d : h
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
        })
        #endif
    }
}

extension ShapeStyle where Self == Color {
    /// Nebentext (Jahr, Laufzeit, Restzeit, Zaehlungen) statt `.secondary`: das System-Grau liegt auf Weiss bei rund
    /// 4:1 und damit unter 4,5:1. Hell #636366 (6,0:1 auf Weiss, 5,4:1 auf F2F2F7), dunkel #A1A1A6 (8,2:1 auf Schwarz,
    /// 5,4:1 auf 2C2C2E). Als `.nebentext` wie `.secondary` zu schreiben, ausdruecklich auch `Color.nebentext`.
    static var nebentext: Color { nebentextFarbe }
}

private let nebentextFarbe = Color.dynamisch(hell: (0x63, 0x63, 0x66), dunkel: (0xA1, 0xA1, 0xA6))

// MARK: - Oberflaechen-Palette (Entwurf docs/entwurf-oberflaeche, Auftrag Engine 51)

/// Farben der Mediathek (Start, Bibliothek, Detailseite). Die Mediathek ist immer dunkel, auch im Hellmodus von iOS und
/// macOS; Einstellungen und Server-Seiten bleiben beim System. Kein farbiger Akzent: Fokus und aktive Knoepfe sind weiss
/// mit dunkler Schrift. Kontraste (WCAG 2.2, gemessen in docs/barrierefreiheit.md): Text #F4F5F7 auf #07080A 18,4:1,
/// Nebentext 78 % 11,3:1, Nebentext 55 % 6,0:1, dunkle Schrift #0B0C0E auf Weiss #F4F5F7 18,0:1.
enum Palette {
    /// Grund #07080A
    static let grund = Color(red: 7 / 255, green: 8 / 255, blue: 10 / 255)
    /// Flaechen #0B0C0E (dunkle Schrift auf Weiss) und #1A1C20 (Platz eines fehlenden Bildes)
    static let flaeche = Color(red: 11 / 255, green: 12 / 255, blue: 14 / 255)
    static let flaeche2 = Color(red: 26 / 255, green: 28 / 255, blue: 32 / 255)
    /// Bibliothek: etwas heller als der Grund (#0C0D10 im Entwurf)
    static let grundBibliothek = Color(red: 12 / 255, green: 13 / 255, blue: 16 / 255)
    /// Text #F4F5F7
    static let text = Color(red: 244 / 255, green: 245 / 255, blue: 247 / 255)
    /// Nebentext: Meta-Zeile, Kurztext (78 %) und Jahr, Anzahl, Ueberschriften der Spalten (55 %)
    static let neben = text.opacity(0.78)
    static let neben2 = text.opacity(0.55)
    /// Rand der Technik-Abzeichen (Entwurf: rgba(244,245,247,0.55), 2 pt)
    static let abzeichenRand = text.opacity(0.55)
    /// Glas-Knopf ohne Fokus (weiss 16 %), Chip ohne Wahl (12 %), Fassung ohne Wahl (10 %)
    static let glas = Color.white.opacity(0.16)
    static let chip = Color.white.opacity(0.12)
    static let fassungAus = Color.white.opacity(0.10)
    /// Aktive Pille der Navigation (weiss 92 %)
    static let pille = Color.white.opacity(0.92)
    /// Fortschritt: Spur weiss 30 %, Balken Text
    static let spur = Color.white.opacity(0.30)
}

import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// Colors for text with meaning. The system orange (#FF9500) and red (#FF3B30) reach only 2.2:1 and 3.6:1 on a white
// background and thus not the 4.5:1 that WCAG 2.2 (AA) requires for normal text. On a light background therefore
// darker tones, on a dark one (tvOS, dark mode, playback) the light ones. Values and measurement: docs/accessibility.md.

extension Color {
    /// Notices: unreachable, unplayable, expiring soon. Light #A84300 (6.1:1 on white, 5.4:1 on gray F2F2F7), dark #FFB340 (11.8:1 on black).
    static let warningText = Color.dynamic(bright: (0xA8, 0x43, 0x00), dark: (0xFF, 0xB3, 0x40))
    /// Errors. Light #C0161D (6.2:1 on white, 5.6:1 on gray), dark #FF6961 (7.5:1 on black, 6.0:1 on 1C1C1E).
    static let failure = Color.dynamic(bright: (0xC0, 0x16, 0x1D), dark: (0xFF, 0x69, 0x61))

    /// Accent (buttons, links, selection) on iOS: the system blue #007AFF reaches only 4.0:1 on white and 3.6:1 on the
    /// gray of grouped lists. Light #0062CC (5.8:1 and 5.2:1), dark #409CFF (7.4:1 on black, 6.0:1 on 1C1C1E).
    static let accent = Color.dynamic(bright: (0x00, 0x62, 0xCC), dark: (0x40, 0x9C, 0xFF))
    /// Green for "done": 5.1:1 on white, 9.6:1 on black
    static let success = Color.dynamic(bright: (0x1B, 0x7A, 0x34), dark: (0x4C, 0xD9, 0x64))

    static func dynamic(bright: (Int, Int, Int), dark: (Int, Int, Int)) -> Color {
        func color(_ w: (Int, Int, Int)) -> (CGFloat, CGFloat, CGFloat) { (CGFloat(w.0) / 255, CGFloat(w.1) / 255, CGFloat(w.2) / 255) }
        let h = color(bright), d = color(dark)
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
    /// Secondary text (year, runtime, remaining time, counts) instead of `.secondary`: the system gray on white is around
    /// 4:1 and thus below 4.5:1. Light #636366 (6.0:1 on white, 5.4:1 on F2F2F7), dark #A1A1A6 (8.2:1 on black,
    /// 5.4:1 on 2C2C2E). Written as `.secondaryText` like `.secondary`, explicitly also `Color.secondaryText`.
    static var secondaryText: Color { secondaryTextColor }
}

private let secondaryTextColor = Color.dynamic(bright: (0x63, 0x63, 0x66), dark: (0xA1, 0xA1, 0xA6))

// MARK: - Surface palette (design docs/ui-design, task Engine 51)

/// Colors of the library (home, library, detail page). The library is always dark, even in light mode on iOS and
/// macOS; settings and server pages follow the system. No colored accent: focus and active buttons are white
/// with dark text. Contrasts (WCAG 2.2, measured in docs/accessibility.md): text #F4F5F7 on #07080A 18.4:1,
/// secondary text 78 % 11.3:1, secondary text 55 % 6.0:1, dark text #0B0C0E on white #F4F5F7 18.0:1.
enum Palette {
    /// Background #07080A
    static let reason = Color(red: 7 / 255, green: 8 / 255, blue: 10 / 255)
    /// Surfaces #0B0C0E (dark text on white) and #1A1C20 (placeholder of a missing image)
    static let surface = Color(red: 11 / 255, green: 12 / 255, blue: 14 / 255)
    static let surface2 = Color(red: 26 / 255, green: 28 / 255, blue: 32 / 255)
    /// Library: slightly lighter than the background (#0C0D10 in the design)
    static let libraryBase = Color(red: 12 / 255, green: 13 / 255, blue: 16 / 255)
    /// Text #F4F5F7
    static let text = Color(red: 244 / 255, green: 245 / 255, blue: 247 / 255)
    /// Secondary text: meta line, short text (78 %) and year, count, column headings (55 %)
    static let beside = text.opacity(0.78)
    static let secondary2 = text.opacity(0.55)
    /// Border of the technical badges (design: rgba(244,245,247,0.55), 2 pt)
    static let badgeBorder = text.opacity(0.55)
    /// Glass button without focus (white 16 %), chip without selection (12 %), version without selection (10 %)
    static let glass = Color.white.opacity(0.16)
    static let chip = Color.white.opacity(0.12)
    static let versionOff = Color.white.opacity(0.10)
    /// Active pill of the navigation (white 92 %)
    static let pill = Color.white.opacity(0.92)
    /// Progress: track white 30 %, bar text
    static let track = Color.white.opacity(0.30)
}

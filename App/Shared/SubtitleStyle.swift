import CineviaProtocol
import CineviaControl
import Foundation
import MediaAccessibility
import SwiftUI

// Subtitle appearance in three layers: system (Apple's subtitle setting, MACaptionAppearance) <
// app setting (app.subtitle_*) < current playback (only until the next open). Control:
// get_subtitle_style/set_subtitle_style, set_setting.

/// Values from Settings ▸ Accessibility ▸ Subtitles (or System Settings on the Mac). Reread when they change there.
@Observable @MainActor
final class SystemSubtitles {
    static let shared = SystemSubtitles()
    private(set) var values: SubtitleStyleValues
    @ObservationIgnored private var observer: NSObjectProtocol?

    private init() {
        values = Self.readInto()
        observer = NotificationCenter.default.addObserver(forName: Notification.Name(kMACaptionAppearanceSettingsChangedNotification as String),
                                                            object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { SystemSubtitles.shared.values = SystemSubtitles.readInto() }
        }
    }

    static func readInto() -> SubtitleStyleValues {
        var b = MACaptionAppearanceBehavior.useValue
        let size = Double(MACaptionAppearanceGetRelativeCharacterSize(.user, &b))
        let foreground = MACaptionAppearanceCopyForegroundColor(.user, &b).takeRetainedValue()
        let opacity = Double(MACaptionAppearanceGetBackgroundOpacity(.user, &b))
        let backdrop = opacity < 0.05 ? "none" : opacity < 0.9 ? "half" : "full"
        return SubtitleStyleValues(size: min(2, max(0.5, size.isFinite && size > 0 ? (size * 100).rounded() / 100 : 1)),
                                   color: hex(foreground) ?? "#FFFFFF", backdrop: backdrop, position: "bottom", imageSize: 1)
    }

    static func hex(_ c: CGColor) -> String? {
        guard let s = c.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil),
              let k = s.components, k.count >= 3 else { return nil }
        func b(_ x: CGFloat) -> Int { Int((min(1, max(0, x)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", b(k[0]), b(k[1]), b(k[2]))
    }
}

extension Color {
    /// "#RRGGBB"
    init?(hex: String) {
        guard let h = SubtitleStyleValues.hex(hex), let v = UInt32(h.dropFirst(), radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

extension AppSettings {
    static let subtitleSettingNames = ["size", "color", "background", "position", "frame_size"].map { "app.subtitle_\($0)" }
}

extension SubtitleStyleValues {
    /// From UserDefaults (app.subtitle_*), missing fields = system
    static func off(_ d: UserDefaults) -> SubtitleStyleValues {
        var w = SubtitleStyleValues()
        // Settings keep their German suffixes and internal values; `set` takes wire field names and values
        let fields = ["size": "size", "color": "color", "background": "background", "position": "position", "frame_size": "image_size"]
        for (suffix, f) in fields {
            guard let v = d.object(forKey: "app.subtitle_\(suffix)") else { continue }
            var j: JSONValue = (v as? String).map(JSONValue.text) ?? (v as? NSNumber).map { .number($0.doubleValue) } ?? .null
            if let t = j.text, f == "background" { j = .text(WireValues.out(t, WireValues.subtitleBackground)) }
            if let t = j.text, f == "position" { j = .text(WireValues.out(t, WireValues.subtitlePosition)) }
            try? w.set(f, j)
        }
        return w
    }

    func save(_ d: UserDefaults) {
        let z: [String: Any?] = ["size": size, "color": color, "background": backdrop, "position": position, "frame_size": imageSize]
        for (f, v) in z {
            if let v { d.set(v, forKey: "app.subtitle_\(f)") } else { d.removeObject(forKey: "app.subtitle_\(f)") }
        }
    }

    /// Value of a field for get_settings: number, text or "system"
    func json(_ f: String) -> JSONValue {
        switch f {
        case "size": size.map(JSONValue.number) ?? "system"
        case "frame_size": imageSize.map(JSONValue.number) ?? "system"
        case "color": color.map(JSONValue.text) ?? "system"
        case "background": backdrop.map(JSONValue.text) ?? "system"
        case "position": position.map(JSONValue.text) ?? "system"
        default: .null
        }
    }
}

/// In the track list: appearance for this playback only (size, position, background), like
/// set_subtitle_style without persisting. Identifiers subtitle:size-, subtitle:size+, subtitle:position,
/// subtitle:background, subtitle:standard.
struct SubtitleControls: View {
    @Environment(AppSettings.self) private var settings
    @Environment(AppSession.self) private var session

    var body: some View {
        let w = effective
        VStack(alignment: .leading, spacing: 8) {
            Text("Subtitle appearance").font(.headline).padding(.top).accessibilityAddTraits(.isHeader)
            HStack(spacing: 12) {
                Text("Size")
                Spacer()
                Button("Smaller", systemImage: "textformat.size.smaller") { Self.change(session, settings, "size-") }
                    .labelStyle(.iconOnly).disabled((w.size ?? 1) <= 0.5).identifier("subtitle:size-")
                Text((w.size ?? 1).formatted(.percent.precision(.fractionLength(0)))).monospacedDigit().frame(minWidth: 70)
                Button("Larger", systemImage: "textformat.size.larger") { Self.change(session, settings, "size+") }
                    .labelStyle(.iconOnly).disabled((w.size ?? 1) >= 2).identifier("subtitle:size+")
            }
            Button(w.position == "top" ? String(localized: "Position: top") : String(localized: "Position: bottom")) {
                Self.change(session, settings, "position")
            }
            .identifier("subtitle:position")
            Button(String(localized: "Background: \(Self.backgroundName(w.backdrop ?? "none"))")) {
                Self.change(session, settings, "background")
            }
            .identifier("subtitle:background")
            if session.subtitleStyle != SubtitleStyleValues() {
                Button("As in Settings") { Self.change(session, settings, "standard") }
                    .identifier("subtitle:standard")
            }
        }
    }

    private var effective: SubtitleStyleValues {
        SubtitleAppearance(system: SystemSubtitles.shared.values, settings: settings.subtitleStyle, playback: session.subtitleStyle).effective
    }

    /// The same change for button and control (activate subtitle:<what>)
    static func change(_ session: AppSession, _ settings: AppSettings, _ was: String) {
        let w = SubtitleAppearance(system: SystemSubtitles.shared.values, settings: settings.subtitleStyle,
                                      playback: session.subtitleStyle).effective
        var s = session.subtitleStyle
        switch was {
        case "size-": s.size = max(0.5, ((w.size ?? 1) * 10 - 1).rounded() / 10)
        case "size+": s.size = min(2, ((w.size ?? 1) * 10 + 1).rounded() / 10)
        case "position": s.position = w.position == "top" ? "bottom" : "top"
        case "background":
            let l = SubtitleStyleValues.backgrounds
            s.backdrop = l[((l.firstIndex(of: w.backdrop ?? "none") ?? 0) + 1) % l.count]
        case "standard": s = SubtitleStyleValues()
        default: return
        }
        session.subtitleStyle = s
    }

    static func backgroundName(_ h: String) -> String {
        switch h {
        case "half": String(localized: "semi-transparent")
        case "full": String(localized: "opaque")
        default: String(localized: "None")
        }
    }
}

/// Settings: subtitle appearance; "Same as System" follows Apple's subtitle setting.
struct SubtitleSettings: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let sys = SystemSubtitles.shared.values
        Section {
            Picker("Size", selection: field(\.size)) {
                Text("Same as System (\((sys.size ?? 1).formatted(.percent.precision(.fractionLength(0)))))").tag(Double?.none)
                ForEach([0.75, 1, 1.25, 1.5, 2], id: \.self) { Text($0.formatted(.percent.precision(.fractionLength(0)))).tag(Double?.some($0)) }
            }
            .identifier("app.subtitle_size")
            Picker("Color", selection: field(\.color)) {
                Text("Same as System").tag(String?.none)
                Text("White").tag(String?.some("#FFFFFF"))
                Text("Yellow").tag(String?.some("#FFE600"))
                Text("Cyan").tag(String?.some("#00FFFF"))
                Text("Green").tag(String?.some("#4CFF4C"))
                if let f = settings.subtitleStyle.color, !["#FFFFFF", "#FFE600", "#00FFFF", "#4CFF4C"].contains(f) { Text(verbatim: f).tag(String?.some(f)) }
            }
            .identifier("app.subtitle_color")
            Picker("Background", selection: field(\.backdrop)) {
                Text("Same as System (\(SubtitleControls.backgroundName(sys.backdrop ?? "none")))").tag(String?.none)
                ForEach(SubtitleStyleValues.backgrounds, id: \.self) { Text(SubtitleControls.backgroundName($0)).tag(String?.some($0)) }
            }
            .identifier("app.subtitle_background")
            Picker("Position", selection: field(\.position)) {
                Text("Bottom").tag(String?.none)
                Text("Top").tag(String?.some("top"))
            }
            .identifier("app.subtitle_position")
            Picker("Image subtitles", selection: field(\.imageSize)) {
                Text("As broadcast").tag(Double?.none)
                ForEach([0.75, 1.25, 1.5], id: \.self) { Text($0.formatted(.percent.precision(.fractionLength(0)))).tag(Double?.some($0)) }
            }
            .identifier("app.subtitle_frame_size")
        } header: {
            Text("Subtitle appearance")
        } footer: {
            Text("“Like the system” follows the subtitle setting in Accessibility. During playback you can change the appearance for the current movie.")
        }
    }

    private func field<T>(_ k: WritableKeyPath<SubtitleStyleValues, T>) -> Binding<T> {
        Binding(get: { settings.subtitleStyle[keyPath: k] }, set: { settings.subtitleStyle[keyPath: k] = $0 })
    }
}

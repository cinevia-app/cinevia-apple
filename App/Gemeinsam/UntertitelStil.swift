import FilmhortProtokoll
import FilmhortSteuerung
import Foundation
import MediaAccessibility
import SwiftUI

// Darstellung der Untertitel in drei Ebenen: System (Apple-Einstellung fuer Untertitel, MACaptionAppearance) <
// Einstellung der App (app.untertitel_*) < laufende Wiedergabe (nur bis zum naechsten Oeffnen). Steuerung:
// untertitel_darstellung_lesen/_setzen, einstellungen_setzen.

/// Werte aus Einstellungen ▸ Bedienungshilfen ▸ Untertitel (bzw. am Mac Systemeinstellungen). Wird beim Wechsel dort neu gelesen.
@Observable @MainActor
final class SystemUntertitel {
    static let geteilt = SystemUntertitel()
    private(set) var werte: UntertitelStilWerte
    @ObservationIgnored private var beobachter: NSObjectProtocol?

    private init() {
        werte = Self.lies()
        beobachter = NotificationCenter.default.addObserver(forName: Notification.Name(kMACaptionAppearanceSettingsChangedNotification as String),
                                                            object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { SystemUntertitel.geteilt.werte = SystemUntertitel.lies() }
        }
    }

    static func lies() -> UntertitelStilWerte {
        var b = MACaptionAppearanceBehavior.useValue
        let groesse = Double(MACaptionAppearanceGetRelativeCharacterSize(.user, &b))
        let vorne = MACaptionAppearanceCopyForegroundColor(.user, &b).takeRetainedValue()
        let deckkraft = Double(MACaptionAppearanceGetBackgroundOpacity(.user, &b))
        let hintergrund = deckkraft < 0.05 ? "keiner" : deckkraft < 0.9 ? "halb" : "voll"
        return UntertitelStilWerte(groesse: min(2, max(0.5, groesse.isFinite && groesse > 0 ? (groesse * 100).rounded() / 100 : 1)),
                                   farbe: hex(vorne) ?? "#FFFFFF", hintergrund: hintergrund, position: "unten", bildgroesse: 1)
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
        guard let h = UntertitelStilWerte.hex(hex), let v = UInt32(h.dropFirst(), radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

extension AppEinstellungen {
    static let untertitelNamen = ["groesse", "farbe", "hintergrund", "position", "bildgroesse"].map { "app.untertitel_\($0)" }
}

extension UntertitelStilWerte {
    /// Aus UserDefaults (app.untertitel_*), fehlende Felder = System
    static func aus(_ d: UserDefaults) -> UntertitelStilWerte {
        var w = UntertitelStilWerte()
        for f in felder {
            guard let v = d.object(forKey: "app.untertitel_\(f)") else { continue }
            let j: JSONWert = (v as? String).map(JSONWert.text) ?? (v as? NSNumber).map { .zahl($0.doubleValue) } ?? .null
            try? w.setze(f, j)
        }
        return w
    }

    func speichere(_ d: UserDefaults) {
        let z: [String: Any?] = ["groesse": groesse, "farbe": farbe, "hintergrund": hintergrund, "position": position, "bildgroesse": bildgroesse]
        for (f, v) in z {
            if let v { d.set(v, forKey: "app.untertitel_\(f)") } else { d.removeObject(forKey: "app.untertitel_\(f)") }
        }
    }

    /// Wert eines Felds fuer einstellungen_lesen: Zahl, Text oder "system"
    func json(_ f: String) -> JSONWert {
        switch f {
        case "groesse": groesse.map(JSONWert.zahl) ?? "system"
        case "bildgroesse": bildgroesse.map(JSONWert.zahl) ?? "system"
        case "farbe": farbe.map(JSONWert.text) ?? "system"
        case "hintergrund": hintergrund.map(JSONWert.text) ?? "system"
        case "position": position.map(JSONWert.text) ?? "system"
        default: .null
        }
    }
}

/// In der Spurenliste: Darstellung nur fuer diese Wiedergabe (Groesse, Position, Hintergrund), wie
/// untertitel_darstellung_setzen ohne dauerhaft. Kennungen untertitel:groesse-, untertitel:groesse+, untertitel:position,
/// untertitel:hintergrund, untertitel:standard.
struct UntertitelRegler: View {
    @Environment(AppEinstellungen.self) private var einstellungen
    @Environment(Sitzung.self) private var sitzung

    var body: some View {
        let w = wirksam
        VStack(alignment: .leading, spacing: 8) {
            Text("Untertitel-Darstellung").font(.headline).padding(.top).accessibilityAddTraits(.isHeader)
            HStack(spacing: 12) {
                Text("Größe")
                Spacer()
                Button("Kleiner", systemImage: "textformat.size.smaller") { Self.aendere(sitzung, einstellungen, "groesse-") }
                    .labelStyle(.iconOnly).disabled((w.groesse ?? 1) <= 0.5).kennung("untertitel:groesse-")
                Text((w.groesse ?? 1).formatted(.percent.precision(.fractionLength(0)))).monospacedDigit().frame(minWidth: 70)
                Button("Größer", systemImage: "textformat.size.larger") { Self.aendere(sitzung, einstellungen, "groesse+") }
                    .labelStyle(.iconOnly).disabled((w.groesse ?? 1) >= 2).kennung("untertitel:groesse+")
            }
            Button(w.position == "oben" ? String(localized: "Position: oben") : String(localized: "Position: unten")) {
                Self.aendere(sitzung, einstellungen, "position")
            }
            .kennung("untertitel:position")
            Button(String(localized: "Hintergrund: \(Self.hintergrundName(w.hintergrund ?? "keiner"))")) {
                Self.aendere(sitzung, einstellungen, "hintergrund")
            }
            .kennung("untertitel:hintergrund")
            if sitzung.untertitelStil != UntertitelStilWerte() {
                Button("Wie in den Einstellungen") { Self.aendere(sitzung, einstellungen, "standard") }
                    .kennung("untertitel:standard")
            }
        }
    }

    private var wirksam: UntertitelStilWerte {
        UntertitelDarstellung(system: SystemUntertitel.geteilt.werte, einstellung: einstellungen.untertitelStil, wiedergabe: sitzung.untertitelStil).wirksam
    }

    /// Dieselbe Aenderung fuer Knopf und Steuerung (aktivieren untertitel:<was>)
    static func aendere(_ sitzung: Sitzung, _ einstellungen: AppEinstellungen, _ was: String) {
        let w = UntertitelDarstellung(system: SystemUntertitel.geteilt.werte, einstellung: einstellungen.untertitelStil,
                                      wiedergabe: sitzung.untertitelStil).wirksam
        var s = sitzung.untertitelStil
        switch was {
        case "groesse-": s.groesse = max(0.5, ((w.groesse ?? 1) * 10 - 1).rounded() / 10)
        case "groesse+": s.groesse = min(2, ((w.groesse ?? 1) * 10 + 1).rounded() / 10)
        case "position": s.position = w.position == "oben" ? "unten" : "oben"
        case "hintergrund":
            let l = UntertitelStilWerte.hintergruende
            s.hintergrund = l[((l.firstIndex(of: w.hintergrund ?? "keiner") ?? 0) + 1) % l.count]
        case "standard": s = UntertitelStilWerte()
        default: return
        }
        sitzung.untertitelStil = s
    }

    static func hintergrundName(_ h: String) -> String {
        switch h {
        case "halb": String(localized: "halbtransparent")
        case "voll": String(localized: "deckend")
        default: String(localized: "keiner")
        }
    }
}

/// Einstellungen: Darstellung der Untertitel; "Wie das System" folgt der Apple-Einstellung fuer Untertitel.
struct UntertitelEinstellungen: View {
    @Environment(AppEinstellungen.self) private var einstellungen

    var body: some View {
        let sys = SystemUntertitel.geteilt.werte
        Section {
            Picker("Größe", selection: feld(\.groesse)) {
                Text("Wie das System (\((sys.groesse ?? 1).formatted(.percent.precision(.fractionLength(0)))))").tag(Double?.none)
                ForEach([0.75, 1, 1.25, 1.5, 2], id: \.self) { Text($0.formatted(.percent.precision(.fractionLength(0)))).tag(Double?.some($0)) }
            }
            .kennung("app.untertitel_groesse")
            Picker("Farbe", selection: feld(\.farbe)) {
                Text("Wie das System").tag(String?.none)
                Text("Weiß").tag(String?.some("#FFFFFF"))
                Text("Gelb").tag(String?.some("#FFE600"))
                Text("Cyan").tag(String?.some("#00FFFF"))
                Text("Grün").tag(String?.some("#4CFF4C"))
                if let f = einstellungen.untertitelStil.farbe, !["#FFFFFF", "#FFE600", "#00FFFF", "#4CFF4C"].contains(f) { Text(verbatim: f).tag(String?.some(f)) }
            }
            .kennung("app.untertitel_farbe")
            Picker("Hintergrund", selection: feld(\.hintergrund)) {
                Text("Wie das System (\(UntertitelRegler.hintergrundName(sys.hintergrund ?? "keiner")))").tag(String?.none)
                ForEach(UntertitelStilWerte.hintergruende, id: \.self) { Text(UntertitelRegler.hintergrundName($0)).tag(String?.some($0)) }
            }
            .kennung("app.untertitel_hintergrund")
            Picker("Position", selection: feld(\.position)) {
                Text("Unten").tag(String?.none)
                Text("Oben").tag(String?.some("oben"))
            }
            .kennung("app.untertitel_position")
            Picker("Bilduntertitel", selection: feld(\.bildgroesse)) {
                Text("Wie gesendet").tag(Double?.none)
                ForEach([0.75, 1.25, 1.5], id: \.self) { Text($0.formatted(.percent.precision(.fractionLength(0)))).tag(Double?.some($0)) }
            }
            .kennung("app.untertitel_bildgroesse")
        } header: {
            Text("Untertitel-Darstellung")
        } footer: {
            Text("„Wie das System“ folgt der Einstellung für Untertitel in den Bedienungshilfen. In der Wiedergabe lässt sich die Darstellung für den laufenden Film ändern.")
        }
    }

    private func feld<T>(_ k: WritableKeyPath<UntertitelStilWerte, T>) -> Binding<T> {
        Binding(get: { einstellungen.untertitelStil[keyPath: k] }, set: { einstellungen.untertitelStil[keyPath: k] = $0 })
    }
}

import AVFoundation
import FilmhortProtokoll
import FilmhortSteuerung
import SwiftUI
#if os(tvOS)
import AVKit
#endif
#if canImport(UIKit)
import UIKit
#endif

// Einrichtungshinweise: Geraete-Einstellungen, die eine App nicht selbst setzen darf und deren Fehlen sonst niemand merkt
// (Apple TV: "Inhalt anpassen" aus, der Fernseher bleibt bei 60 Hz SDR). Muster fuer jeden Hinweis:
// - Die App zeigt von sich aus, was zu tun ist, solange es nicht erledigt ist: als Schritt des Erststarts (nach dem
//   Koppeln, vor der Mediathek), danach beim Start und vor der ersten Wiedergabe. Ist es erledigt, zeigt sie nichts
//   (in den Einstellungen nur den gruenen Zustand).
// - Karte: Ueberschrift, ein Satz warum, nummerierte Schritte mit den Menuenamen des Systems, ein erzeugtes Bild der
//   Einstellungsseite, "Einstellungen oeffnen" (Fokus) und "Spaeter". "Nicht mehr fragen" nur in den Einstellungen der App.
// - Nach der Rueckkehr in die App sofort neu pruefen; passt es nun, kurz "Erledigt" mit Haken, dann weiter.
// - Nicht erkennbar (`unbekannt`): nichts zeigen.
// Weitere Hinweise (Audioformat, Netzwerkfreigabe) brauchen nur einen Eintrag in `Einrichtungshinweis.alle` und eine
// Pruefung in `Einrichtung.ermittle`.

struct Einrichtungshinweis: Identifiable, Equatable {
    /// Kennung fuer Steuerung und Einstellungen (`app.hinweise_aus`)
    let id: String
    let titel: String
    /// Ein Satz: was ohne die Einstellung passiert
    let warum: String
    /// Schritte mit den Bezeichnungen des Systems
    let schritte: [String]
    /// Erzeugtes Bild der Zielseite (kein Bildschirmfoto)
    let bild: EinstellungsBild.Inhalt
    /// Kurzform fuer Einstellungen und HUD
    let kurz: String
    let kurzErledigt: String
    let kurzOffen: String

    /// Reihenfolge = Vorrang: ein spaeterer Hinweis erscheint erst, wenn die frueheren erledigt oder abbestellt sind.
    static var alle: [Einrichtungshinweis] { [inhaltAnpassen, hdrAusgabe] }

    static func mit(_ id: String) -> Einrichtungshinweis? { alle.first { $0.id == id } }

    static var inhaltAnpassen: Einrichtungshinweis {
        Einrichtungshinweis(
            id: "inhalt_anpassen",
            titel: String(localized: "Bildrate und HDR anpassen"),
            warum: String(localized: "Sonst laufen Filme mit 60 Hz und ohne HDR: Kinofilme ruckeln leicht, HDR-Filme wirken flau."),
            // openSettingsURLString oeffnet auf tvOS 27 die oberste Ebene der Einstellungen (EinrichtungTests, docs/offen.md)
            schritte: [String(localized: "„Einstellungen“ öffnen"),
                       String(localized: "„Video und Audio“ wählen"),
                       String(localized: "„Inhalt anpassen“ wählen"),
                       String(localized: "„Dynamikbereich anpassen“ und „Bildrate anpassen“ einschalten")],
            bild: .init(pfad: [String(localized: "Einstellungen"), String(localized: "Video und Audio")],
                        kopf: String(localized: "Inhalt anpassen"),
                        zeilen: [(String(localized: "Dynamikbereich anpassen"), String(localized: "Ein")),
                                 (String(localized: "Bildrate anpassen"), String(localized: "Ein"))]),
            kurz: String(localized: "Bildrate und HDR"),
            kurzErledigt: String(localized: "Apple TV passt an"),
            kurzOffen: String(localized: "Apple TV passt nicht an"))
    }

    static var hdrAusgabe: Einrichtungshinweis {
        Einrichtungshinweis(
            id: "hdr_ausgabe",
            titel: String(localized: "HDR-Ausgabe einschalten"),
            warum: String(localized: "Der Fernseher kann HDR, das Apple TV gibt aber nur SDR aus: HDR-Filme laufen ohne HDR."),
            schritte: [String(localized: "„Einstellungen“ öffnen"),
                       String(localized: "„Video und Audio“ wählen"),
                       String(localized: "„Format“ wählen"),
                       String(localized: "Ein Format mit „HDR“ wählen, etwa „4K HDR“")],
            bild: .init(pfad: [String(localized: "Einstellungen"), String(localized: "Video und Audio")],
                        kopf: String(localized: "Format"),
                        zeilen: [(String(localized: "4K HDR"), "✓"), (String(localized: "4K SDR"), "")]),
            kurz: String(localized: "HDR-Ausgabe"),
            kurzErledigt: String(localized: "HDR möglich"),
            kurzOffen: String(localized: "nur SDR"))
    }
}

/// Stand und Ablauf aller Einrichtungshinweise. Eine Instanz je App (`geteilt` fuer Wiedergabe und Steuerung).
@Observable @MainActor final class Einrichtung {
    enum Zustand: String { case erledigt, offen, unbekannt }

    static weak var geteilt: Einrichtung?

    /// Offene Karte (id) und ob sie gerade "Erledigt" zeigt
    private(set) var karte: String?
    private(set) var erledigt = false
    /// Je Hinweis: Zustand und bei einer Wiedergabe gemessene Luecken (`bildrate`, `dynamik`)
    private(set) var stand: [String: Zustand] = [:]
    private(set) var fehlt: [String: [String]] = [:]
    private(set) var spaeter: Set<String> = []
    private(set) var aus: Set<String>
    /// Rohwerte der letzten Pruefung (Steuerung)
    private(set) var anpassenErlaubt: Bool?
    private(set) var hdrMoeglich = false
    private(set) var hdrAktiv = false

    /// Von sich aus zeigen (Start, erste Wiedergabe). Aus im Testbetrieb der Steuerung, sonst verdeckt die Karte
    /// jede automatische Bedienung; `-einrichtung-hinweise an|aus` erzwingt es.
    let automatisch: Bool

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var beimStartGezeigt = false
    @ObservationIgnored private var vorWiedergabeGezeigt = false
    @ObservationIgnored private var warten: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var wartetAufRueckkehr = false

    static let ausSchluessel = "app.hinweise_aus"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        aus = Set((defaults.string(forKey: Self.ausSchluessel) ?? "").split(separator: ",").map(String.init))
        switch Startargumente.wert("-einrichtung-hinweise") {
        case "an"?: automatisch = true
        case "aus"?: automatisch = false
        default: automatisch = !Startargumente.steuerungImTest && !Startargumente.messlauf
        }
        Self.geteilt = self
        pruefe()
    }

    func zustand(_ id: String) -> Zustand { stand[id] ?? .unbekannt }

    /// Liest den Zustand aller Hinweise neu
    func pruefe() {
        var s: [String: Zustand] = [:]
        for h in Einrichtungshinweis.alle { s[h.id] = ermittle(h.id) }
        stand = s
    }

    private func ermittle(_ id: String) -> Zustand {
        #if os(tvOS)
        let m = Self.fenster()?.avDisplayManager
        anpassenErlaubt = m?.isDisplayCriteriaMatchingEnabled
        hdrMoeglich = HDRFaehigkeit.wert ?? false  // im Hintergrund gelesen; kommt der Wert, prueft HDRFaehigkeit neu
        hdrAktiv = (Self.fenster()?.windowScene?.screen ?? UIScreen.main).currentEDRHeadroom > 1.001
        switch id {
        case "inhalt_anpassen":
            // Eine Eigenschaft fuer beide Schalter: false heisst beide aus. Ist nur einer aus, zeigt das erst die Messung
            // bei einer Wiedergabe (`gemessen`).
            guard let a = anpassenErlaubt else { return .unbekannt }
            return a && (fehlt[id] ?? []).isEmpty ? .erledigt : .offen
        case "hdr_ausgabe":
            // Erkennbar nur: Fernseher kann HDR (eligibleForHDRPlayback), Ausgang laeuft SDR und nichts schaltet um.
            // Kann der Fernseher laut tvOS kein HDR (auch wenn das Panel es koennte), ist es nicht erkennbar.
            guard hdrMoeglich else { return .unbekannt }
            if hdrAktiv || anpassenErlaubt == true { return .erledigt }
            return .offen
        default: return .unbekannt
        }
        #else
        // iOS und macOS schalten selbst um bzw. haben keine solche Einstellung, die sich verlaesslich lesen liesse
        return .unbekannt
        #endif
    }

    /// Naechster Hinweis, der von sich aus erscheinen soll
    /// `trotzSpaeter`: vor der ersten Wiedergabe kommt die Karte wieder, auch wenn beim Start "Spaeter" gewaehlt war
    private func naechster(trotzSpaeter: Bool = false) -> Einrichtungshinweis? {
        for h in Einrichtungshinweis.alle {
            guard zustand(h.id) == .offen, !aus.contains(h.id) else { continue }
            if spaeter.contains(h.id), !trotzSpaeter { return nil }
            return h
        }
        return nil
    }

    /// Hinweise, die gerade offen sind (Einstellungen, Menue der Wiedergabe)
    var offene: [Einrichtungshinweis] { Einrichtungshinweis.alle.filter { zustand($0.id) == .offen } }

    // MARK: Ablauf

    /// Beim Start (nach dem Koppeln, vor der Mediathek): einmal je Start
    func zeigeBeimStart() {
        guard automatisch, !beimStartGezeigt, karte == nil else { return }
        pruefe()
        guard let h = naechster() else { return }
        beimStartGezeigt = true
        karte = h.id
        Startargumente.log("EINRICHTUNG Karte \(h.id) beim Start")
    }

    /// Vor der ersten Wiedergabe dieses Starts: zeigt die Karte und wartet, bis sie geschlossen ist
    func vorWiedergabe() async {
        guard automatisch, !vorWiedergabeGezeigt else { return }
        vorWiedergabeGezeigt = true
        pruefe()
        guard karte == nil, let h = naechster(trotzSpaeter: true) else { return }
        karte = h.id
        Startargumente.log("EINRICHTUNG Karte \(h.id) vor der Wiedergabe")
        await withCheckedContinuation { warten.append($0) }
    }

    /// Von Hand (Einstellungen, "Warum 60 Hz?", Steuerung): nur solange offen
    @discardableResult func zeige(_ id: String) -> Bool {
        pruefe()
        guard zustand(id) == .offen else { return false }
        erledigt = false
        karte = id
        return true
    }

    func spaeterGedrueckt() {
        if let k = karte { spaeter.insert(k) }
        schliesse()
    }

    func oeffneEinstellungen() {
        #if canImport(UIKit)
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        wartetAufRueckkehr = true
        Startargumente.log("EINRICHTUNG oeffne \(url.absoluteString)")
        UIApplication.shared.open(url)
        #endif
    }

    /// Die App ist wieder vorn (scenePhase active): sofort neu pruefen, bei Erfolg kurz "Erledigt", dann weiter
    func zurueckInDerApp() {
        let k = karte
        pruefe()
        wartetAufRueckkehr = false
        guard let k, zustand(k) != .offen else { return }
        erledigt = true
        Startargumente.log("EINRICHTUNG \(k) erledigt")
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            if self.karte == k, self.erledigt { self.schliesse() }
        }
    }

    /// Wie zurueckInDerApp, fuer die Steuerung ohne Wartezeit
    func pruefeKarte() {
        guard let k = karte else { pruefe(); return }
        pruefe()
        if zustand(k) != .offen { schliesse() }
    }

    func setzeAus(_ id: String, _ an: Bool) {
        if an { aus.insert(id) } else { aus.remove(id) }
        defaults.set(aus.sorted().joined(separator: ","), forKey: Self.ausSchluessel)
        if an, karte == id { schliesse() }
    }

    private func schliesse() {
        karte = nil
        erledigt = false
        let w = warten
        warten = []
        w.forEach { $0.resume() }
    }

    // MARK: Messung bei der Wiedergabe

    /// Einige Sekunden nach Beginn einer Wiedergabe: hat das Geraet umgeschaltet, wie gewuenscht? Erkennt, ob nur einer
    /// der Schalter fehlt (Bildrate: Wunsch 23,976/24/25/30, gemessen um 60; Dynamik: Wunsch HDR, Ausgang SDR).
    func pruefeWiedergabe() async {
        #if os(tvOS)
        try? await Task.sleep(for: .seconds(3))
        _ = Anzeigemodus.geteilt.stand() // startet die Messung
        try? await Task.sleep(for: .seconds(3))
        guard !Task.isCancelled, case .objekt(let o) = Anzeigemodus.geteilt.stand(), o["umschaltung_laeuft"]?.bool != true,
              o["anpassen_erlaubt"]?.bool == true, case .objekt(let k)? = o["kriterien"] else { return }
        var luecke: [String] = []
        if let r = k["bildrate"]?.zahl, r > 20, r < 31, let hz = o["gemessen_hz"]?.zahl, hz > 45, abs(hz - 2 * r) > 1 {
            luecke.append("bildrate")
        }
        if let d = k["dynamik"]?.text, d != "sdr", o["hdr_moeglich"]?.bool == true, o["hdr_aktiv"]?.bool == false {
            luecke.append("dynamik")
        }
        Startargumente.log("EINRICHTUNG Messung: Wunsch \(k["bildrate"]?.zahl ?? 0) \(k["dynamik"]?.text ?? "-"), "
                           + "gemessen \(o["gemessen_hz"]?.zahl ?? 0) Hz, hdr_aktiv \(o["hdr_aktiv"]?.bool ?? false), fehlt \(luecke)")
        fehlt["inhalt_anpassen"] = luecke
        pruefe()
        #endif
    }

    /// Text fuer die Karte, wenn bei der Messung nur ein Schalter fehlte
    func fehltText(_ id: String) -> String? {
        switch fehlt[id] ?? [] {
        case ["bildrate"]: String(localized: "Gemessen: „Bildrate anpassen“ ist aus.")
        case ["dynamik"]: String(localized: "Gemessen: „Dynamikbereich anpassen“ ist aus.")
        case let f where f.count == 2: String(localized: "Gemessen: beide Schalter sind aus.")
        default: nil
        }
    }

    // MARK: Steuerung

    func json() -> JSONWert {
        pruefe()
        let h: [JSONWert] = Einrichtungshinweis.alle.map { h in
            ["id": .text(h.id), "titel": .text(h.titel), "zustand": .text(zustand(h.id).rawValue),
             "fehlt": .liste((fehlt[h.id] ?? []).map { .text($0) }), "nicht_mehr_fragen": .bool(aus.contains(h.id)),
             "spaeter": .bool(spaeter.contains(h.id))]
        }
        return ["hinweise": .liste(h), "anpassen_erlaubt": anpassenErlaubt.map { .bool($0) } ?? .null,
                "hdr_moeglich": .bool(hdrMoeglich), "hdr_aktiv": .bool(hdrAktiv),
                "karte": karte.map { .text($0) } ?? .null, "erledigt": .bool(erledigt)]
    }

    func bestaetige(_ id: String, aktion: String) throws -> JSONWert {
        guard Einrichtungshinweis.mit(id) != nil else { throw SteuerFehler("hinweis_unbekannt", "Unbekannter Hinweis \(id).", status: 404) }
        switch aktion {
        case "zeigen":
            guard zeige(id) else { throw SteuerFehler("hinweis_erledigt", "\(id) ist nicht offen.", status: 409) }
        case "spaeter":
            spaeter.insert(id)
            if karte == id { schliesse() }
        case "pruefen": pruefeKarte()
        case "nicht_mehr_fragen": setzeAus(id, true)
        case "wieder_fragen": setzeAus(id, false); spaeter.remove(id)
        default:
            throw SteuerFehler("ungueltige_anfrage", "aktion: zeigen, spaeter, pruefen, nicht_mehr_fragen oder wieder_fragen.", status: 400)
        }
        return json()
    }

    #if canImport(UIKit)
    static func fenster() -> UIWindow? {
        if let f = Anzeigemodus.geteilt.fenster { return f }
        let szenen = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return szenen.flatMap(\.windows).first { $0.isKeyWindow } ?? szenen.first?.windows.first
    }
    #endif
}

// MARK: - Karte

/// Die Karte eines Hinweises, bildschirmfuellend. Kennungen `hinweis:<id>`, `hinweis_schritt:<n>`, `hinweis_bild`,
/// `hinweis_einstellungen`, `hinweis_spaeter`, `hinweis_erledigt`.
struct EinrichtungsKarte: View {
    @Environment(Einrichtung.self) private var einrichtung
    let hinweis: Einrichtungshinweis
    @FocusState private var fokus: String?

    #if os(tvOS)
    static let grund = Color.black
    #elseif os(iOS)
    static let grund = Color(uiColor: .systemBackground)
    #else
    static let grund = Color(nsColor: .windowBackgroundColor)
    #endif

    #if os(tvOS)
    static let breite: CGFloat = 1500
    static let schrift = Font.body
    #else
    static let breite: CGFloat = 640
    static let schrift = Font.body
    #endif

    var body: some View {
        Group {
            if einrichtung.erledigt {
                VStack(spacing: 24) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 96)).foregroundStyle(Color.erfolg)
                        .accessibilityHidden(true)
                    Text("Erledigt").font(.title)
                }
                .accessibilityElement(children: .combine)
                .kennung("hinweis_erledigt")
            } else {
                inhalt
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Self.grund.ignoresSafeArea())
    }

    private var inhalt: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                Text(hinweis.titel).font(.largeTitle.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .kennung("hinweis:\(hinweis.id)")
                Text(hinweis.warum).font(Self.schrift).fixedSize(horizontal: false, vertical: true)
                if let f = einrichtung.fehltText(hinweis.id) {
                    Text(f).font(Self.schrift).foregroundStyle(Color.warnung).fixedSize(horizontal: false, vertical: true)
                }
                schritteUndBild
                Text("Apple erlaubt keiner App, diese Einstellung selbst zu ändern. Der Knopf öffnet die Einstellungen des Apple TV; danach diese App wieder öffnen, sie prüft dann sofort.")
                    .font(.callout).foregroundStyle(.nebentext).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 16) {
                    Button("Einstellungen öffnen") { einrichtung.oeffneEinstellungen() }
                        .buttonStyle(.borderedProminent)
                        .focused($fokus, equals: "einstellungen")
                        .kennung("hinweis_einstellungen")
                    Button("Später") { einrichtung.spaeterGedrueckt() }
                        .focused($fokus, equals: "spaeter")
                        .kennung("hinweis_spaeter")
                }
            }
            .frame(maxWidth: Self.breite, alignment: .leading)
            .padding(48)
            .frame(maxWidth: .infinity)
        }
        .defaultFocus($fokus, "einstellungen")
        .task {
            try? await Task.sleep(for: .milliseconds(200))
            if fokus == nil { fokus = "einstellungen" }
        }
        #if os(tvOS)
        // Menue-Taste: wie "Spaeter"
        .onExitCommand { einrichtung.spaeterGedrueckt() }
        #endif
    }

    @ViewBuilder private var schritteUndBild: some View {
        let schritte = VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(hinweis.schritte.enumerated()), id: \.offset) { i, s in
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text(verbatim: "\(i + 1).").font(Self.schrift.weight(.semibold)).monospacedDigit()
                    Text(s).font(Self.schrift).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .kennung("hinweis_schritt:\(i + 1)")
            }
        }
        #if os(tvOS)
        HStack(alignment: .top, spacing: 60) {
            schritte.frame(maxWidth: 720, alignment: .leading)
            EinstellungsBild(inhalt: hinweis.bild).frame(width: 640)
        }
        #else
        schritte
        EinstellungsBild(inhalt: hinweis.bild).frame(maxWidth: 420)
        #endif
    }
}

/// Erzeugtes Bild einer Einstellungsseite des Systems (kein Bildschirmfoto): Pfad, Ueberschrift, Zeilen mit Wert,
/// die erste hervorgehoben. Fuer VoiceOver ein Bild mit Beschreibung.
struct EinstellungsBild: View {
    struct Inhalt: Equatable {
        let pfad: [String]
        let kopf: String
        let zeilen: [(String, String)]
        static func == (a: Inhalt, b: Inhalt) -> Bool {
            a.pfad == b.pfad && a.kopf == b.kopf && a.zeilen.map(\.0) == b.zeilen.map(\.0) && a.zeilen.map(\.1) == b.zeilen.map(\.1)
        }
    }
    let inhalt: Inhalt

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: inhalt.pfad.joined(separator: " › ")).font(.caption).foregroundStyle(Color.bildNebentext)
            Text(verbatim: inhalt.kopf).font(.headline).foregroundStyle(Color.bildText)
            ForEach(Array(inhalt.zeilen.enumerated()), id: \.offset) { i, z in
                HStack {
                    Text(verbatim: z.0)
                    Spacer()
                    Text(verbatim: z.1).fontWeight(.semibold)
                }
                .font(.callout)
                .foregroundStyle(i == 0 ? Color.black : Color.bildText)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(i == 0 ? Color.white : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(24)
        .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 18))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Bild der Einstellungsseite „\(inhalt.kopf)“: \(inhalt.zeilen.map { "\($0.0) \($0.1)" }.joined(separator: ", "))"))
        .accessibilityAddTraits(.isImage)
        .kennung("hinweis_bild")
    }
}

private extension Color {
    /// Auf dem dunklen Bild (0,16 Weiss): 13,9:1 bzw. 7,4:1
    static let bildText = Color(white: 0.96)
    static let bildNebentext = Color(white: 0.72)
}

/// Zeigt die Karte ueber der Ansicht, solange `einrichtung.karte` gesetzt ist und `aktiv` gilt (HauptAnsicht und
/// Einstellungen praesentieren je fuer sich, weil auf tvOS nur ein Vollbild zugleich geht).
struct EinrichtungsKarteZeigen: ViewModifier {
    @Environment(Einrichtung.self) private var einrichtung
    let aktiv: Bool

    func body(content: Content) -> some View {
        let offen = Binding(get: { aktiv && einrichtung.karte != nil }, set: { if !$0 { einrichtung.spaeterGedrueckt() } })
        #if os(macOS)
        content.sheet(isPresented: offen) { karte.frame(minWidth: 640, minHeight: 560) }
        #else
        content.fullScreenCover(isPresented: offen) { karte }
        #endif
    }

    @ViewBuilder private var karte: some View {
        if let h = einrichtung.karte.flatMap(Einrichtungshinweis.mit) {
            EinrichtungsKarte(hinweis: h)
                #if os(tvOS)
                .preferredColorScheme(.dark)
                #endif
        }
    }
}

extension View {
    func einrichtungsKarte(aktiv: Bool) -> some View { modifier(EinrichtungsKarteZeigen(aktiv: aktiv)) }
}

// MARK: - Einstellungen

/// Abschnitt in den Einstellungen: der Zustand jedes erkennbaren Hinweises. Erledigt nur gruen; offen mit Anleitung
/// und "Nicht mehr fragen". Kennungen `einrichtung:<id>`, `einrichtung_zeigen:<id>`, `einrichtung_aus:<id>`.
struct EinrichtungTeil: View {
    @Environment(Einrichtung.self) private var einrichtung

    var body: some View {
        let sichtbar = Einrichtungshinweis.alle.filter { h in
            let z = einrichtung.zustand(h.id)
            // Bildrate/HDR immer mit Zustand (auch gruen); weitere Hinweise nur, solange offen
            return z == .offen || (z == .erledigt && h.id == "inhalt_anpassen")
        }
        if !sichtbar.isEmpty {
            Section("Bild") {
                ForEach(sichtbar) { h in zeile(h) }
            }
        }
    }

    @ViewBuilder private func zeile(_ h: Einrichtungshinweis) -> some View {
        let offen = einrichtung.zustand(h.id) == .offen
        HStack(spacing: 12) {
            Image(systemName: offen ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(offen ? Color.warnung : Color.erfolg)
                .accessibilityHidden(true)
            Text(h.kurz)
            Spacer()
            Text(offen ? h.kurzOffen : h.kurzErledigt).foregroundStyle(offen ? Color.warnung : Color.erfolg)
        }
        .accessibilityElement(children: .combine)
        .kennung("einrichtung:\(h.id)")
        if offen {
            Button("Anleitung zeigen") { einrichtung.zeige(h.id) }
                .kennung("einrichtung_zeigen:\(h.id)")
            Toggle("Nicht mehr fragen", isOn: Binding(get: { einrichtung.aus.contains(h.id) }, set: { einrichtung.setzeAus(h.id, $0) }))
                .kennung("einrichtung_aus:\(h.id)")
        }
    }
}

#if os(macOS) || os(iOS)
import CineviaEngine
import SwiftUI
#if os(macOS)
import AppKit
#endif

// Tastatur und Menueleiste (macOS, iPad mit Tastatur; iPadOS zeigt dieselben Befehle in seiner Menueleiste und beim
// Halten der Befehlstaste):
// - Wiedergabe: Leertaste, Pfeile links/rechts (Halten spult beschleunigt wie die Touchflaeche auf tvOS), mit Umschalt
//   60 s, mit Befehl ein Kapitel, F Vollbild (Mac), Esc schliesst Listen, verlaesst das Vollbild, dann die Wiedergabe
// - Ablage: Datei oeffnen, Server wechseln; Fenster: Bild-in-Bild; Hilfe: Tastaturkuerzel (Wahl-Cmd-K; Cmd-? oeffnet das
//   Hilfe-Menue, dort steht der Punkt oben)
// Die Befehle sind nur in der Wiedergabe aktiv: ein deaktivierter Menuepunkt nimmt der Mediathek (Suche, Pfeile) keine
// Taste weg.

/// Halten einer Pfeiltaste erkennen. Menuebefehle bekommen beim Halten die Tastenwiederholung, aber kein Loslassen.
/// Erster Druck: ein Spulschritt. Wiederholungen (Mac: `NSEvent.isARepeat`; iPad: Abstand unter 0,2 s) starten 0,5 s
/// nach dem ersten Druck das beschleunigte Spulen (Touchspulen, Vorschau der Zielzeit). Losgelassen: Mac am keyUp
/// (lokaler Ereignis-Beobachter), iPad nach 0,3 s ohne Wiederholung; dann springt die Wiedergabe.
@MainActor
final class TastenSpulen {
    static let geteilt = TastenSpulen()
    static let haltenAb: TimeInterval = 0.5
    static let wiederholungUnter: TimeInterval = 0.2
    static let pauseFuerLoslassen: TimeInterval = 0.3

    private var richtung = 0
    private var erster: Date?
    private var letzter: Date?
    private var ende: Task<Void, Never>?

    func taste(_ r: Int, engine: PlaybackEngine, schritt: Int, jetzt: Date = Date()) {
        let t = Touchspulen.geteilt
        t.engine = engine
        t.schritt = { schritt }
        #if os(macOS)
        let ereignis = NSApp.currentEvent
        let wiederholung = r == richtung && ereignis?.type == .keyDown && ereignis?.isARepeat == true
        #else
        let wiederholung = r == richtung && letzter.map { jetzt.timeIntervalSince($0) < Self.wiederholungUnter } == true
        #endif
        letzter = jetzt
        if !wiederholung {
            if t.vorschau != nil { t.haltenEndet() }
            richtung = r
            erster = jetzt
            t.schritt(r, geste: "taste")
            return
        }
        guard t.vorschau == nil, let e = erster, jetzt.timeIntervalSince(e) >= Self.haltenAb else { return }
        t.haltenBeginnt(r)
        #if os(macOS)
        // Loslassen kommt als keyUp am Fenster der App an (der Menuebefehl sieht es nicht)
        if beobachter == nil {
            beobachter = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] ev in
                if ev.keyCode == 123 || ev.keyCode == 124 { self?.losgelassen() }
                return ev
            }
        }
        #endif
        ende?.cancel()
        ende = Task { [weak self] in
            // Sicherheitsnetz (Mac: keyUp verpasst, etwa bei einem Fensterwechsel; iPad: der einzige Weg)
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, let l = self.letzter, Date().timeIntervalSince(l) < Self.pauseFuerLoslassen * Self.netzFaktor else { break }
            }
            guard !Task.isCancelled else { return }
            self?.losgelassen()
        }
    }

    #if os(macOS)
    private var beobachter: Any?
    /// Mac: Wiederholungen kommen mindestens alle 2 s (langsamste Einstellung); erst danach gilt die Taste als los
    private static let netzFaktor: Double = 7
    #else
    private static let netzFaktor: Double = 1
    #endif

    private func losgelassen() {
        ende?.cancel()
        ende = nil
        #if os(macOS)
        if let b = beobachter { NSEvent.removeMonitor(b); beobachter = nil }
        #endif
        if Touchspulen.geteilt.vorschau != nil { Touchspulen.geteilt.haltenEndet() }
        richtung = 0
        erster = nil
    }
}

/// Tasten der Wiedergabe, die keinen eigenen Engine-Befehl haben (Mac und iPad, docs/steuerung.md): S und A schalten
/// reihum durch die spielbaren Spuren (Untertitel mit "aus" dazwischen), Hoch/Runter die Lautstaerke in Zehnteln.
/// Jede Aenderung steht kurz als Hinweis ueber dem Bild (`Oberflaeche.tastenHinweis`).
@MainActor
enum WiedergabeTasten {
    static func untertitel(_ engine: PlaybackEngine, _ o: Oberflaeche) {
        let spuren = engine.tracks.filter { $0.kind == "subtitle" && $0.isPlayable }
        guard !spuren.isEmpty else { return }
        let i = spuren.firstIndex { $0.number == engine.selectedSubtitleTrack }
        let neu: TrackSummary? = i.map { $0 + 1 < spuren.count ? spuren[$0 + 1] : nil } ?? spuren.first
        o.eingabe()
        engine.selectSubtitleTrack(neu?.number)
        o.zeigeHinweis(neu.map { String(localized: "Untertitel: \(Self.name($0))") } ?? String(localized: "Untertitel aus"))
    }

    static func tonspur(_ engine: PlaybackEngine, _ o: Oberflaeche) {
        let spuren = engine.tracks.filter { $0.kind == "audio" && $0.isPlayable }
        guard spuren.count > 1 else { return }
        let i = spuren.firstIndex { $0.number == engine.selectedAudioTrack } ?? -1
        let neu = spuren[(i + 1) % spuren.count]
        o.eingabe()
        engine.selectAudioTrack(neu.number)
        o.zeigeHinweis(String(localized: "Ton: \(Self.name(neu))"))
    }

    static func lautstaerke(_ engine: PlaybackEngine, _ o: Oberflaeche, _ d: Float) {
        engine.volume = ((engine.volume + d) * 10).rounded() / 10
        o.zeigeHinweis(String(localized: "Lautstärke \(Int((engine.volume * 100).rounded())) %"))
    }

    /// Esc: erst Listen zu, dann (Mac) das Vollbild verlassen, dann die Wiedergabe beenden; liefert, was geschah
    @discardableResult
    static func esc(_ engine: PlaybackEngine, _ sitzung: Sitzung, _ o: Oberflaeche) -> String {
        if o.naechsteFolge.karte != nil { o.naechsteFolge.abbrechen(); return "naechste Folge abgebrochen" }
        if o.spurenSichtbar { o.spurenSichtbar = false; return "Liste zu" }
        if o.kapitelSichtbar { withAnimation { o.kapitelSichtbar = false }; return "Kapitelleiste zu" }
        #if os(macOS)
        if let w = hauptfenster, w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil); return "Vollbild verlassen" }
        #endif
        sitzung.schliessen(engine: engine)
        return "Wiedergabe beendet"
    }

    #if os(macOS)
    /// Fenster der Wiedergabe: das aktive, sonst das gemerkte Hauptfenster (Steuerung, App nicht vorn)
    static var hauptfenster: NSWindow? {
        NSApp.keyWindow ?? MacAlltag.fenster ?? NSApp.mainWindow
    }
    #endif

    static func name(_ t: TrackSummary) -> String {
        ([Sprachname.text(t.language), t.codec] + (t.name.map { [$0] } ?? []) + (t.isRecognized ? [String(localized: "erkannt")] : []))
            .joined(separator: " · ")
    }
}

/// Alle Tastaturkuerzel (Uebersicht mit Wahl-Cmd-K, docs/steuerung.md)
@MainActor
enum Tastenkuerzel {
    struct Eintrag: Identifiable {
        let tasten: String
        let was: LocalizedStringKey
        var id: String { tasten }
    }

    struct Gruppe: Identifiable {
        let name: LocalizedStringKey
        let id: String
        let eintraege: [Eintrag]
    }

    static func gruppen(schritt: Int) -> [Gruppe] {
        var wiedergabe: [Eintrag] = [
            .init(tasten: String(localized: "Leertaste"), was: "Abspielen oder Pause"),
            .init(tasten: "←  →", was: "\(schritt) Sekunden zurück oder vor; halten spult schneller"),
            .init(tasten: "⇧←  ⇧→", was: "60 Sekunden zurück oder vor"),
            .init(tasten: "⌘←  ⌘→", was: "Vorheriges oder nächstes Kapitel"),
            .init(tasten: "⌘T", was: "Ton, Untertitel und Kapitel"),
            .init(tasten: "⌘K", was: "Kapitelleiste"),
        ]
        wiedergabe.append(.init(tasten: "↑  ↓", was: "Lauter oder leiser"))
        wiedergabe.append(.init(tasten: "S", was: "Nächste Untertitelspur oder aus"))
        wiedergabe.append(.init(tasten: "A", was: "Nächste Tonspur"))
        wiedergabe.append(.init(tasten: "I", was: "Diagnose ein- oder ausblenden"))
        #if os(macOS)
        wiedergabe.append(.init(tasten: "F", was: "Vollbild ein oder aus (auch Doppelklick)"))
        #endif
        #if os(macOS)
        wiedergabe.append(.init(tasten: "Esc", was: "Liste schließen, Vollbild verlassen, dann Wiedergabe beenden"))
        #else
        wiedergabe.append(.init(tasten: "Esc  ⌘.", was: "Liste schließen, dann Wiedergabe beenden"))
        #endif
        var app: [Eintrag] = [
            .init(tasten: "⌘O", was: "Datei öffnen"),
            .init(tasten: "⌘,", was: "Einstellungen"),
        ]
        if BildImBild.unterstuetzt { app.append(.init(tasten: "⌥⌘P", was: "Bild-in-Bild")) }
        app.append(.init(tasten: "⌥⌘K", was: "Diese Übersicht (auch Hilfe-Menü, ⌘?)"))
        let mediathek: [Eintrag] = [
            .init(tasten: "↑ ↓ ← →", was: "Zwischen Kacheln wechseln"),
            .init(tasten: "↩", was: "Öffnen oder abspielen"),
            .init(tasten: "Esc", was: "Zurück"),
            .init(tasten: "⌘F", was: "Suchen"),
        ]
        return [.init(name: "Wiedergabe", id: "wiedergabe", eintraege: wiedergabe),
                .init(name: "Mediathek", id: "mediathek", eintraege: mediathek),
                .init(name: "App", id: "app", eintraege: app)]
    }
}

/// Uebersicht der Tastaturkuerzel (Hilfe > Tastaturkuerzel, Wahl-Cmd-K)
struct TastenkuerzelAnsicht: View {
    @Environment(AppEinstellungen.self) private var einstellungen
    @Environment(\.dismiss) private var schliessen

    var body: some View {
        NavigationStack {
            List {
                ForEach(Tastenkuerzel.gruppen(schritt: einstellungen.spulschritt)) { g in
                    Section(g.name) {
                        ForEach(g.eintraege) { e in
                            HStack(alignment: .firstTextBaseline) {
                                Text(verbatim: e.tasten)
                                    .font(.body.monospaced())
                                    .frame(minWidth: 110, alignment: .leading)
                                Text(e.was).foregroundStyle(.nebentext)
                            }
                            .accessibilityElement(children: .combine)
                            .kennung("kuerzel:\(g.id):\(e.tasten)")
                        }
                    }
                }
            }
            .navigationTitle("Tastaturkürzel")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { schliessen() }
                        .keyboardShortcut(.defaultAction)
                        .kennung("kuerzel_fertig")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 520)
        #endif
        .kennung("tastenkuerzel")
    }
}

/// Menueleiste: Wiedergabe, Ablage, Fenster, Hilfe
struct WiedergabeBefehle: Commands {
    let engine: PlaybackEngine
    let sitzung: Sitzung
    let oberflaeche: Oberflaeche
    let einstellungen: AppEinstellungen
    let bildImBild: BildImBild
    let server: ServerVerbindung
    let fassade: AppFassade

    private var spielt: Bool { sitzung.spielt }
    private var listeOffen: Bool { oberflaeche.spurenSichtbar || oberflaeche.kapitelSichtbar }
    private var schritt: Int { einstellungen.spulschritt }

    var body: some Commands {
        CommandMenu("Wiedergabe") {
            Button(engine.state == .playing ? "Pause" : "Abspielen") { oberflaeche.eingabe(); engine.togglePlayPause() }
                .keyboardShortcut(nurInDerWiedergabe(.space, []))
                .disabled(!spielt)
            Divider()
            Button("\(schritt) Sekunden zurück") { spule(-1) }
                .keyboardShortcut(nurInDerWiedergabe(.leftArrow, []))
                .disabled(!spielt)
            Button("\(schritt) Sekunden vor") { spule(1) }
                .keyboardShortcut(nurInDerWiedergabe(.rightArrow, []))
                .disabled(!spielt)
            Button("60 Sekunden zurück") { spule60(-1) }
                .keyboardShortcut(nurInDerWiedergabe(.leftArrow, .shift))
                .disabled(!spielt)
            Button("60 Sekunden vor") { spule60(1) }
                .keyboardShortcut(nurInDerWiedergabe(.rightArrow, .shift))
                .disabled(!spielt)
            Button("Vorheriges Kapitel") { kapitel(-1) }
                .keyboardShortcut(nurInDerWiedergabe(.leftArrow, .command))
                .disabled(!spielt || engine.chapters.isEmpty)
            Button("Nächstes Kapitel") { kapitel(1) }
                .keyboardShortcut(nurInDerWiedergabe(.rightArrow, .command))
                .disabled(!spielt || engine.chapters.isEmpty)
            Divider()
            Button("Ton, Untertitel und Kapitel") {
                oberflaeche.eingabe()
                oberflaeche.spurenSichtbar.toggle()
            }
            .keyboardShortcut(nurInDerWiedergabe("t", .command))
            .disabled(!spielt)
            Button("Kapitelleiste") { withAnimation { oberflaeche.kapitelSichtbar.toggle() } }
                .keyboardShortcut(nurInDerWiedergabe("k", .command))
                .disabled(!spielt || engine.chapters.isEmpty)
            if engine.winkelAnzahl > 1 {
                Menu("Winkel") {
                    ForEach(1...engine.winkelAnzahl, id: \.self) { w in
                        Button {
                            engine.waehleWinkel(w)
                        } label: {
                            if engine.winkel == w { Label("Winkel \(w)", systemImage: "checkmark") } else { Text("Winkel \(w)") }
                        }
                    }
                }
                .disabled(!spielt)
            }
            Button("Untertitel wechseln") { WiedergabeTasten.untertitel(engine, oberflaeche) }
                .keyboardShortcut(nurInDerWiedergabe("s", []))
                .disabled(!spielt || !engine.tracks.contains { $0.kind == "subtitle" && $0.isPlayable })
            Button("Tonspur wechseln") { WiedergabeTasten.tonspur(engine, oberflaeche) }
                .keyboardShortcut(nurInDerWiedergabe("a", []))
                .disabled(!spielt || engine.tracks.filter { $0.kind == "audio" && $0.isPlayable }.count < 2)
            Divider()
            // Hoch/Runter nicht, solange eine Liste offen ist (dort waehlen die Pfeile)
            Button("Lauter") { WiedergabeTasten.lautstaerke(engine, oberflaeche, +0.1) }
                .keyboardShortcut(listeOffen ? nil : nurInDerWiedergabe(.upArrow, []))
                .disabled(!spielt)
            Button("Leiser") { WiedergabeTasten.lautstaerke(engine, oberflaeche, -0.1) }
                .keyboardShortcut(listeOffen ? nil : nurInDerWiedergabe(.downArrow, []))
                .disabled(!spielt)
            Button(einstellungen.hud ? "Diagnose ausblenden" : "Diagnose einblenden") { einstellungen.hud.toggle() }
                .keyboardShortcut(nurInDerWiedergabe("i", []))
                .disabled(!spielt)
            #if DEBUG || TESTBETRIEB
            // A/B-Vergleich der Glaettung fuer die Sichtpruefung (GlaettungVergleich.swift), nur im Testbetrieb; Text nicht
            // uebersetzt (Werkzeug fuer Tests)
            Button("Glättung vergleichen (A/B)" as String) { GlaettungVergleichEingabe.umschalten(engine, oberflaeche, geste: "taste_g") }
                .keyboardShortcut(nurInDerWiedergabe("g", []))
                .disabled(!spielt)
            #endif
            Menu("Geschwindigkeit") {
                ForEach([Float(0.75), 1, 1.25, 1.5, 2], id: \.self) { r in
                    Button {
                        engine.setPlaybackRate(r)
                    } label: {
                        if engine.playbackRate == r { Label(AppFassade.rateText(r), systemImage: "checkmark") } else { Text(verbatim: AppFassade.rateText(r)) }
                    }
                }
            }
            .disabled(!spielt)
            #if os(macOS)
            Divider()
            Button("Vollbild") { WiedergabeTasten.hauptfenster?.toggleFullScreen(nil) }
                .keyboardShortcut(nurInDerWiedergabe("f", []))
                .disabled(!spielt)
            #endif
            Divider()
            Button("Wiedergabe beenden") { esc() }
                #if os(macOS)
                .keyboardShortcut(nurInDerWiedergabe(.escape, []))
                #else
                // iPadOS gibt eine nackte Esc-Taste nicht an die Menuebefehle; als Abbrechen-Aktion kommt sie an
                .keyboardShortcut(spielt ? .cancelAction : nil)
                #endif
                .disabled(!spielt)
        }
        CommandGroup(replacing: .newItem) {
            Button("Datei öffnen …") {
                if spielt { sitzung.schliessen(engine: engine) }
                oberflaeche.pfad = []
                oberflaeche.dateiOeffnen = true
            }
            .keyboardShortcut("o", modifiers: .command)
            Button("Server wechseln …") {
                if spielt { sitzung.schliessen(engine: engine) }
                oberflaeche.einstellungen = false
                oberflaeche.pfad = [.server]
                server.starteSuche()
            }
        }
        CommandGroup(after: .windowArrangement) {
            if BildImBild.unterstuetzt {
                Button(bildImBild.aktiv ? "Bild-in-Bild beenden" : "Bild-in-Bild") {
                    if bildImBild.aktiv { bildImBild.beende() } else { try? bildImBild.starte() }
                }
                .keyboardShortcut("p", modifiers: [.command, .option])
                .disabled(!spielt)
            }
        }
        CommandGroup(before: .help) {
            // Cmd-? gehoert macOS ("Hilfemenue einblenden") und oeffnet dieses Menue mit diesem Punkt oben; direkt geht
            // Wahl-Cmd-K (wie die Tastaturbefehle in Final Cut und Logic). Cmd-/ liegt auf deutschen Tastaturen auf Umschalt-7.
            Button("Tastaturkürzel") { oberflaeche.tastenkuerzel = true }
                .keyboardShortcut("k", modifiers: [.command, .option])
            #if os(macOS)
            // Geraetelaeufe: Ruckel-Protokoll, Kadenz, Hoertest und Feedback-Anhang als eine Datei
            Button("Diagnose exportieren …") { Task { await fassade.diagnoseSichern() } }
            #endif
        }
    }

    /// Kuerzel nur in der Wiedergabe: ein deaktivierter Menuepunkt mit Pfeil oder Leertaste nahm der Mediathek die
    /// Taste trotzdem weg (Auswahl der Kacheln mit den Pfeilen, Suche)
    private func nurInDerWiedergabe(_ taste: KeyEquivalent, _ mod: EventModifiers) -> KeyboardShortcut? {
        spielt ? KeyboardShortcut(taste, modifiers: mod) : nil
    }

    private func spule(_ r: Int) {
        TastenSpulen.geteilt.taste(r, engine: engine, schritt: schritt)
    }

    /// Umschalt-Pfeil: 60 s mit derselben Anzeige wie der Spulschritt ("−60 s"), ohne Halten
    private func spule60(_ r: Int) {
        Touchspulen.geteilt.engine = engine
        Touchspulen.geteilt.springe(r, sekunden: 60, geste: "taste_umschalt")
    }

    private func kapitel(_ r: Int) {
        let jetzt = engine.currentTime
        let starts = engine.chapters.map(\.start.seconds)
        // Zurueck: Anfang des laufenden Kapitels, wenn mehr als 3 s hinein, sonst das davor (wie bei Apple)
        let ziel: Double? = r > 0 ? starts.first { $0 > jetzt + 0.5 } : (starts.last { $0 < jetzt - 3 } ?? starts.first)
        if let ziel { oberflaeche.eingabe(); engine.seek(to: ziel) }
    }

    /// Esc: erst Listen zu, dann (Mac) das Vollbild verlassen, dann die Wiedergabe beenden
    private func esc() { WiedergabeTasten.esc(engine, sitzung, oberflaeche) }
}
#endif

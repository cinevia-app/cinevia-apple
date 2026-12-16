import CineviaEngine
import FilmhortSteuerung
import SwiftUI

struct WiedergabeAnsicht: View {
    @Environment(PlaybackEngine.self) private var engine
    @Environment(BildImBild.self) private var bildImBild
    @Environment(Sitzung.self) private var sitzung
    @Environment(Oberflaeche.self) private var oberflaeche
    @Environment(AppEinstellungen.self) private var einstellungen

    #if os(iOS)
    @State private var wischStart: Double?
    #if DEBUG || TESTBETRIEB
    /// Doppeltipp in die Bildmitte (tut sonst nichts): folgt binnen 0,6 s ein Tipp, ist das der Dreifachtipp des
    /// A/B-Vergleichs (GlaettungVergleich.swift). Von Hand erkannt: eine SwiftUI-Geste mit drei Tipps liess jeden
    /// Doppeltipp warten, auch als gleichzeitige Geste (SpulGestenTests, die Spulanzeige kam zu spaet)
    @State private var mitteDoppeltipp: Date?
    #endif
    #endif

    private func leisteUmschalten() {
        #if os(iOS) && (DEBUG || TESTBETRIEB)
        if let t = mitteDoppeltipp, Date().timeIntervalSince(t) < 0.6 {
            mitteDoppeltipp = nil
            GlaettungVergleichEingabe.umschalten(engine, oberflaeche, geste: "dreifachtipp")
            return
        }
        #endif
        if oberflaeche.bedienungSichtbar && engine.state == .playing {
            withAnimation { oberflaeche.bedienungSichtbar = false }
        } else {
            withAnimation { oberflaeche.eingabe() }
        }
    }

    #if os(iOS)
    /// Doppeltipp: linkes Drittel zurueck, rechtes vor; mehrere hintereinander zaehlen zusammen (Anzeige "−30 s")
    private func doppeltippen(bei p: CGPoint) {
        let breite = max(oberflaeche.groesse.width, 1)
        let r = p.x < breite / 3 ? -1 : (p.x > breite * 2 / 3 ? 1 : 0)
        guard r != 0 else {
            #if DEBUG || TESTBETRIEB
            mitteDoppeltipp = Date()
            #endif
            return
        }
        Touchspulen.geteilt.engine = engine
        Touchspulen.geteilt.doppeltippen(r, schritt: einstellungen.spulschritt)
    }

    /// Wischen: die volle Breite sind 5 Minuten (bei kuerzeren Medien die ganze Dauer)
    private func wischen(_ g: DragGesture.Value) {
        let dx = g.translation.width, dy = g.translation.height
        if wischStart == nil {
            guard abs(dx) > abs(dy) * 1.5, engine.duration > 0 else { return }
            wischStart = engine.currentTime
        }
        guard let start = wischStart else { return }
        let spanne = min(engine.duration, 300)
        Touchspulen.geteilt.engine = engine
        Touchspulen.geteilt.ziehen(start + Double(dx / max(oberflaeche.groesse.width, 1)) * spanne, von: start)
    }

    private func wischenEndet(_ g: DragGesture.Value) {
        guard wischStart != nil else { return }
        wischStart = nil
        Touchspulen.geteilt.ziehenEndet()
    }
    #endif

    var body: some View {
        @Bindable var o = oberflaeche
        ZStack {
            Color.black.ignoresSafeArea()
            VideoEbene(engine: engine, ausgaberate: inhaltsrate(engine))
                .ignoresSafeArea()
            UntertitelEbene()
                .ignoresSafeArea()
                .allowsHitTesting(false)
            if let h = oberflaeche.tastenHinweis {
                VStack {
                    Text(verbatim: h)
                        .font(.headline)
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .background(.black.opacity(0.6), in: Capsule())
                        .foregroundStyle(.white)
                        .kennung("tasten_hinweis")
                    Spacer()
                }
                .padding(.top, 40)
                .allowsHitTesting(false)
                .transition(.opacity)
            }
            if oberflaeche.naechsteFolge.karte == nil, !oberflaeche.bedienungSichtbar {
                TonHinweis()
            }
            if oberflaeche.naechsteFolge.karte == nil {
                TonEingeschraenktHinweis()
            }
            // Datei am Server in Bewegung (503 datei_in_bewegung): die Engine wartet und haelt die Stelle; der Hinweis
            // steht auch ohne Bedienleiste ueber dem Bild (Bewegung.swift)
            if oberflaeche.bewegung.wartet(datei: sitzung.dateiID) {
                VStack {
                    BewegungsHinweis(anzeige: oberflaeche.bewegung)
                        .foregroundStyle(.white)
                        .environment(\.colorScheme, .dark)
                    Spacer()
                }
                .padding(.top, 90)
                .allowsHitTesting(false)
                .transition(.opacity)
            }
            #if os(tvOS)
            // Am Ende (ohne naechste Folge) statt des letzten Bildes das Hintergrundbild des Titels, weichgezeichnet
            if engine.state == .ended, let t = sitzung.titelID {
                HintergrundBild(titelID: t, unschaerfe: 30, abdunkeln: 0.6)
                    .ignoresSafeArea()
                    .transition(.opacity)
            }
            #endif
            // Mit der Karte "Naechste Folge" nur die Karte (wie bei Apple): sonst haelt die Leiste den Fokus fest
            if oberflaeche.naechsteFolge.karte == nil, oberflaeche.bedienungSichtbar || engine.state != .playing {
                Bedienung(spurenSichtbar: $o.spurenSichtbar)
                    .transition(.opacity)
            }
            #if os(tvOS)
            // Ohne Leiste gibt es keinen Knopf mit Fokus; dann nimmt diese Flaeche ihn, damit Wischen, Klick und
            // Play/Pause ankommen (Spulen, Leiste zurueckholen). Mit Leiste oder Karte ist sie weg, der Fokus gehoert den Knoepfen.
            if oberflaeche.naechsteFolge.karte == nil, !oberflaeche.bedienungSichtbar, !oberflaeche.kapitelSichtbar, engine.state == .playing,
               !BildraenderPruefung.geteilt.aktiv {
                TouchFlaeche()
            }
            #endif
            // Vorschau der Zielzeit: Halten (Touchflaeche, Pfeiltaste), Wischen auf dem Bild (iOS)
            if let v = Touchspulen.geteilt.vorschau {
                SpulVorschau(ziel: v, richtung: Touchspulen.geteilt.richtung, tempo: Touchspulen.geteilt.tempo)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            }
            // Sprung (Doppeltipp, Klick oder Wischen auf der Touchflaeche, Pfeiltaste): "+10 s" an der Seite, alle Plattformen
            if let d = Touchspulen.geteilt.doppeltipp {
                DoppeltippAnzeige(stand: d)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: d.richtung > 0 ? .trailing : .leading)
                    .padding(.horizontal, 40)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
            if let f = oberflaeche.naechsteFolge.karte {
                NaechsteFolgeKarte(folge: f)
                    .frame(maxWidth: 1000)
                    .padding(.trailing, 60)
                    .padding(.bottom, 200)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
            if oberflaeche.kapitelSichtbar, !engine.chapters.isEmpty {
                KapitelLeiste()
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        // Diagnose als Overlay, nicht im Stapel: im Stapel machte eine lange Zeile (fixedSize) den ganzen Stapel breiter
        // als den Bildschirm, mit ihm die Videoebene (Befund Apple TV 13: Ebene 2291 statt 1920 Punkte, Bild 185 Punkte
        // nach rechts, schwarzer Balken nur links, rechts abgeschnitten, Leiste und Titel verschoben). Ein Overlay
        // bekommt die Groesse des Stapels und aendert sie nie.
        .overlay(alignment: .topLeading) {
            if einstellungen.hud {
                DiagnoseHUD()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(DiagnoseHUD.rand)
                    // Unter die Kopfzeile der Bedienleiste (Zurueck, Titel), solange sie eingeblendet ist
                    .padding(.top, oberflaeche.bedienungSichtbar ? DiagnoseHUD.unterLeiste : 0)
                    .animation(.easeInOut(duration: 0.2), value: oberflaeche.bedienungSichtbar)
                    .allowsHitTesting(false)
            }
        }
        // Messwerte der Wiedergabe (Auftrag Engine 52): oben rechts, mit dem HUD oder ueber den eigenen Schalter
        .overlay(alignment: .topTrailing) {
            if einstellungen.messwerte || einstellungen.hud {
                WiedergabeMesswerteAnzeige()
                    .padding(DiagnoseHUD.rand)
                    .padding(.top, oberflaeche.bedienungSichtbar ? DiagnoseHUD.unterLeiste : 0)
                    .allowsHitTesting(false)
            }
        }
        // Bildraender pruefen (Einstellungen > Diagnose, Steuerung bildraender_setzen): Rahmen, Muster, Tafel. Als Overlay
        // ueber dem HUD (Befund Apple TV 16: das HUD verdeckte die Tafel, "ABGESCHNITTEN" war nur zu erahnen)
        .overlay {
            if BildraenderPruefung.geteilt.aktiv {
                BildraenderAnsicht()
            }
        }
        // Bedienleiste nach einigen Sekunden ohne Eingabe ausblenden, solange die Wiedergabe laeuft und keine Liste offen ist
        .task(id: AusblendTakt(eingaben: o.eingaben, sichtbar: o.bedienungSichtbar, spielt: engine.state == .playing,
                               offen: o.spurenSichtbar || o.kapitelSichtbar)) {
            guard o.bedienungSichtbar, engine.state == .playing, !o.spurenSichtbar, !o.kapitelSichtbar else {
                o.bedienungAusAb = nil
                return
            }
            o.bedienungAusAb = Date().addingTimeInterval(Oberflaeche.ausblendenNach)
            try? await Task.sleep(for: .seconds(Oberflaeche.ausblendenNach))
            guard !Task.isCancelled else { return }
            o.bedienungAusAb = nil
            withAnimation { o.bedienungSichtbar = false }
        }
        #if os(tvOS)
        // Nicht die ganze Ansicht fokussierbar machen: `.focusable(false)` an diesem Stapel (Leiste sichtbar, Pause, Ende)
        // nahm allen Knoepfen darin die Fokus-Navigation, Pfeile bewegten nichts (offen.md Technisch 0j). Ohne Leiste
        // haelt stattdessen die Touchflaeche (eigene Ebene) den Fokus.
        .onPlayPauseCommand {
            oberflaeche.eingabe()
            engine.togglePlayPause()
        }
        .onExitCommand {
            // Menue-Taste bei offener Karte: Abbrechen (wie bei Apple), nicht gleich die Wiedergabe schliessen
            if oberflaeche.naechsteFolge.karte != nil { oberflaeche.naechsteFolge.abbrechen() }
            else if oberflaeche.spurenSichtbar { oberflaeche.spurenSichtbar = false }
            else if oberflaeche.kapitelSichtbar { oberflaeche.kapitelSichtbar = false }
            else { sitzung.schliessen(engine: engine) }
        }
        // Touchflaeche: aktiv, solange die Pfeile nichts anderes bewegen (Leiste, Spuren, Kapitel, Karte)
        .onChange(of: TouchspulenStand(leiste: o.bedienungSichtbar, spuren: o.spurenSichtbar, kapitel: o.kapitelSichtbar,
                                       karte: o.naechsteFolge.karte != nil, spielt: engine.state == .playing), initial: true) { _, z in
            let t = Touchspulen.geteilt
            t.engine = engine
            t.schritt = { [einstellungen] in einstellungen.spulschritt }
            t.aktiv = !z.spuren && !z.karte && !z.kapitel && !z.leiste && z.spielt
        }
        .onDisappear { Touchspulen.geteilt.aktiv = false }
        // Karte "Naechste Folge" als einzige Fokus-Ebene: Spurenliste und Kapitelleiste zu, sonst koennte der Fokus
        // dort stehen bleiben (Leiste und Touchflaeche sind mit der Karte ohnehin weg)
        .onChange(of: o.naechsteFolge.karte != nil) { _, karte in
            guard karte else { return }
            o.spurenSichtbar = false
            o.kapitelSichtbar = false
        }
        // Der Handler bekommt die Pfeile des fokussierten Elements mit, haelt die Fokus-Navigation aber nicht auf.
        // Leiste verborgen (Touchflaeche hat den Fokus): links/rechts spult, runter holt die Kapitelleiste, hoch die
        // Leiste. Sonst bewegen die Pfeile den Fokus und halten die Leiste offen.
        .onMoveCommand { richtung in
            let t = Touchspulen.geteilt
            if t.aktiv {
                switch richtung {
                case .left, .right: t.schritt(richtung == .right ? 1 : -1, geste: "klick")
                case .down:
                    if engine.chapters.isEmpty { oberflaeche.eingabe() } else { withAnimation { oberflaeche.kapitelSichtbar = true } }
                default: withAnimation { oberflaeche.eingabe() }
                }
                return
            }
            if oberflaeche.naechsteFolge.karte == nil, !oberflaeche.kapitelSichtbar { oberflaeche.eingabe(haeufig: true) }
        }
        #elseif os(iOS)
        // Wischen waagrecht auf dem Bild spult mit Vorschau; Doppeltipp links/rechts (je ein Drittel) +/- Spulschritt;
        // ein Tipp blendet die Leiste ein und aus. Gesten der Knoepfe und des Schiebers gehen vor (Kind vor Eltern).
        // Doppeltipp vor dem einfachen Tipp (der wartet dann kurz); alle drei getrennt, ein zusammengesetztes
        // `exclusively` liess den Doppeltipp nie zu (jeder Finger beginnt das Wischen neu). Dreifachtipp des A/B-Vergleichs:
        // Doppeltipp in der Mitte und ein Tipp hinterher (`mitteDoppeltipp`)
        .onTapGesture(count: 2, coordinateSpace: .global) { doppeltippen(bei: $0) }
        .onTapGesture { leisteUmschalten() }
        .gesture(DragGesture(minimumDistance: 24).onChanged { wischen($0) }.onEnded { wischenEndet($0) })
        #else
        .onTapGesture(count: 2) { NSApp.keyWindow?.toggleFullScreen(nil) }
        .onTapGesture { leisteUmschalten() }
        #endif
        #if os(macOS)
        // Maus ueber dem Bild holt die Leiste zurueck
        .onContinuousHover { if case .active = $0 { oberflaeche.eingabe(haeufig: true) } }
        #endif
        #if os(iOS) || os(macOS)
        // Bild-in-Bild-Fenster: Controller an der Display-Layer, Stand (Pause, Dauer) nachziehen
        .onAppear { bildImBild.einrichten() }
        // Wiedergabe zu (stopp, Zurueck): Bild-in-Bild-Fenster mit schliessen
        .onDisappear { bildImBild.beende(); oberflaeche.naechsteFolge.verwerfen() }
        .onChange(of: engine.state) { bildImBild.zustandGeaendert() }
        .onChange(of: engine.duration) { bildImBild.zustandGeaendert() }
        #endif
        // macOS und iPad: Tasten ueber die Menuebefehle (Tastatur.swift, WiedergabeBefehle)
    }
}

/// Ton weg (Auftrag Engine 22, Punkt 4): die Meldung 8 s lang oben, auch ohne Bedienung; danach nur noch in der Leiste
private struct TonHinweis: View {
    @Environment(PlaybackEngine.self) private var engine
    @State private var sichtbar = false

    static func text(_ p: TonProblem) -> String {
        switch p {
        case .antwortetNicht: String(localized: "Tonausgabe antwortet nicht, Wiedergabe ohne Ton")
        case .stehtWiederholt: String(localized: "Ton stockt wiederholt, Wiedergabe ohne Ton")
        }
    }

    var body: some View {
        VStack {
            if sichtbar, let p = engine.tonProblem {
                Text(Self.text(p))
                    .font(.headline)
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(.black.opacity(0.6), in: Capsule())
                    .foregroundStyle(.white)
                    .kennung("ton_hinweis")
                    .transition(.opacity)
            }
            Spacer()
        }
        .padding(.top, 40)
        .allowsHitTesting(false)
        .task(id: engine.tonProblem) {
            guard engine.tonProblem != nil else { sichtbar = false; return }
            withAnimation { sichtbar = true }
            try? await Task.sleep(for: .seconds(8))
            withAnimation { sichtbar = false }
        }
    }
}

/// Ton eingeschraenkt (Auftrag Engine 54, Punkt 4): spielt DTS ueber den eigenen Kern-Decoder (kein Begleitton vom
/// Server), zeigt die Wiedergabe das 6 s lang oben, auch ohne Bedienung; ebenso, wenn die Tondatei fehlt oder ausfaellt.
/// Nie still schlechter.
struct TonEingeschraenktHinweis: View {
    @Environment(PlaybackEngine.self) private var engine
    @State private var sichtbar = false

    static func text(eingeschraenkt: Bool, stoerung: BegleittonStoerung?) -> String? {
        switch stoerung {
        case .tondateiFehlt?:
            return eingeschraenkt
                ? String(localized: "Begleitton nicht erreichbar – Ton eingeschränkt",
                         comment: "Hinweis: Tondatei des Servers fehlt, die App spielt DTS über den eigenen Kern-Decoder")
                : String(localized: "Begleitton nicht erreichbar", comment: "Hinweis: Tondatei des Servers fehlt, eine andere Tonspur spielt")
        case .ausgefallenOriginal?:
            return eingeschraenkt
                ? String(localized: "Begleitton ausgefallen – Ton eingeschränkt",
                         comment: "Hinweis: Tondatei fiel aus, die App spielt die DTS-Originalspur über den eigenen Kern-Decoder")
                : String(localized: "Begleitton ausgefallen – spielt die Originalspur",
                         comment: "Hinweis: Tondatei fiel aus, die App spielt die Originalspur derselben Sprache")
        case .ausgefallenOhneTon?:
            return String(localized: "Begleitton ausgefallen – Wiedergabe ohne Ton", comment: "Hinweis: Tondatei fiel aus, keine andere Tonspur")
        case nil:
            return eingeschraenkt ? String(localized: "Ton eingeschränkt", comment: "Hinweis beim Start: DTS über den eigenen Kern-Decoder") : nil
        }
    }

    private var text: String? {
        guard engine.state == .playing || engine.state == .paused || engine.state == .ready else { return nil }
        return Self.text(eingeschraenkt: engine.tonEingeschraenkt, stoerung: engine.begleittonStoerung)
    }

    var body: some View {
        VStack {
            if sichtbar, let t = text {
                Label(t, systemImage: "speaker.badge.exclamationmark")
                    .font(.headline)
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(.black.opacity(0.6), in: Capsule())
                    .foregroundStyle(.white)
                    .kennung("ton_eingeschraenkt")
                    .transition(.opacity)
            }
            Spacer()
        }
        .padding(.top, 96)
        .allowsHitTesting(false)
        .task(id: text) {
            guard text != nil else { sichtbar = false; return }
            withAnimation { sichtbar = true }
            try? await Task.sleep(for: .seconds(6))
            withAnimation { sichtbar = false }
        }
    }
}

#if os(tvOS)
/// Unsichtbare Flaeche ueber dem Bild, die bei verborgener Leiste den Fokus haelt. Pfeile (Klick, Wischen) kommen als
/// Move-Command bei der Wiedergabe an (Touchspulen), Klick in der Mitte holt die Leiste.
private struct TouchFlaeche: View {
    @Environment(Oberflaeche.self) private var oberflaeche
    @FocusState private var fokus: Bool

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .ignoresSafeArea()
            .focusable()
            .focused($fokus)
            .focusEffectDisabled()
            .onTapGesture { withAnimation { oberflaeche.eingabe() } }
            .onAppear { fokus = true }
            .accessibilityHidden(true)
    }
}
#endif

/// Rueckmeldung bei einem Sprung (Doppeltipp, Touchflaeche, Pfeiltaste): Symbol und Summe an der Seite der Richtung.
/// Kennung `doppeltipp` (aus der Zeit, als es sie nur fuer den Doppeltipp gab).
private struct DoppeltippAnzeige: View {
    let stand: DoppeltippStand

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: stand.richtung > 0 ? "goforward" : "gobackward").font(.largeTitle)
            Text(verbatim: "\(stand.richtung > 0 ? "+" : "−")\(stand.sekunden) s").font(.headline.monospacedDigit())
        }
        .foregroundStyle(.white)
        .padding(20)
        .background(Color.black.opacity(0.6), in: Circle())
        .accessibilityElement(children: .combine)
        .kennung("doppeltipp")
    }
}

/// Schluessel fuer das Ausblenden der Bedienleiste: aendert sich einer, plant die Ansicht neu
private struct AusblendTakt: Equatable {
    var eingaben: Int
    var sichtbar: Bool
    var spielt: Bool
    var offen: Bool
}

/// Was entscheidet, ob die Touchflaeche spult
private struct TouchspulenStand: Equatable {
    var leiste: Bool
    var spuren: Bool
    var kapitel: Bool
    var karte: Bool
    var spielt: Bool
}

private struct Bedienung: View {
    @Environment(PlaybackEngine.self) private var engine
    @Environment(Oberflaeche.self) private var oberflaeche
    @Environment(Sitzung.self) private var sitzung
    @Environment(AppEinstellungen.self) private var einstellungen
    @Environment(ServerVerbindung.self) private var server
    @Binding var spurenSichtbar: Bool
    @State private var schieber: Double?

    var body: some View {
        VStack {
            HStack {
                Button("Zurück", systemImage: "chevron.left") { sitzung.schliessen(engine: engine) }
                    .kennung("zurueck")
                Spacer()
                // Titel vom Server (Folgen: Folgentitel, darunter "Serie · S01E02"), sonst der Titel der Datei
                VStack(spacing: 2) {
                    Text(sitzung.kopf?.titel ?? engine.title ?? "").font(.headline).lineLimit(1)
                    if let u = sitzung.kopf?.unterzeile {
                        Text(u).font(.subheadline).foregroundStyle(.nebentext).lineLimit(1)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                .kennung("wiedergabe_titel")
                Spacer()
                KomfortMenues()
                Button("Ton, Untertitel und Kapitel", systemImage: "list.bullet") { spurenSichtbar.toggle() }
                    .labelStyle(.iconOnly)
                    .accessibilityValue(spurenSichtbar ? String(localized: "eingeblendet") : String(localized: "ausgeblendet"))
                    .kennung("spuren")
            }
            .padding()
            #if os(tvOS)
            .focusSection()
            #endif
            // Versatz, Geschwindigkeit und Schlummer sichtbar, solange gesetzt
            HStack(spacing: 8) {
                if let v = VersatzRegler.anzeige(ton: VersatzLager.ms(engine.audioOffset), untertitel: VersatzLager.ms(engine.subtitleOffset)) {
                    Text(v).kapsel().kennung("versatz")
                }
                if engine.playbackRate != 1 {
                    Text(verbatim: AppFassade.rateText(engine.playbackRate)).kapsel()
                }
                if sitzung.schlummer.aktiv { SchlummerAnzeige().kapsel() }
                AnpassungsPlakette()
            }
            if spurenSichtbar {
                SpurenListe()
                    .frame(maxWidth: 900)
            }
            Spacer()
            statusZeile
            VStack(spacing: 12) {
                zeitleiste
                HStack(spacing: 24) {
                    // Beschriftung fuer VoiceOver in Worten, sichtbar ist nur das Symbol
                    Button(Self.zurueckText(60), systemImage: "gobackward.60") { oberflaeche.eingabe(); engine.skip(by: -60) }
                        .kennung("spulen-60")
                    Button(Self.zurueckText(schritt), systemImage: "gobackward.\(Self.symbolSchritt(schritt))") { oberflaeche.eingabe(); engine.skip(by: -Double(schritt)) }
                        .kennung("spulen-\(schritt)")
                    Button(engine.state == .playing ? String(localized: "Pause") : String(localized: "Abspielen"),
                           systemImage: engine.state == .playing ? "pause.fill" : "play.fill") { oberflaeche.eingabe(); engine.togglePlayPause() }
                        .kennung("abspielen_pause")
                    Button(Self.vorText(schritt), systemImage: "goforward.\(Self.symbolSchritt(schritt))") { oberflaeche.eingabe(); engine.skip(by: Double(schritt)) }
                        .kennung("spulen+\(schritt)")
                    Button(Self.vorText(60), systemImage: "goforward.60") { oberflaeche.eingabe(); engine.skip(by: 60) }
                        .kennung("spulen+60")
                }
                .labelStyle(.iconOnly)
                .font(.title2)
            }
            .padding()
            #if os(tvOS)
            // Ueber die ganze Breite (Zeitleiste): runter erreicht die Reihe auch von Zurueck links oben
            .focusSection()
            #endif
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
            .padding()
        }
        .foregroundStyle(.white)
        // Die Bedienung liegt immer auf dem Bild: dunkle Farben (auch Color.fehler) unabhaengig vom Erscheinungsbild
        .environment(\.colorScheme, .dark)
    }

    private var schritt: Int { einstellungen.spulschritt }

    static func zurueckText(_ s: Int) -> String { String(localized: "\(s) Sekunden zurück") }
    static func vorText(_ s: Int) -> String { String(localized: "\(s) Sekunden vor") }

    /// SF Symbols gibt es fuer 5, 10, 15, 30, 45, 60, 75, 90; sonst das naechste.
    static func symbolSchritt(_ s: Int) -> Int {
        [5, 10, 15, 30, 45, 60, 75, 90].min { abs($0 - s) < abs($1 - s) } ?? 10
    }

    /// Auftrag Engine 22, Punkt 4: die Tonausgabe antwortet nicht, die Wiedergabe laeuft ohne Ton weiter
    static func tonProblemText(_ p: TonProblem) -> String { TonHinweis.text(p) }

    @ViewBuilder private var statusZeile: some View {
        if let problem = engine.videoProblem {
            Text(problem).padding().background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
        }
        // Ton weg: solange die Bedienung sichtbar ist (ohne Bedienung zeigt `TonHinweis` ihn 8 s lang)
        if let p = engine.tonProblem {
            Text(Self.tonProblemText(p)).padding().background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                .kennung("ton_problem")
        }
        // Wartet die Engine auf eine Datei in Bewegung, sagt das der Hinweis ueber dem Bild (statt "Puffere …")
        let bewegt = oberflaeche.bewegung.wartet(datei: sitzung.dateiID)
        if engine.isBuffering, !bewegt { ProgressView("Puffere …") }
        switch engine.state {
        case .loading: if !bewegt { ProgressView("Lade …") }
        case let .failed(m):
            // Die Meldung der Engine ist technisch (deutsch); darueber ein Satz in der Sprache der App
            VStack(spacing: 10) {
                VStack(spacing: 6) {
                    Text(Verfuegbarkeit.wiedergabeFehler(m) ?? WiedergabeErneut.text(m) ?? String(localized: "Die Wiedergabe ist fehlgeschlagen."))
                        .font(.headline)
                    Text(m).font(.caption)
                }
                .foregroundStyle(Color.fehler)
                .accessibilityElement(children: .combine)
                .kennung("fehler")
                // Vom Server (die Engine hat 60 s lang neu verbunden): an derselben Stelle neu oeffnen
                if sitzung.titelID != nil, Verfuegbarkeit.wiedergabeFehler(m) == nil {
                    Button("Erneut versuchen", systemImage: "arrow.clockwise") {
                        oberflaeche.eingabe()
                        WiedergabeErneut.versuchen(server: server, sitzung: sitzung, engine: engine, einstellungen: einstellungen,
                                                   verbindung: oberflaeche.verbindung)
                    }
                    .kennung("erneut_versuchen")
                }
            }
            .padding().background(.black.opacity(0.6))
        case .ended: Text("Ende")
        default: EmptyView()
        }
    }

    @ViewBuilder private var zeitleiste: some View {
        HStack {
            Text(zeit(schieber ?? engine.currentTime)).monospacedDigit()
                .accessibilityHidden(true)
            #if os(tvOS)
            ProgressView(value: min(engine.currentTime, max(engine.duration, 0.001)), total: max(engine.duration, 0.001))
                .accessibilityLabel("Position")
                .accessibilityValue(positionText)
            #else
            Slider(value: Binding(get: { schieber ?? engine.currentTime }, set: { schieber = $0 }),
                   in: 0...max(engine.duration, 0.001)) { bearbeitet in
                if !bearbeitet, let ziel = schieber {
                    engine.seek(to: ziel)
                    schieber = nil
                }
            }
            .accessibilityLabel("Position")
            .accessibilityValue(positionText)
            // VoiceOver: Wischen hoch/runter springt um den Spulschritt
            .accessibilityAdjustableAction { r in
                switch r {
                case .increment: engine.skip(by: Double(schritt))
                case .decrement: engine.skip(by: -Double(schritt))
                @unknown default: break
                }
            }
            #endif
            Text(zeit(engine.duration)).monospacedDigit()
                .accessibilityHidden(true)
        }
    }

    private func zeit(_ s: Double) -> String { Zeit.text(s.isFinite ? s : 0) }

    /// "12 Min. von 1 Std., 58 Min." fuer VoiceOver (die Uhrzeit-Schreibweise liest es schlecht vor)
    private var positionText: String {
        let p = schieber ?? engine.currentTime, d = engine.duration
        return String(localized: "\(Zeit.dauer(p.isFinite ? p : 0)) von \(Zeit.dauer(d.isFinite ? d : 0))")
    }
}

/// Untertitel ueber dem Bild: Text im Bildrechteck unten oder oben (Groesse, Farbe, Hintergrund nach der Darstellung:
/// Wiedergabe > Einstellung > Apple-Einstellung fuer Untertitel), Bilduntertitel (PGS, VobSub) an ihrer Stelle, skaliert.
private struct UntertitelEbene: View {
    @Environment(PlaybackEngine.self) private var engine
    @Environment(AppEinstellungen.self) private var einstellungen
    @Environment(Sitzung.self) private var sitzung

    var body: some View {
        let stil = UntertitelDarstellung(system: SystemUntertitel.geteilt.werte, einstellung: einstellungen.untertitelStil,
                                         wiedergabe: sitzung.untertitelStil).wirksam
        GeometryReader { geo in
            let bild = bildRechteck(in: geo.size)
            if let u = engine.subtitleImage {
                // PGS/VobSub: Koordinaten des Stroms (meist 1920×1080) auf das Bildrechteck abbilden, dann um den Faktor
                // skalieren; die Kante zum naeheren Bildrand bleibt stehen (unten bleibt unten), nie aus dem Bild heraus
                let sx = bild.width / u.canvas.width, sy = bild.height / u.canvas.height
                let k = stil.bildgroesse ?? 1
                let w = u.frame.width * sx * k, h = u.frame.height * sy * k
                let unten = u.frame.midY > u.canvas.height / 2
                let y0 = unten ? bild.minY + u.frame.maxY * sy - h : bild.minY + u.frame.minY * sy
                let x = min(max(bild.minX + u.frame.midX * sx, bild.minX + w / 2), bild.maxX - w / 2)
                let y = min(max(y0 + h / 2, bild.minY + h / 2), bild.maxY - h / 2)
                Image(decorative: u.image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: w, height: h)
                    .position(x: x, y: y)
            }
            if let p = engine.subtitleWartetProzent {
                // Server liest die Bildspur des Abbilds noch (503 untertitel_wird_gelesen); die Spur bleibt gewaehlt
                Text(p >= 0 ? String(localized: "Untertitel werden vom Server vorbereitet … \(p) %")
                            : String(localized: "Untertitel werden vom Server vorbereitet …"))
                    .font(.caption)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(.black.opacity(0.6), in: Capsule())
                    .foregroundStyle(.white)
                    .position(x: bild.midX, y: bild.maxY - 30)
                    .kennung("untertitel_wird_gelesen")
            }
            if let text = engine.subtitleText {
                let oben = stil.position == "oben"
                VStack {
                    if !oben { Spacer(minLength: 0) }
                    textUntertitel(text, stil: stil, hoehe: bild.height)
                    if oben { Spacer(minLength: 0) }
                }
                .padding(.vertical, bild.height * 0.06)
                .padding(.horizontal, bild.width * 0.08)
                .frame(width: bild.width, height: bild.height)
                .position(x: bild.midX, y: bild.midY)
            }
        }
    }

    @ViewBuilder private func textUntertitel(_ text: String, stil: UntertitelStilWerte, hoehe: CGFloat) -> some View {
        let groesse = max(14, hoehe * 0.045 * (stil.groesse ?? 1))
        let t = Text(text)
            .font(.system(size: groesse, weight: .medium))
            .foregroundStyle(Color(hex: stil.farbe ?? "#FFFFFF") ?? .white)
            .multilineTextAlignment(.center)
        switch stil.hintergrund {
        case "halb", "voll":
            t.padding(.horizontal, groesse * 0.35).padding(.vertical, groesse * 0.12)
                .background(.black.opacity(stil.hintergrund == "voll" ? 1 : 0.5), in: RoundedRectangle(cornerRadius: groesse * 0.15))
        default:
            t.shadow(color: .black, radius: 2).shadow(color: .black, radius: 4)
        }
    }

    private func bildRechteck(in groesse: CGSize) -> CGRect {
        let d = engine.videoFormat?.dimensions
        let seitenverhaeltnis = d.map { CGFloat($0.width) / CGFloat(max($0.height, 1)) } ?? 16 / 9
        var w = groesse.width, h = w / seitenverhaeltnis
        if h > groesse.height { h = groesse.height; w = h * seitenverhaeltnis }
        return CGRect(x: (groesse.width - w) / 2, y: (groesse.height - h) / 2, width: w, height: h)
    }
}

/// Spuren und Kapitel; Ton, Untertitel (Text, PGS; erneutes Tippen schaltet aus) und Kapitel sind waehlbar.
private struct SpurenListe: View {
    @Environment(PlaybackEngine.self) private var engine
    @FocusState private var fokus: UInt64?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(engine.tracks) { t in
                    Button {
                        if t.kind == "audio", t.isPlayable { engine.selectAudioTrack(t.number) }
                        if t.kind == "subtitle", t.isPlayable {
                            engine.selectSubtitleTrack(engine.selectedSubtitleTrack == t.number ? nil : t.number)
                        }
                    } label: {
                        HStack {
                            Image(systemName: symbol(t)).accessibilityLabel(Self.art(t.kind))
                            VStack(alignment: .leading) {
                                Text(verbatim: "\(t.codec) · \(t.language)\(t.name.map { " · \($0)" } ?? "")")
                                Text(Spurdetail.anzeige(t.detail)).font(.caption).foregroundStyle(.nebentext)
                            }
                            Spacer()
                            if t.number == engine.selectedAudioTrack || t.number == engine.selectedSubtitleTrack {
                                Image(systemName: "checkmark")
                            }
                            if !t.isPlayable {
                                Text(t.note ?? (t.kind == "subtitle" ? String(localized: "nicht angezeigt") : String(localized: "nicht abspielbar")))
                                    .font(.caption).foregroundStyle(Color.warnung)
                            } else if t.isLimited {
                                // DTS ueber den eigenen Kern-Decoder (Auftrag Engine 54, Punkt 4): spielt, aber hoerbar schlechter
                                Text("Ton eingeschränkt", comment: "Spurliste: DTS spielt nur über den eigenen Kern-Decoder, hörbar schlechter")
                                    .font(.caption).foregroundStyle(Color.warnung)
                                    .kennung("ton_eingeschraenkt:\(t.number)")
                            }
                        }
                    }
                    .disabled(!["audio", "subtitle"].contains(t.kind) || !t.isPlayable)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(t.number == engine.selectedAudioTrack || t.number == engine.selectedSubtitleTrack ? .isSelected : [])
                    .kennung("spur:\(t.number)")
                    .focused($fokus, equals: t.number)
                }
                // Winkel (Blu-ray, DVD mit Winkelblock): nur bei mehr als einem; die Wiedergabe beginnt mit Winkel 1
                if engine.winkelAnzahl > 1 {
                    Text("Winkel").font(.headline).padding(.top).accessibilityAddTraits(.isHeader)
                    ForEach(1...engine.winkelAnzahl, id: \.self) { w in
                        Button {
                            engine.waehleWinkel(w)
                        } label: {
                            HStack {
                                Image(systemName: "video").accessibilityHidden(true)
                                Text("Winkel \(w)")
                                Spacer()
                                if w == engine.winkel { Image(systemName: "checkmark") }
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(w == engine.winkel ? .isSelected : [])
                        .kennung("winkel:\(w)")
                    }
                }
                if engine.state != .idle {
                    KomfortListe()
                    VersatzRegler()
                    UntertitelRegler()
                }
                if !engine.chapters.isEmpty {
                    Text("Kapitel").font(.headline).padding(.top).accessibilityAddTraits(.isHeader)
                    ForEach(Array(engine.chapters.enumerated()), id: \.element.id) { i, c in
                        Button("\(c.title ?? String(localized: "Kapitel \(i + 1)")) · \(Zeit.text(c.start.seconds))" as String) {
                            engine.seek(to: c.start.seconds)
                        }
                        .kennung("kapitel:\(i + 1)")
                    }
                }
            }
            .padding()
        }
        .frame(maxHeight: 500)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        #if os(tvOS)
        // Erreichbar von jedem Knopf der Kopfzeile (der Knopf "spuren" steht rechts aussen, die Liste in der Mitte)
        .focusSection()
        // Fokus gleich in die Liste: auf den laufenden Ton, sonst die erste waehlbare Spur. Die Zuweisung im onAppear
        // allein ging verloren (1y (4), Fokus blieb auf "zurueck"): beim Einblenden sucht tvOS selbst einen Fokus und
        // nimmt dabei die Vorgabe der Ansicht, nicht den FocusState. `defaultFocus` ist diese Vorgabe.
        .defaultFocus($fokus, startFokus, priority: .userInitiated)
        .onAppear { fokus = startFokus }
        #endif
    }

    /// Anfangsfokus der Liste: der laufende Ton, sonst die erste waehlbare Spur
    private var startFokus: UInt64? {
        let waehlbar = engine.tracks.filter { ["audio", "subtitle"].contains($0.kind) && $0.isPlayable }
        return waehlbar.first { $0.number == engine.selectedAudioTrack }?.number ?? waehlbar.first?.number
    }

    static func art(_ kind: String) -> String {
        switch kind {
        case "video": String(localized: "Bild")
        case "audio": String(localized: "Ton")
        case "subtitle": String(localized: "Untertitel")
        default: kind
        }
    }

    private func symbol(_ t: TrackSummary) -> String {
        switch t.kind {
        case "video": "film"
        case "audio": "speaker.wave.2"
        case "subtitle": "captions.bubble"
        default: "questionmark"
        }
    }
}

private extension View {
    func kapsel() -> some View {
        font(.caption).monospacedDigit()
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(.black.opacity(0.6), in: Capsule())
    }
}

/// Plakette in der Bedienleiste, solange das Geraet Bildrate/Dynamik nicht anpasst (tvOS). Kennung `anzeige_anpassung`.
private struct AnpassungsPlakette: View {
    @Environment(Einrichtung.self) private var einrichtung

    var body: some View {
        if einrichtung.zustand("inhalt_anpassen") == .offen {
            Label(String(localized: "Bildrate und HDR: Apple TV passt nicht an"), systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.warnung)
                .kapsel()
                .kennung("anzeige_anpassung")
        }
    }
}

/// "Schlummer 29:12" bzw. "Schlummer am Kapitelende", jede Sekunde neu
private struct SchlummerAnzeige: View {
    @Environment(PlaybackEngine.self) private var engine
    @Environment(Sitzung.self) private var sitzung

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let s = sitzung.schlummer
            Label(s.art == .titelende ? String(localized: "Schlummer am Titelende")
                  : String(localized: "Schlummer \(Zeit.text(s.rest(engine: engine) ?? 0))"), systemImage: "moon.zzz")
        }
        .kennung("schlummer_anzeige")
    }
}

/// Kopfzeile: Kapitel (Sprung), Geschwindigkeit, Schlummer als Menues
private struct KomfortMenues: View {
    @Environment(PlaybackEngine.self) private var engine
    @Environment(BildImBild.self) private var bildImBild
    @Environment(Sitzung.self) private var sitzung
    @Environment(Oberflaeche.self) private var oberflaeche

    var body: some View {
        HStack(spacing: 16) {
            if !engine.chapters.isEmpty {
                #if os(tvOS)
                Button("Kapitel", systemImage: "list.number") { withAnimation { oberflaeche.kapitelSichtbar.toggle() } }
                    .kennung("kapitelmenue")
                #else
                Menu {
                    ForEach(Array(engine.chapters.enumerated()), id: \.element.id) { i, c in
                        Button(KapitelLeiste.text(c, i)) { engine.seek(to: c.start.seconds) }
                    }
                } label: { Label("Kapitel", systemImage: "list.number") }
                .kennung("kapitelmenue")
                #endif
            }
            Menu {
                Picker("Geschwindigkeit", selection: Binding(get: { Double(engine.playbackRate) }, set: { engine.setPlaybackRate(Float($0)) })) {
                    ForEach(AppFassade.raten, id: \.self) { Text(verbatim: AppFassade.rateText(Float($0))).tag($0) }
                }
            } label: { Label("Geschwindigkeit", systemImage: "gauge.with.dots.needle.67percent") }
            .kennung("geschwindigkeit")
            Menu {
                ForEach(Schlummer.minutenAuswahl, id: \.self) { m in
                    Button("\(m) Minuten") { sitzung.schlummer.starte(minuten: m, engine: engine) }
                }
                if !engine.chapters.isEmpty {
                    Button("Ende des Kapitels") { try? sitzung.schlummer.starteBisKapitelende(engine: engine) }
                }
                Button("Ende des Titels") { sitzung.schlummer.starteBisTitelende(engine: engine) }
                if sitzung.schlummer.aktiv {
                    Button("Aus", role: .destructive) { sitzung.schlummer.aus(engine: engine) }
                }
            } label: { Label("Schlummer", systemImage: sitzung.schlummer.aktiv ? "moon.zzz.fill" : "moon.zzz") }
            .kennung("schlummer")
            if let t = sitzung.titelID { MerkenKnopf(titelID: t) }
            #if os(tvOS)
            // Solange das Apple TV Bildrate und Dynamikbereich nicht anpasst: dieselbe Karte wie beim Start
            if oberflaeche.einrichtung.zustand("inhalt_anpassen") == .offen {
                Button("Warum 60 Hz?", systemImage: "questionmark.circle") { oberflaeche.einrichtung.zeige("inhalt_anpassen") }
                    .kennung("warum_60hz")
            }
            #endif
            #if os(iOS) || os(macOS)
            if BildImBild.unterstuetzt {
                Button(bildImBild.aktiv ? "Bild-in-Bild beenden" : "Bild-in-Bild",
                       systemImage: bildImBild.aktiv ? "pip.exit" : "pip.enter") {
                    if bildImBild.aktiv { bildImBild.beende() } else { try? bildImBild.starte() }
                }
                .disabled(!bildImBild.moeglich && !bildImBild.aktiv)
                .kennung("bild_im_bild")
            }
            #endif
        }
        .labelStyle(.iconOnly)
    }
}

/// Spurenliste: Geschwindigkeit und Schlummer als Zeilen (tvOS erreicht so alles ohne Menue)
private struct KomfortListe: View {
    @Environment(PlaybackEngine.self) private var engine
    @Environment(Sitzung.self) private var sitzung

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Geschwindigkeit").font(.headline).padding(.top).accessibilityAddTraits(.isHeader)
            HStack(spacing: 12) {
                ForEach(AppFassade.raten, id: \.self) { r in
                    Button(AppFassade.rateText(Float(r))) { engine.setPlaybackRate(Float(r)) }
                        .accessibilityAddTraits(Float(r) == engine.playbackRate ? .isSelected : [])
                        .fontWeight(Float(r) == engine.playbackRate ? .bold : .regular)
                        .kennung("geschwindigkeit:\(r)")
                }
            }
            Text("Schlummer").font(.headline).padding(.top).accessibilityAddTraits(.isHeader)
            HStack(spacing: 12) {
                ForEach(Schlummer.minutenAuswahl, id: \.self) { m in
                    Button("\(m) min") { sitzung.schlummer.starte(minuten: m, engine: engine) }
                        .accessibilityLabel(String(localized: "\(m) Minuten"))
                        .kennung("schlummer:\(m)")
                }
                if !engine.chapters.isEmpty {
                    Button("Kapitelende") { try? sitzung.schlummer.starteBisKapitelende(engine: engine) }
                        .kennung("schlummer:kapitelende")
                }
                Button("Titelende") { sitzung.schlummer.starteBisTitelende(engine: engine) }
                    .kennung("schlummer:titelende")
                if sitzung.schlummer.aktiv {
                    Button("Aus") { sitzung.schlummer.aus(engine: engine) }
                        .kennung("schlummer:aus")
                }
            }
        }
    }
}

/// Kapitel als Leiste unten (tvOS: Wischen nach unten; ueberall: Steuerung einblenden kapitel); Auswahl springt
private struct KapitelLeiste: View {
    @Environment(PlaybackEngine.self) private var engine
    @Environment(Oberflaeche.self) private var oberflaeche
    @FocusState private var fokus: Int?

    static func text(_ c: Chapter, _ i: Int) -> String {
        "\(c.title ?? String(localized: "Kapitel \(i + 1)")) · \(Zeit.text(c.start.seconds))"
    }

    var body: some View {
        let jetzt = engine.chapters.lastIndex { $0.start.seconds <= engine.currentTime + 0.01 }
        ScrollViewReader { leser in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 24) {
                    ForEach(Array(engine.chapters.enumerated()), id: \.element.id) { i, c in
                        Button {
                            engine.seek(to: c.start.seconds)
                            withAnimation { oberflaeche.kapitelSichtbar = false }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(c.title ?? String(localized: "Kapitel \(i + 1)")).lineLimit(1)
                                Text(Zeit.text(c.start.seconds)).font(.caption).monospacedDigit().foregroundStyle(.nebentext)
                            }
                            .frame(minWidth: 180, alignment: .leading)
                        }
                        .accessibilityAddTraits(i == jetzt ? .isSelected : [])
                        .kennung("kapitel:\(i + 1)")
                        .focused($fokus, equals: i)
                        .id(i)
                    }
                }
                .padding(.horizontal, 48).padding(.vertical, 24)
            }
            // Fokus auf das laufende Kapitel (tvOS: von dort mit den Pfeilen weiter). Wie bei der Spurenliste reichte die
            // Zuweisung im onAppear nicht (1y (4), Fokus auf "kapitel:1"): beim Einblenden verschwindet die Touchflaeche
            // mit dem Fokus, tvOS sucht einen neuen und nimmt die Vorgabe (`defaultFocus`)
            .defaultFocus($fokus, jetzt ?? 0, priority: .userInitiated)
            .onAppear {
                if let jetzt { leser.scrollTo(jetzt, anchor: .center) }
                fokus = jetzt ?? 0
            }
        }
        .background(.ultraThinMaterial)
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
    }
}

/// Die Engine beschreibt Spuren auf Deutsch ("2 Kan. 48000 Hz · DTS-Kern"); fuer die Oberflaeche die festen Bausteine
/// uebersetzen. Die Steuerung (spuren_auflisten) behaelt den Text der Engine.
enum Spurdetail {
    static func anzeige(_ d: String) -> String {
        var s = d
        let bausteine: [(String, String)] = [
            (" · spielt Kern ", String(localized: " · spielt Kern ", comment: "Spurdetail: Ton spielt den Kern, dahinter der Codec")),
            (" · DTS-Kern", String(localized: " · DTS-Kern", comment: "Spurdetail")),
            (" · Begleitton", String(localized: " · Begleitton", comment: "Spurdetail: Tonspur aus der Tondatei des Servers (E-AC-3 aus DTS umgerechnet)")),
            (" · erzwungen", String(localized: " · erzwungen", comment: "Spurdetail: erzwungene Untertitel")),
            ("Bild (VobSub, Server)", String(localized: "Bild (VobSub, vom Server)", comment: "Spurdetail: Bilduntertitel, die der Server als Bilder liefert")),
            ("Bild (PGS, Server)", String(localized: "Bild (PGS, vom Server)", comment: "Spurdetail: Bilduntertitel, die der Server als Bilder liefert")),
            ("Bild (VobSub)", String(localized: "Bild (VobSub)", comment: "Spurdetail: Bilduntertitel")),
            ("Bild (PGS)", String(localized: "Bild (PGS)", comment: "Spurdetail: Bilduntertitel")),
            ("nicht unterstuetzt", String(localized: "nicht unterstützt", comment: "Spurdetail")),
        ]
        for (de, x) in bausteine { s = s.replacingOccurrences(of: de, with: x) }
        // Untertiteldatei neben dem Film, die der Server liefert: "Datei (SRT, Server)"
        if let r = s.range(of: #"^Datei \([A-Z]+, Server\)"#, options: .regularExpression) {
            let format = s[r].dropFirst(7).prefix { $0 != "," }
            s.replaceSubrange(r, with: String(localized: "Untertiteldatei (\(String(format))) vom Server",
                                              comment: "Spurdetail: Untertiteldatei neben dem Film, Format in Klammern"))
        }
        s = s.replacingOccurrences(of: " · SDH", with: String(localized: " · für Hörgeschädigte", comment: "Spurdetail: Untertitel SDH"))
        s = s.replacingOccurrences(of: " · erkannt", with: String(localized: " · erkannt (Texterkennung, kann Lesefehler enthalten)",
                                                                  comment: "Spurdetail: Untertitel, die der Server per Texterkennung aus einer Bildspur gewonnen hat"))
        if let r = s.range(of: #"^\d+ Kan\."#, options: .regularExpression), let n = Int(s[r].split(separator: " ")[0]) {
            s.replaceSubrange(r, with: String(localized: "\(n) Kan.", comment: "Tonkanaele"))
        }
        return s
    }
}

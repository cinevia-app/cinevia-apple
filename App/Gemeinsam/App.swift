import CineviaEngine
import FilmhortProtokoll
import FilmhortSteuerung
import SwiftUI
#if os(macOS)
import AppKit
import SystemConfiguration
#else
import UIKit
#endif

@main
struct WiedergabeApp: App {
    @State private var engine: PlaybackEngine
    @State private var sitzung: Sitzung
    @State private var oberflaeche: Oberflaeche
    @State private var einstellungen: AppEinstellungen
    @State private var server: ServerVerbindung
    @State private var zentrale: SteuerZentrale
    @State private var weg: GeraeteWeg
    @State private var melder: FortschrittMelder
    @State private var dienste: Dienste
    @State private var bildImBild: BildImBild
    private let fassade: AppFassade
    @Environment(\.scenePhase) private var phase

    init() {
        // -ton aus: Testbetrieb ohne Ton schon beim Anlegen (kein Audio-Renderer am Synchronizer, kein Zugriff aufs Tonsystem)
        let e = PlaybackEngine(tonAus: Startargumente.tonAus), s = Sitzung(), o = Oberflaeche(), a = AppEinstellungen()
        DiagnoseHUD.umschalten = { [weak a] in a?.hud.toggle(); Startargumente.log("HUD \(a?.hud == true ? "an" : "aus")") }
        GlaettungVergleichEingabe.ausloesen = { [weak e, weak o] geste in
            guard let e, let o else { return }
            GlaettungVergleichEingabe.umschalten(e, o, geste: geste)
        }
        // Bewegungsglaettung: Automatik (Standard) mit der Probe dieses Geraets, oder die Expertenwahl unter Diagnose
        GlaettungsDienst.geteilt.verbinden(engine: e, einstellungen: a)
        // Verdeckt, Bildschirm aus, Hintergrund: Glaettung ruht (Auftrag Engine 24, Punkt 2)
        AnzeigeWaechter.verbinden(e)
        // Szenenwechsel mit Uhrzeit und Zusammenhang (Befund 11: Steuerung nach dem Lauf weg, Grund unklar)
        Lebenslauf.starten(e)
        // HDR-Faehigkeit des Ausgangs im Hintergrund lesen (nie auf dem Hauptthread, Engine 30)
        HDRFaehigkeit.starten()
        let bundle = Bundle.main.bundleIdentifier ?? "software.juergenkoller.cinevia"
        let v = ServerVerbindung(schluesselbund: bundle)
        let name = Self.geraetName
        let f = AppFassade(engine: e, sitzung: s, oberflaeche: o, einstellungen: a, server: v, geraetName: name)
        s.versatzServer = v
        let b = BildImBild(engine: e)
        f.bib = b
        _bildImBild = State(initialValue: b)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let z = SteuerZentrale(grundlage: .init(dienstName: Produkt.dienstName, produktName: Produkt.name, version: version,
                                                bonjourTyp: Produkt.bonjourDienst, schluesselbund: bundle,
                                                geraetName: name, plattform: AppFassade.plattform), app: f)
        #if DEBUG || TESTBETRIEB
        // Cockpit-Seite aus der App (/cockpit/): nur im Testbetrieb; der Kundenbuild kennt weder Seite noch Route
        z.seiten = CockpitSeite.dateien
        #endif
        f.geraetID = { [weak z] in z?.geraetID ?? "app" }
        f.kopplungOffen = { [weak z] in z?.offeneKopplung != nil }
        // Server-Weg: Befehle vom Mediathek-Server, ausgefuehrt ueber denselben Katalog wie die direkte Steuerung
        let w = GeraeteWeg(app: f) { z.katalog() }
        v.weg = w
        _engine = State(initialValue: e)
        _sitzung = State(initialValue: s)
        // Nachrangige Abfragen beim Start warten auf einen laufenden Wiedergabestart (Startfolge, Engine 21)
        Startfolge.wiedergabeStartet = { [weak s] in s?.startLaeuft ?? false }
        _oberflaeche = State(initialValue: o)
        _einstellungen = State(initialValue: a)
        _server = State(initialValue: v)
        _zentrale = State(initialValue: z)
        _weg = State(initialValue: w)
        let m = FortschrittMelder()
        m.nachMeldung = { [weak o] in o?.weiterschauen.veraltet() }
        m.starte(server: v, sitzung: s, engine: e)
        // Server weg und wieder da (Verbindung.swift): Proben, danach Fortschritt nachmelden und Listen frisch holen
        o.verbindung.starte(v)
        if let f = Startargumente.wert("-verbindung-abstand").flatMap(Double.init), f > 0 { o.verbindung.abstandFaktor = f }
        if let f = Startargumente.wert("-wiederverbinden-frist").flatMap(Double.init), f > 0 { NetzWiederverbindung.geteilt.frist = f }
        // Datei in Bewegung (Bewegung.swift): Stand der Engine fuer Hinweis und Steuerung; Tests stellen die Frist kuerzer
        o.bewegung.starte()
        // Neustart-Ankuendigung des Servers (Neustart.swift): Ereignisse aus dem Server-Weg oder einem eigenen Strom
        o.neustart.starte(server: v, oberflaeche: o, weg: w, sitzung: s)
        if let t = Startargumente.wert("-neustart-takt").flatMap(Double.init), t > 0 { o.neustart.takt = t }
        if let f = Startargumente.wert("-bewegung-frist").flatMap(Double.init), f > 0 { DateiBewegung.geteilt.frist = f }
        o.verbindung.beiRueckkehr = [{ [weak m] in await m?.nachmelden(v) }, { [weak o] in await o?.serverWiederDa(v) },
                                     { [weak o] in o?.neustart.stromPruefen() }]
        _melder = State(initialValue: m)
        f.melder = m
        o.fortschritt = m
        let d = Dienste()
        f.dienste = d
        _dienste = State(initialValue: d)
        fassade = f
        // Nicht an ein Fenster gebunden: auf macOS laeuft die App (und die Steuerung) auch ohne offenes Fenster.
        Task { @MainActor in
            if !(await Startargumente.steuerung(z)) { await z.neuStarten() }
            v.starteWeg()
            await Startargumente.ausfuehren(engine: e, sitzung: s, server: v)
            // Stand aus einem frueheren Lauf, der den Server nicht mehr erreichte
            Task {
                await Startfolge.nachrangig("fortschritt")
                await m.nachmelden(v)
            }
            // Kennung des Servers (server_id) fuer Eintraege von vor der Serverwahl: einmal GET /server, dann Umzug der
            // Zwischenspeicher von der Adresse auf die Kennung
            Task {
                await Startfolge.nachrangig("kennung")
                await v.kennungNachholen()
            }
            // Rechte des Tokens (GET /ich), ohne den Start aufzuhalten; die Pflege-Knoepfe erscheinen danach
            Task {
                await Startfolge.nachrangig("rechte")
                await v.ladeRechte()
            }
            o.erststart(server: v, sitzung: s, startseite: a.startseite)
            d.start()
            #if DEBUG || TESTBETRIEB
            // Messlauf ohne Menschen (-diag.abspielen, -diag.seite, -diag.protokoll …; DiagnoseLauf.swift)
            DiagnoseLauf.starten(fassade: f, engine: e, sitzung: s, server: v, oberflaeche: o)
            #endif
            #if os(macOS)
            Self.fensterSicherstellen()
            #endif
        }
    }

    #if os(macOS)
    /// Startet die App mit Argumenten, die AppKit als Dateien liest (etwa die Zahl in `-ohne-server -steuerung-port
    /// 47894`), legt SwiftUI kein Fenster an: der Start gilt als "Dokument oeffnen". Dann selbst eines oeffnen.
    static func fensterSicherstellen() {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            guard !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) else { return }
            Startargumente.log("FENSTER keines nach dem Start, neues Fenster")
            // Wie ein zweites "open": das Reopen-Ereignis an die laufende App legt das Fenster der WindowGroup an
            let c = NSWorkspace.OpenConfiguration()
            c.activates = true
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: c) { _, f in
                if let f { Startargumente.log("FENSTER Reopen fehlgeschlagen: \(f)") }
            }
        }
    }
    #endif

    static var geraetName: String {
        #if os(macOS)
        // Nicht Host.current(): loest Namen per DNS auf und blockiert.
        SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac"
        #else
        UIDevice.current.name
        #endif
    }

    var body: some Scene {
        WindowGroup {
            HauptAnsicht()
                #if os(macOS)
                // Fenstergroesse und -lage merken (MacAlltag.swift)
                .background(FensterMerker())
                // Vor den Umgebungen: das Blatt (Feedback mit Diagnose-Anhang) braucht Engine, Server, Einstellungen
                .modifier(DiensteSheets(dienste: dienste))
                #endif
                .environment(engine)
                .environment(sitzung)
                .environment(oberflaeche)
                .environment(einstellungen)
                .environment(server)
                .environment(zentrale)
                .environment(weg)
                .environment(melder)
                .environment(dienste)
                .environment(bildImBild)
                .environment(oberflaeche.einrichtung)
                // Deep Links (Top Shelf, openurl, andere Apps): derselbe Weg wie link_oeffnen der Steuerung
                .onOpenURL { url in
                    Task { @MainActor in
                        do { _ = try await fassade.oeffneLink(url.absoluteString) } catch { Startargumente.log("LINK \(url.absoluteString) Fehler: \(error)") }
                    }
                }
                // Link auf einen anderen Server, waehrend eine Wiedergabe laeuft (Serverwahl Stufe B)
                // presenting: SwiftUI setzt die Bindung beim Schliessen vor der Knopfaktion zurueck, die Rueckfrage kommt mit
                .alert(oberflaeche.linkRueckfrage.map { String(localized: "Zu \($0.server) wechseln?") } ?? "",
                       isPresented: Binding(get: { oberflaeche.linkRueckfrage != nil }, set: { if !$0 { oberflaeche.linkRueckfrage = nil } }),
                       presenting: oberflaeche.linkRueckfrage) { r in
                    Button("Wechseln") { Task { @MainActor in try? await fassade.linkRueckfrageBeantworten(wechseln: true, r) } }
                        .kennung("link_wechseln")
                    Button("Abbrechen", role: .cancel) { Task { @MainActor in try? await fassade.linkRueckfrageBeantworten(wechseln: false, r) } }
                        .kennung("link_abbrechen")
                } message: { _ in
                    Text("Der Link gehört zu einem anderen Server. Die Wiedergabe endet.")
                }
                #if os(macOS)
                // Kein zweites Fenster fuer einen Link: das offene nimmt ihn
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                #endif
                #if os(iOS)
                // Akzent mit 4,5:1 auf Weiss und Listengrau (Farben.swift); macOS nimmt die Akzentfarbe des Nutzers
                .tint(.akzent)
                #endif
        }
        .onChange(of: phase) { _, neu in
            AnzeigeWaechter.szene(neu)
            Lebenslauf.szene(neu)
            switch neu {
            case .active:
                // Zurueck aus den Einstellungen des Geraets: Einrichtungshinweis sofort neu pruefen
                oberflaeche.einrichtung.zurueckInDerApp()
                // Listener neu (Bonjour kuendigt neu an), Server-Weg wieder verbinden
                Task {
                    await zentrale.aufwachen()
                    if !weg.laeuft { server.starteWeg() }
                    oberflaeche.neustart.stromPruefen()
                }
            case .background:
                #if os(iOS) || os(tvOS)
                // iOS/tvOS schliessen Sockets im Hintergrund ohnehin. Vorher sauber anhalten: Listener zu,
                // Bonjour zurueck, dem Server den letzten Zustand melden und die Ereignis-Verbindung schliessen
                // (dort gilt das Geraet dann als nicht erreichbar, Befehle bekommen 409).
                Hintergrund.erledige("Steuerung anhalten") {
                    await zentrale.anhalten("Hintergrund")
                    await weg.anhalten("Hintergrund")
                    oberflaeche.neustart.anhalten()
                }
                #endif
                #if os(iOS)
                // Hintergrund-Ton (UIBackgroundModes audio) ist fuer Bild-in-Bild da: ohne Bild-in-Bild anhalten.
                // Der automatische Start (Home-Geste) meldet sich kurz nach dem Wechsel, daher eine Sekunde Luft.
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1))
                    if UIApplication.shared.applicationState == .background, !bildImBild.aktiv, engine.state == .playing { engine.pause() }
                }
                #endif
            default:
                break
            }
        }
        #if os(macOS)
        .defaultSize(width: 1280, height: 800)
        .commands {
            DiensteBefehle(dienste: dienste)
            WiedergabeBefehle(engine: engine, sitzung: sitzung, oberflaeche: oberflaeche, einstellungen: einstellungen,
                              bildImBild: bildImBild, server: server, fassade: fassade)
        }
        #elseif os(iOS)
        // iPad mit Tastatur: dieselben Befehle (Menueleiste von iPadOS, Uebersicht beim Halten der Befehlstaste)
        .commands {
            WiedergabeBefehle(engine: engine, sitzung: sitzung, oberflaeche: oberflaeche, einstellungen: einstellungen,
                              bildImBild: bildImBild, server: server, fassade: fassade)
        }
        #endif
    }
}

#if os(iOS) || os(tvOS)
/// Arbeit, die beim Wechsel in den Hintergrund noch fertig werden soll (das System gibt einige Sekunden).
@MainActor
enum Hintergrund {
    final class Kennung: @unchecked Sendable {
        var id = UIBackgroundTaskIdentifier.invalid
    }

    static func erledige(_ name: String, _ arbeit: @escaping @MainActor () async -> Void) {
        let k = Kennung()
        k.id = UIApplication.shared.beginBackgroundTask(withName: name) {
            Task { @MainActor in beende(k) }
        }
        Task { @MainActor in
            await arbeit()
            beende(k)
        }
    }

    private static func beende(_ k: Kennung) {
        guard k.id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(k.id)
        k.id = .invalid
    }
}
#endif

/// Was gerade gezeigt wird: Auswahl oder Wiedergabe.
@Observable @MainActor
final class Sitzung {
    var spielt = false
    var zuletzt: [URL] = []
    /// Was nach dem Ende der laufenden Datei kommt (Steuerung: wiedergabe_starten mit playlist).
    var warteschlange: [URL] = []
    /// Dateien und Blu-ray-Ordner im Dokumente-Ordner der App.
    var lokaleDateien: [URL] = []
    /// Titel und Datei vom Server, wenn die Wiedergabe von dort kommt.
    var titelID: String?
    var dateiID: String?
    /// Kopf der Bedienleiste fuer `titelID` (Folgentitel, "Serie · S01E02"); nil: Titel der Datei (`engine.title`)
    var kopf: TitelAnsicht.Kopf?
    /// Wie die Fassung gewaehlt wurde ("Aushandeln: dat-9005 umwandlung voll …, umgewandelte Fassung der DVD"), fuer
    /// diagnose_lesen (fassungswahl) und Lauf AF
    var fassungsWahl: String?
    /// Speicherort, von dem gerade gelesen wird (nil: unbekannt, der Server waehlt)
    var speicherortID: String?
    /// Orte dieser Datei, die in dieser Wiedergabe schon versagt haben (Ortswechsel probiert jeden hoechstens einmal)
    var versagteOrte: Set<String> = []
    /// Letzter Ortswechsel, fuer Anzeige und `ansicht_lesen`
    var ortWechsel: String?
    /// Schluessel der laufenden Fassung fuer den Versatz (`datei:<id>` bzw. `url:<adresse>`), nil ohne Wiedergabe
    private(set) var fassung: String?
    /// Ton- und Untertitelversatz je Fassung (lokal, bei Fassungen vom Server auch dort: Versatz.swift)
    @ObservationIgnored let versatz = VersatzLager()
    @ObservationIgnored weak var versatzServer: (any VersatzAmServer)?
    @ObservationIgnored var versatzSenden: Task<Void, Never>?
    /// Datei-ID der laufenden Fassung vom Server (fuer den Versatz am Server)
    private(set) var versatzDatei: String?
    /// Versatz der laufenden Fassung liegt am Server (true), der Server kennt ihn nicht (false), unbekannt (nil)
    var versatzAmServer: Bool?
    /// Schlummer-Timer (gilt ueber das Oeffnen der naechsten Datei hinaus, nicht nach dem Schliessen)
    let schlummer = Schlummer()
    /// Untertitel-Darstellung nur fuer diese Wiedergabe (ueber der Einstellung); leer nach jedem Oeffnen
    var untertitelStil = UntertitelStilWerte()
    /// Startposition, Tonspur und Autoplay werden noch angewandt.
    private(set) var startLaeuft = false
    /// Bei Dateien aus dem Dateiauswahl-Dialog (iOS/macOS) muss der Zugriff offen bleiben.
    private var sicherheitsbereich: URL?
    private var start: Task<Void, Never>?
    private var generation = 0

    func oeffnen(_ url: URL, engine: PlaybackEngine, autoplay: Bool = true, kopf: [String: String] = [:],
                 netz: URLSession? = nil, position: Double? = nil, audioSpur: UInt64? = nil, audiosprache: String = "",
                 untertitelsprache: String = "", playlist: String? = nil, datei: String? = nil,
                 anzeige: (breite: Int, hoehe: Int)? = nil, untertitelAngebot: [Angebot.Untertitel]? = nil, hls: URL? = nil,
                 begleitton: [BegleittonSpur] = []) {
        start?.cancel()
        sicherheitsbereich?.stopAccessingSecurityScopedResource()
        sicherheitsbereich = nil
        if url.isFileURL, url.startAccessingSecurityScopedResource() { sicherheitsbereich = url }
        // Mit Token im Kopf (Server) nicht in "Zuletzt": die Adresse allein spielt nicht.
        if kopf.isEmpty {
            zuletzt.removeAll { $0 == url }
            zuletzt.insert(url, at: 0)
        }
        titelID = nil
        dateiID = nil
        speicherortID = nil
        // Versatz je Fassung: vom Server nach Datei-ID (die Adresse traegt Token und Ort), sonst nach Adresse
        fassung = VersatzLager.fassung(datei: datei, url: kopf.isEmpty || datei != nil ? url : nil)
        versatzDatei = datei
        versatzAmServer = nil
        versatzSenden?.cancel()
        untertitelStil = UntertitelStilWerte()
        let v = versatz.wert(fassung)
        // Weiterschauen: gleich an der Stelle aufsetzen (ein Aufsetzen statt zweier, Auftrag Engine 20, Punkt 3)
        engine.open(url: url, headers: kopf, session: netz, playlist: playlist,
                    audioOffset: VersatzLager.sekunden(v.tonMs), subtitleOffset: VersatzLager.sekunden(v.untertitelMs),
                    anzeige: anzeige, ab: position, hls: hls, begleitton: begleitton)
        // Vom Server (Token im Kopf): seine Last beobachten, damit die Engine unter Last mehr vorpuffert
        if !kopf.isEmpty {
            ServerLastWaechter.geteilt.beobachten(server: versatzServer as? ServerVerbindung, engine: engine)
        } else {
            ServerLastWaechter.geteilt.beenden(engine: engine)
        }
        spielt = true
        startLaeuft = true
        generation += 1
        let g = generation
        // Versatz und Bildspuren am Server gleich mit dem Oeffnen fragen, nicht erst, wenn die Engine bereit ist: sonst
        // wartete der Takt nach dem Vorrat noch zwei Anfragen nacheinander ab (Auftrag Engine 20, Punkt 3: am Demo-Server
        // Vorrat bei 123 ms, Takt erst bei 335 ms)
        let bildServer = kopf.isEmpty ? nil : versatzServer as? ServerVerbindung
        var versatzVorab: Task<VersatzLager.Wert??, Never>?
        if let d = datei, let s = versatzServer { versatzVorab = Task { @MainActor in await s.versatzLesen(datei: d) } }
        var spurenVorab: Task<[UntertitelSpur]?, Never>?
        if let d = datei, let s = bildServer { spurenVorab = Task { @MainActor in await s.untertitelSpuren(datei: d) } }
        start = Task {
            // Ein abgebrochener Start darf den Zustand des neuen nicht zuruecksetzen.
            defer { if generation == g { startLaeuft = false } }
            // open() laeuft in der Engine nacheinander ab; bis dahin steht noch der Zustand der vorigen Datei.
            for _ in 0..<300 where engine.state != .loading {
                if Task.isCancelled { return }
                try? await Task.sleep(for: .milliseconds(10))
            }
            // Warten, bis die Engine bereit ist (Disc per Netz: Playlists, CLPI, Probe – bis 30 s). Wartet die Engine auf
            // eine Datei in Bewegung (503 datei_in_bewegung, bis 5 min), laeuft die Zeit nicht: sonst bliebe die
            // Wiedergabe nach dem Umzug ohne Startposition, Spurwahl und Autoplay stehen
            var gewartet = 0
            while gewartet < 600 {
                if Task.isCancelled { return }
                if case .failed = engine.state { return }
                if engine.state == .paused || engine.state == .ready { break }
                if !DateiBewegung.geteilt.aktuell.wartet { gewartet += 1 }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard engine.state == .paused || engine.state == .ready else { return }
            // Versatz vom Server vor dem lokalen (vor Spurwahl und Sprung, damit nur einmal neu aufgesetzt wird)
            if let datei { await versatzAbgleichen(datei: datei, engine: engine, vorab: versatzVorab) }
            if Task.isCancelled { return }
            // Bildspuren, die die Engine nicht selbst zeigt, als Bilder vom Server (vor der Wahl nach Sprache)
            if let datei, !kopf.isEmpty, let server = versatzServer as? ServerVerbindung {
                await bildUntertitelVomServer(datei: datei, server: server, url: url, kopf: kopf, netz: netz, engine: engine,
                                              vorab: spurenVorab, angebot: untertitelAngebot)
            }
            if Task.isCancelled { return }
            if let n = audioSpur {
                engine.selectAudioTrack(n)
            } else if !audiosprache.isEmpty,
                      let t = Self.tonNachSprache(engine.tracks, audiosprache),
                      t.number != engine.selectedAudioTrack {
                engine.selectAudioTrack(t.number)
            }
            // "system": Untertitel in der Systemsprache, aber nur, wenn der Ton eine andere Sprache hat
            var ut = untertitelsprache
            if ut == AppEinstellungen.systemUntertitel {
                let system = AppEinstellungen.systemsprache()
                let ton = engine.tracks.first { $0.number == engine.selectedAudioTrack }?.language ?? ""
                ut = Sprache.gleich(ton, system) ? "" : system
            }
            // Sprache des Nutzers: vor der automatischen Wahl erzwungener Untertitel (Engine beim Oeffnen); die ganze Spur
            // vor einer erzwungenen, sonst Reihenfolge (eingebettet, Untertiteldateien, Bilder vom Server)
            let automatisch = engine.selectedSubtitleTrack.flatMap { n in engine.tracks.first { $0.number == n } }
                .map { $0.detail.contains("erzwungen") } ?? true
            if !ut.isEmpty, automatisch,
               let u = Self.untertitelNachSprache(engine.tracks, ut) {
                engine.selectSubtitleTrack(u)
            }
            // Ohne Wahl nur Erzwungenes: eine als erzwungen gekennzeichnete Server-Spur wie die eigenen (Engine)
            if engine.selectedSubtitleTrack == nil,
               let n = BildUntertitelVomServer.erzwungen(engine.tracks, tonSprache: engine.tracks.first { $0.number == engine.selectedAudioTrack }?.language) {
                engine.selectSubtitleTrack(n)
            }
            // Die Engine setzt schon an der Stelle auf (open ab:); nur spulen, wenn sie woanders steht (Ende der Datei)
            if let p = position, p > 0, abs(engine.currentTime - p) > 1.5, p < engine.duration - 1 {
                engine.seek(to: p)
                for _ in 0..<200 where engine.isSeeking { try? await Task.sleep(for: .milliseconds(50)) }
            }
            if autoplay {
                engine.play()
                // play() laeuft in der Engine nacheinander ab; erst danach stimmt der Zustand fuer die Steuerung.
                for _ in 0..<100 where engine.state != .playing && !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(20))
                }
            }
        }
    }

    /// Untertitelspur in der Sprache des Nutzers: abspielbar, die ganze Spur vor einer erzwungenen, sonst die erste in
    /// der Reihenfolge der Engine (Spuren der Datei, dann Untertiteldateien, dann Bilder vom Server)
    nonisolated static func untertitelNachSprache(_ spuren: [TrackSummary], _ sprache: String) -> UInt64? {
        let alle = spuren.filter { $0.kind == "subtitle" && $0.isPlayable && Sprache.gleich($0.language, sprache) }
        // Erkannte Spuren (Texterkennung) nur, wenn keine andere dieser Sprache spielt: die Bildspur bleibt die Referenz
        let ohneErkannte = alle.filter { !$0.isRecognized }
        let passend = ohneErkannte.isEmpty ? alle : ohneErkannte
        return (passend.first { !$0.detail.contains("erzwungen") } ?? passend.first)?.number
    }

    /// Naechste Datei aus der Warteschlange; false, wenn sie leer ist.
    /// Tonspur in der Sprache des Nutzers: Begleitton und andere volle Spuren vor DTS ueber den eigenen Kern-Decoder
    /// (eingeschraenkt), sonst die erste spielbare der Sprache (Auftrag Engine 54)
    static func tonNachSprache(_ tracks: [TrackSummary], _ sprache: String) -> TrackSummary? {
        let passend = tracks.filter { $0.kind == "audio" && $0.isPlayable && Sprache.gleich($0.language, sprache) }
        return passend.first(where: \.isBegleitton) ?? passend.first { !$0.isLimited } ?? passend.first
    }

    func naechste(engine: PlaybackEngine, autoplay: Bool, audiosprache: String) -> Bool {
        guard !warteschlange.isEmpty else { return false }
        // Schlummer bis zum Titelende: hier ist Schluss, die Warteschlange bleibt fuer spaeter
        if schlummer.art == .titelende { return false }
        if let a = schlummer.ausgeloest, Date().timeIntervalSince(a) < 3 { return false }
        oeffnen(warteschlange.removeFirst(), engine: engine, autoplay: autoplay, audiosprache: audiosprache)
        return true
    }

    func schliessen(engine: PlaybackEngine) {
        schlummer.aus(engine: engine)
        start?.cancel()
        startLaeuft = false
        generation += 1
        engine.close()
        ServerLastWaechter.geteilt.beenden(engine: engine)
        spielt = false
        titelID = nil
        dateiID = nil
        speicherortID = nil
        fassung = nil
        versatzDatei = nil
        versatzAmServer = nil
        versatzSenden = nil
        untertitelStil = UntertitelStilWerte()
        versagteOrte = []
        ortWechsel = nil
        warteschlange = []
        sicherheitsbereich?.stopAccessingSecurityScopedResource()
        sicherheitsbereich = nil
    }

    func ladeLokaleDateien() {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
              let inhalt = try? FileManager.default.contentsOfDirectory(at: docs, includingPropertiesForKeys: nil) else { return }
        let fm = FileManager.default
        lokaleDateien = inhalt.filter { url in
            ["mkv", "webm", "mka", "m2ts", "mts", "ts"].contains(url.pathExtension.lowercased())
                || fm.fileExists(atPath: url.appendingPathComponent("BDMV/index.bdmv").path)
                || fm.fileExists(atPath: url.appendingPathComponent("index.bdmv").path)
        }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}

struct HauptAnsicht: View {
    /// Aendert sich mit Suche, Filter und Kriterien der Mediathek (Zustand wiederherstellen)
    private var mediathekSchluessel: String {
        let l = oberflaeche.titelListe, k = l.kriterien
        return [l.suche, l.filter.rawValue, k.genre ?? "", k.jahrVon.map(String.init) ?? "", k.jahrBis.map(String.init) ?? "",
                k.sortierung ?? ""].joined(separator: "|")
    }

    private func merkeWiedergabe(_ t: String, _ name: String) {
        guard engine.state != .ended, engine.currentTime > 1, !Ruckelprotokoll.aus("wiederherstellung") else { return }
        oberflaeche.wiederherstellung.merkeWiedergabe(.init(titelID: t, dateiID: sitzung.dateiID, name: name, position: engine.currentTime,
                                                             dauer: engine.duration > 0 ? engine.duration : nil))
    }

    private var topShelfMerkliste: [TopShelfSchreiber.Kachel] {
        let m = oberflaeche.merkliste
        return m.sichtbar.map { .init(titelID: $0, name: m.name($0), serie: m.serie($0)) }
    }

    @Environment(PlaybackEngine.self) private var engine
    @Environment(Sitzung.self) private var sitzung
    @Environment(Oberflaeche.self) private var oberflaeche
    @Environment(AppEinstellungen.self) private var einstellungen
    @Environment(SteuerZentrale.self) private var zentrale
    @Environment(ServerVerbindung.self) private var server
    @Environment(\.scenePhase) private var szene

    var body: some View {
        @Bindable var o = oberflaeche
        GeometryReader { geo in
            Group {
                if sitzung.spielt {
                    WiedergabeAnsicht()
                } else {
                    AuswahlAnsicht()
                }
            }
            .onAppear { oberflaeche.groesse = geo.size }
            .onChange(of: geo.size) { _, neu in oberflaeche.groesse = neu }
            #if !os(tvOS)
            // Hilfe > Tastaturkuerzel (Cmd-?); nicht neben dem Blatt der Einstellungen am selben Knoten
            .sheet(isPresented: $o.tastenkuerzel) { TastenkuerzelAnsicht() }
            #endif
        }
        .overlay {
            if let k = zentrale.offeneKopplung { KopplungsHinweis(offen: k) }
        }
        #if DEBUG || TESTBETRIEB
        .overlay(alignment: .topLeading) { FernsteuerungPlakette() }
        #endif
        // Server weg: stille Leiste ueber der Mediathek (Verbindung.swift); in der Wiedergabe puffert die Engine
        .overlay(alignment: .top) {
            VStack(spacing: 0) {
                // Angekuendigter Neustart des Servers: "Server startet in n s neu", auch ueber der Wiedergabe; solange
                // ersetzt er die Leiste "Server nicht erreichbar" (der Grund ist bekannt)
                if oberflaeche.neustart.aktiv, server.gekoppelt {
                    NeustartLeiste(anzeige: oberflaeche.neustart, aufBild: sitzung.spielt)
                } else if oberflaeche.verbindung.getrennt, !sitzung.spielt, server.gekoppelt {
                    VerbindungsLeiste(waechter: oberflaeche.verbindung)
                }
                // Kurze Meldung, etwa nach einer Wiedergabe, deren Datei endgueltig weg ist (Bewegung.swift)
                if let m = oberflaeche.meldung, !sitzung.spielt { MeldungsLeiste(text: m.text, kennung: m.kennung) }
            }
        }
        .animation(.default, value: oberflaeche.verbindung.getrennt)
        .animation(.default, value: oberflaeche.meldung)
        .animation(.default, value: oberflaeche.neustart.aktiv)
        // Koppeln, Entkoppeln, Serverwechsel: Ereignisstrom fuer die Neustart-Ankuendigung passend halten
        .onChange(of: "\(server.eingetragen?.adresse ?? "")|\(server.gekoppelt)") { _, _ in oberflaeche.neustart.stromPruefen() }
        // Einrichtungshinweis: Schritt nach dem Koppeln vor der Mediathek, danach bei jedem Start (solange offen)
        .einrichtungsKarte(aktiv: !oberflaeche.einstellungen && !oberflaeche.profile.karteOffen)
        // Mit mehreren Profilen am Server: Karte "Wer schaut?" beim Start (vor Einrichtung und Wiederherstellen)
        .profilwahlKarte(aktiv: !oberflaeche.einstellungen && !sitzung.spielt)
        // Nach einem Neustart: letzte Ansicht, Karte "Weiterschauen bei …?" (nach Profilwahl und Einrichtungskarte)
        .wiederherstellenKarte(aktiv: !oberflaeche.einstellungen && oberflaeche.einrichtung.karte == nil && !sitzung.spielt
                                   && !oberflaeche.profile.karteOffen)
        // Profile: beim Start und nach jedem Koppeln bzw. Serverwechsel laden; jeder Wechsel laedt die Listen neu
        .task(id: "\(server.eingetragen?.adresse ?? "")|\(server.gekoppelt)") {
            let o = oberflaeche
            o.profile.nachWechsel = { [server] p in await o.profilGewechselt(p, server: server) }
            await o.profile.beimStart(server)
        }
        .task(id: server.eingetragen != nil) {
            guard server.eingetragen != nil else { return }
            try? await Task.sleep(for: .milliseconds(600))
            oberflaeche.einrichtung.zeigeBeimStart()
            let w = oberflaeche.wiederherstellung
            w.abspielen = { [server, sitzung, engine, einstellungen] z in
                do {
                    try await MediathekAbspielen.spiele(titel: z.titelID, datei: z.dateiID, ab: z.position, server: server, sitzung: sitzung,
                                                        engine: engine, einstellungen: einstellungen)
                } catch {
                    print("WIEDERHERSTELLEN \(z.titelID): \(error)")
                }
            }
            await w.beimStart(oberflaeche) { [server, sitzung, engine, oberflaeche] k in
                await oberflaeche.serverUmschalten(k, server: server, sitzung: sitzung, engine: engine) != nil
            }
        }
        .onChange(of: oberflaeche.pfad) { _, neu in oberflaeche.wiederherstellung.merkePfad(neu) }
        // Suche, Filter und Kriterien der Mediathek merken (Suche erst nach 1 s Ruhe; Rollposition merkt das Raster)
        .task(id: mediathekSchluessel) {
            oberflaeche.wiederherstellung.listeGeaendert()
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            oberflaeche.wiederherstellung.merkeMediathek(oberflaeche.titelListe)
        }
        // Laufende Wiedergabe vom Server alle 5 s merken (fuer den Neustart); zu oder zu Ende: vergessen
        .task(id: sitzung.titelID) {
            sitzung.kopf = nil
            guard let t = sitzung.titelID else { return }
            let titel = try? await server.titel(t)
            if sitzung.titelID == t { sitzung.kopf = titel.map(TitelAnsicht.kopf) }
            let name = titel.map(TitelAnsicht.ueberschrift) ?? engine.title ?? t
            while !Task.isCancelled, sitzung.titelID == t {
                merkeWiedergabe(t, name)
                try? await Task.sleep(for: .seconds(5))
            }
        }
        .onChange(of: sitzung.spielt) { _, spielt in if !spielt { oberflaeche.wiederherstellung.merkeWiedergabe(nil) } }
        .onChange(of: szene) { _, neu in
            if neu != .active, let t = sitzung.titelID { merkeWiedergabe(t, oberflaeche.wiederherstellung.stand.wiedergabe?.name ?? t) }
            if neu != .active { oberflaeche.wiederherstellung.merkeMediathek(oberflaeche.titelListe) }
        }
        #if os(macOS)
        // Bildschirmschoner und Ruhezustand nur waehrend der Wiedergabe unterbinden (Pause gibt frei)
        .onChange(of: engine.state == .playing, initial: true) { _, spielt in MacAlltag.ruheSperren(spielt) }
        #endif
        // Diagnose-Anhang fuer Feedback: waehrend der Wiedergabe jede Sekunde eine DIAGNOSE-Zeile in den Ringpuffer
        .task(id: engine.state == .playing) {
            guard engine.state == .playing else { return }
            await DiagnoseProtokoll.geteilt.mitschreiben(engine)
        }
        // Einige Sekunden nach Beginn jeder Wiedergabe: hat das Geraet wirklich umgeschaltet?
        .task(id: engine.state == .playing ? sitzung.titelID ?? engine.title ?? "" : nil) {
            guard engine.state == .playing else { return }
            await oberflaeche.einrichtung.pruefeWiedergabe()
        }
        // tvOS: Top Shelf "Weiterschauen" nach jedem Laden der Reihe neu schreiben
        .onChange(of: oberflaeche.weiterschauen.sichtbar) { _, neu in
            TopShelfSchreiber.aktualisiere(neu, merkliste: topShelfMerkliste, poster: oberflaeche.poster, server: server)
        }
        // ... und nach jeder Aenderung der Merkliste (zweite Reihe)
        .onChange(of: oberflaeche.merkliste.sichtbar) { _, _ in
            TopShelfSchreiber.aktualisiere(oberflaeche.weiterschauen.sichtbar, merkliste: topShelfMerkliste, poster: oberflaeche.poster,
                                           server: server)
        }
        // Naechste Folge: Kandidat beim Start jeder Wiedergabe suchen
        .task(id: sitzung.titelID) {
            let n = oberflaeche.naechsteFolge
            n.abspielen = { [server, sitzung, engine, einstellungen] f in
                do {
                    try await MediathekAbspielen.spiele(titel: f.id, datei: nil, ab: nil, server: server, sitzung: sitzung, engine: engine,
                                                        einstellungen: einstellungen)
                } catch {
                    print("NAECHSTE_FOLGE \(f.id): \(error)")
                }
            }
            await n.ermittle(sitzung.titelID, server: server, freigabe: oberflaeche.freigabe)
        }
        .onChange(of: engine.state) { alt, neu in
            if neu == .ended { oberflaeche.wiederherstellung.merkeWiedergabe(nil) }
            if neu == .ended, !sitzung.naechste(engine: engine, autoplay: true, audiosprache: einstellungen.tonsprache) {
                // Nicht, wenn der Schlummer-Timer laeuft oder gerade angehalten hat: der soll das Ende sein
                let schlummer = sitzung.schlummer.aktiv || sitzung.schlummer.ausgeloest.map { Date().timeIntervalSince($0) < 5 } == true
                oberflaeche.naechsteFolge.beiEnde(an: einstellungen.naechsteFolge && sitzung.titelID != nil && !schlummer)
            }
            if neu == .playing || neu == .loading { oberflaeche.naechsteFolge.verwerfen() }
            // Lesefehler bei einer Fassung vom Server: an einem anderen Speicherort derselben Datei weiter (Umzug)
            if case .failed = neu, sitzung.titelID != nil {
                let position = engine.currentTime
                Task {
                    let gewechselt = await MediathekAbspielen.ortWechseln(position: position, server: server, sitzung: sitzung,
                                                                          engine: engine, einstellungen: einstellungen)
                    // Kein anderer Ort, und es war ein 404 nach "Datei wird verschoben": endgueltig, zurueck zur Mediathek
                    if !gewechselt,
                       !(await BewegungsEnde.pruefe(server: server, sitzung: sitzung, engine: engine, oberflaeche: oberflaeche)) {
                        // Waehrend oder kurz nach einem angekuendigten Neustart des Servers: nach der Rueckkehr von selbst
                        // an derselben Stelle neu oeffnen (Neustart.swift)
                        await NeustartUeberbrueckung.pruefe(server: server, sitzung: sitzung, engine: engine,
                                                            einstellungen: einstellungen, oberflaeche: oberflaeche)
                    }
                }
            }
        }
        #if os(tvOS)
        // Ein Blatt ist auf tvOS ein kleines Fenster in der Mitte; PIN und QR-Code brauchen den ganzen Bildschirm.
        .fullScreenCover(isPresented: $o.einstellungen) {
            EinstellungenAnsicht()
                .background(Color.black.ignoresSafeArea())
                .preferredColorScheme(.dark)
        }
        #else
        .sheet(isPresented: $o.einstellungen) {
            EinstellungenAnsicht()
                #if os(macOS)
                .frame(minWidth: 640, minHeight: 560)
                #endif
        }
        #endif
    }
}

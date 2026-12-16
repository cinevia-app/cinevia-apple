import CineviaEngine
import FilmhortProtokoll
import FilmhortSteuerung
import Foundation
import SwiftUI

/// Zustand der Oberflaeche, den bisher die Ansichten selbst hielten (`@State`). Liegt hier, damit
/// Bedienung und Steuerung (ansicht_lesen, ansicht_navigieren) dieselbe Quelle haben.
@Observable @MainActor
final class Oberflaeche {
    /// Einstellungen ("API & MCP" und App) sind offen.
    var einstellungen = false

    /// Bereich der Mediathek (Entwurf Engine 51): Start, Filme, Serien, Bibliothek, Suche. tvOS: Reiter oben (`TabView`),
    /// iPad/Mac: Seitenleiste, iPhone: Pillen oben. Filme, Serien und Bibliothek sind das Raster mit `titelListe.filter`
    /// filme, serien bzw. alle; der Filter folgt dem Bereich (und die Steuerung `filter` setzt den Bereich).
    enum Bereich: String, CaseIterable, Identifiable {
        case start, filme, serien, bibliothek, suche
        var id: String { rawValue }
        var name: String {
            switch self {
            case .start: String(localized: "Start")
            case .filme: String(localized: "Filme")
            case .serien: String(localized: "Serien")
            case .bibliothek: String(localized: "Bibliothek")
            case .suche: String(localized: "Suche")
            }
        }
        var symbol: String {
            switch self {
            case .start: "house"
            case .filme: "film"
            case .serien: "tv"
            case .bibliothek: "square.grid.3x3"
            case .suche: "magnifyingglass"
            }
        }
        /// Filter des Rasters in diesem Bereich (Start: das Raster ist nicht zu sehen, die Liste bleibt ungefiltert)
        var filter: TitelListe.Filter {
            switch self {
            case .filme: .filme
            case .serien: .serien
            default: .alle
            }
        }
        /// Bereich zum Filter der Steuerung bzw. Seitenleiste
        static func zu(_ f: TitelListe.Filter) -> Bereich {
            switch f {
            case .filme: .filme
            case .serien: .serien
            case .alle: .bibliothek
            }
        }
        /// Bereich zur Einstellung `app.startseite` (weiterschauen gilt als start)
        static func zu(startseite: String) -> Bereich {
            switch startseite {
            case "filme": .filme
            case "serien": .serien
            case "bibliothek": .bibliothek
            case "suche": .suche        // nur per Startargument (UI-Tests), die Einstellung bietet es nicht an
            default: .start
            }
        }
    }
    var bereich: Bereich = .start {
        didSet {
            guard bereich != oldValue else { return }
            if titelListe.filter != bereich.filter { titelListe.filter = bereich.filter }
            titelListe.startSichtbar = bereich == .start
            // Die Suche gehoert zum Bereich Suche; zurueck in einem anderen Bereich zeigt das Raster wieder alles
            if oldValue == .suche, !titelListe.suche.isEmpty { titelListe.suche = "" }
            wiederherstellung.merkeMediathek(titelListe, bereich: bereich)
        }
    }
    /// "Zuletzt hinzugefuegt" (Startseite)
    let neu = NeuListe()
    /// Titel im Kopf der Startseite und sein Abspielen (gesetzt von StartAnsicht; fuer die Steuerung)
    @ObservationIgnored var startKopf: String?
    @ObservationIgnored var startAbspielen: ((String) -> Void)?
    /// Uebersicht der Tastaturkuerzel (macOS, iPad: Hilfe > Tastaturkuerzel, Cmd-?)
    var tastenkuerzel = false
    /// Ablage > Datei oeffnen (Cmd-O): die Auswahl zeigt den Dateidialog
    var dateiOeffnen = false
    var bedienungSichtbar = true
    /// Eingaben in der Wiedergabe (Fernbedienung, Tippen, Maus, Steuerung `einblenden: bedienung`); jede zeigt die
    /// Bedienleiste und startet das Ausblenden neu (WiedergabeAnsicht, AusblendTakt)
    private(set) var eingaben = 0
    /// Wann die Bedienleiste ohne weitere Eingabe ausblendet; nil, solange sie stehen bleibt (Pause, Liste offen)
    var bedienungAusAb: Date?
    @ObservationIgnored private var letzteEingabe = Date.distantPast
    /// Sekunden ohne Eingabe bis zum Ausblenden (Apple: einige Sekunden; tvOS etwas laenger, die Leiste ist weiter weg)
    static let ausblendenNach: Double = {
        #if os(tvOS)
        5
        #else
        4
        #endif
    }()

    /// Eine Eingabe in der Wiedergabe: Leiste zeigen, Ausblenden neu planen. Mausbewegungen kommen oft; hoechstens
    /// zweimal je Sekunde neu planen.
    /// Kurzer Hinweis ueber dem Bild nach einer Taste (Lautstaerke, Spur), 1,5 s
    var tastenHinweis: String?
    @ObservationIgnored private var hinweisAufgabe: Task<Void, Never>?
    func zeigeHinweis(_ text: String, dauer: Double = 1.5) {
        tastenHinweis = text
        hinweisAufgabe?.cancel()
        hinweisAufgabe = Task { [weak self] in
            try? await Task.sleep(for: .seconds(dauer))
            guard !Task.isCancelled else { return }
            self?.tastenHinweis = nil
        }
    }

    func eingabe(haeufig: Bool = false) {
        let jetzt = Date()
        if haeufig, bedienungSichtbar, jetzt.timeIntervalSince(letzteEingabe) < 0.5 { return }
        letzteEingabe = jetzt
        bedienungSichtbar = true
        eingaben &+= 1
    }
    var spurenSichtbar = false
    /// Kapitelliste in der Wiedergabe (tvOS: Wischen nach unten; Steuerung: einblenden kapitel)
    var kapitelSichtbar = false
    /// Text im Adressfeld der Auswahl.
    var adresse = ""
    /// Zuletzt aktiviertes Element (Bedienung oder Steuerung).
    var fokus: String?
    /// Fenster- bzw. Bildschirmgroesse in Punkten.
    var groesse: CGSize = .zero

    /// Bildschirme unter der Auswahl (NavigationStack).
    enum Ziel: Hashable {
        case server
        case mediathek
        case serie(String)
        case titel(String)
    }

    var pfad: [Ziel] = [] {
        didSet {
            guard pfad != oldValue else { return }
            pfadProtokoll.append(PfadSchrieb(zeit: Date(), von: pfadSchreiber, stelle: Self.aufrufer(), alt: oldValue.map(\.name), neu: pfad.map(\.name)))
            if pfadProtokoll.count > 40 { pfadProtokoll.removeFirst(pfadProtokoll.count - 40) }
        }
    }

    /// Wer den Pfad zuletzt geaendert hat (diagnose_lesen `steuerung.pfad_protokoll`): "app" (Bedienung, Steuerung,
    /// Wiederherstellung) oder "stapel" (der NavigationStack schreibt seinen Stand ueber die Bindung zurueck: Zurueck
    /// mit Menu-Taste oder Wischen, aber auch das Ende eines Uebergangs). Die letzten 40.
    struct PfadSchrieb: Sendable {
        let zeit: Date
        let von: String
        /// Die naechsten Aufrufer in der App (Funktionsnamen aus dem Aufrufstapel), damit die Stelle feststeht
        let stelle: [String]
        let alt: [String]
        let neu: [String]
    }
    @ObservationIgnored private(set) var pfadProtokoll: [PfadSchrieb] = []
    @ObservationIgnored private var pfadSchreiber = "app"

    /// Bindung fuer den NavigationStack: wie `$oberflaeche.pfad`, nur steht im Protokoll, dass der Stapel schrieb.
    var pfadDesStapels: Binding<[Ziel]> {
        Binding { self.pfad } set: { neu in self.setzeVomStapel(neu) }
    }

    /// Bis zu drei Aufrufer oberhalb des Setzens, gekuerzt auf den Namen (der Pfad aendert sich selten: das kostet nichts)
    private static func aufrufer() -> [String] {
        Thread.callStackSymbols.dropFirst(2).compactMap { z -> String? in
            let t = z.split(separator: " ", omittingEmptySubsequences: true)
            guard t.count > 3 else { return nil }
            let name = t[3...].joined(separator: " ").components(separatedBy: " + ").first ?? ""
            // Zugriffe auf `pfad` selbst (Setter, modify) weglassen: gesucht ist, wer sie ruft
            if name.contains("11OberflaecheC4pfad") || name.contains("11OberflaecheC5_pfad") { return nil }
            if name.contains("ObservationRegistrar") || name.contains("withMutation") { return nil }
            return String(name.prefix(110))
        }.prefix(3).map { $0 }
    }

    func setzeVomStapel(_ neu: [Ziel]) {
        pfadSchreiber = "stapel"
        pfad = neu
        pfadSchreiber = "app"
    }

    /// Detailseite eines Titels ueber der Mediathek (Steuerung titel_oeffnen, Auftragsliste)
    func zeigeTitel(_ id: String) {
        guard pfad.last != .titel(id) else { return }
        if pfad.first != .mediathek { pfad = [.mediathek] }
        // Andere Titel weg, eine Serie nur behalten, wenn der Titel eine ihrer Folgen ist
        pfad.removeAll { z in
            switch z {
            case .titel: return true
            case .serie(let k): return titelListe.serie(k)?.folgen.contains { $0.id == id } != true
            default: return false
            }
        }
        pfad.append(.titel(id))
    }
    /// Hervorgehobenes Element (ansicht_navigieren auswahl), ohne es zu aktivieren.
    var auswahl: String?
    /// Steuerung `ansicht_navigieren rollen`: Raster der Mediathek gleichmaessig rollen (Messung grosser Kataloge)
    var rollauftrag: KatalogLast.Rollauftrag?
    /// Fokus, den die Steuerung setzen will; die Ansichten uebernehmen ihn in ihren @FocusState.
    var fokusZiel: String?
    /// tvOS: Den Anfangsfokus (erste Kachel bzw. Abspielen) setzt die App nur einmal nach dem Start. Beim Blaettern in der
    /// Reiterleiste blieb der Fokus sonst nicht in der Leiste, sondern sprang beim ersten Besuch jedes Reiters in den Inhalt.
    @ObservationIgnored var anfangsFokusVergeben = false
    /// Sprung "Zuordnung prüfen" auf Wunsch der Steuerung: Titel und laufende Nummer (jede Anforderung ein neuer Wert)
    var zuordnungSprung: ZuordnungSprung?
    struct ZuordnungSprung: Equatable { let titel: String; let nummer: Int }
    /// Titelliste der Mediathek (Suche, Seiten).
    let titelListe = TitelListe()
    /// Altersfreigabe: blendet Titel ueber der Grenze in allen Listen aus (Altersfreigabe.swift)
    let freigabe = Altersfreigabe()
    /// Einrichtungshinweise (Inhalt anpassen, HDR-Ausgabe), Einrichtung.swift
    let einrichtung = Einrichtung()
    /// Merkliste des Geraete-Kontos am Server (Merkliste.swift)
    let merkliste = Merkliste()
    /// Am Ende einer Folge: Karte "Naechste Folge in 10 s"
    let naechsteFolge = NaechsteFolge()
    /// Zustand ueber einen Neustart der App (Pfad, unterbrochene Wiedergabe)
    let wiederherstellung = Wiederherstellung()
    /// Profile am Server, Karte "Wer schaut?" (Profile.swift)
    let profile = Profile()
    /// Auftraege des Servers: Karte "DVD umwandeln" und Auftragsliste (Umwandeln.swift)
    let auftraege = AuftragsLager()
    /// Uebersicht, Einstellungen des Umwandlers und "alle DVDs einreihen" (Einstellungen > Auftraege)
    let umwandler = UmwandlerLager()
    /// Erkannte Untertitel je Datei fuer die Detailseite (Texterkennung.swift)
    let erkannte = ErkannteLager()
    /// Einstellungen > Auftraege offen
    var auftraegeOffen = false
    /// Einstellungen > Nicht abspielbar (`GET /titel?verfuegbar=false`, Verfuegbarkeit.swift); `offen` zeigt die Seite
    let nichtAbspielbar = NichtAbspielbarLager()
    /// Einstellungen > Server-Stand: Version, Last, Sicherung, Quellen (ServerSeite.swift); `offen` zeigt die Seite
    let serverSeite = ServerSeiteLager()
    /// Server weg und wieder da: Zustand, Proben, Leiste (Verbindung.swift)
    let verbindung = VerbindungsWaechter()
    /// Datei in Bewegung (503 datei_in_bewegung): Stand fuer den Hinweis in der Wiedergabe und die Steuerung (Bewegung.swift)
    let bewegung = BewegungsAnzeige()
    /// Neustart-Ankuendigung des Servers: Hinweis "Server startet in n s neu", Ueberbrueckung (Neustart.swift)
    let neustart = NeustartAnzeige()
    /// Kurze Meldung ueber der Mediathek (`MeldungsLeiste`), verschwindet nach einigen Sekunden von selbst
    struct LeistenMeldung: Equatable {
        var text: String
        var kennung: String
    }
    private(set) var meldung: LeistenMeldung?
    @ObservationIgnored private var meldungAufgabe: Task<Void, Never>?
    func zeigeMeldung(_ text: String, kennung: String, sekunden: Double = 12) {
        meldung = LeistenMeldung(text: text, kennung: kennung)
        meldungAufgabe?.cancel()
        meldungAufgabe = Task { [weak self] in
            try? await Task.sleep(for: .seconds(sekunden))
            guard !Task.isCancelled else { return }
            self?.meldung = nil
        }
    }
    /// Serverwahl (ServerWahl.swift): Ampeln der gekoppelten Server, Entfernen; `offen` zeigt die Seite in den Einstellungen
    let serverWahl = ServerWahlLager()
    /// Deep Link auf einen anderen gekoppelten Server, waehrend eine Wiedergabe laeuft: erst fragen (Serverwahl Stufe B)
    var linkRueckfrage: LinkRueckfrage?
    /// Fortschritt-Melder der App (liegengebliebene Staende je Server, Vorschau beim Entfernen)
    @ObservationIgnored weak var fortschritt: FortschrittMelder?

    init() {
        titelListe.freigabe = freigabe
        weiterschauen.freigabe = freigabe
        merkliste.freigabe = freigabe
        neu.freigabe = freigabe
        titelListe.formatVon = { [unowned self] t in self.format(t) }
        titelListe.passtFormat = { [unowned self] t, f in self.hatFormat(t, f) }
    }
    /// Reihe "Weiterschauen" (GET /fortschritt).
    let weiterschauen = WeiterschauenListe()
    /// Folgentitel und -beschreibungen (GET /titel/{id}, nur fuer geoeffnete Serien).
    let folgenTexte = FolgenTexte()
    /// Poster der Titel (GET /titel/{id}/bilder/poster).
    let poster = PosterLager()
    /// Hintergrundbilder (GET /titel/{id}/bilder/hintergrund): Detailseite und Ende der Wiedergabe
    let hintergrund = PosterLager(art: .hintergrund)
    /// Hintergrund in Kartengroesse (Reihe Weiterschauen)
    let karten = PosterLager(art: .karte)
    /// Schriftzuege (Bildart `logo`): Start und Detailseite, nur wenn `Titel.bilder.logo` sie nennt
    let logos = PosterLager(art: .logo)
    /// Bilder der Kandidaten in der Zuordnung (`kandidaten[].bild`, ueber den Server), gecacht wie Poster
    let kandidatBilder = PosterLager(art: .kandidat)
    /// Pruefliste des Servers (Zuordnung in der Detailseite).
    let pruefliste = PrueflisteLager()
    /// Aenderungen der Zuordnung gesammelt nachziehen (Zuordnung.swift)
    @ObservationIgnored let zuordnungsNachzug = ZuordnungsNachzug()
    /// tvOS: Erststart-Fuehrung (Server finden bzw. gleich die Mediathek) ist gelaufen.
    var erststartGefuehrt = false
    /// Geoeffnete Titel, je ID (die Ansicht und die Steuerung lesen denselben Stand).
    private(set) var titelStaende: [String: TitelStand] = [:]

    /// Nach dem Zusammenlegen: Staende der beteiligten Titel neu aufbauen; stand die Detailseite eines weggefallenen
    /// Titels oben, zeigt sie danach den, der bleibt
    func titelZusammengelegt(bleibt: String, entfernt: [String]) {
        for id in entfernt { titelStaende[id] = nil }
        if case .titel(let id)? = pfad.last, entfernt.contains(id) { pfad[pfad.count - 1] = .titel(bleibt) }
    }

    /// Nach dem Laden der Profile und nach jedem Wechsel: Grenze des Profils merken; ist es ein anderes Profil als das,
    /// fuer das die Listen geladen sind, alles leeren und neu laden (Titel, Weiterschauen, Merkliste; die Top Shelf
    /// schreibt sich danach selbst neu). Nach einem Wechsel geht eine offene Detailseite zurueck in die Mediathek.
    /// Beim Start (noch kein Wechsel; das gemerkte Profil passt nur nicht zu dem, das der Server fuer dieses Geraet
    /// fuehrt) bleibt sie stehen und holt sich ihren Titel frisch: sie wurde in diesem Start geoeffnet
    /// (Wiederherstellung, Link, Steuerung), und der Abgleich kommt nachrangig, also danach. Vorher warf er sie
    /// hinaus (docs/offen.md 1s; das war der Fund "Pfad bleibt auf der Mediathek" aus 1q (7)).
    func profilGewechselt(_ p: Profil?, server: ServerVerbindung) async {
        freigabe.profilGewechselt(grenze: p?.fsk, name: p?.name, ohneFSK: p?.ohneFskZeigen == true)
        TopShelfSchreiber.profilName = profile.mehrere ? p?.name : nil
        guard titelListe.profil != p?.id else { return }
        // Ohne gemerktes Profil (erster Start mit Profilen): Die Listen kommen vom Server schon fuer das aktive Profil
        // dieses Geraets, nur der Zwischenspeicher bekommt ab jetzt den Schluessel mit Profil. Neu laden nur, wenn ein
        // anderes Profil gemerkt war (Zwischenspeicher und Listen gehoerten dann ihm) oder gewechselt wurde.
        let erstesMal = titelListe.profil == nil
        titelListe.profil = p?.id
        if erstesMal, profile.wechsel == 0 { return }
        titelListe.leeren()
        neu.leeren()
        weiterschauen.leeren()
        merkliste.leeren()
        let gewechselt = profile.wechsel > 0
        // Offene Detailseiten (nur beim Start): ihr Stand bleibt, damit die Seite nicht leer wird, und laedt unten neu
        let offen: [String] = gewechselt ? [] : pfad.compactMap { if case .titel(let id) = $0 { id } else { nil } }
        titelStaende = titelStaende.filter { offen.contains($0.key) }
        if gewechselt, pfad.contains(where: { if case .titel = $0 { true } else { false } }) || pfad.count > 1 {
            pfad = server.gekoppelt ? [.mediathek] : pfad
        }
        if gewechselt { wiederherstellung.merkeWiedergabe(nil) }
        guard server.gekoppelt else { return }
        await titelListe.ladeWennNoetig(server)
        await weiterschauen.lade(server, liste: titelListe)
        await merkliste.lade(server, liste: titelListe)
        for id in offen {
            guard let st = titelStaende[id] else { continue }
            st.veraltet()
            await st.ladeWennNoetig(server)
        }
    }

    /// Schon geoeffnete Titel (ohne einen neuen Stand anzulegen)
    var titelStaendeOffen: [String: TitelStand] { titelStaende }

    /// Formatklasse eines Titels der Liste, soweit bekannt: aus dem geladenen Titel (Technik der Fassungen), sonst DVD aus
    /// `umwandlung` der Liste; nie geraten
    func format(_ t: TitelKurz) -> TechnikAbzeichen.Format? {
        if let titel = titelStaende[t.id]?.titel { return TechnikAbzeichen.format(titel) }
        return TechnikAbzeichen.format(t)
    }

    /// Formate fuer die Chips der Bibliothek: DVD, wenn die Liste DVD-Titel nennt; 4K UHD und Blu-ray nur, wenn die App
    /// die Technik aller Filme der Liste kennt (die Liste des Servers nennt sie nicht)
    func bekannteFormate() -> Set<TechnikAbzeichen.Format> {
        var r = Set<TechnikAbzeichen.Format>(), alleBekannt = true, serverNennt = false
        for e in titelListe.gruppiert {
            guard case .titel(let t) = e else { continue }
            // Server mit Formatfeld (Auftrag 68): alle Formate der Fassungen zaehlen
            if let fs = TechnikAbzeichen.formate(t) { r.formUnion(fs); serverNennt = true; continue }
            if let f = format(t) { r.insert(f) } else { alleBekannt = false }
        }
        // Nennt der Server das Feld, fehlt es nur bei Titeln ohne Video: die sind kein Grund, Chips wegzulassen
        return alleBekannt || serverNennt ? r : r.intersection([.dvd])
    }

    /// Passt der Titel zum Format-Chip? Mit Formatfeld: hat eine Fassung in diesem Format; sonst die bekannte beste
    func hatFormat(_ t: TitelKurz, _ f: TechnikAbzeichen.Format) -> Bool {
        if let fs = TechnikAbzeichen.formate(t) { return fs.contains(f) }
        if let titel = titelStaende[t.id]?.titel { return titel.fassungen.contains { TechnikAbzeichen.format($0) == f } }
        return format(t) == f
    }

    func titelStand(_ id: String) -> TitelStand {
        if let s = titelStaende[id] { return s }
        let s = TitelStand(id: id, kurz: titelListe.eintraege.first { $0.id == id })
        titelStaende[id] = s
        return s
    }

    /// Erststart (nach den Startargumenten): ohne gekoppelten Server gleich "Server finden" (Bonjour, Adresse, Code),
    /// sonst gleich die Mediathek. Die Auswahl (Adresse, Dateien) bleibt mit Zurueck bzw. der Seitenleiste erreichbar.
    func erststart(server: ServerVerbindung, sitzung: Sitzung, startseite: String = "weiterschauen") {
        guard !erststartGefuehrt else { return }
        erststartGefuehrt = true
        guard pfad.isEmpty, !sitzung.spielt, !einstellungen else {
            // Kein Kern beim Start (direkt in die Wiedergabe: Link, Top Shelf, -titel): die nachrangigen Abfragen warten
            // nicht 6 s auf ihn, nur noch auf den Wiedergabestart (Startfolge, Engine 21)
            Startfolge.kernIstFertig()
            return
        }
        if server.gekoppelt {
            // Zwischenspeicher des zuletzt gewaehlten Profils (stimmt es nicht mehr, laedt profilGewechselt neu)
            if titelListe.profil == nil { titelListe.profil = profile.zuletzt(server) }
            pfad = [.mediathek]
            bereich = Bereich.zu(startseite: startseite)
            titelListe.filter = bereich.filter
            // Nicht erst, wenn die Ansicht erscheint (ohne Fenster, Steuerung): Liste und Weiterschauen gleich laden
            // Zuerst der Kern (Katalog und Weiterschauen), danach der Rest gestaffelt (Startfolge.swift)
            Task {
                await titelListe.ladeWennNoetig(server)
                await weiterschauen.ladeWennAlt(server, liste: titelListe)
                Startfolge.kernIstFertig()
            }
        } else {
            Startfolge.kernIstFertig()
            pfad = [.server]
            server.starteSuche()
        }
    }

    /// Der Server ist wieder da (VerbindungsWaechter): was aus dem Zwischenspeicher stand, frisch holen. Katalog ohne Suche
    /// und Filter, Weiterschauen, Merkliste und die oben offene Detailseite; je eine Abfrage, gestaffelt wie beim Start.
    func serverWiederDa(_ server: ServerVerbindung) async {
        guard server.gekoppelt else { return }
        titelListe.katalogVeraltet()
        if titelListe.suche.isEmpty, !titelListe.kriterien.aktiv { await titelListe.lade(server, neu: true) }
        await weiterschauen.lade(server, liste: titelListe)
        try? await Task.sleep(for: Startfolge.abstand)
        await merkliste.lade(server, liste: titelListe)
        if case .titel(let id)? = pfad.last, let s = titelStaende[id], s.ausZwischenspeicher || s.titel == nil {
            try? await Task.sleep(for: Startfolge.abstand)
            await s.neuLaden(server)
        }
        // Andere Detailseiten aus dem Zwischenspeicher holen sich beim naechsten Oeffnen frisch
        for (_, s) in titelStaende where s.ausZwischenspeicher { s.veraltet() }
    }

    /// Auf einen anderen gekoppelten Server umgeschaltet (Serverwahl, Stufe A): Mediathek leeren, zur Startseite, frisch
    /// laden wie nach einer Rueckkehr. Die Einstellungen schliessen; die Liste der Auftraege usw. gehoert zum alten Server.
    func serverGewechselt(_ server: ServerVerbindung) async {
        mediathekLeeren()
        pfad = [.mediathek]
        einstellungen = false
        auftraegeOffen = false
        nichtAbspielbar.offen = false
        serverSeite.offen = false
        serverWahl.offen = false
        verbindung.serverGewechselt()
        await serverWiederDa(server)
        // Was nach einem Wechsel noch fuer diesen Server liegt (Ausfall vorher): nachmelden
        await fortschritt?.nachmelden(server)
    }

    /// "Wechseln" auf dem Bildschirm Server bzw. `server_umschalten`: eine laufende Wiedergabe endet (ihr Stand geht noch an
    /// den alten Server), dann umschalten und laden
    @discardableResult
    func serverUmschalten(_ kennung: String, server: ServerVerbindung, sitzung: Sitzung, engine: PlaybackEngine) async -> ServerVerbindung.Eingetragen? {
        if sitzung.spielt { sitzung.schliessen(engine: engine) }
        do {
            let e = try server.umschalten(adresse: kennung)
            serverWahl.meldung = nil
            await serverGewechselt(server)
            return e
        } catch {
            serverWahl.meldung = Fehlertext.anzeige(error)
            return nil
        }
    }

    /// Entfernen nach Bestaetigung auf dem Bildschirm: der aktive Server weicht dem naechsten (Mediathek laedt neu) oder
    /// die App steht ohne Server da (Server suchen)
    func serverEntfernen(_ kennung: String, server: ServerVerbindung, sitzung: Sitzung, engine: PlaybackEngine) async {
        let aktiv = server.gekoppelter(kennung)?.schluessel == server.schluessel
        if aktiv, sitzung.spielt { sitzung.schliessen(engine: engine) }
        do {
            let name = server.gekoppelter(kennung)?.name ?? kennung
            let neu = try server.entfernen(kennung)
            serverWahl.meldung = String(localized: "\(name) entfernt.")
            guard aktiv else { return }
            if neu != nil {
                await serverGewechselt(server)
            } else {
                mediathekLeeren()
                verbindung.serverGewechselt()
                einstellungen = false
                serverWahl.offen = false
                pfad = [.server]
                server.starteSuche()
            }
        } catch {
            serverWahl.meldung = Fehlertext.anzeige(error)
        }
    }

    /// "Weiteren Server koppeln …": zur Suche; der jetzige bleibt gekoppelt (er wird beim Verbinden geparkt)
    func serverHinzufuegen(_ server: ServerVerbindung) {
        einstellungen = false
        serverWahl.offen = false
        pfad = [.server]
        server.starteSuche()
    }

    /// Server vergessen oder neu gekoppelt: Mediathek leeren.
    func mediathekLeeren() {
        pfad.removeAll { $0 != .server }
        titelListe.leeren()
        weiterschauen.leeren()
        merkliste.leeren()
        poster.leeren()
        hintergrund.leeren()
        logos.leeren()
        karten.leeren()
        kandidatBilder.leeren()
        pruefliste.leeren()
        folgenTexte.leeren()
        nichtAbspielbar.leeren()
        serverSeite.leeren()
        Verfuegbarkeit.vergiss()
        titelStaende = [:]
    }
}

/// Einstellungen der App (ohne die der Steuerung, die haelt `SteuerZentrale`).
@Observable @MainActor
final class AppEinstellungen {
    private let defaults: UserDefaults

    /// Nach dem Oeffnen sofort abspielen.
    var autoplay: Bool { didSet { defaults.set(autoplay, forKey: "app.autoplay") } }
    /// Am Ende einer Folge nach 10 s die naechste derselben Staffel starten (Karte mit Abbrechen).
    var naechsteFolge: Bool { didSet { defaults.set(naechsteFolge, forKey: "app.naechste_folge") } }
    /// Feedback & Support: Diagnose als zweite Nachricht ans Ticket (DiagnoseAnhang.swift)
    var feedbackDiagnose: Bool { didSet { defaults.set(feedbackDiagnose, forKey: "app.feedback_diagnose") } }
    /// Sekunden fuer die kleinen Spulknoepfe und die Pfeiltasten.
    var spulschritt: Int { didSet { defaults.set(spulschritt, forKey: "app.spulschritt") } }
    /// Bevorzugte Tonsprache (ISO 639-2/B wie die Spuren des Servers, etwa "ger"); leer = Systemsprache (`tonsprache`).
    var audiosprache: String { didSet { defaults.set(audiosprache, forKey: "app.audiosprache") } }
    /// Bevorzugte Untertitelsprache (ISO 639-2/B); leer = keine Untertitel (erzwungene zeigt die Engine trotzdem);
    /// "system" = in der Systemsprache, wenn der Ton eine andere Sprache hat.
    var untertitelsprache: String { didSet { defaults.set(untertitelsprache, forKey: "app.untertitelsprache") } }
    /// Was die Mediathek beim Start zeigt: weiterschauen (alles, oben die Reihe Weiterschauen), filme, serien.
    var startseite: String { didSet { defaults.set(startseite, forKey: "app.startseite") } }
    /// Diagnose: Zahlen der Engine in der Wiedergabe einblenden und ins Log schreiben (wie das Startargument -diagnose).
    var diagnose: Bool { didSet { defaults.set(diagnose, forKey: "app.diagnose"); hud = diagnose } }
    /// Vergleichsweg Spike AC-3: AC-3/E-AC-3 in der Engine dekodieren und LPCM an den Renderer (gilt ab dem naechsten
    /// Oeffnen). Nur zum Gegenhoeren am Geraet; sichtbar mit Diagnose, auch per Startargument `-ton-pcm`.
    var tonSelbstDekodieren: Bool {
        didSet { defaults.set(tonSelbstDekodieren, forKey: "app.ton_pcm"); AC3PCM.aktiv = tonSelbstDekodieren }
    }
    /// Bildrate anpassen (Standard an): Anzeige auf ein Vielfaches der Inhaltsrate (BildrateAnpassen.swift)
    var bildrateAnpassen: Bool {
        didSet {
            defaults.set(bildrateAnpassen, forKey: BildrateAnpassen.schluessel)
            BildrateAnpassen.geteilt.einstellungGeaendert()
        }
    }
    /// Mac: im Vollbild den Anzeigemodus auf ein Vielfaches schalten (Standard an, BildrateAnpassen.swift)
    var anzeigeUmschalten: Bool {
        didSet {
            defaults.set(anzeigeUmschalten, forKey: BildrateAnpassen.schluesselUmschalten)
            BildrateAnpassen.geteilt.einstellungGeaendert()
        }
    }
    /// Diagnose-Einblendung (HUD) in der Wiedergabe. Folgt dem Schalter Diagnose; Steuerung (diagnose_anzeige_setzen),
    /// tvOS-Geste (langes Druecken Play/Pause) und `-hud` schalten sie nur fuer diesen Start, ohne die Einstellung.
    var hud = false
    /// Messwerte der Wiedergabe einblenden (Auftrag Engine 52; Einstellungen > Diagnose, Startargument -messwerte)
    var messwerte: Bool { didSet { defaults.set(messwerte, forKey: "app.messwerte") } }

    static let systemUntertitel = "system"
    static let startseiten = ["weiterschauen", "start", "filme", "serien", "bibliothek"]

    /// Tonsprache fuer die Wahl der Spur und das Aushandeln: die eingestellte, sonst die erste Systemsprache, als
    /// ISO 639-2/B ("ger", "eng"). Leer nur, wenn das System keine brauchbare Sprache nennt.
    var tonsprache: String { audiosprache.isEmpty ? Self.systemsprache() : audiosprache }

    /// Erste bevorzugte Sprache des Systems als ISO 639-2/B ("de-AT" -> "ger", "en-US" -> "eng").
    static func systemsprache(_ bevorzugt: [String] = Locale.preferredLanguages) -> String {
        bevorzugt.lazy.compactMap(Sprachcode.normalisiere).first { !Sprachcode.sonder.contains($0) } ?? ""
    }
    /// Bewegungsglaettung: automatisch (Standard, die App waehlt), aus, niedrigeLatenz, hoheQualitaet (Expertenwahl unter
    /// Diagnose). Bis Engine-Sitzung 19 war es ein Schalter mit Standard aus; der Stand von damals gilt nicht weiter
    /// (Version 2 des Schluessels), damit jedes Geraet mit der Automatik beginnt.
    var glaettung: String { didSet { defaults.set(glaettung, forKey: "app.glaettung") } }
    /// Aussehen der Untertitel (app.untertitel_*); nicht gesetzte Felder folgen der Apple-Einstellung fuer Untertitel
    var untertitelStil: UntertitelStilWerte { didSet { untertitelStil.speichere(defaults) } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // bool(forKey:) versteht auch "NO" aus dem Startargument -app.autoplay NO (as? Bool nicht)
        autoplay = defaults.object(forKey: "app.autoplay") == nil ? true : defaults.bool(forKey: "app.autoplay")
        spulschritt = defaults.object(forKey: "app.spulschritt") as? Int ?? 10
        // bool(forKey:): auch "NO"/"0" als Startargument (-app.naechste_folge NO)
        naechsteFolge = defaults.object(forKey: "app.naechste_folge") == nil ? true : defaults.bool(forKey: "app.naechste_folge")
        feedbackDiagnose = defaults.object(forKey: "app.feedback_diagnose") == nil ? true : defaults.bool(forKey: "app.feedback_diagnose")
        // Fruehere Staende hatten ISO 639-2/T ("deu"): beim Laden auf 639-2/B ("ger")
        audiosprache = (defaults.string(forKey: "app.audiosprache")).flatMap(Sprachcode.normalisiere) ?? ""
        let u = defaults.string(forKey: "app.untertitelsprache") ?? ""
        untertitelsprache = u == Self.systemUntertitel ? u : Sprachcode.normalisiere(u) ?? ""
        startseite = defaults.string(forKey: "app.startseite").flatMap { (Self.startseiten + ["suche"]).contains($0) ? $0 : nil } ?? "weiterschauen"  // suche nur per Startargument (UI-Tests)
        diagnose = defaults.bool(forKey: "app.diagnose")
        messwerte = defaults.bool(forKey: "app.messwerte") || ProcessInfo.processInfo.arguments.contains("-messwerte")
        let pcm = defaults.bool(forKey: "app.ton_pcm") || ProcessInfo.processInfo.arguments.contains("-ton-pcm")
        tonSelbstDekodieren = pcm
        AC3PCM.aktiv = pcm
        if defaults.integer(forKey: "app.glaettung.version") < 2 {
            defaults.removeObject(forKey: "app.glaettung")
            defaults.set(2, forKey: "app.glaettung.version")
        }
        glaettung = defaults.string(forKey: "app.glaettung").flatMap { GlaettungsWunsch(rawValue: $0)?.rawValue } ?? "automatisch"
        bildrateAnpassen = defaults.object(forKey: BildrateAnpassen.schluessel) == nil ? true : defaults.bool(forKey: BildrateAnpassen.schluessel)
        anzeigeUmschalten = BildrateAnpassen.umschaltenErlaubt
        untertitelStil = UntertitelStilWerte.aus(defaults)
        hud = diagnose || ProcessInfo.processInfo.arguments.contains("-hud")
    }
}

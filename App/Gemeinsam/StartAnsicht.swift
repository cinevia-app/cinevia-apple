import CineviaEngine
import FilmhortProtokoll
import FilmhortSteuerung
import SwiftUI

// Startseite der Mediathek (Entwurf docs/entwurf-oberflaeche/Main.dc.html, Auftrag Engine 51 Punkt 3): oben der neueste
// Titel mit Hintergrund, Augenbraue, Logo oder Titel, Meta-Zeile, Abzeichen, Kurztext, Abspielen und Details; darunter
// die Reihen Weiterschauen (Querformat mit Fortschritt), Zuletzt hinzugefuegt (Plakate), Merkliste, Filme, Serien.
// Kennungen: `start_abspielen`, `start_details`, `weiterschauen:<titel>`, `neu:<titel>` bzw. `neu:serie:<schluessel>`,
// `merkliste:<titel>`, `titel:<id>`, `serie:<schluessel>`, `start_alle_filme`, `start_alle_serien`.

// MARK: - Stand

/// "Zuletzt hinzugefuegt": `GET /titel?sortierung=-hinzugefuegt&limit=40`, Folgen zur Serie zusammengefasst. Eigene
/// kleine Abfrage neben dem Katalog (der kennt kein Datum des Hinzufuegens).
@Observable @MainActor
final class NeuListe {
    enum Eintrag: Identifiable, Equatable {
        case titel(TitelKurz)
        /// Folgen einer Serie: Schluessel, Name, neueste Folge (fuer das Plakat)
        case serie(schluessel: String, name: String, folge: TitelKurz)

        var id: String {
            switch self {
            case .titel(let t): "neu:\(t.id)"
            case .serie(let k, _, _): "neu:serie:\(k)"
            }
        }
        var name: String {
            switch self {
            case .titel(let t): t.titel
            case .serie(_, let n, _): n
            }
        }
        /// Titel, dessen Kopf (Hintergrund, Logo, Technik) die Startseite zeigt
        var titelID: String {
            switch self {
            case .titel(let t): t.id
            case .serie(_, _, let f): f.id
            }
        }
        var kurz: TitelKurz {
            switch self {
            case .titel(let t): t
            case .serie(_, _, let f): f
            }
        }
    }

    private(set) var eintraege: [Eintrag] = []
    private(set) var geladen = false
    private(set) var meldung: String?
    /// Server ohne Sortierung nach Datum (aeltere): die Reihe bleibt weg
    private(set) var nichtUnterstuetzt = false
    @ObservationIgnored private var geladenAm: Date?
    @ObservationIgnored private var laeuft: Task<Void, Never>?
    @ObservationIgnored var freigabe: Altersfreigabe?

    /// Eintraege ohne die, die die Altersfreigabe ausblendet
    var sichtbar: [Eintrag] { freigabe.map { f in eintraege.filter { f.sichtbar($0.titelID) } } ?? eintraege }

    static let grenze = 40

    func leeren() {
        laeuft?.cancel()
        laeuft = nil
        eintraege = []
        geladen = false
        meldung = nil
        nichtUnterstuetzt = false
        geladenAm = nil
    }

    /// Laden, wenn noch nie oder vor mehr als `frischS` geladen
    func ladeWennAlt(_ server: ServerVerbindung, frischS: TimeInterval = 120) async {
        if let a = geladenAm, Date().timeIntervalSince(a) < frischS { return }
        await lade(server)
    }

    func lade(_ server: ServerVerbindung) async {
        if let l = laeuft { await l.value; return }
        let t = Task { @MainActor in
            do {
                let s = try await server.titelSeite(suche: "", nach: nil, grenze: Self.grenze,
                                                    kriterien: TitelListe.Kriterien(sortierung: "-hinzugefuegt"))
                self.eintraege = Self.zusammenfassen(s.eintraege)
                self.meldung = nil
                self.geladenAm = Date()
            } catch let f as SteuerFehler where f.status == 400 {
                // Aeltere Server ohne Sortierung: nichts zeigen statt einer Reihe in falscher Reihenfolge
                self.nichtUnterstuetzt = true
                self.geladenAm = Date()
            } catch {
                self.meldung = Fehlertext.anzeige(error)
            }
            self.geladen = true
        }
        laeuft = t
        await t.value
        laeuft = nil
    }

    /// Folgen einer Serie zu einem Eintrag (an der Stelle der neuesten); Extras weg
    nonisolated static func zusammenfassen(_ liste: [TitelKurz]) -> [Eintrag] {
        var r: [Eintrag] = [], serien = Set<String>()
        for t in liste where t.art != .extra {
            if let s = t.serie {
                let k = Serie.schluessel(s)
                guard serien.insert(k).inserted else { continue }
                r.append(.serie(schluessel: k, name: s.titel, folge: t))
            } else {
                r.append(.titel(t))
            }
        }
        return r
    }
}

// MARK: - Ansicht

struct StartAnsicht: View {
    @Environment(ServerVerbindung.self) private var server
    @Environment(Oberflaeche.self) private var oberflaeche
    @Environment(PlaybackEngine.self) private var engine
    @Environment(Sitzung.self) private var sitzung
    @Environment(AppEinstellungen.self) private var einstellungen
    @FocusState private var fokus: String?

    /// Titel im Kopf: der neueste mit Hintergrundbild unter den ersten vier, sonst der neueste. Ohne Liste "Zuletzt
    /// hinzugefuegt" (aelterer Server): der erste Eintrag von Weiterschauen, sonst der erste Film des Katalogs.
    private var kopfID: String? {
        let kandidaten = Self.kopfKandidaten(oberflaeche)
        let mitBild = kandidaten.first { oberflaeche.titelStand($0).titel?.bilder?.hintergrund != nil }
        return mitBild ?? kandidaten.first
    }

    static func kopfKandidaten(_ o: Oberflaeche) -> [String] {
        let neu = o.neu.sichtbar.prefix(4).map(\.titelID)
        if !neu.isEmpty { return Array(neu) }
        if let w = o.weiterschauen.sichtbar.first { return [w.titelID] }
        for e in o.titelListe.sichtbar { if case .titel(let t) = e { return [t.id] } }
        return []
    }

    var body: some View {
        let l = oberflaeche.titelListe, w = oberflaeche.weiterschauen, m = oberflaeche.merkliste
        ScrollViewReader { rollen in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: Self.reihenAbstand) {
                    if let id = kopfID {
                        StartKopf(titelID: id, fokus: $fokus, abspielen: { abspielen(id) }, details: { oeffne("titel:\(id)") })
                            .id("kopf")
                    } else {
                        leererKopf(l)
                    }
                    VStack(alignment: .leading, spacing: Self.reihenAbstand) {
                        if let mld = l.meldung ?? w.meldung {
                            Text(mld).foregroundStyle(Color.warnung).padding(.horizontal, Mass.rand)
                        }
                        if !w.sichtbar.isEmpty {
                            Reihe(titel: String(localized: "Weiterschauen")) {
                                ForEach(w.sichtbar) { e in
                                    QuerKarte(titelID: e.titelID, name: e.name, rest: e.unterzeile, anteil: e.anteil,
                                              posterID: e.titelID, kennung: "weiterschauen:\(e.titelID)", fokus: $fokus) {
                                        oeffne("weiterschauen:\(e.titelID)")
                                    }
                                    .equatable()
                                }
                            }
                        }
                        let neu = oberflaeche.neu.sichtbar
                        if !neu.isEmpty {
                            Reihe(titel: String(localized: "Zuletzt hinzugefügt"), abstand: Self.plakatAbstand) {
                                ForEach(neu) { e in
                                    Kachel(titelID: PosterLager.kennung(e.kurz), name: e.name, jahr: e.kurz.jahr, unterzeile: nil, anteil: nil,
                                           breite: Mass.plakatBreite, kennung: e.id, ersatz: e.kurz.serie.map(Serie.schluessel),
                                           format: TechnikAbzeichen.format(e.kurz), ohneText: true, fokus: $fokus) { oeffne(e.id) }
                                        .equatable()
                                }
                            }
                        }
                        if m.verfuegbar, !m.sichtbar.isEmpty {
                            Reihe(titel: String(localized: "Merkliste"), abstand: Self.plakatAbstand) {
                                ForEach(m.sichtbar, id: \.self) { id in
                                    Kachel(titelID: id, name: m.name(id), jahr: m.jahr(id), unterzeile: m.jahr(id).map(String.init), anteil: nil,
                                           breite: Mass.plakatBreite, kennung: "merkliste:\(id)", ersatz: m.serie(id), fokus: $fokus) {
                                        oeffne("merkliste:\(id)")
                                    }
                                    .equatable()
                                }
                            }
                        }
                        // Filme und Serien des Katalogs (ungefiltert): je die ersten 30, dahinter "Alle" in den Bereich
                        if !l.kriterien.aktiv, l.suche.isEmpty {
                            let alle = l.freigabe.map { f in f.aktiv ? l.gruppiert.filter { f.sichtbar($0) } : l.gruppiert } ?? l.gruppiert
                            let filme = alle.lazy.filter { if case .titel = $0 { true } else { false } }.prefix(Self.reihenGrenze)
                            let serien = alle.lazy.filter { if case .serie = $0 { true } else { false } }.prefix(Self.reihenGrenze)
                            if !filme.isEmpty { katalogReihe(String(localized: "Filme"), Array(filme), alle: "start_alle_filme", bereich: .filme) }
                            if !serien.isEmpty { katalogReihe(String(localized: "Serien"), Array(serien), alle: "start_alle_serien", bereich: .serien) }
                        }
                        if l.laedt, l.gruppiert.isEmpty { ProgressView().frame(maxWidth: .infinity) }
                    }
                    // Die Reihen stehen im unteren Verlauf des Kopfbilds (Entwurf: Bild 800 hoch, Weiterschauen ab 680); der
                    // Kopf ist so hoch wie sein Inhalt, das Bild laeuft unter den Reihen aus
                }
                .padding(.bottom, Self.unten)
            }
            .scrollClipDisabled()
            #if os(tvOS)
            // Fokus wieder oben (Abspielen): ganz nach oben, damit der Kopf ganz zu sehen ist
            .onChange(of: fokus) { _, f in if f == "start_abspielen" || f == "start_details" { withAnimation { rollen.scrollTo("kopf", anchor: .top) } } }
            #endif
        }
        .oberflaechenGrund()
        .ignoresSafeArea(edges: Self.randlos)
        .task {
            // Startfolge: Katalog und Weiterschauen zuerst (beide laedt auch das Raster), dann die neuesten Titel
            await l.ladeWennNoetig(server)
            await w.ladeWennAlt(server, liste: l)
            await oberflaeche.neu.ladeWennAlt(server)
            await Startfolge.nachrangig("merkliste")
            await m.ladeWennAlt(server, liste: l)
        }
        .task(id: Self.kopfKandidaten(oberflaeche)) {
            // Kopf der Kandidaten laden (Hintergrund, Logo, Technik), hoechstens zwei zugleich
            for id in Self.kopfKandidaten(oberflaeche) { await oberflaeche.titelStand(id).ladeKopf(server) }
        }
        // Fuer die Steuerung: welcher Titel im Kopf steht und wie "Abspielen" ihn startet
        .onChange(of: kopfID, initial: true) { _, k in
            oberflaeche.startKopf = k
            oberflaeche.startAbspielen = { abspielen($0) }
        }
        #if os(tvOS)
        // Erster Fokus auf Abspielen, sonst die erste Karte (tvOS setzt ihn sonst in die Reiterleiste)
        .task(id: kopfID) {
            guard oberflaeche.fokusZiel == nil, !oberflaeche.anfangsFokusVergeben else { return }
            try? await Task.sleep(for: .milliseconds(200))
            if fokus == nil, let z = kopfID != nil ? "start_abspielen" : w.sichtbar.first.map({ "weiterschauen:\($0.titelID)" }) {
                fokus = z
                // Erst mit dem Kopf gilt der Anfang als vergeben (vorher rueckt Abspielen noch nach)
                if kopfID != nil { oberflaeche.anfangsFokusVergeben = true }
            }
        }
        // Vorgabe, wenn tvOS selbst einen Fokus sucht (nach einer Einrichtungskarte, beim Zurueckkehren in den Reiter):
        // sonst landete er in der Reiterleiste (EinrichtungTests)
        .defaultFocus($fokus, kopfID != nil ? "start_abspielen" : w.sichtbar.first.map { "weiterschauen:\($0.titelID)" },
                      priority: .userInitiated)
        #endif
        .fokusAbgleich($fokus)
    }

    @ViewBuilder private func katalogReihe(_ titel: String, _ eintraege: [MediathekEintrag], alle: String, bereich: Oberflaeche.Bereich) -> some View {
        Reihe(titel: titel, abstand: Self.plakatAbstand) {
            ForEach(eintraege) { e in
                switch e {
                case .titel(let t):
                    Kachel(titelID: PosterLager.kennung(t), name: t.titel, jahr: t.jahr, unterzeile: t.jahr.map(String.init), anteil: nil,
                           breite: Mass.plakatBreite, kennung: e.id, gedimmt: !t.verfuegbar, ersatz: t.serie.map(Serie.schluessel),
                           format: TechnikAbzeichen.format(t), fokus: $fokus) { oeffne(e.id) }
                        .equatable()
                case .serie(let s):
                    Kachel(titelID: s.posterTitel, name: s.titel, jahr: nil, unterzeile: s.unterzeile, anteil: nil,
                           breite: Mass.plakatBreite, kennung: e.id, stapel: true, fokus: $fokus) { oeffne(e.id) }
                        .equatable()
                }
            }
            Button { oberflaeche.bereich = bereich } label: {
                VStack(spacing: 10) {
                    Image(systemName: "square.grid.3x3").font(Schrift.reihe)
                    Text("Alle").font(Schrift.plakatTitel)
                }
                .foregroundStyle(Palette.text)
                .frame(width: Mass.plakatBreite, height: Mass.plakatBreite * 1.5)
                .background(Palette.flaeche2, in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(PlakatKnopfStil())
            .focused($fokus, equals: alle)
            .kennung(alle)
            .accessibilityLabel(String(localized: "Alle \(titel)"))
        }
    }

    @ViewBuilder private func leererKopf(_ l: TitelListe) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if l.laedt || !oberflaeche.neu.geladen {
                ProgressView()
            } else if l.gruppiert.isEmpty, l.geladenFuer != nil {
                Text("Keine Titel.").font(Schrift.reihe).foregroundStyle(Palette.neben)
            }
        }
        .frame(maxWidth: .infinity, minHeight: Mass.kopfHoehe * 0.4, alignment: .leading)
        .padding(.horizontal, Mass.rand)
        .padding(.top, Self.oben)
    }

    private func oeffne(_ kennung: String) {
        oberflaeche.auswahl = kennung
        var k = kennung
        if k.hasPrefix("neu:") { k.removeFirst(4) }
        let teile = k.split(separator: ":", maxSplits: 1).map(String.init)
        guard teile.count == 2 else {
            oberflaeche.pfad.append(.titel(k))
            return
        }
        switch teile[0] {
        case "serie": oberflaeche.pfad.append(.serie(teile[1]))
        default: oberflaeche.pfad.append(.titel(teile[1]))
        }
    }

    /// Abspielen im Kopf: die erste spielbare Fassung (wie die Detailseite: die mit Stand zuerst), ab dem Stand
    private func abspielen(_ id: String) {
        let s = oberflaeche.titelStand(id)
        Task {
            await s.ladeWennNoetig(server)
            await s.standAktualisieren(server)
            guard let f = s.fassungen.first(where: { Spielbarkeit($0.technik).fassung }) ?? s.fassungen.first else {
                oeffne("titel:\(id)")
                return
            }
            await TitelAnsicht.spiele(s, f, ab: s.weiterAb(f.id), server: server, sitzung: sitzung, engine: engine,
                                      einstellungen: einstellungen, oberflaeche: oberflaeche)
            // Ging es nicht (nicht verfuegbar, Fehler): die Detailseite zeigt die Meldung
            if s.meldungBeimSpielen != nil, !sitzung.spielt { oeffne("titel:\(id)") }
        }
    }

    static let reihenGrenze = 30
    #if os(tvOS)
    static let reihenAbstand: CGFloat = 40
    static let plakatAbstand: CGFloat = 30
    static let ueberlappung: CGFloat = 150
    static let oben: CGFloat = 140
    static let unten: CGFloat = 80
    static let randlos: Edge.Set = .all
    #elseif os(macOS)
    static let reihenAbstand: CGFloat = 26
    static let plakatAbstand: CGFloat = 18
    static let ueberlappung: CGFloat = 90
    static let oben: CGFloat = 40
    static let unten: CGFloat = 40
    static let randlos: Edge.Set = []
    #else
    static let reihenAbstand: CGFloat = 22
    static let plakatAbstand: CGFloat = 12
    static let ueberlappung: CGFloat = 70
    static let oben: CGFloat = 20
    static let unten: CGFloat = 30
    static let randlos: Edge.Set = []
    #endif
}

/// Kopf der Startseite: Hintergrund, Augenbraue, Schriftzug, Meta, Abzeichen, Kurztext, Abspielen und Details
private struct StartKopf: View {
    @Environment(Oberflaeche.self) private var oberflaeche
    let titelID: String
    let fokus: FocusState<String?>.Binding
    let abspielen: () -> Void
    let details: () -> Void

    var body: some View {
        let st = oberflaeche.titelStand(titelID)
        let t = st.titel
        let name = t.map { $0.identitaet.serie?.titel ?? $0.identitaet.titel } ?? st.kurz?.titel ?? oberflaeche.neu.sichtbar.first { $0.titelID == titelID }?.name ?? ""
        VStack(alignment: .leading, spacing: Self.abstand) {
                Text("Neu in der Mediathek")
                    .font(Schrift.augenbraue).tracking(Self.sperrung).textCase(.uppercase)
                    .foregroundStyle(Palette.text.opacity(0.7))
                    .kennung("start_augenbraue")
                TitelSchriftzug(titelID: titelID, name: name, hatLogo: t?.bilder?.logo != nil, schrift: Schrift.kopfTitel)
                if let t {
                    MetaZeile(titel: t, mitRegie: true)
                    AbzeichenReihe(texte: TechnikAbzeichen.fuerTitel(t))
                    if let kurz = Self.kurztext(t) {
                        Text(kurz).font(Schrift.kurztext).foregroundStyle(Palette.neben).lineSpacing(Self.zeilenAbstand)
                            .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 4)
                            .kennung("start_kurztext")
                    }
                }
                HStack(spacing: 18) {
                    Button(action: abspielen) { Label("Abspielen", systemImage: "play.fill") }
                        .buttonStyle(OberflaechenKnopfStil(art: .weiss))
                        .focused(fokus, equals: "start_abspielen")
                        .kennung("start_abspielen")
                    Button("Details", action: details)
                        .buttonStyle(OberflaechenKnopfStil(art: .glas))
                        .focused(fokus, equals: "start_details")
                        .kennung("start_details")
                }
                .padding(.top, 10)
                #if os(tvOS)
                .focusSection()
                #endif
            }
        .frame(maxWidth: Mass.kopfBreite, alignment: .leading)
        .padding(.horizontal, Mass.rand)
        .padding(.top, StartAnsicht.oben)
        .padding(.bottom, Self.unten)
        .frame(maxWidth: .infinity, minHeight: Mass.kopfHoehe - StartAnsicht.ueberlappung, alignment: .topLeading)
        .background(alignment: .top) {
            HintergrundEbene(titelID: titelID, hatHintergrund: t?.bilder?.hintergrund != nil,
                             posterID: t?.bilder?.poster.flatMap(PosterLager.serie(aus:)) ?? titelID, art: .start)
                .frame(height: max(Mass.kopfHoehe, 0))
                // Das Bild laeuft unter die Navigationsleiste (iPad/iPhone/Mac), der Text bleibt darunter
                .ignoresSafeArea(edges: .top)
        }
    }

    /// Kurztext: Handlung (TMDB), sonst die Kurzbeschreibung (Wikidata)
    static func kurztext(_ t: Titel) -> String? {
        let m = t.metadaten
        return [m?.folgenbeschreibung, m?.inhalt, m?.beschreibung].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    #if os(tvOS)
    static let unten: CGFloat = 10
    static let abstand: CGFloat = 18
    static let sperrung: CGFloat = 3
    static let zeilenAbstand: CGFloat = 10
    #else
    static let unten: CGFloat = 6
    static let abstand: CGFloat = 10
    static let sperrung: CGFloat = 1.5
    static let zeilenAbstand: CGFloat = 4
    #endif
}

/// Meta-Zeile: Jahr · Laufzeit · Genres · FSK (Altersfreigabe der Metadaten) · Regie (nur auf der Startseite).
/// Kennung `meta:kopf` wie bisher.
struct MetaZeile: View {
    let titel: Titel
    var mitRegie = false

    var body: some View {
        let teile = Self.teile(titel, mitRegie: mitRegie)
        let fsk = titel.metadaten?.fsk
        if !teile.isEmpty || fsk != nil {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                if !teile.isEmpty {
                    Text(teile.joined(separator: "  ·  "))
                        .font(Schrift.meta).foregroundStyle(Palette.neben)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        .kennung("meta:kopf")
                }
                // Altersfreigabe als farbige Plakette (bestehende Logik, Kennung `meta:fsk`)
                if let fsk { FSKPlakette(stufe: fsk) }
            }
        }
    }

    static func teile(_ t: Titel, mitRegie: Bool) -> [String] {
        let m = t.metadaten
        var r = [MetadatenZeilen.jahr(t).map(String.init), MetadatenZeilen.laufzeit(t).map { Zeit.dauer($0) }].compactMap { $0 }
        if let s = t.identitaet.serie { r.append(Serie.kurz(s)) }
        if let g = m?.genres, !g.isEmpty { r.append(g.prefix(3).joined(separator: ", ")) }
        if mitRegie, let regie = m?.regie, !regie.isEmpty { r.append(regie.prefix(2).joined(separator: ", ")) }
        return r
    }
}

#if os(iOS)
/// iPhone: Bereiche als Pillen oben (Entwurf: Navigation als Pillen; aktive Pille weiss 92 % mit dunkler Schrift).
/// Kennungen `bereich:<name>`.
struct BereichsPillen: View {
    @Environment(Oberflaeche.self) private var oberflaeche

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Oberflaeche.Bereich.allCases.filter { $0 != .suche }) { b in
                    let an = oberflaeche.bereich == b
                    // Polster und Mindesthoehe 44 pt innerhalb des Knopfs: Trefferflaeche (Audit)
                    Button { oberflaeche.bereich = b } label: {
                        Text(b.name)
                            .font(an ? Schrift.chip : Schrift.f(21, mac: 13, ios: .subheadline, .medium))
                            .foregroundStyle(an ? Palette.flaeche : Palette.neben)
                            .padding(.horizontal, 16)
                            .frame(minHeight: 44)
                            .background(Capsule().fill(an ? Palette.pille : Color.clear).padding(.vertical, 5))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                        .accessibilityAddTraits(an ? .isSelected : [])
                        .kennung("bereich:\(b.rawValue)")
                }
            }
            .padding(.horizontal, Mass.rand)
            .padding(.vertical, 8)
        }
        .background(Palette.grund.opacity(0.85))
        .environment(\.colorScheme, .dark)
    }
}
#endif

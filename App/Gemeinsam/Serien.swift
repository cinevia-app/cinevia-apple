import FilmhortProtokoll
import FilmhortSteuerung
import SwiftUI

// Serien in der Mediathek: Der Server fuehrt jede Folge als eigenen Titel (`art: folge`, `serie {titel, staffel,
// folge}`). Die App fasst sie nach der Serie zusammen (TMDB-ID der Serie, sonst der Name) und zeigt darunter
// Staffeln und Folgen mit dem Stand je Folge. Weiterschauen nennt je Serie die naechste ungesehene Folge.

/// Eine Serie aus ihren Folgen.
struct Serie: Identifiable, Equatable {
    /// Kennung wie beim Server: `ser-4087`, `ser-Q23558`, `ser-n-misfits`
    let id: String
    let titel: String
    /// Nach Staffel und Folge sortiert; leer, solange die Folgen einer Server-Serie noch nicht geladen sind
    var folgen: [TitelKurz]
    /// Eintrag aus `GET /serien` (Staffeln, Folgenzahl, erste und naechste Folge, Poster); nil bei eigener Gruppierung
    var server: FilmhortProtokoll.Serie? = nil
    /// Bei Suchtreffern: die Folge, die der Server zuerst nannte (bester Treffer, mit `treffer_grund`)
    var besterTreffer: TitelKurz? = nil

    /// Kennung der Serie wie beim Server (`GET /serien`, `?serie=`; Server ab 05146b6): `ser-<tmdb>`, sonst
    /// `ser-<Wikidata>`, sonst `ser-n-<name>`. Dieselbe Regel auch fuer die eigene Gruppierung (Server ohne `/serien`),
    /// damit Kennungen (`serie:ser-4087`) und Weiterschauen bei beiden Wegen gleich sind.
    static func schluessel(_ s: SerienBezug) -> String {
        if let t = s.tmdbId { return "ser-\(t)" }
        if let w = s.wikidataId, w.first == "Q", w.count > 1, w.dropFirst().allSatisfy(\.isNumber) { return "ser-\(w)" }
        return "ser-n-" + namensteil(s.titel)
    }

    /// Wie `Katalog.namensteil` im Server: Kleinbuchstaben und Ziffern, Umlaute ausgeschrieben, sonst ein Bindestrich
    static func namensteil(_ s: String) -> String {
        var r = ""
        for c in s.lowercased() {
            switch c {
            case "ä": r += "ae"
            case "ö": r += "oe"
            case "ü": r += "ue"
            case "ß": r += "ss"
            case "a"..."z", "0"..."9": r.append(c)
            default: if !r.isEmpty, r.last != "-" { r += "-" }
            }
        }
        while r.last == "-" { r.removeLast() }
        return r.isEmpty ? "unbenannt" : r
    }

    /// Schluessel einer Server-Serie: ihre `id` aus `GET /serien` (die eigene Gruppierung bildet dieselbe)
    static func schluessel(_ s: FilmhortProtokoll.Serie) -> String { s.id }

    /// Folgen fehlen noch (Server-Serie, nicht geoeffnet)
    var folgenFehlen: Bool { server != nil && folgen.isEmpty }

    var staffeln: [(nummer: Int, folgen: [TitelKurz])] {
        Dictionary(grouping: folgen) { $0.serie?.staffel ?? 0 }.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    /// Poster: das der Serie (`Serie.poster` auf `/serien/{id}/bilder/poster`, Server ab 05146b6), sonst das der ersten
    /// Folge (aeltere Server: dort zeigt `Serie.poster` auf eine Folge)
    var posterTitel: String {
        if let p = server?.poster, let s = PosterLager.serie(aus: p) { return s }
        return folgen.first?.id ?? server?.ersteFolge.id ?? id
    }

    var anzahlStaffeln: Int { folgenFehlen ? server!.staffeln.count : staffeln.count }
    var anzahlFolgen: Int { folgenFehlen ? server!.folgen : folgen.count }

    var unterzeile: String {
        String(localized: "\(anzahlStaffeln) Staffeln") + " · " + String(localized: "\(anzahlFolgen) Folgen")
    }

    /// Naechste Folge zum Weiterschauen: die zuletzt gespielte, wenn sie nicht zu Ende ist, sonst die erste ungesehene
    /// danach (bzw. die erste ungesehene ueberhaupt). nil: alles gesehen oder nichts begonnen.
    ///
    /// Dieselbe Folge kann mehrmals da sein, je Fassung ein eigener Titel (am Pi alle 62 Folgen von Breaking Bad als MKV
    /// und als Abbild, Befund 21): eine Folge gilt als gesehen, wenn einer ihrer Titel gesehen ist, und von der naechsten
    /// Folge nimmt die Reihe einen schon begonnenen Titel, sonst den an derselben Stelle wie den zuletzt gesehenen (MKV
    /// bleibt MKV). Vorher kam nach dem gesehenen S01E01 (MKV) das S01E01 aus dem Abbild.
    func naechste(_ staende: [String: Fortschritt]) -> (folge: TitelKurz, stand: Fortschritt?)? {
        let begonnen = folgen.compactMap { f in staende[f.id].map { (f, $0) } }
        guard let letzte = begonnen.max(by: { $0.1.geaendertAm < $1.1.geaendertAm }) else { return nil }
        // Nicht zu Ende: dieselbe Folge (unter 5 s zeigt die Reihe "weiter mit", nicht "bei")
        if !letzte.1.gesehen { return (letzte.0, letzte.1) }
        // Folgen in Katalogreihenfolge, gleiche Staffel und Folge zusammen (ohne Folgennummer jeder Titel fuer sich)
        func schluessel(_ t: TitelKurz) -> String {
            guard let b = t.serie, b.folge > 0 else { return "titel:" + t.id }
            return "\(b.staffel):\(b.folge)"
        }
        var gruppen: [(schluessel: String, titel: [TitelKurz])] = []
        var platz: [String: Int] = [:]
        for f in folgen {
            let k = schluessel(f)
            if let i = platz[k] { gruppen[i].titel.append(f) } else { platz[k] = gruppen.count; gruppen.append((k, [f])) }
        }
        let gesehen = Set(gruppen.filter { $0.titel.contains { staende[$0.id]?.gesehen == true } }.map(\.schluessel))
        let ab = platz[schluessel(letzte.0)] ?? 0
        let stelle = gruppen[ab].titel.firstIndex { $0.id == letzte.0.id } ?? 0
        let reihe = gruppen[ab...].dropFirst() + gruppen[..<ab]
        guard let g = reihe.first(where: { !gesehen.contains($0.schluessel) }) else { return nil }
        let n = g.titel.first { staende[$0.id] != nil } ?? g.titel[min(stelle, g.titel.count - 1)]
        return (n, staende[n.id])
    }

    static func kurz(_ s: SerienBezug?) -> String {
        guard let s else { return "" }
        return String(format: "S%02dE%02d", s.staffel, s.folge)
    }
}

/// Eintrag der Mediathek: ein Film (oder ein Titel ohne Serie) oder eine ganze Serie.
enum MediathekEintrag: Identifiable, Equatable {
    case titel(TitelKurz)
    case serie(Serie)

    /// Kennung wie in `ansicht_lesen`: `titel:<id>` bzw. `serie:<schluessel>`
    var id: String {
        switch self {
        case .titel(let t): "titel:\(t.id)"
        case .serie(let s): "serie:\(s.id)"
        }
    }

    var name: String {
        switch self {
        case .titel(let t): t.titel
        case .serie(let s): s.titel
        }
    }

    /// Folgen nach Serie zusammenfassen; die Serie steht dort, wo ihre erste Folge stand.
    static func gruppiere(_ liste: [TitelKurz]) -> [MediathekEintrag] {
        var folgen: [String: [TitelKurz]] = [:]
        var namen: [String: String] = [:]
        var reihe: [MediathekEintrag?] = []
        var platz: [String: Int] = [:]
        var bester: [String: TitelKurz] = [:]
        for t in liste {
            guard let s = t.serie else { reihe.append(.titel(t)); continue }
            let k = Serie.schluessel(s)
            if platz[k] == nil { platz[k] = reihe.count; reihe.append(nil); namen[k] = s.titel; bester[k] = t }
            folgen[k, default: []].append(t)
        }
        for (k, i) in platz {
            let f = folgen[k, default: []].sorted { ($0.serie?.staffel ?? 0, $0.serie?.folge ?? 0) < ($1.serie?.staffel ?? 0, $1.serie?.folge ?? 0) }
            reihe[i] = .serie(Serie(id: k, titel: namen[k] ?? k, folgen: f,
                                    besterTreffer: bester[k]?.trefferGrund == nil ? nil : bester[k]))
        }
        return reihe.compactMap { $0 }
    }
}

/// Staffeln und Folgen einer Serie, je Folge der Stand (gesehen, angefangen mit Balken). IDs: `folge:<titel>`.
struct SerienAnsicht: View {
    @Environment(ServerVerbindung.self) private var server
    @Environment(Oberflaeche.self) private var oberflaeche
    let id: String
    @FocusState private var fokus: String?
    /// Staffel, fuer die die Rueckfrage "umwandeln?" offen ist, und Ergebnis bzw. Fehler je Staffel
    @State private var umwandelnFrage: Int?

    var body: some View {
        let serie = oberflaeche.titelListe.serie(id)
        let staende = oberflaeche.weiterschauen.staende
        List {
            if let serie {
                // Kopf wie die Detailseite (Engine 51): Plakat links, Titel gross, Weiter-Knopf weiss
                Section {
                    HStack(alignment: .top, spacing: Self.plakatAbstand) {
                        PosterBild(titelID: serie.posterTitel, name: serie.titel)
                            .frame(width: Mass.detailPlakat)
                            .background(Palette.flaeche2)
                            .clipShape(RoundedRectangle(cornerRadius: DetailKopf.plakatEcke, style: .continuous))
                            .shadow(color: .black.opacity(0.6), radius: 30, y: 24)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: DetailKopf.abstand) {
                            Text(serie.titel).font(Schrift.detailTitel).foregroundStyle(Palette.text)
                                .lineLimit(3).minimumScaleFactor(0.6)
                                .accessibilityAddTraits(.isHeader)
                                .kennung("kopf_titel")
                            Text(serie.unterzeile).font(Schrift.meta).foregroundStyle(Palette.neben)
                            let gesehen = serie.folgen.filter { staende[$0.id]?.gesehen == true }.count
                            Text("\(gesehen) von \(serie.folgen.count) gesehen").font(Schrift.nebenzeile).foregroundStyle(Palette.neben2)
                            if let n = serie.naechste(staende), oberflaeche.freigabe.sichtbar(n.folge.id) {
                                Button {
                                    oberflaeche.pfad.append(.titel(n.folge.id))
                                } label: {
                                    let kurz = Serie.kurz(n.folge.serie)
                                    Label(n.stand == nil || n.stand?.gesehen == true ? String(localized: "Weiter mit \(kurz)")
                                          : String(localized: "Weiterschauen \(kurz)"), systemImage: "play.fill")
                                }
                                .buttonStyle(OberflaechenKnopfStil(art: .weiss))
                                .steuerbar("naechste:\(n.folge.id)", fokus: $fokus)
                                .padding(.top, 8)
                            }
                        }
                        .frame(maxWidth: DetailKopf.textBreite, alignment: .leading)
                    }
                    .padding(.top, DetailKopf.oben)
                    .padding(.bottom, DetailKopf.unten)
                    .padding(.horizontal, DetailKopf.rand)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                    #if os(tvOS)
                    .focusSection()
                    #endif
                }
                if serie.folgenFehlen {
                    Section { ProgressView("Folgen werden geladen …") }
                }
                ForEach(serie.staffeln, id: \.nummer) { st in
                    Section {
                        ForEach(st.folgen.filter { oberflaeche.freigabe.sichtbar($0.id) }, id: \.id) { f in
                            NavigationLink(value: Oberflaeche.Ziel.titel(f.id)) {
                                FolgenZeile(folge: f, stand: staende[f.id], text: oberflaeche.folgenTexte.texte[f.id])
                            }
                            .steuerbar("folge:\(f.id)", fokus: $fokus)
                        }
                        let offen = Self.umzuwandeln(st.folgen)
                        if !offen.isEmpty, server.darfPflegen != false {
                            Button { umwandelnFrage = st.nummer } label: {
                                // umbrechen statt kuerzen (Audit "Text clipped" bei grosser Schrift)
                                Label {
                                    Text("Staffel für dieses Gerät umwandeln (\(offen.count) DVDs)").fixedSize(horizontal: false, vertical: true)
                                } icon: {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                }
                            }
                            .disabled(oberflaeche.auftraege.stapelLaeuft != nil)
                            .steuerbar("staffel_umwandeln:\(st.nummer)", fokus: $fokus)
                        }
                        if let t = oberflaeche.auftraege.stapelText["\(serie.id)/\(st.nummer)"] {
                            Text(t).font(.callout).foregroundStyle(.nebentext)
                                .kennung("staffel_umwandeln_stand:\(st.nummer)")
                        }
                    } header: {
                        Text(st.nummer == 0 ? String(localized: "Ohne Staffel") : String(localized: "Staffel \(st.nummer)"))
                            .font(Schrift.reihe).foregroundStyle(Palette.text).textCase(nil)
                            .accessibilityAddTraits(.isHeader)
                            .kennung("staffel:\(st.nummer)")
                    }
                }
            } else {
                Text("Serie nicht (mehr) in der Liste.").foregroundStyle(.nebentext)
            }
        }
        .navigationTitle(serie?.titel ?? String(localized: "Serie"))
        #if !os(tvOS)
        .scrollContentBackground(.hidden)
        #endif
        .background {
            HintergrundEbene(titelID: serie?.posterTitel ?? id, hatHintergrund: false, posterID: serie?.posterTitel ?? id, art: .detail)
                .ignoresSafeArea()
        }
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        #if os(iOS)
        .toolbarColorScheme(.dark, for: .navigationBar)
        // Kein farbiger Akzent (Entwurf): Knoepfe, Menues und Leiste in Textfarbe
        .tint(Palette.text)
        // Kleiner Titel: der grosse laege ueber dem Kopf der Seite (Titel, Hero)
        .navigationBarTitleDisplayMode(.inline)
        #elseif os(tvOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .confirmationDialog(Text("Staffel umwandeln?"), isPresented: Binding(get: { umwandelnFrage != nil }, set: { if !$0 { umwandelnFrage = nil } }),
                            titleVisibility: .visible, presenting: umwandelnFrage) { nr in
            Button("Umwandeln lassen") { if let serie { umwandeln(serie, staffel: nr) } }
                .kennung("staffel_umwandeln_ja")
            Button("Abbrechen", role: .cancel) {}
        } message: { nr in
            let n = serie.map { Self.umzuwandeln($0.staffeln.first { $0.nummer == nr }?.folgen ?? []).count } ?? 0
            Text("Der Server rechnet \(n) DVDs dieser Staffel einmal für dieses Gerät um. Die Aufträge stehen danach in Einstellungen > Aufträge.")
        }
        .escZurueck()
        .task {
            await oberflaeche.titelListe.ladeWennNoetig(server)
            await oberflaeche.titelListe.folgen(id, server)
            await oberflaeche.weiterschauen.ladeWennAlt(server, liste: oberflaeche.titelListe)
            await oberflaeche.folgenTexte.lade(oberflaeche.titelListe.serie(id)?.folgen ?? [], server)
        }
        .fokusAbgleich($fokus)
    }

    /// Folgen der Staffel, deren DVD auf diesem Geraet erst umgewandelt werden muss (`umwandlung: moeglich`); mit
    /// MPEG-2 (Mac) keine
    static func umzuwandeln(_ folgen: [TitelKurz], kannMPEG2: Bool = DVDFassung.kannMPEG2) -> [TitelKurz] {
        kannMPEG2 ? [] : folgen.filter { $0.umwandlung == .moeglich }
    }

    private func umwandeln(_ serie: Serie, staffel nr: Int) {
        Task { _ = try? await Self.umwandeln(serie, staffel: nr, oberflaeche: oberflaeche, server: server) }
    }

    /// POST /auftraege/stapel: mit Staffel ueber serie_id (der Server nimmt alle Folgen der Staffel, auch nicht geladene),
    /// "Ohne Staffel" ueber die Folgen.
    /// Ergebnis bzw. Fehler stehen danach unter der Staffel (`stapelText`); Steuerung: aktivieren staffel_umwandeln:<n>.
    @discardableResult
    static func umwandeln(_ serie: Serie, staffel nr: Int, oberflaeche: Oberflaeche, server: ServerVerbindung) async throws -> StapelErgebnis? {
        let folgen = umzuwandeln(serie.staffeln.first { $0.nummer == nr }?.folgen ?? [])
        guard !folgen.isEmpty else { return nil }
        // Die Kennung der eigenen Gruppierung folgt derselben Regel wie die des Servers; kennt er sie doch nicht
        // (404 serie_unbekannt), gehen die geladenen Folgen als titel_ids
        let nachFolgen = AuftragsStapel(art: .videoUmwandeln, titelIds: folgen.map(\.id))
        let lager = oberflaeche.auftraege, schluessel = "\(serie.id)/\(nr)"
        lager.stapelLaeuft = schluessel
        defer { lager.stapelLaeuft = nil }
        do {
            let e: StapelErgebnis
            if nr > 0 {
                do {
                    e = try await lager.stapel(AuftragsStapel(art: .videoUmwandeln, serieId: serie.id, staffel: nr), server: server)
                } catch let f as SteuerFehler where f.status == 404 {
                    e = try await lager.stapel(nachFolgen, server: server)
                }
            } else {
                e = try await lager.stapel(nachFolgen, server: server)
            }
            oberflaeche.titelListe.setzeUmwandlung(Set(e.eintraege.compactMap(\.titelId)), .wartet)
            lager.stapelText[schluessel] = AuftragsLager.stapelText(e)
            return e
        } catch {
            lager.stapelText[schluessel] = Fehlertext.anzeige(error)
            throw error
        }
    }

    #if os(tvOS)
    static let plakatAbstand: CGFloat = 56
    #else
    static let plakatAbstand: CGFloat = 20
    #endif
}

struct FolgenZeile: View {
    let folge: TitelKurz
    let stand: Fortschritt?
    /// Folgentitel und -beschreibung aus den Metadaten (`FolgenTexte`), wenn schon geladen
    var text: FolgenTexte.Text? = nil

    var body: some View {
        HStack(spacing: 14) {
            Text(String(format: "%02d", folge.serie?.folge ?? 0)).monospacedDigit().foregroundStyle(.nebentext)
            VStack(alignment: .leading, spacing: 4) {
                Text(Self.name(folge, text)).foregroundStyle(folge.verfuegbar ? Color.primary : Color.nebentext)
                if let b = text?.beschreibung {
                    Text(b).font(.caption).foregroundStyle(.nebentext).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                        .kennung("folgentext:\(folge.id)")
                }
                if let s = stand, !s.gesehen, let d = s.dauer, d > 0 {
                    ProgressView(value: min(1, s.position / d)).frame(maxWidth: 240)
                    Text("noch \(Zeit.dauer(max(0, d - s.position)))").font(.caption).foregroundStyle(.nebentext)
                } else if let l = folge.laufzeitSoll {
                    Text(Zeit.dauer(l)).font(.caption).foregroundStyle(.nebentext)
                }
            }
            Spacer()
            if stand?.gesehen == true {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("gesehen")
            }
        }
    }

    /// Folgentitel (aus den Metadaten in der Sprache der App, sonst der Identitaet), sonst "Folge n"
    static func name(_ f: TitelKurz, _ text: FolgenTexte.Text? = nil) -> String {
        if let t = text?.titel, !t.isEmpty { return t }
        if let t = f.serie?.folgentitel, !t.isEmpty { return t }
        if let s = f.serie { return String(localized: "Folge \(s.folge)") }
        return f.titel
    }

    /// Fuer `ansicht_lesen`
    static func details(_ f: TitelKurz, _ s: Fortschritt?) -> String {
        var teile = [Serie.kurz(f.serie)]
        if let s { teile.append(s.gesehen ? String(localized: "gesehen") : String(localized: "bei \(Zeit.text(s.position))")) }
        if !f.verfuegbar { teile.append(Verfuegbarkeit.kurz(f.verfuegbarGrund)) }
        return teile.joined(separator: " · ")
    }
}

/// Folgentitel und -beschreibung je Folge aus `GET /titel/{id}` (Metadaten). `GET /serien/{id}/folgen` liefert nur die
/// Kurzform ohne Beschreibung; deshalb holt die Serienansicht die Texte ihrer Folgen nach, vier zugleich, jede einmal
/// (auch ohne Metadaten: dann leer). Server-Wunsch: `folgenbeschreibung` in der Kurzform (docs/offen.md).
@Observable @MainActor
final class FolgenTexte {
    struct Text: Equatable {
        var titel: String?
        var beschreibung: String?
    }

    private(set) var texte: [String: Text] = [:]
    /// Anfragen an `GET /titel/{id}` fuer Folgentexte (Diagnose in ansicht_lesen)
    private(set) var anfragen = 0
    @ObservationIgnored private var angefragt: Set<String> = []

    static func text(_ t: Titel) -> Text {
        let m = t.metadaten
        let b = [m?.folgenbeschreibung, m?.inhalt].compactMap { $0 }.first { !$0.isEmpty }
        return Text(titel: m?.folgentitel?.nilWennLeer, beschreibung: b)
    }

    func lade(_ folgen: [TitelKurz], _ server: ServerVerbindung) async {
        let offen = folgen.map(\.id).filter { !angefragt.contains($0) }
        guard !offen.isEmpty else { return }
        angefragt.formUnion(offen)
        // In Viererbloecken: wenige Anfragen zugleich, die oberen Folgen zuerst
        var i = 0
        while i < offen.count {
            let block = Array(offen[i..<min(i + 4, offen.count)])
            i += block.count
            let auftraege = block.map { id in Task { @MainActor in try? await server.titel(id) } }
            for n in block.indices {
                let t = await auftraege[n].value
                anfragen += 1
                if let t { texte[block[n]] = Self.text(t) } else { angefragt.remove(block[n]) }
            }
        }
    }

    func leeren() {
        texte = [:]
        angefragt = []
    }
}

#if DEBUG || TESTBETRIEB
extension Serie {
    /// Selbstpruefung mit erfundenen Daten (`-serien-pruefen`): Gruppierung, naechste Folge, Weiterschauen-Reihe.
    /// Gibt die Fehler zurueck (leer = gut).
    @MainActor static func selbstpruefung() -> [String] {
        var f: [String] = []
        func folge(_ id: String, _ st: Int, _ nr: Int, serie: String = "Akte X", tmdb: Int? = 4087) -> TitelKurz {
            TitelKurz(id: id, art: .folge, titel: "\(serie) S\(st)E\(nr)", status: .vorschlag,
                      serie: SerienBezug(tmdbId: tmdb, titel: serie, staffel: st, folge: nr), verfuegbar: true)
        }
        func film(_ id: String) -> TitelKurz { TitelKurz(id: id, art: .film, titel: "Film \(id)", status: .vorschlag, verfuegbar: true) }
        func stand(_ id: String, _ pos: Double, gesehen: Bool, _ zeit: String) -> Fortschritt {
            Fortschritt(titelId: id, position: pos, dauer: 2700, gesehen: gesehen, geaendertAm: zeit)
        }
        // Katalogreihenfolge durcheinander: Film, Folge 2, Film, Folge 1 (Staffel 2 vor 1), andere Serie ohne TMDB
        let liste = [film("f1"), folge("a2", 1, 2), film("f2"), folge("a1", 1, 1), folge("b1", 2, 1),
                     folge("h1", 1, 1, serie: "Dr. House", tmdb: nil), folge("a3", 1, 3)]
        let g = MediathekEintrag.gruppiere(liste)
        if g.map(\.id) != ["titel:f1", "serie:ser-4087", "titel:f2", "serie:ser-n-dr-house"] { f.append("Gruppierung \(g.map(\.id))") }
        guard case .serie(let ax)? = g.first(where: { $0.id == "serie:ser-4087" }) else { return f + ["Akte X fehlt"] }
        if ax.folgen.map(\.id) != ["a1", "a2", "a3", "b1"] { f.append("Reihenfolge \(ax.folgen.map(\.id))") }
        if ax.staffeln.map(\.nummer) != [1, 2] { f.append("Staffeln \(ax.staffeln.map(\.nummer))") }
        // nichts begonnen -> keine naechste
        if ax.naechste([:]) != nil { f.append("ohne Stand trotzdem eine naechste") }
        // a1 gesehen -> a2
        var st = ["a1": stand("a1", 2690, gesehen: true, "2026-11-09T10:00:00Z")]
        if ax.naechste(st)?.folge.id != "a2" { f.append("nach a1 gesehen: \(ax.naechste(st)?.folge.id ?? "-")") }
        // a2 angefangen (juenger) -> a2 mit Stand
        st["a2"] = stand("a2", 600, gesehen: false, "2026-11-09T11:00:00Z")
        if ax.naechste(st)?.folge.id != "a2" || ax.naechste(st)?.stand?.position != 600 { f.append("a2 angefangen") }
        // a3 gesehen als letzte -> b1 (Staffelwechsel), a2 offen bleibt dahinter
        st["a3"] = stand("a3", 2700, gesehen: true, "2026-11-09T12:00:00Z")
        if ax.naechste(st)?.folge.id != "b1" { f.append("nach a3: \(ax.naechste(st)?.folge.id ?? "-")") }
        // letzte gesehen, danach nichts -> vorne die erste ungesehene (a2)
        st["b1"] = stand("b1", 2700, gesehen: true, "2026-11-09T13:00:00Z")
        if ax.naechste(st)?.folge.id != "a2" { f.append("Rundlauf: \(ax.naechste(st)?.folge.id ?? "-")") }
        // alles gesehen -> keine
        st["a2"] = stand("a2", 2700, gesehen: true, "2026-11-09T14:00:00Z")
        if ax.naechste(st) != nil { f.append("alles gesehen, trotzdem \(ax.naechste(st)!.folge.id)") }
        // Dieselbe Folge zweimal (MKV und Abbild, wie Breaking Bad am Pi, Befund 21): nach dem gesehenen m1 (MKV) kommt
        // m2 (MKV), nicht i1 (Abbild derselben Folge); ist i2 schon begonnen, i2; steht i1 zuletzt offen, i1
        let bb = MediathekEintrag.gruppiere([folge("m1", 1, 1, serie: "Breaking Bad", tmdb: 1396), folge("i1", 1, 1, serie: "Breaking Bad", tmdb: 1396),
                                             folge("m2", 1, 2, serie: "Breaking Bad", tmdb: 1396), folge("i2", 1, 2, serie: "Breaking Bad", tmdb: 1396),
                                             folge("m3", 1, 3, serie: "Breaking Bad", tmdb: 1396), folge("i3", 1, 3, serie: "Breaking Bad", tmdb: 1396)])
        if case .serie(let b)? = bb.first {
            var sb = ["m1": stand("m1", 2700, gesehen: true, "2026-11-15T14:16:51Z")]
            if b.naechste(sb)?.folge.id != "m2" { f.append("Doppel: nach m1 \(b.naechste(sb)?.folge.id ?? "-")") }
            sb["i1"] = stand("i1", 126, gesehen: false, "2026-11-15T14:17:09Z")
            if b.naechste(sb)?.folge.id != "i1" { f.append("Doppel: i1 zuletzt offen \(b.naechste(sb)?.folge.id ?? "-")") }
            sb["m1"] = stand("m1", 2700, gesehen: true, "2026-11-16T10:00:00Z")
            if b.naechste(sb)?.folge.id != "m2" { f.append("Doppel: m1 wieder zuletzt \(b.naechste(sb)?.folge.id ?? "-")") }
            sb["i2"] = stand("i2", 300, gesehen: false, "2026-11-01T10:00:00Z")
            if b.naechste(sb)?.folge.id != "i2" { f.append("Doppel: i2 begonnen \(b.naechste(sb)?.folge.id ?? "-")") }
            sb = ["i2": stand("i2", 2700, gesehen: true, "2026-11-16T10:00:00Z")]
            if b.naechste(sb)?.folge.id != "i3" { f.append("Doppel: nach i2 \(b.naechste(sb)?.folge.id ?? "-")") }
        } else {
            f.append("Doppel: Gruppierung \(bb.map(\.id))")
        }
        // Reihe: Server-Reihenfolge (neueste zuerst), je Serie einmal, gesehene Filme nicht
        let server = [stand("a3", 2700, gesehen: true, "3"), stand("f1", 1200, gesehen: false, "2"), stand("a1", 2700, gesehen: true, "1"),
                      stand("f2", 2700, gesehen: true, "0")]
        var alle: [String: Fortschritt] = [:]
        for s in server { alle[s.titelId] = s }
        let r = WeiterschauenListe.reihe(server, katalog: Dictionary(uniqueKeysWithValues: liste.map { ($0.id, $0) }), staende: alle, bekannte: liste)
        let soll = ["Akte X|b1|S02E01", "Film f1|f1|-"]
        let ist = r.map { "\($0.name)|\($0.titelID)|\($0.folge ?? "-")" }
        if ist != soll { f.append("Reihe \(ist)") }
        // Wie am Pi (09.11.2026, zwei Geraete): Folge 1 mitten drin, zuletzt von Geraet B gemeldet ->
        // "S01E01 · bei 25:00"; danach Folge 1 zu Ende -> "weiter mit S01E02"
        let katalog = Dictionary(uniqueKeysWithValues: liste.map { ($0.id, $0) })
        func zeile(_ s: [Fortschritt]) -> String {
            var m: [String: Fortschritt] = [:]
            for x in s where m[x.titelId] == nil { m[x.titelId] = x }
            return WeiterschauenListe.reihe(s, katalog: katalog, staende: m, bekannte: liste).first
                .map { "\($0.name)|\($0.titelID)|\($0.unterzeile)" } ?? "-"
        }
        var mitten = stand("a1", 1500, gesehen: false, "2026-11-09T02:00:00Z")
        mitten.geraetId = "ger-18"
        // Erwartung in der Sprache der App (der Selbsttest laeuft auch mit Englisch)
        let bei = String(localized: "\("S01E01") · bei \("25:00")"), weiter = String(localized: "weiter mit \("S01E02")")
        if zeile([mitten]) != "Akte X|a1|\(bei)" { f.append("mitten drin: \(zeile([mitten]))") }
        let ende = stand("a1", 2670, gesehen: true, "2026-11-09T02:05:00Z")
        if zeile([ende]) != "Akte X|a2|\(weiter)" { f.append("zu Ende: \(zeile([ende]))") }
        // Stand unter 5 s zaehlt nicht als angefangen: weiter mit derselben Folge, ohne "bei"
        if zeile([stand("a2", 3, gesehen: false, "2026-11-09T02:06:00Z"), ende]) != "Akte X|a2|\(weiter)" {
            f.append("kurz angespielt: \(zeile([stand("a2", 3, gesehen: false, "x"), ende]))")
        }
        return f
    }
}
#endif

/// Worueber die Suche des Servers einen Titel traf (`treffer_grund`, Server-Sitzung 30), als dezenter Hinweis an der
/// Kachel. Treffer im Titel selbst brauchen keinen (man sieht ihn); unbekannte Gruende wie `inhalt` (offene Aufzaehlung).
enum Trefferhinweis {
    static func text(_ t: TitelKurz) -> String? {
        guard let g = t.trefferGrund else { return nil }
        switch g {
        case .titel, .titelAnfang, .titelWoerter, .titelTeilwort, .jahr: return nil
        case .originaltitel:
            if let o = t.originaltitel, !o.isEmpty { return String(localized: "Originaltitel: \(o)") }
            return String(localized: "Originaltitel")
        case .serie: return String(localized: "Folge einer Serie")
        case .besetzung: return String(localized: "Besetzung")
        case .regie: return String(localized: "Regie")
        case .tippfehler: return String(localized: "Ähnlich geschrieben")
        default: return String(localized: "Inhalt")
        }
    }

    /// Serienkachel: Grund der besten Folge; trifft der Serienname oder ein Folgentitel, die Folge selbst ("Folge:
    /// S01E02 Pilot"), damit man sieht, welche
    static func text(_ s: Serie) -> String? {
        guard let b = s.besterTreffer, let g = b.trefferGrund else { return nil }
        switch g {
        case .serie, .titel, .titelAnfang, .titelWoerter, .titelTeilwort:
            guard let bezug = b.serie else { return nil }
            let kurz = Serie.kurz(bezug)
            // Folgentitel ohne Seriennamen und SxxEyy (manche Kataloge nennen die Folge "Serie S01E02")
            var rest = b.titel
            if let r = rest.range(of: s.titel, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) { rest.removeSubrange(r) }
            rest = rest.replacingOccurrences(of: kurz, with: "", options: .caseInsensitive)
                .trimmingCharacters(in: CharacterSet(charactersIn: " -–·:,"))
            return rest.isEmpty ? String(localized: "Folge \(kurz)") : String(localized: "Folge: \(kurz) \(rest)")
        default: return text(b)
        }
    }

    /// Kennung fuer UI-Tests und `ansicht_lesen` (sprachunabhaengig)
    static func kennung(_ t: TitelKurz?) -> String? { t?.trefferGrund?.rawValue }
}

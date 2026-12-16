import CineviaEngine
import FilmhortProtokoll
import FilmhortSteuerung
import SwiftUI

// Mediathek in der Oberflaeche. Der Stand (Pfad, Liste, Titel, Auswahl, Fokus) liegt in `Oberflaeche`,
// damit Bedienung und Steuerung (ansicht_lesen, ansicht_navigieren) dieselbe Quelle haben. Jedes
// bedienbare Element hat eine ID wie in `AppFassade.ansicht()`.

// MARK: - Stand

/// Titel des Servers, mit Suche und Nachladen ueber den Cursor.
@Observable @MainActor
final class TitelListe {
    enum Filter: String, CaseIterable, Identifiable {
        case alle, filme, serien
        var id: String { rawValue }
        var name: String {
            switch self {
            case .alle: String(localized: "Alle")
            case .filme: String(localized: "Filme")
            case .serien: String(localized: "Serien")
            }
        }
    }

    /// Filter des Servers: Genre, Jahre, Sortierung (`GET /titel?genre=&jahr_von=&jahr_bis=&sortierung=`)
    struct Kriterien: Hashable {
        /// Wikidata-Q-ID aus `GET /genres` (oder ein Name)
        var genre: String?
        var jahrVon: Int?
        var jahrBis: Int?
        /// `name`, `jahr`, `hinzugefuegt`, `laufzeit`, mit `-` davor absteigend; nil = Reihenfolge des Katalogs
        var sortierung: String?

        static let sortierungen = ["name", "jahr", "-jahr", "hinzugefuegt", "-hinzugefuegt", "laufzeit", "-laufzeit"]

        /// Ohne Genre, Jahre und mit Namensreihenfolge zeigt die Mediathek den Katalog (Filme und Serien gruppiert)
        var aktiv: Bool { genre != nil || jahrVon != nil || jahrBis != nil || (sortierung != nil && sortierung != "name") }

        static func sortierungName(_ s: String?) -> String {
            switch s {
            case "jahr": String(localized: "Jahr, älteste zuerst")
            case "-jahr": String(localized: "Jahr, neueste zuerst")
            case "hinzugefuegt": String(localized: "Hinzugefügt, älteste zuerst")
            case "-hinzugefuegt": String(localized: "Zuletzt hinzugefügt")
            case "laufzeit": String(localized: "Laufzeit, kürzeste zuerst")
            case "-laufzeit": String(localized: "Laufzeit, längste zuerst")
            default: String(localized: "Name")
            }
        }

        /// Jahrzehnte fuer die Auswahl; `nil` = alle Jahre
        static let jahrzehnte: [Int] = [2020, 2010, 2000, 1990, 1980, 1970]

        var jahreName: String {
            switch (jahrVon, jahrBis) {
            case (nil, nil): return String(localized: "Alle Jahre")
            case (let v?, let b?) where b == v + 9 && v % 10 == 0: return String(localized: "\(String(v))er")
            case (nil, let b?): return String(localized: "bis \(String(b))")
            case (let v?, nil): return String(localized: "ab \(String(v))")
            case (let v?, let b?): return "\(v)–\(b)"
            }
        }
    }

    var suche = ""
    /// Filme, Serien oder alles (Seitenleiste bzw. Auswahl oben)
    var filter: Filter = .alle
    /// Genre, Jahre, Sortierung (Server-Filter)
    var kriterien = Kriterien()
    /// Genres des Katalogs mit Zahl der Titel (`GET /genres`, haeufigste zuerst); leer ohne Metadaten
    private(set) var genres: [Genre] = []
    /// `GET /genres` gibt es (nil: noch nicht gefragt; false: Server ohne Metadaten, 404)
    private(set) var genresDa: Bool?
    /// "Sonstiges" in der Leiste aufgeklappt (seine Einzelgenres stehen dahinter)
    var sonstigesOffen = false

    /// Knopf der Filterleiste: Familie (Server ab Sitzung 7: `GET /genres` mit `genres` je Familie), aufklappbares
    /// "Sonstiges" oder ein Einzelgenre darin; aeltere Server liefern nur Einzelgenres.
    struct GenreKnopfDaten: Identifiable, Equatable {
        enum Art { case genre, klappe, unter }
        let id: String
        let name: String
        let anzahl: Int
        let art: Art
    }

    static let sonstiges = "sonstiges"

    var genreKnoepfe: [GenreKnopfDaten] {
        var k: [GenreKnopfDaten] = []
        for g in genres {
            if g.id == Self.sonstiges, let unter = g.genres, !unter.isEmpty {
                k.append(.init(id: g.id, name: g.name, anzahl: g.anzahl, art: .klappe))
                if sonstigesOffen || unter.contains(where: { $0.id == kriterien.genre }) {
                    k += unter.map { .init(id: $0.id, name: $0.name, anzahl: $0.anzahl, art: .unter) }
                }
            } else {
                k.append(.init(id: g.id, name: g.name, anzahl: g.anzahl, art: .genre))
            }
        }
        return k
    }

    /// Name einer Familie oder eines Einzelgenres (fuer Ueberschrift und Steuerung)
    func genreName(_ id: String) -> String? {
        for g in genres {
            if g.id == id { return g.name }
            if let u = g.genres?.first(where: { $0.id == id }) { return u.name }
        }
        return nil
    }

    /// ID zu einem Namen (Familie zuerst, dann Einzelgenres), ohne Gross-/Kleinschreibung und Akzente
    func genreID(name t: String) -> String? {
        func passt(_ g: Genre) -> Bool { g.name.compare(t, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame || g.id == t }
        if let g = genres.first(where: passt) { return g.id }
        return genres.flatMap { $0.genres ?? [] }.first(where: passt)?.id
    }
    private(set) var eintraege: [TitelKurz] = []
    private(set) var weiter: Cursor?
    private(set) var gesamt: Int?
    private(set) var laedt = false
    private(set) var meldung: String?
    /// Suchtext, fuer den `eintraege` gilt (nil: noch nie geladen).
    private(set) var geladenFuer: String?
    /// Kriterien, fuer die `eintraege` gilt
    private(set) var geladenMit: Kriterien?
    /// Liste passt zu Suche und Kriterien
    var aktuell: Bool { geladenFuer == suche && geladenMit == kriterien }
    /// Fuer `.task(id:)` der Ansichten: aendert sich mit Suche und Kriterien
    var abfrageSchluessel: String { "\(suche)|\(kriterien.hashValue)" }
    /// Aktives Profil am Server (Profile.swift): eigener Zwischenspeicher je Profil, damit nach einem Wechsel nicht
    /// kurz der Katalog eines anderen Profils dasteht
    var profil: String?
    @ObservationIgnored private var abfrage = 0

    /// `eintraege` mit Folgen nach Serie zusammengefasst
    private(set) var gruppiert: [MediathekEintrag] = [] { didSet { gruppiertStand &+= 1 } }
    /// Zaehlt die Aenderungen an `gruppiert`: die Ansicht der Steuerung merkt sich ihre Elemente bis zur naechsten
    @ObservationIgnored private(set) var gruppiertStand = 0
    /// Woher der Katalog ohne Suche kommt (heute alles laden und selbst gruppieren, spaeter GET /serien)
    @ObservationIgnored var quelle: any KatalogQuelle = Startargumente.gesetzt("-katalog-ganz") ? GanzerKatalog() : SerienKatalog()
    /// Zuletzt uebernommener Katalog (Filme bzw. alle Titel und die Serien), um gleiche Antworten zu erkennen
    @ObservationIgnored private var stand: (titel: [TitelKurz], serien: [FilmhortProtokoll.Serie]?)?
    /// Der ganze Katalog, wie er vor der ersten Suche bzw. den ersten Kriterien stand (mit nachgeladenen Folgen):
    /// zurueck zum Katalog kommt er sofort von hier, statt ihn neu zu holen (Engine 33, Punkt 3: bei 10.000 Titeln
    /// 20 Seiten, 7,7 s an der Anfragegrenze, danach wartete auch die naechste Anfrage)
    @ObservationIgnored private var katalogVorSuche: (eintraege: [TitelKurz], gruppiert: [MediathekEintrag], gesamt: Int?)?
    /// Wann der ganze Katalog zuletzt vom Server kam; aelter als `katalogFrischS`: zurueck aus der Suche neu laden
    @ObservationIgnored private var katalogVomServerAm: Date?
    static let katalogFrischS: TimeInterval = 600
    /// Folgen, die gerade geladen werden (Serien-Schluessel)
    @ObservationIgnored private var folgenLaden: [String: Task<Void, Never>] = [:]
    /// Anfragen an `GET /serien/{id}/folgen` (Diagnose)
    private(set) var folgenAnfragen = 0
    /// Nachgeschlagene Titel (`GET /titel/{id}`), gemeinsam fuer Weiterschauen und Merkliste, und die laufenden Abfragen
    @ObservationIgnored private var kurzSpeicher: [String: TitelKurz] = [:]
    @ObservationIgnored private var kurzLaeuft: [String: Task<TitelKurz?, Never>] = [:]
    /// Hoechstens so viele `GET /titel/{id}` zugleich (Anfragegrenze des Servers, abgleich.md 16: vorher bis zu 60 auf
    /// einmal von Weiterschauen und Merkliste, dahinter 429 bei Merkliste und Folgen)
    static let nachschlagenGleichzeitig = 4
    /// Letzte Messung vom Server bzw. von der Platte (Zwischenspeicher beim Start)
    private(set) var messung: KatalogMessung?
    private(set) var messungPlatte: KatalogMessung?

    /// "179 Filme, 8 Serien, 627 Titel" (Server-Serien) bzw. "50 von 263" (ganzer Katalog, Suche)
    var zaehlung: String? {
        guard let g = gesamt else { return nil }
        if geladenFuer == "", geladenMit?.aktiv == false, stand?.serien != nil {
            let frei = freigabe?.aktiv == true ? gruppiert.filter { freigabe!.sichtbar($0) } : gruppiert
            let serien = frei.filter { if case .serie = $0 { true } else { false } }.count
            var teile = [String(localized: "\(frei.count - serien) Filme"), String(localized: "\(serien) Serien")]
            // Mit Altersfreigabe nicht die Titelzahl des Servers (sie zaehlt die ausgeblendeten mit)
            if freigabe?.aktiv == true { teile.append(String(localized: "\(ausgeblendet) ausgeblendet")) } else { teile.append(String(localized: "\(g) Titel")) }
            return teile.joined(separator: ", ")
        }
        return String(localized: "\(eintraege.count) von \(g)")
    }

    private func uebernehmen(_ k: Katalog, text: String) {
        eintraege = k.titel
        gruppiert = k.gruppiert
        stand = (k.titel, k.serien)
        folgenLaden = [:]
        kurzSpeicher = [:]
        weiter = nil
        gesamt = k.gesamt
        geladenFuer = text
        geladenMit = Kriterien()
        meldung = nil
    }

    private static func protokoll(_ m: KatalogMessung) {
        if Startargumente.diagnose || Startargumente.gesetzt("-steuerung-port") { Startargumente.log("KATALOG \(m.text)") }
    }

    /// Startseite ist der Bereich der Mediathek (Engine 51; gesetzt von `Oberflaeche.bereich`)
    var startSichtbar = true
    /// Format-Chip der Bibliothek (nil = alle); filtert `sichtbar` nach der bekannten Formatklasse
    var formatFilter: TechnikAbzeichen.Format?
    /// Formatklasse je Titel, soweit die App sie kennt (geladene Titel; DVD aus `umwandlung`), gesetzt von `Oberflaeche`
    @ObservationIgnored var formatVon: ((TitelKurz) -> TechnikAbzeichen.Format?)?
    /// Hat der Titel eine Fassung im Format des Chips (gesetzt von `Oberflaeche`)
    @ObservationIgnored var passtFormat: ((TitelKurz, TechnikAbzeichen.Format) -> Bool)?
    /// Reihen "Weiterschauen" und "Merkliste" (Startseite): nur ohne Suche, Filter und Kriterien
    var zeigtWeiterschauen: Bool { startSichtbar && suche.isEmpty && filter == .alle && !kriterien.aktiv }

    /// Altersfreigabe (gesetzt von `Oberflaeche`)
    @ObservationIgnored var freigabe: Altersfreigabe?

    /// Gruppiert, nach `filter` und ohne Titel ueber der Altersfreigabe
    var sichtbar: [MediathekEintrag] {
        let frei = freigabe.map { f in f.aktiv ? gruppiert.filter { f.sichtbar($0) } : gruppiert } ?? gruppiert
        let gefiltert: [MediathekEintrag]
        switch filter {
        case .alle: gefiltert = frei
        case .filme: gefiltert = frei.filter { if case .titel = $0 { true } else { false } }
        case .serien: gefiltert = frei.filter { if case .serie = $0 { true } else { false } }
        }
        guard let ff = formatFilter, !startSichtbar else { return gefiltert }
        return gefiltert.filter { if case .titel(let t) = $0 { passtFormat?(t, ff) ?? (formatVon?(t) == ff) } else { false } }
    }

    /// Wegen der Altersfreigabe ausgeblendete Eintraege der Liste
    var ausgeblendet: Int {
        guard let f = freigabe, f.aktiv else { return 0 }
        return gruppiert.filter { !f.sichtbar($0) }.count
    }

    func serie(_ id: String) -> Serie? {
        for e in gruppiert { if case .serie(let s) = e, s.id == id { return s } }
        return nil
    }

    /// Folgen einer Server-Serie laden (`GET /serien/{id}/folgen`), wenn sie noch fehlen; die Folgen kommen in die Serie
    /// und in `eintraege` (fuer Weiterschauen und Detailseite). Gleichzeitige Aufrufe warten auf dieselbe Anfrage.
    /// Titel, die (noch) nicht in der Liste stehen, einzeln nachschlagen: aus dem Zwischenspeicher, sonst
    /// `GET /titel/{id}` in Gruppen zu `nachschlagenGleichzeitig`; eine laufende Abfrage desselben Titels wird geteilt.
    func nachschlagen(_ ids: [String], _ server: ServerVerbindung) async -> [String: TitelKurz] {
        var r: [String: TitelKurz] = [:]
        var offen: [String] = []
        for id in ids {
            if let k = kurzSpeicher[id] { r[id] = k } else if !offen.contains(id) { offen.append(id) }
        }
        var i = 0
        while i < offen.count {
            let teil = offen[i..<min(i + Self.nachschlagenGleichzeitig, offen.count)]
            let aufgaben = teil.map { id -> (String, Task<TitelKurz?, Never>) in
                if let t = kurzLaeuft[id] { return (id, t) }
                let t = Task { @MainActor () -> TitelKurz? in
                    guard let t = try? await server.titel(id) else { return nil }
                    return TitelKurz(id: id, art: t.art, titel: t.identitaet.titel, jahr: t.identitaet.jahr, status: t.identitaet.status,
                                     serie: t.identitaet.serie, laufzeitSoll: t.identitaet.laufzeitSoll, verfuegbar: true)
                }
                kurzLaeuft[id] = t
                return (id, t)
            }
            for (id, t) in aufgaben {
                let k = await t.value
                if kurzLaeuft[id] == t { kurzLaeuft[id] = nil }
                if let k { r[id] = k; kurzSpeicher[id] = k }
            }
            i += teil.count
        }
        return r
    }

    func folgen(_ schluessel: String, _ server: ServerVerbindung) async {
        guard let s = serie(schluessel), s.folgenFehlen, let id = s.server?.id else { return }
        if let t = folgenLaden[schluessel] { await t.value; return }
        let nr = abfrage
        let t = Task { @MainActor in
            self.folgenAnfragen += 1
            guard let f = try? await server.folgen(serie: id), nr == self.abfrage else { return }
            guard let i = self.gruppiert.firstIndex(where: { $0.id == "serie:\(schluessel)" }), case .serie(var neu) = self.gruppiert[i] else { return }
            neu.folgen = f.sorted { ($0.serie?.staffel ?? 0, $0.serie?.folge ?? 0) < ($1.serie?.staffel ?? 0, $1.serie?.folge ?? 0) }
            self.gruppiert[i] = .serie(neu)
            let da = Set(self.eintraege.map(\.id))
            self.eintraege += f.filter { !da.contains($0.id) }
        }
        folgenLaden[schluessel] = t
        await t.value
        if folgenLaden[schluessel] == t { folgenLaden[schluessel] = nil }
    }

    /// Nach einem Stapel (Serienansicht): Folgen mit Auftrag als wartend fuehren, ohne die Serie neu zu laden
    func setzeUmwandlung(_ ids: Set<String>, _ stand: Umwandlungsstand) {
        guard !ids.isEmpty else { return }
        Self.umwandlung(ids, stand, &eintraege, &gruppiert)
        // Auch im gemerkten Katalog (Rueckweg aus der Suche)
        if var v = katalogVorSuche {
            Self.umwandlung(ids, stand, &v.eintraege, &v.gruppiert)
            katalogVorSuche = v
        }
    }

    private static func umwandlung(_ ids: Set<String>, _ stand: Umwandlungsstand, _ eintraege: inout [TitelKurz],
                                   _ gruppiert: inout [MediathekEintrag]) {
        for i in eintraege.indices where ids.contains(eintraege[i].id) { eintraege[i].umwandlung = stand }
        for i in gruppiert.indices {
            guard case .serie(var s) = gruppiert[i], s.folgen.contains(where: { ids.contains($0.id) }) else { continue }
            for j in s.folgen.indices where ids.contains(s.folgen[j].id) { s.folgen[j].umwandlung = stand }
            gruppiert[i] = .serie(s)
        }
    }

    /// Der Katalog hat sich am Server geaendert (Zuordnung, Server wieder da): der gemerkte Katalog der Suche zeigt sich
    /// beim Rueckweg zwar sofort, wird dann aber neu geholt
    func katalogVeraltet() { katalogVomServerAm = nil }

    func leeren() {
        abfrage += 1
        stand = nil
        katalogVorSuche = nil
        katalogVomServerAm = nil
        folgenLaden = [:]
        kurzSpeicher = [:]
        eintraege = []
        gruppiert = []
        weiter = nil
        gesamt = nil
        geladenFuer = nil
        geladenMit = nil
        genres = []
        genresDa = nil
        sonstigesOffen = false
        meldung = nil
        laedt = false
    }

    /// `GET /genres` in der Sprache der App; ohne Metadaten (404, aelterer Server) bleibt die Leiste weg.
    func ladeGenres(_ server: ServerVerbindung) async {
        do {
            genres = try await server.genres()
            genresDa = true
        } catch let f as SteuerFehler where f.status == 404 {
            genres = []
            genresDa = false
        } catch {
            Startfolge.nochmal("genres", nach: error) { [weak self] in
                guard let self, self.genresDa == nil else { return }
                await self.ladeGenres(server)
            }
        }
    }

    /// Mit Suchtext oder Kriterien: seitenweise vom Server (`GET /titel?suche=`), in seiner Reihenfolge
    var istSuche: Bool { !suche.isEmpty || kriterien.aktiv }

    /// Zahlen der Suche beim Tippen (diagnose_lesen `suche`): Anfragen, abgebrochene, hoechstens gleichzeitig im Flug
    struct SuchZahlen: Equatable {
        var anfragen = 0
        /// davon weitere Seiten derselben Suche (Ende der Liste sichtbar, etwa wenn Folgen zu wenigen Serien-Kacheln
        /// zusammenfallen), keine neue Eingabe
        var nachgeladen = 0
        var abgebrochen = 0
        var imFlug = 0
        var hoechstensImFlug = 0
        var letzteMs: Double?
        var letzterText: String?
        var letzteTreffer: Int?
    }
    private(set) var suchZahlen = SuchZahlen()
    /// Laufende Suche und wofuer (`abfrageSchluessel`): hoechstens eine Anfrage im Flug
    @ObservationIgnored private var suchAufgabe: Task<Void, Never>?
    @ObservationIgnored private var suchSchluessel: String?

    /// Erste Seite fuer `suche` und `kriterien`, wenn sie noch nicht geladen ist. Laeuft schon eine (Erststart und
    /// Ansicht zugleich), wird sie abgewartet statt den Katalog ein zweites Mal zu holen.
    func ladeWennNoetig(_ server: ServerVerbindung) async {
        if istSuche { await sucheLaden(server); return }
        // Zurueck zum Katalog: eine laufende Suche braucht niemand mehr
        if let s = suchAufgabe { s.cancel(); suchAufgabe = nil; suchSchluessel = nil }
        if let t = laedtWennNoetig { await t.value; return }
        let t = Task { @MainActor in
            if !self.aktuell { await self.lade(server, neu: true) }
            // Genres und Altersfreigabe sind nachrangig: beim Start nach dem Kern (Startfolge), sonst gleich
            if Startfolge.kernFertig {
                if self.genresDa == nil { await self.ladeGenres(server) }
                await self.freigabe?.ladeWennNoetig(server)
            } else {
                // Beide unabhaengig: die Altersfreigabe wartete bisher auf das Ende der Genres (Befund 74f4bb5: +3639 ms)
                Task { @MainActor in
                    await Startfolge.nachrangig("genres")
                    if self.genresDa == nil { await self.ladeGenres(server) }
                }
                Task { @MainActor in
                    await Startfolge.nachrangig("altersfreigabe")
                    await self.freigabe?.ladeWennNoetig(server)
                }
            }
        }
        laedtWennNoetig = t
        await t.value
        if laedtWennNoetig == t { laedtWennNoetig = nil }
    }
    @ObservationIgnored private var laedtWennNoetig: Task<Void, Never>?

    /// Suche (beim Tippen): hoechstens eine Anfrage im Flug. Dieselbe Abfrage laeuft schon (Ansicht und Steuerung
    /// zugleich): mitwarten. Eine andere: die alte abbrechen (`URLSession` bricht die Anfrage ab) und ihr Ende abwarten,
    /// dann neu. Wird der Aufrufer abgebrochen (`.task(id:)` der Ansicht bei jedem Tastendruck), bricht die Anfrage sofort
    /// ab, sobald sich der Suchtext geaendert hat, nicht erst nach der Verzoegerung von 250 ms.
    func sucheLaden(_ server: ServerVerbindung, neu: Bool = true) async {
        if neu, aktuell { return }
        // Nachladen gehoert zur geladenen Abfrage und nur, wenn es weitere Seiten gibt. Sonst brach es eine neue Suche ab:
        // auf tvOS steht nach dem Setzen der Suche kurz noch die ganze Mediathek, ihre letzte Kachel erscheint und
        // fragte "weiter" an, das die laufende Suche abbrach (SucheTests tvOS: die Steuerung meldete die alte Liste)
        if !neu, !aktuell || weiter == nil { return }
        let schluessel = abfrageSchluessel + (neu ? "" : "|weiter")
        let aufgabe: Task<Void, Never>
        if let t = suchAufgabe, suchSchluessel == schluessel {
            aufgabe = t
        } else {
            let alt = suchAufgabe
            alt?.cancel()
            aufgabe = Task { @MainActor in
                await alt?.value
                guard !Task.isCancelled else { return }
                await self.lade(server, neu: neu)
            }
            suchAufgabe = aufgabe
            suchSchluessel = schluessel
        }
        await withTaskCancellationHandler {
            await aufgabe.value
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.suchSchluessel == schluessel, self.abfrageSchluessel + (neu ? "" : "|weiter") != schluessel else { return }
                aufgabe.cancel()
            }
        }
        if suchAufgabe == aufgabe { suchAufgabe = nil; suchSchluessel = nil }
    }

    func lade(_ server: ServerVerbindung, neu: Bool) async {
        if !neu, weiter == nil { return }
        abfrage += 1
        let nr = abfrage, text = suche, krit = kriterien
        laedt = true
        defer { if nr == abfrage { laedt = false } }
        do {
            // Ohne Suche der ganze Katalog ueber die `KatalogQuelle` (Folgen einer Serie stehen verstreut, gruppieren
            // geht nur ueber alles), vorher sofort der Stand von der Platte. Mit Suche seitenweise.
            if text.isEmpty, !krit.aktiv, neu, let adresse = server.schluessel {
                // Zurueck aus Suche oder Kriterien: der Katalog von vorher sofort; frisch genug, dann ohne Server
                if let v = katalogVorSuche {
                    katalogVorSuche = nil
                    eintraege = v.eintraege
                    gruppiert = v.gruppiert
                    gesamt = v.gesamt
                    weiter = nil
                    geladenFuer = text
                    geladenMit = krit
                    meldung = nil
                    if let am = katalogVomServerAm, Date().timeIntervalSince(am) < Self.katalogFrischS { return }
                }
                let platte = KatalogPlatte(server: adresse + (profil.map { "#" + $0 } ?? ""))
                if eintraege.isEmpty, let k = await platte.lesen(), nr == abfrage, eintraege.isEmpty {
                    uebernehmen(k, text: text)
                    messungPlatte = k.messung
                    Self.protokoll(k.messung)
                }
                var k = try await quelle.laden(server)
                guard nr == abfrage else { return }
                katalogVomServerAm = Date()
                k.messung.platteMs = await platte.schreiben(k) ?? -1
                guard nr == abfrage else { return }
                // Uebernehmen, wenn sich der Katalog geaendert hat oder zuletzt Suchtreffer angezeigt wurden
                // (sonst bliebe nach dem Leeren der Suche die Trefferliste stehen)
                let warSuche = geladenFuer.map { !$0.isEmpty } ?? false || geladenMit?.aktiv == true
                if warSuche || stand.map({ $0.titel != k.titel || $0.serien != k.serien }) ?? true {
                    uebernehmen(k, text: text)
                } else {
                    geladenFuer = text; geladenMit = krit; meldung = nil
                }
                messung = k.messung
                Self.protokoll(k.messung)
                return
            }
            suchZahlen.anfragen += 1
            if !neu { suchZahlen.nachgeladen += 1 }
            suchZahlen.imFlug += 1
            suchZahlen.hoechstensImFlug = max(suchZahlen.hoechstensImFlug, suchZahlen.imFlug)
            let beginn = Date()
            let s: ServerVerbindung.Seite
            do {
                defer { suchZahlen.imFlug -= 1 }
                s = try await server.titelSeite(suche: text, nach: neu ? nil : weiter, grenze: 100, kriterien: krit)
            }
            // Server-Reihenfolge (Guete, `treffer_grund`) bleibt: kein eigenes Nachsortieren; Folgen einer Serie stehen
            // gesammelt dort, wo die beste Folge stand (`MediathekEintrag.gruppiere`)
            let alle = neu ? s.eintraege : eintraege + s.eintraege
            suchZahlen.letzteMs = (Date().timeIntervalSince(beginn) * 10000).rounded() / 10
            suchZahlen.letzterText = text
            suchZahlen.letzteTreffer = s.gesamt ?? alle.count
            guard nr == abfrage else { return }
            // Der ganze Katalog steht noch da (erste Suche bzw. erste Kriterien): fuer den Rueckweg merken
            if geladenFuer == "", geladenMit?.aktiv == false, !gruppiert.isEmpty {
                katalogVorSuche = (eintraege, gruppiert, gesamt)
            }
            eintraege = alle
            gruppiert = MediathekEintrag.gruppiere(alle)
            weiter = s.weiter
            gesamt = s.gesamt
            geladenFuer = text
            geladenMit = krit
            meldung = nil
        } catch {
            // Abgebrochen (neue Eingabe): still, die neue Anfrage folgt
            if error is CancellationError || Task.isCancelled { suchZahlen.abgebrochen += 1; return }
            guard nr == abfrage else { return }
            // Server weg, Stand von der Platte steht: keine Fehlermeldung, die Leiste sagt es (VerbindungsWaechter)
            let weg = (error as? SteuerFehler)?.istVerbindungsfehler == true && !eintraege.isEmpty
            meldung = weg ? nil : Fehlertext.anzeige(error)
            // Beim Start an der Anfragegrenze gescheitert: einmal nachladen (der Stand von der Platte bleibt solange)
            if neu, text.isEmpty, !krit.aktiv {
                Startfolge.nochmal("katalog", nach: error) { [weak self] in
                    guard let self, !self.aktuell else { return }
                    await self.lade(server, neu: true)
                }
            }
        }
    }
}

/// Ein geoeffneter Titel mit Fassungen und Wiedergabestand des Servers.
@Observable @MainActor
final class TitelStand {
    let id: String
    let kurz: TitelKurz?
    private(set) var titel: Titel?
    private(set) var stand: Fortschritt?
    private(set) var meldung: String?
    var meldungBeimSpielen: String?
    /// Kapitel je Fassung (GET /dateien/{id}/kapitel), leer wenn der Server keine liefert
    private(set) var kapitel: [String: [FilmhortProtokoll.Kapitel]] = [:]
    var zuordnungMeldung: String?
    var zuordnungArbeitet = false
    /// Letzte eigene Aenderung der Zuordnung, solange sie sich zuruecknehmen laesst (Zuordnung.swift)
    var zuordnungRueckgaengig: ZuordnungsSchritt?
    /// Zeitpunkt der letzten eigenen Aenderung (Titel und Pruefliste sind dann frisch; der Nachzug laesst sie aus)
    @ObservationIgnored var eigeneAenderungAm: Date?
    /// Formular "Zuordnung ändern" (Suchbegriff, Jahr, Film oder Folge) ist offen; Eingabe und Fehler darin (die Ansicht
    /// und die Steuerung teilen sie)
    var zuordnungAendernOffen = false
    var zuordnungEingabe = ZuordnungsEingabe()
    var zuordnungEingabeFehler: String?
    /// Suchbegriff geaendert: neue Kandidaten kommen erst mit dem naechsten Abgleich des Servers
    var zuordnungWartetAufAbgleich = false

    init(id: String, kurz: TitelKurz?) {
        self.id = id
        self.kurz = kurz
    }

    var ueberschrift: String { titel.map(TitelAnsicht.ueberschrift) ?? kurz?.titel ?? id }
    /// Kopf der Seite: Folgentitel und "Serie · S01E02" (TitelAnsicht.kopf), vor dem Laden aus dem Eintrag der Liste
    var kopf: TitelAnsicht.Kopf {
        if let titel { return TitelAnsicht.kopf(titel) }
        return TitelAnsicht.kopf(serie: kurz?.serie, folgentitel: nil, sonst: ueberschrift)
    }

    /// Laufendes Laden (Ansicht und Steuerung oeffnen dieselbe Seite zugleich: eine Abfrage) und wann der Stand kam
    @ObservationIgnored private var laedt: Task<Void, Never>?
    @ObservationIgnored private var standUm: Date?

    /// Titel kam aus dem Zwischenspeicher (Server war nicht erreichbar)
    private(set) var ausZwischenspeicher = false

    /// Beim naechsten Oeffnen frisch holen (Server wieder da)
    func veraltet() { ausZwischenspeicher = true }

    func ladeWennNoetig(_ server: ServerVerbindung) async {
        if let t = laedt { await t.value; return }
        // Nicht verfuegbar gewesen: beim naechsten Oeffnen frisch nachsehen (Datei wieder da?); ebenso nach dem Zwischenspeicher
        guard titel == nil || nichtVerfuegbar != nil || ausZwischenspeicher else { return }
        let t = Task { @MainActor in
            let platte = AntwortPlatte.fuer(server)
            do {
                let t = try await server.titel(self.id)
                self.titel = t
                self.ausZwischenspeicher = false
                // Prozessor fuer die Groessen der Fassungen vorwaermen, solange man die Detailseite liest
                GlaettungsDienst.geteilt.vorwaermen(t.fassungen)
                platte?.schreiben(t, "titel-" + self.id)
                // Nicht erreichbar, Grund unbekannt (direkt geoeffnet, die Liste nannte ihn noch nicht): einmal nachsehen
                if self.nichtVerfuegbar == "" {
                    await Verfuegbarkeit.grundNachladen(server)
                    self.grundGeladen += 1
                }
                if case .stand(let s) = try await server.fortschritt(self.id) { self.stand = s }
                self.standUm = Date()
                self.meldung = nil
            } catch let f as SteuerFehler where f.istVerbindungsfehler {
                // Server weg: die Detailseite aus dem letzten Stand (die Leiste sagt, dass er nicht erreichbar ist)
                if self.titel == nil, let alt = platte?.lesen(Titel.self, "titel-" + self.id) {
                    self.titel = alt
                    self.ausZwischenspeicher = true
                }
                self.meldung = self.titel == nil ? Fehlertext.anzeige(f) : nil
            } catch {
                self.meldung = Fehlertext.anzeige(error)
            }
        }
        laedt = t
        await t.value
        laedt = nil
    }

    /// Nur der Titel, ohne Stand (Startseite: Kopf, Karten Weiterschauen, Abzeichen): erst von der Platte (sofort, auch ohne
    /// Server), dann einmal vom Server; hoechstens zwei zugleich (`kopfStaffel`), damit die Startseite die Anfragegrenze
    /// nicht fuer Katalog und Weiterschauen aufbraucht. Ein offenes `ladeWennNoetig` wird abgewartet.
    func ladeKopf(_ server: ServerVerbindung) async {
        if let t = laedt { await t.value; return }
        guard titel == nil, !kopfGeladen else { return }
        kopfGeladen = true
        if let alt = AntwortPlatte.fuer(server)?.lesen(Titel.self, "titel-" + id) {
            titel = alt
            ausZwischenspeicher = true
        }
        await Self.kopfStaffel.betreten()
        defer { Task { await Self.kopfStaffel.verlassen() } }
        guard let t = try? await server.titel(id) else { return }
        if titel != t { titel = t }
        ausZwischenspeicher = false
        AntwortPlatte.fuer(server)?.schreiben(t, "titel-" + id)
    }
    @ObservationIgnored private var kopfGeladen = false
    nonisolated static let kopfStaffel = Staffel(grenze: 2)

    /// Titel neu holen (nach einer Aenderung der Zuordnung)
    /// `true`, wenn der Titel frisch vom Server kam. Ein gleicher Titel wird nicht neu zugewiesen: die Zuweisung allein
    /// zeichnete die Seite neu (Nachzug nach dem Ereignis der eigenen Aenderung), gerade wenn man weiterdrueckt.
    @discardableResult
    func neuLaden(_ server: ServerVerbindung) async -> Bool {
        if ausZwischenspeicher || titel == nil { await ladeWennNoetig(server); return titel != nil && !ausZwischenspeicher }
        guard let t = try? await server.titel(id) else { return false }
        if titel != t { titel = t }
        AntwortPlatte.fuer(server)?.schreiben(t, "titel-" + id)
        return true
    }

    @ObservationIgnored private var kapitelLaedt = Set<String>()

    func ladeKapitel(_ server: ServerVerbindung) async {
        for f in titel?.fassungen ?? [] where kapitel[f.id] == nil && !kapitelLaedt.contains(f.id) {
            kapitelLaedt.insert(f.id)
            kapitel[f.id] = await server.kapitel(f.id) ?? []
            kapitelLaedt.remove(f.id)
        }
    }

    /// Stand neu holen (nach der Wiedergabe ist er sonst veraltet); Fehler aendern nichts.
    func standAktualisieren(_ server: ServerVerbindung) async {
        // Eben erst mit dem Titel geholt: nicht gleich noch einmal (abgleich.md 16)
        if let u = standUm, Date().timeIntervalSince(u) < 2 { return }
        guard titel != nil, let a = try? await server.fortschritt(id) else { return }
        standUm = Date()
        switch a {
        case .stand(let s): stand = s
        case .keiner: stand = nil
        case .nichtUnterstuetzt: break
        }
    }

    /// Fassungen fuer die Detailseite: die mit Stand (Weiterschauen) zuerst, sonst in der Reihenfolge des Servers. So
    /// steht Weiterschauen oben, auch wenn der Server die Fassung mit dem Stand nicht als erste nennt (Titel mit MKV und
    /// Abbild); tvOS kann den Fokus nicht auf noch nicht erzeugte Zeilen weiter unten legen. Ohne MPEG-2 steht die
    /// umgewandelte Fassung einer DVD vor dem Original (`DVDFassung.reihenfolge`).
    var fassungen: [Datei] {
        let alle = DVDFassung.reihenfolge(titel?.fassungen ?? [])
        return alle.filter { weiterAb($0.id) != nil } + alle.filter { weiterAb($0.id) == nil }
    }

    /// Gewaehlte Fassung der Detailseite (Fassungswahl, Engine 51); nil = die erste von `fassungen`
    var gewaehlt: String? { didSet { if gewaehlt != oldValue { kapitelOffen = false } } }
    /// Kapitelliste der gewaehlten Fassung aufgeklappt (Knopf "Kapitel" im Kopf)
    var kapitelOffen = false
    var gewaehlteFassung: Datei? {
        let alle = fassungen
        return alle.first { $0.id == gewaehlt } ?? alle.first
    }

    /// Nicht abspielbar: Grund (`verfuegbar_grund`, "" = unbekannt), sonst nil (Verfuegbarkeit.swift)
    var nichtVerfuegbar: String? {
        _ = grundGeladen
        return Verfuegbarkeit.grund(titel: titel, kurz: kurz)
    }
    /// Zaehlt nachgeladene Gruende (der Zwischenspeicher in `Verfuegbarkeit` wird nicht beobachtet)
    private var grundGeladen = 0

    /// DVD, die auf diesem Geraet erst umgewandelt werden muss (Karte in der Detailseite); nil am Mac oder wenn die
    /// Fassung "umgewandelt" schon da ist
    var umwandeln: Datei? { DVDFassung.mussUmwandeln(titel?.fassungen ?? []) }

    /// Wiedergabestand fuer eine Fassung (ohne datei_id gilt er fuer alle). Umwandlung und Original teilen ihn: die
    /// Umwandlung hat dieselben Zeiten (DVD am Mac angefangen, am Apple TV in der umgewandelten Fassung weiter).
    func stand(fuer datei: String) -> Fortschritt? {
        guard let s = stand else { return nil }
        if s.dateiId == nil || s.dateiId == datei { return s }
        let alle = titel?.fassungen ?? []
        let a = alle.first { $0.id == datei }, b = alle.first { $0.id == s.dateiId }
        if let a, let b, (a.abgeleitetVon == b.id && DVDFassung.istUmgewandelt(a, in: alle))
            || (b.abgeleitetVon == a.id && DVDFassung.istUmgewandelt(b, in: alle)) { return s }
        return nil
    }

    /// Weiterschauen lohnt sich: nicht zu Ende gesehen und mehr als 5 s.
    func weiterAb(_ datei: String) -> Double? {
        guard let s = stand(fuer: datei), !s.gesehen, s.position > 5 else { return nil }
        return s.position
    }
}

/// Abspielen einer Fassung vom Server: fuer den Knopf und fuer `ansicht_navigieren aktivieren abspielen:<datei>`.
@MainActor
enum MediathekAbspielen {
    /// Ueber `/wiedergabe/aushandeln` (URL mit `zugang`, Einschraenkungen), Rueckfall auf den Stream der Fassung.
    static func spiele(titel t: String, datei f: String?, ab: Double?, server: ServerVerbindung, sitzung: Sitzung,
                       engine: PlaybackEngine, einstellungen: AppEinstellungen) async throws {
        try await Altersfreigabe.pruefeAbspielen(t, server: server)
        let sprachen = [einstellungen.tonsprache].filter { !$0.isEmpty }
        let z: ServerVerbindung.Abspielziel
        do {
            z = try await server.abspielAdresse(titel: t, datei: f, geraet: AppFassade.geraetFuerAushandeln, sprachen: sprachen,
                                                glaettung: engine.glaettungGewuenscht)
        } catch {
            throw Verfuegbarkeit.meldung(error, titel: t)
        }
        print("MEDIATHEK \(t) \(z.wahl)")
        sitzung.fassungsWahl = z.wahl
        sitzung.oeffnen(z.url, engine: engine, autoplay: true, kopf: z.kopf, netz: z.sitzung, position: ab,
                        audiosprache: einstellungen.tonsprache, untertitelsprache: einstellungen.untertitelsprache, playlist: z.playlist,
                        datei: z.dateiID ?? f, anzeige: z.anzeige, untertitelAngebot: z.untertitel, hls: z.hls,
                        begleitton: z.begleitton)
        // Der FortschrittMelder (Mediathek.swift) haengt an diesen beiden.
        sitzung.titelID = t
        sitzung.dateiID = z.dateiID ?? f
        sitzung.speicherortID = z.speicherort
        sitzung.versagteOrte = []
        sitzung.ortWechsel = nil
    }

    /// Nach einem Fehler der Engine: liegt dieselbe Datei an einem anderen erreichbaren Speicherort (Hardlink, Kopie,
    /// Umzug zwischen Quellen), dort an derselben Stelle weiter. Titel und Datei bleiben gleich, also auch der
    /// Wiedergabestand am Server (der Melder meldet nur Positionen > 0, der Fehler loescht nichts). Jeder Ort wird je
    /// Wiedergabe hoechstens einmal versucht; ohne Ausweichort bleibt der Fehler stehen.
    @discardableResult
    static func ortWechseln(position: Double, server: ServerVerbindung, sitzung: Sitzung, engine: PlaybackEngine,
                            einstellungen: AppEinstellungen) async -> Bool {
        guard let t = sitzung.titelID, let f = sitzung.dateiID, case .failed(let grund) = engine.state,
              Self.ortsabhaengig(grund) else { return false }
        let alt = sitzung.speicherortID
        var versagt = sitzung.versagteOrte
        guard let datei = try? await server.datei(f) else { return false }
        // Unbekannt, von wo gelesen wurde: der Server nimmt den schnellsten erreichbaren, also den ersten erreichbaren
        let bisher = alt ?? datei.speicherorte.first { $0.erreichbar }?.id
        if let bisher { versagt.insert(bisher) }
        guard let neu = datei.speicherorte.first(where: { $0.erreichbar && !versagt.contains($0.id) }),
              var z = try? server.streamZiel(datei: f, speicherort: neu.id) else {
            sitzung.versagteOrte = versagt
            sitzung.ortWechsel = "kein anderer erreichbarer Speicherort fuer \(f) (\(grund))"
            Startargumente.log("ORTWECHSEL \(sitzung.ortWechsel!)")
            return false
        }
        // Playlist (Blu-ray/DVD-Titel) wie beim Aushandeln aus der Technik der Datei
        z.playlist = datei.technik.playlist.flatMap { p in
            p.name.lowercased().hasSuffix(".mpls") ? p.name : p.name.lowercased().hasPrefix("titel-") ? String(p.nummer) : nil
        }
        z.anzeige = ServerVerbindung.anzeige(datei)
        let ab = position > 5 ? position : nil
        let text = "\(f) von \(bisher ?? "?") nach \(neu.id) (\(Speicherorte.name(neu))) bei \(Zeit.text(ab ?? 0)), weil: \(grund)"
        Startargumente.log("ORTWECHSEL \(text)")
        sitzung.oeffnen(z.url, engine: engine, autoplay: true, kopf: z.kopf, netz: z.sitzung, position: ab,
                        audioSpur: engine.selectedAudioTrack, audiosprache: einstellungen.tonsprache,
                        untertitelsprache: einstellungen.untertitelsprache, playlist: z.playlist, datei: f,
                        anzeige: z.anzeige)
        sitzung.titelID = t
        sitzung.dateiID = f
        sitzung.speicherortID = neu.id
        sitzung.versagteOrte = versagt
        sitzung.ortWechsel = text
        return true
    }
}

extension MediathekAbspielen {
    /// Fehler, die ein anderer Speicherort beheben kann (Lesen, Netz, HTTP); nicht: Decoder, Format, fehlende Spur
    static func ortsabhaengig(_ grund: String) -> Bool {
        let g = grund.lowercased()
        return !["nicht spielbar", "umwandler", "decoder", "keine abspielbare spur", "video:", "spulen:"].contains { g.contains($0) }
    }
}

/// Anzeige der Speicherorte einer Fassung
@MainActor
enum Speicherorte {
    /// "mediathek: Miami Vice (2006).iso" (Quelle ohne "qu-", der Server hat keine Namen fuer Quellen)
    static func name(_ o: Speicherort) -> String {
        let q = o.quelleId.hasPrefix("qu-") ? String(o.quelleId.dropFirst(3)) : o.quelleId
        return "\(q): \(o.pfad)"
    }

    /// Zustand eines Ortes fuer die laufende bzw. naechste Wiedergabe
    static func zustand(_ o: Speicherort, datei: Datei, sitzung: Sitzung) -> String {
        let ausweich = String(localized: "Ausweichort")
        if !o.erreichbar { return String(localized: "nicht erreichbar") }
        if sitzung.dateiID == datei.id, sitzung.spielt {
            if let a = sitzung.speicherortID { return a == o.id ? String(localized: "spielt") : ausweich }
            return datei.speicherorte.first(where: \.erreichbar)?.id == o.id ? String(localized: "spielt (vom Server gewählt)") : ausweich
        }
        return datei.speicherorte.first(where: \.erreichbar)?.id == o.id ? String(localized: "Server wählt diesen") : ausweich
    }
}

// MARK: - Fokus und Auswahl

/// ID, Fokus und Hervorhebung eines Elements. Die ID ist dieselbe wie in `ansicht_lesen`.
private struct Steuerbar: ViewModifier {
    @Environment(Oberflaeche.self) private var oberflaeche
    let id: String
    let fokus: FocusState<String?>.Binding

    func body(content: Content) -> some View {
        content
            .focused(fokus, equals: id)
            .listRowBackground(oberflaeche.auswahl == id ? Self.markierung : nil)
            .kennung(id)
    }

    /// Hintergrund der ausgewaehlten Zeile. iOS: so hell, dass Knopftext in der Akzentfarbe ueber 5:1 behaelt.
    #if os(iOS)
    static let markierung = Color.akzent.opacity(0.08)
    #else
    static let markierung = Color.accentColor.opacity(0.25)
    #endif
}

/// Gleicht den @FocusState einer Ansicht mit der Oberflaeche ab: der echte Fokus geht nach
/// `oberflaeche.fokus` (ansicht_lesen), ein Fokus-Wunsch der Steuerung (`fokusZiel`) in den FocusState.
private struct FokusAbgleich: ViewModifier {
    @Environment(Oberflaeche.self) private var oberflaeche
    let fokus: FocusState<String?>.Binding

    func body(content: Content) -> some View {
        content
            .onChange(of: fokus.wrappedValue) { _, neu in
                if let neu { oberflaeche.fokus = neu; Lebenslauf.fokus(); Fluessigkeit.geteilt.fokusGewechselt(neu) }
            }
            .onChange(of: oberflaeche.fokusZiel) { _, neu in
                // Kurz warten: Listen scrollen erst zur Zeile (ScrollViewReader), vorher ist sie nicht fokussierbar.
                guard let neu else { return }
                Task {
                    // Mehrmals: waehrend die Liste rollt, verwirft tvOS einen Fokus auf noch nicht erzeugte Zeilen.
                    for ms in [80, 250, 500] {
                        try? await Task.sleep(for: .milliseconds(ms))
                        guard oberflaeche.fokusZiel == neu else { return }
                        if fokus.wrappedValue == neu { return }
                        fokus.wrappedValue = neu
                    }
                }
            }
            .onAppear {
                if let z = oberflaeche.fokusZiel { fokus.wrappedValue = z }
            }
    }
}

extension View {
    func steuerbar(_ id: String, fokus: FocusState<String?>.Binding) -> some View {
        modifier(Steuerbar(id: id, fokus: fokus))
    }

    func fokusAbgleich(_ fokus: FocusState<String?>.Binding) -> some View {
        modifier(FokusAbgleich(fokus: fokus))
    }

    /// Mac: Esc geht einen Schritt zurueck (Detail- und Serienseite); sonst nichts.
    func escZurueck() -> some View {
        modifier(EscZurueck())
    }
}

private struct EscZurueck: ViewModifier {
    @Environment(Oberflaeche.self) private var oberflaeche

    func body(content: Content) -> some View {
        #if os(macOS)
        content.background {
            // Unsichtbarer Knopf: das Tastenkuerzel gilt im ganzen Fenster, solange die Seite oben liegt
            Button("Zurück") { if !oberflaeche.pfad.isEmpty { oberflaeche.pfad.removeLast() } }
                .keyboardShortcut(.escape, modifiers: [])
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        #else
        content
        #endif
    }
}

// MARK: - Einstieg und Ziele

/// "Demo ansehen" (ID `demo`): eingebauter Demo-Katalog ohne Server (DemoModus.swift, App Review Richtlinie 2.1)
struct DemoKnopf: View {
    @Environment(ServerVerbindung.self) private var server
    @Environment(Oberflaeche.self) private var oberflaeche
    let fokus: FocusState<String?>.Binding
    @State private var arbeitet = false
    @State private var fehler: String?

    var body: some View {
        Button {
            arbeitet = true
            Task {
                defer { arbeitet = false }
                do {
                    try await DemoModus.starten(server)
                    fehler = nil
                    oberflaeche.mediathekLeeren()
                    oberflaeche.pfad = [.mediathek]
                } catch {
                    fehler = (error as? SteuerFehler)?.meldung ?? error.localizedDescription
                }
            }
        } label: {
            Label("Demo ansehen", systemImage: "play.rectangle.on.rectangle")
        }
        .disabled(arbeitet)
        .steuerbar("demo", fokus: fokus)
        if let fehler { Text(fehler).foregroundStyle(Color.warnung) }
    }
}

/// Eintrag in der Auswahl: Mediathek des gekoppelten Servers oder Server verbinden (ID `mediathek`).
struct MediathekEinstieg: View {
    @Environment(ServerVerbindung.self) private var server
    let fokus: FocusState<String?>.Binding

    var body: some View {
        Section("Mediathek") {
            NavigationLink(value: server.gekoppelt ? Oberflaeche.Ziel.mediathek : .server) {
                Label(Self.text(server), systemImage: server.gekoppelt ? "film.stack" : "server.rack")
            }
            .steuerbar("mediathek", fokus: fokus)
            if !server.gekoppelt && server.eingetragen == nil {
                DemoKnopf(fokus: fokus)
            }
        }
    }

    static func text(_ server: ServerVerbindung) -> String {
        if server.gekoppelt, let e = server.eingetragen { return e.name }
        if let e = server.eingetragen { return String(localized: "Mit \(e.name) koppeln …") }
        return String(localized: "Server verbinden …")
    }
}

extension Oberflaeche.Ziel {
    @MainActor @ViewBuilder
    var ansicht: some View {
        switch self {
        case .server: ServerFindenAnsicht()
        case .mediathek: MediathekListe()
        case .serie(let id): SerienAnsicht(id: id)
        case .titel(let id): TitelAnsicht(id: id)
        }
    }

    /// Fuer `ansicht_lesen.pfad`.
    var name: String {
        switch self {
        case .server: "server"
        case .mediathek: "mediathek"
        case .serie(let id): "serie:\(id)"
        case .titel(let id): "titel:\(id)"
        }
    }
}

// MARK: - Finden und koppeln

/// Server per Bonjour (`_cinevia._tcp`/`_filmhort._tcp`) oder Adresse eintragen, dann mit dem Code koppeln, den der Server anzeigt.
/// IDs: `gefunden:<i>`, `server_adresse`, `verbinden`, `kopplung_anfragen`, `code`, `bestaetigen`.
struct ServerFindenAnsicht: View {
    @Environment(ServerVerbindung.self) private var server
    @Environment(Oberflaeche.self) private var oberflaeche
    @State private var adresse = ""
    @State private var code = ""
    @State private var meldung: String?
    /// Meldung des Koppelns (Fehler oder Status), steht am Codefeld
    @State private var kopplungMeldung: KoppelMeldung?
    @State private var kopplungFehler = false
    /// Die letzte Anfrage gilt nicht mehr: der Knopf heisst "Neuen Code anfordern"
    @State private var kopplungNeu = false
    @State private var arbeitet = false
    @FocusState private var fokus: String?
    @Environment(\.scenePhase) private var szene

    struct KoppelMeldung: Equatable {
        var text: String
        var fehler: Bool
    }

    var body: some View {
        ScrollViewReader { leser in
            formular
                // iPhone: Codefeld, Bestaetigen und Meldung ueber der Tastatur halten
                .onChange(of: fokus) { _, neu in
                    if neu == "code" { Task { try? await Task.sleep(for: .milliseconds(350)); withAnimation { leser.scrollTo("koppeln_unten", anchor: .bottom) } } }
                }
                .onChange(of: kopplungMeldung) { _, neu in
                    if neu != nil { withAnimation { leser.scrollTo("koppeln_unten", anchor: .bottom) } }
                }
        }
    }

    private func koppelMeldung(_ m: KoppelMeldung) -> some View {
        Label(m.text, systemImage: m.fehler ? "exclamationmark.triangle.fill" : "checkmark.circle")
            .foregroundStyle(m.fehler ? Color.warnung : Color.nebentext)
            .kennung("koppel_meldung")
    }

    private var formular: some View {
        Form {
            if let e = server.eingetragen, !server.gekoppelt {
                Section {
                    LabeledContent("Server", value: e.name)
                    LabeledContent("Adresse") { Text(e.adresse).monospaced() }
                    if let f = e.fingerabdruck {
                        LabeledContent("Schlüssel") { Text(f).font(.caption).monospaced() }
                    }
                    if server.offeneKopplung == nil {
                        if let kopplungMeldung { koppelMeldung(kopplungMeldung) }
                        Button(kopplungNeu ? "Neuen Code anfordern" : "Kopplung anfragen") {
                            arbeite { try await Self.kopplungAnfragen(server) }
                        }
                        .steuerbar("kopplung_anfragen", fokus: $fokus)
                    } else {
                        // Was der Code ist und unter welchem Namen der Server ihn zeigt: jedes Geraet hat seinen eigenen
                        // (Befund Owner 16.12.: bei zwei wartenden Geraeten den Code des Macs am iPhone eingegeben)
                        Text("„\(e.name)“ hat gerade einen 6-stelligen Code erzeugt. Damit bestätigst du, dass dieses Gerät dir gehört. Der Code gilt 5 Minuten.")
                            .kennung("koppel_erklaerung")
                        Text("Jedes Gerät bekommt seinen eigenen Code: Nimm den, der beim Gerät „\(Self.geraet.name)“ steht.")
                            .font(.callout.weight(.semibold))
                            .kennung("koppel_geraetename")
                        PinAnzeige(code: code, gueltigBis: server.kopplungGueltigBis)
                        TextField("Code", text: $code, prompt: Text("Code (6 Ziffern)"))
                            .labelsHidden()
                            #if os(iOS)
                            .keyboardType(.numberPad)
                            #endif
                                #if os(tvOS)
                            .keyboardType(.numberPad)
                            #endif
                            .onSubmit { bestaetigen() }
                            .onChange(of: code) { _, neu in
                                let ziffern = String(neu.filter(\.isNumber).prefix(6))
                                if ziffern != neu { code = ziffern }
                                if !ziffern.isEmpty, kopplungFehler { kopplungFehler = false }
                            }
                            .overlay {
                                // Nach einem Fehler rot umrandet, bis neu getippt wird
                                if kopplungFehler { RoundedRectangle(cornerRadius: 6).stroke(Color.warnung, lineWidth: 2).padding(-4) }
                            }
                            .steuerbar("code", fokus: $fokus)
                        // Meldung direkt am Feld (nicht unten im Formular, dort lag die Tastatur darueber)
                        if let kopplungMeldung { koppelMeldung(kopplungMeldung) }
                        Button("Bestätigen", action: bestaetigen)
                            .disabled(code.filter(\.isNumber).count != 6)
                            .steuerbar("bestaetigen", fokus: $fokus)
                            .id("koppeln_unten")
                        Button("Neuen Code anfordern") {
                            code = ""
                            arbeite { try await Self.kopplungAnfragen(server) }
                        }
                        .steuerbar("neuer_code", fokus: $fokus)
                    }
                } header: {
                    Text("Koppeln")
                } footer: {
                    if server.offeneKopplung == nil {
                        Text("Den Schlüssel mit dem vergleichen, den der Server beim Start anzeigt.")
                    }
                }
                if server.offeneKopplung != nil {
                    CodeWege(servername: e.name, adresse: e.adresse, geraetname: Self.geraet.name, fokus: $fokus)
                }
            }
            Section {
                if server.gefunden.isEmpty { Text("Suche …").foregroundStyle(.nebentext) }
                ForEach(Array(server.gefunden.enumerated()), id: \.element.adresse) { i, s in
                    Button {
                        arbeite { try await Self.verbindenUndAnfragen(server, s.adresse, s.fingerabdruck, oberflaeche: oberflaeche) }
                    } label: {
                        VStack(alignment: .leading) {
                            HStack {
                                Text(s.name)
                                if let k = Self.bekannt(s, server) { Text(k).font(.caption).foregroundStyle(.nebentext) }
                            }
                            Text(s.adresse).font(.caption).foregroundStyle(.nebentext)
                        }
                    }
                    .steuerbar("gefunden:\(i)", fokus: $fokus)
                }
            } header: {
                Text("Im Netz gefunden")
            } footer: {
                if server.gefunden.isEmpty, server.sucheBlockiert != nil {
                    Text("Die Suche im Heimnetz ist angehalten. In den Einstellungen unter Datenschutz & Sicherheit › Lokales Netzwerk Cinevia erlauben oder die Adresse unten eingeben.")
                }
            }
            Section("Adresse") {
                // Beschriftung nur fuer VoiceOver: auf dem Mac stuende sie sonst links neben dem Feld (Befund 15.12.)
                TextField("Adresse", text: $adresse, prompt: Text(verbatim: "https://server:\(Self.standardPort)"))
                    .labelsHidden()
                    #if os(iOS)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .onSubmit { verbindeAdresse() }
                    .steuerbar("server_adresse", fokus: $fokus)
                Button("Verbinden", action: verbindeAdresse)
                    .disabled(adresse.trimmingCharacters(in: .whitespaces).isEmpty || URL(string: Self.adresseErgaenzt(adresse))?.host == nil)
                    .steuerbar("verbinden", fokus: $fokus)
            }
            if !server.gekoppelt {
                Section {
                    DemoKnopf(fokus: $fokus)
                } header: {
                    Text("Ohne Server")
                } footer: {
                    Text("Erfundene Titel und kurze Testclips, ohne Netz. Beenden in den Einstellungen mit „Demo beenden“.")
                }
            }
            Section("Hilfe") { HilfeLinks(fokus: $fokus) }
            if let meldung {
                Section { Text(meldung).foregroundStyle(Color.warnung) }
            }
        }
        .formStyle(.grouped)
        .disabled(arbeitet)
        .navigationTitle("Server")
        .onAppear { server.starteSuche() }
        // Wieder vorn (etwa nach dem Erlauben in den Systemeinstellungen): Suche neu, falls noch nichts gefunden
        .onChange(of: szene) { _, neu in
            if neu == .active, server.gefunden.isEmpty { server.sucheNeuStarten() }
        }
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if server.gefunden.isEmpty { server.sucheNeuStarten() }
        }
        #endif
        .onChange(of: server.eingetragen?.adresse) { _, _ in
            code = ""; kopplungMeldung = nil; kopplungFehler = false; kopplungNeu = false
        }
        .onChange(of: server.offeneKopplung) { alt, neu in
            guard neu != nil else { return }
            if alt != nil || kopplungNeu {
                let t = String(localized: "Neuer Code angefordert. Der alte gilt nicht mehr.")
                kopplungMeldung = KoppelMeldung(text: t, fehler: false)
                Self.ansagen(t)
            }
            kopplungNeu = false
            Task { try? await Task.sleep(for: .milliseconds(300)); fokus = "code" }
        }
        .onChange(of: server.gekoppelt) { _, gekoppelt in
            // Gekoppelt: weiter in die Mediathek, wie nach dem Bestaetigen
            if gekoppelt, oberflaeche.pfad.last == .server {
                oberflaeche.mediathekLeeren()
                oberflaeche.pfad = [.mediathek]
            }
        }
        .fokusAbgleich($fokus)
    }

    private func verbindeAdresse() {
        let a = Self.adresseErgaenzt(adresse)
        arbeite { try await Self.verbindenUndAnfragen(server, a, nil, oberflaeche: oberflaeche) }
    }

    /// Port neuer Installationen (.deb, install.sh); andere Ports kommen per Bonjour oder ausdruecklich in der Adresse
    static let standardPort = 8443

    /// Eingabe zur Adresse: ohne Schema https, https ohne Port mit `standardPort` ("pi" -> "https://pi:8443")
    static func adresseErgaenzt(_ eingabe: String) -> String {
        var a = eingabe.trimmingCharacters(in: .whitespaces)
        if !a.contains("://") { a = "https://" + a }
        if var k = URLComponents(string: a), k.scheme == "https", k.host != nil, k.port == nil {
            k.port = standardPort
            if k.path == "/" { k.path = "" }
            if let neu = k.string { a = neu }
        }
        return a
    }

    /// Ein gefundener Server, der schon gekoppelt ist (gleiche `server_id` aus dem Bonjour-TXT, gleiche Adresse oder
    /// gleicher Schluessel): "aktiv" bzw. "gekoppelt"
    static func bekannt(_ s: ServerEintrag, _ server: ServerVerbindung) -> String? {
        let gleich: (ServerVerbindung.Eingetragen) -> Bool = { e in
            if let id = s.serverId, let eid = e.serverID { return id == eid }
            return e.adresse == s.adresse || (s.fingerabdruck != nil && e.fingerabdruck.map { SchluesselFingerabdruck.gleich($0, s.fingerabdruck!) } == true)
        }
        if server.gekoppelt, let e = server.eingetragen, gleich(e) { return String(localized: "aktiv") }
        if server.weitere.contains(where: gleich) { return String(localized: "gekoppelt") }
        return nil
    }

    /// Verbinden und, wenn noch nicht gekoppelt, gleich die Kopplung anfragen: danach steht das Codefeld da. War der
    /// gewaehlte schon gekoppelt (Serverwahl), schaltet `verbinden` auf ihn um: dann gleich in seine Mediathek.
    static func verbindenUndAnfragen(_ server: ServerVerbindung, _ adresse: String, _ fingerabdruck: String?,
                                     oberflaeche: Oberflaeche? = nil) async throws {
        let vorher = server.schluessel, warGekoppelt = server.gekoppelt
        try await verbinden(server, adresse, fingerabdruck)
        if server.gekoppelt, warGekoppelt, server.schluessel != vorher, let oberflaeche {
            await oberflaeche.serverGewechselt(server)
            return
        }
        if !server.gekoppelt, server.offeneKopplung == nil { try await kopplungAnfragen(server) }
    }

    static func verbinden(_ server: ServerVerbindung, _ adresse: String, _ fingerabdruck: String?) async throws {
        _ = try await server.verbinden(adresse: adresse, fingerabdruck: fingerabdruck)
    }

    static func kopplungAnfragen(_ server: ServerVerbindung) async throws {
        _ = try await server.koppeln(code: nil, geraet: geraet)
    }

    private func bestaetigen() {
        let c = code.filter(\.isNumber)
        guard c.count == 6, !arbeitet else { return }
        arbeitet = true
        kopplungMeldung = nil
        Task {
            defer { arbeitet = false }
            do {
                _ = try await server.koppeln(code: c, geraet: Self.geraet)
            } catch {
                let (text, neu) = KoppelHilfe.fehler(error)
                if neu { server.kopplungVergessen(); kopplungNeu = true }
                kopplungMeldung = KoppelMeldung(text: text, fehler: true)
                kopplungFehler = !neu
                code = ""
                Self.ansagen(text)
                if !neu { try? await Task.sleep(for: .milliseconds(100)); fokus = "code" }
            }
        }
    }

    /// VoiceOver sagt die Meldung sofort an
    static func ansagen(_ text: String) {
        #if os(iOS) || os(tvOS)
        UIAccessibility.post(notification: .announcement, argument: text)
        #elseif os(macOS)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        #endif
    }

    static var geraet: Geraet {
        Geraet(id: "", name: WiedergabeApp.geraetName, art: AppFassade.art, plattform: AppFassade.plattform, verbunden: true,
               steuerbar: true, faehigkeiten: AppFassade.faehigkeiten)
    }

    private func arbeite(_ a: @escaping @MainActor () async throws -> Void) {
        arbeitet = true
        meldung = nil
        kopplungMeldung = nil
        kopplungFehler = false
        Task {
            defer { arbeitet = false }
            do { try await a() } catch {
                // Steht der Koppel-Bereich, gehoert die Meldung dorthin (am Codefeld, nicht unten unter der Tastatur)
                if server.eingetragen != nil, !server.gekoppelt {
                    let (text, neu) = KoppelHilfe.fehler(error)
                    if neu { server.kopplungVergessen(); kopplungNeu = true }
                    kopplungMeldung = KoppelMeldung(text: text, fehler: true)
                    Self.ansagen(text)
                } else {
                    meldung = Fehlertext.anzeige(error)
                }
            }
        }
    }
}

// MARK: - Liste

/// Rahmen der Mediathek (Engine 51): Bereiche Start, Filme, Serien, Bibliothek, Suche. tvOS: Reiter oben (`TabView`,
/// dazu "Einstellungen", das die Einstellungen oeffnet); iPhone: Pillen oben (die Tab-Leiste des Systems braeuchte je
/// Reiter einen eigenen Stapel, der Weg `oberflaeche.pfad` ist aber einer, Steuerung und Wiederherstellen haengen an ihm);
/// iPad und Mac: die Seitenleiste waehlt den Bereich. Tippen in die Suche (iOS, Mac) zeigt das Raster mit den Treffern.
/// IDs: `suche`, `titel:<id>`, `bereich:<name>` (Pillen).
struct MediathekListe: View {
    @Environment(ServerVerbindung.self) private var server
    @Environment(Oberflaeche.self) private var oberflaeche
    @FocusState private var fokus: String?
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var breite
    #endif

    var body: some View {
        #if os(tvOS)
        TabView(selection: reiter) {
            ForEach(Oberflaeche.Bereich.allCases) { b in
                inhalt(b).tabItem { Text(b.name) }.tag(b.rawValue)
            }
            Color.clear.tabItem { Text("Einstellungen") }.tag(Self.einstellungen)
        }
        .toolbar(.hidden, for: .navigationBar)
        .preferredColorScheme(.dark)
        #else
        let l = oberflaeche.titelListe
        @Bindable var liste = l
        Group {
            if oberflaeche.bereich == .start, l.suche.isEmpty { StartAnsicht() } else { MediathekKacheln() }
        }
        #if os(iOS)
        .safeAreaInset(edge: .top, spacing: 0) { if breite != .regular { BereichsPillen() } }
        .toolbarColorScheme(.dark, for: .navigationBar)
        // Kein farbiger Akzent (Entwurf): Knoepfe, Menues und Leiste in Textfarbe
        .tint(Palette.text)
        // Kleiner Titel: der grosse laege ueber dem Kopf der Seite (Titel, Hero)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .navigationTitle(server.eingetragen?.name ?? String(localized: "Mediathek"))
        .searchable(text: $liste.suche, prompt: "Titel suchen")
        .preferredColorScheme(.dark)
        #endif
    }

    #if os(tvOS)
    static let einstellungen = "einstellungen"

    /// Reiter: Bereich, oder "Einstellungen" (oeffnet die Einstellungen, der Reiter bleibt beim Bereich)
    private var reiter: Binding<String> {
        Binding { oberflaeche.bereich.rawValue } set: { neu in
            if neu == Self.einstellungen {
                oberflaeche.einstellungen = true
            } else if let b = Oberflaeche.Bereich(rawValue: neu) {
                oberflaeche.bereich = b
            }
        }
    }

    /// Nur der gewaehlte Reiter zeigt etwas: vier Raster nebeneinander rechneten jede Aenderung der Liste vierfach
    @ViewBuilder private func inhalt(_ b: Oberflaeche.Bereich) -> some View {
        if b == oberflaeche.bereich {
            if b == .start { StartAnsicht() } else { MediathekKacheln() }
        } else {
            Color.clear
        }
    }
    #endif

    private var liste: some View {
        let l = oberflaeche.titelListe
        @Bindable var liste = l
        return ScrollViewReader { rollen in
        List {
            if let m = l.meldung { Text(m).foregroundStyle(Color.warnung) }
            ForEach(l.eintraege, id: \.id) { t in
                NavigationLink(value: Oberflaeche.Ziel.titel(t.id)) {
                    TitelZeile(t: t)
                }
                .steuerbar("titel:\(t.id)", fokus: $fokus)
                .id("titel:\(t.id)")
                .onAppear { if t.id == l.eintraege.last?.id { Task { await l.lade(server, neu: false) } } }
            }
            if l.laedt { ProgressView() }
            if let gesamt = l.gesamt, !l.laedt {
                Text("\(l.eintraege.count) von \(gesamt)").font(.caption).foregroundStyle(.nebentext)
            }
        }
        #if !os(tvOS)
        // Auswahl der Steuerung sichtbar machen. Auf tvOS nicht: scrollTo bringt dort die Fokus-Engine aus dem
        // Tritt (danach kommt kein Fokuswunsch mehr an); der Fokus scrollt die Liste selbst.
        .onChange(of: oberflaeche.auswahl) { _, id in if let id { withAnimation { rollen.scrollTo(id, anchor: .center) } } }
        #endif
        }
        .navigationTitle(server.eingetragen?.name ?? String(localized: "Mediathek"))
        .searchable(text: $liste.suche, prompt: "Titel suchen")
        .task(id: l.abfrageSchluessel) {
            // Beim Tippen: kurz warten, dann neu abfragen (nicht, wenn die Steuerung schon geladen hat)
            guard !l.aktuell else { return }
            if l.geladenFuer != nil { try? await Task.sleep(for: .milliseconds(250)) }
            guard !Task.isCancelled else { return }
            await l.ladeWennNoetig(server)
        }
        .fokusAbgleich($fokus)
    }
}

private struct TitelZeile: View {
    let t: TitelKurz

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(t.titel).foregroundStyle(t.verfuegbar ? Color.primary : Color.nebentext)
            if let d = Self.details(t) { Text(d).font(.caption).foregroundStyle(.nebentext) }
        }
    }

    /// Jahr, Laufzeit, Erreichbarkeit (mit Grund: Abbild fehlt, wird kopiert, Quelle weg); auch fuer `ansicht_lesen`.
    static func details(_ t: TitelKurz) -> String? {
        let teile = [t.jahr.map(String.init), (t.laufzeit ?? t.laufzeitSoll).map { Zeit.dauer($0) }, t.verfuegbar ? nil : Verfuegbarkeit.kurz(t.verfuegbarGrund)].compactMap { $0 }
        return teile.isEmpty ? nil : teile.joined(separator: " · ")
    }
}

extension TitelKurz {
    var details: String? { TitelZeile.details(self) }
}

// MARK: - Titel

/// Ein Titel mit seinen Fassungen: Technik je Fassung und Spielbarkeit je Spur auf diesem Geraet, Abspielen,
/// Weiterschauen ab dem Stand des Servers. IDs: `weiter:<datei>`, `abspielen:<datei>`.
struct TitelAnsicht: View {
    @Environment(ServerVerbindung.self) private var server
    @Environment(PlaybackEngine.self) private var engine
    @Environment(Sitzung.self) private var sitzung
    @Environment(AppEinstellungen.self) private var einstellungen
    @Environment(Oberflaeche.self) private var oberflaeche
    let id: String
    @FocusState private var fokus: String?

    var body: some View {
        let s = oberflaeche.titelStand(id)
        ScrollViewReader { rollen in
            liste(s, rollen)
                // Steuerung `aktivieren zuordnung_hinweis`: dasselbe wie der Knopf (rollen, dann Fokus), auch auf iOS und
                // macOS, wo ein Fokuswunsch allein nicht rollt (Engine 34: die Kandidatenzeilen erschienen sonst nie)
                .onChange(of: oberflaeche.zuordnungSprung) { _, z in if z?.titel == id { zuordnungPruefen(s, rollen) } }
                #if os(tvOS)
                // Fokuswunsch der Steuerung (`fokus`, `auswahl`): erst zur Zeile rollen, dann setzt `fokusAbgleich` den
                // Fokus. tvOS verwirft einen Fokus auf eine noch nicht erzeugte Zeile (Befund Apple TV 15, Lauf J:
                // beleg:0, kandidat:0 und zuordnung_bestaetigen blieben unerreicht, der Fokus stand weiter auf Abspielen)
                .onChange(of: oberflaeche.fokusZiel) { _, z in if let z { rollen.scrollTo(z, anchor: .center) } }
                #endif
        }
        .sheet(isPresented: Bindable(s).zuordnungAendernOffen) { ZuordnungAendernAnsicht(stand: s) }
    }

    /// Zweifel an der Zuordnung oben auf der Seite: springt zum Abschnitt Zuordnung (der liegt unter allen Fassungen;
    /// mit der Fernbedienung sonst 15 und mehr Schritte). Fokus danach auf den ersten Kandidaten, sonst "Ändern …".
    private func zuordnungPruefen(_ s: TitelStand, _ rollen: ScrollViewProxy) {
        let ziel = (oberflaeche.pruefliste.eintrag(id)?.kandidaten?.isEmpty == false) ? "kandidat:0"
            : server.darfPflegen == true ? "zuordnung_aendern" : "beleg:0"
        withAnimation { rollen.scrollTo(ziel, anchor: .center) }
        Task {
            // Die Zeile entsteht erst beim Hinrollen; tvOS verwirft den Fokus auf eine noch nicht erzeugte Zeile
            for ms in [120, 300, 600] {
                try? await Task.sleep(for: .milliseconds(ms))
                if fokus == ziel { return }
                fokus = ziel
            }
        }
    }

    /// Hinweise im Kopf unter den Knoepfen: nicht verfuegbar (mit Grund) und Zuordnung pruefen. Unter dem grossen Kopf
    /// lagen sie ausserhalb des Bildes (Engine 51)
    private func kopfHinweise(_ s: TitelStand, _ t: Titel, _ rollen: ScrollViewProxy) -> AnyView? {
        let z = zuordnungHinweis(s, t, rollen)
        guard s.nichtVerfuegbar != nil || z != nil else { return nil }
        return AnyView(VStack(alignment: .leading, spacing: 12) {
            if let g = s.nichtVerfuegbar {
                Label(Verfuegbarkeit.text(g.isEmpty ? nil : g), systemImage: Verfuegbarkeit.symbol(g))
                    .font(Schrift.nebenzeile)
                    .foregroundStyle(Color.warnung)
                    .fixedSize(horizontal: false, vertical: true)
                    // Dunkler Unterbau: die Warnfarbe liegt sonst direkt ueber dem Hintergrundbild (Audit)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.grund.opacity(0.8)))
                    .kennung("nicht_verfuegbar")
            }
            if let z { z }
        })
    }

    /// Hinweis "Zuordnung pruefen" im Kopf unter den Knoepfen (vorher eigene Zeile unter dem Kopf; mit dem grossen Kopf
    /// der neuen Oberflaeche lag er ausserhalb des Bildes)
    private func zuordnungHinweis(_ s: TitelStand, _ t: Titel, _ rollen: ScrollViewProxy) -> AnyView? {
        guard let z = ZuordnungTeil.zweifel(t.identitaet) else { return nil }
        let bester = ZuordnungTeil.zweifelKandidat(oberflaeche.pruefliste.eintrag(id))
        return AnyView(
            Button { zuordnungPruefen(s, rollen) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "questionmark.circle").accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(z)
                        // Der beste Kandidat mit seinem besten Grund: am Fernseher sieht man ohne Hinrollen,
                        // ob es sich lohnt (Engine 34)
                        if let bester { Text(bester).font(Schrift.nebenzeile) }
                    }
                }
                .font(Schrift.nebenzeile)
                .foregroundStyle(Color.warnung)
                .multilineTextAlignment(.leading)
            }
            .buttonStyle(FassungStil(gewaehlt: false))
            .accessibilityHint(String(localized: "Springt zur Zuordnung mit Belegen und Kandidaten."))
            .steuerbar("zuordnung_hinweis", fokus: $fokus)
            // Pruefliste fuer diesen Titel schon hier holen (der Abschnitt Zuordnung liegt weit unten)
            .task(id: id) { await oberflaeche.pruefliste.ladeWennNoetig(server, titel: id) }
        )
    }

    /// Knopf "Kapitel" im Kopf: die Kapitelliste der Fassung aufklappen, hinrollen, Fokus auf ihren Kopf
    private func kapitelZeigen(_ s: TitelStand, _ datei: String, _ rollen: ScrollViewProxy) {
        s.kapitelOffen = true
        let ziel = "kapitelliste:\(datei)"
        withAnimation { rollen.scrollTo(ziel, anchor: .top) }
        Task {
            for ms in [120, 300, 600] {
                try? await Task.sleep(for: .milliseconds(ms))
                if fokus == ziel { return }
                fokus = ziel
            }
        }
    }

    private func liste(_ s: TitelStand, _ rollen: ScrollViewProxy) -> some View {
        List {
            if let m = s.meldung ?? s.meldungBeimSpielen { Text(m).foregroundStyle(Color.warnung) }
            if let t = s.titel, let u = Optional(oberflaeche.freigabe.urteil(t)), !oberflaeche.freigabe.zeigt(u) {
                // Altersfreigabe: kein Poster, keine Texte, keine Fassungen; nur Name, Grund und Freigeben mit PIN
                GesperrtTeil(titel: t, urteil: u)
            } else if let t = s.titel {
                // Kopf nach Entwurf (Plakat, Meta, Abzeichen, Knoepfe, Fassungswahl, Ton/Untertitel/Zuordnung) ohne
                // Zeilengrund, ueber der Hintergrund-Ebene der Seite
                Section {
                    DetailKopf(stand: s, titel: t, fokus: $fokus, spielen: { f, ab in spiele(s, f, ab: ab) },
                               kapitelZeigen: { datei in kapitelZeigen(s, datei, rollen) },
                               hinweis: kopfHinweise(s, t, rollen))
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                        #if os(tvOS)
                        .focusSection()
                        #endif
                }
                if let dvd = s.umwandeln {
                    UmwandelnKarte(stand: s, dvd: dvd, fokus: $fokus) { f in spiele(s, f, ab: s.weiterAb(f.id)) }
                }
                // Technik, Kapitel, Spuren und Speicherorte der gewaehlten Fassung (Abspielen steht im Kopf)
                if let f = s.gewaehlteFassung {
                    FassungTeil(datei: f, titel: id, weiterAb: s.weiterAb(f.id), hatStand: s.stand(fuer: f.id) != nil, kapitel: s.kapitel[f.id] ?? [],
                                kapitelOffen: Bindable(s).kapitelOffen, fokus: $fokus) { ab in
                        spiele(s, f, ab: ab)
                    }
                    .id("fassung_teil:\(f.id)")
                }
                if t.fassungen.isEmpty { Text("Keine Fassung.").foregroundStyle(.nebentext) }
                ZuordnungTeil(stand: s, titel: t, fokus: $fokus, rollen: rollen)
            } else if s.meldung == nil {
                ProgressView()
            }
        }
        .titelKopf(s.kopf)
        #if !os(tvOS)
        .scrollContentBackground(.hidden)
        #endif
        .background {
            HintergrundEbene(titelID: id, hatHintergrund: s.titel?.bilder?.hintergrund != nil,
                             posterID: s.titel?.bilder?.poster.flatMap(PosterLager.serie(aus:)) ?? id, art: .detail)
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
        // Der Titel steht gross im Kopf; die Leiste darueber wiederholte ihn (Entwurf: keine Leiste)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .escZurueck()
        // Erkennen-Auftraege je Datei mit Bildspuren beobachten (Recht pflegen), auf Ebene der Seite: der Abschnitt
        // `ErkennenTeil` ist eine Zeile der List und erscheint erst beim Hinrollen (Texterkennung.swift)
        .task(id: (server.darfPflegen == true ? "p:" : "-:") + s.fassungen.map(\.id).joined(separator: ",")) {
            let dateien = s.fassungen.filter { !Texterkennung.bildspuren($0).isEmpty }
            guard server.darfPflegen == true, !dateien.isEmpty else { return }
            let aufgaben = dateien.map { f in Task { await ErkennenBeobachter(datei: f, server: server, oberflaeche: oberflaeche).laufen() } }
            await withTaskCancellationHandler {
                for a in aufgaben { await a.value }
            } onCancel: {
                for a in aufgaben { a.cancel() }
            }
        }
        .task {
            if oberflaeche.merkliste.stand == .unbekannt { await oberflaeche.merkliste.ladeWennAlt(server, liste: oberflaeche.titelListe) }
            await s.ladeWennNoetig(server)
            await s.standAktualisieren(server)
            Task { await s.ladeKapitel(server) }
            // Begonnen: der Fokus steht gleich auf Weiterschauen (sonst auf dem ersten Abspielen-Knopf). tvOS setzt den
            // ersten Fokus selbst auf den obersten Knopf (das Herz, wenn der Server eine Merkliste hat; es haengt nicht an
            // `fokus`, dann ist der nil); liegt der Stand bei einer spaeteren Fassung, dorthin, solange noch niemand den
            // Fokus bewegt hat (er steht noch auf dem ersten Knopf der Seite).
            let erster = s.fassungen.first.map { s.weiterAb($0.id) != nil ? "weiter:\($0.id)" : "abspielen:\($0.id)" }
            let begonnen = s.fassungen.first(where: { s.weiterAb($0.id) != nil && Spielbarkeit($0.technik).fassung }).map({ "weiter:\($0.id)" })
            #if os(tvOS)
            let weiter = begonnen ?? erster
            #else
            let weiter = begonnen
            #endif
            if oberflaeche.fokusZiel == nil, s.titel != nil, let ziel = weiter {
                if fokus == nil || fokus == erster {
                    try? await Task.sleep(for: .milliseconds(200))
                    if fokus == nil || fokus == erster { fokus = ziel }
                }
            }
        }
        .fokusAbgleich($fokus)
    }

    /// Steuerung (`aktivieren` zuordnung_hinweis): wie der Knopf
    static func zuordnungHinweisZiel(_ oberflaeche: Oberflaeche, _ id: String, darf: Bool) -> String {
        (oberflaeche.pruefliste.eintrag(id)?.kandidaten?.isEmpty == false) ? "kandidat:0" : darf ? "zuordnung_aendern" : "beleg:0"
    }

    static func ueberschrift(_ t: Titel) -> String {
        t.identitaet.jahr.map { "\(t.identitaet.titel) (\($0))" } ?? t.identitaet.titel
    }

    /// Kopf der Detailseite und des Players. Folgen mit Folgentitel: der Folgentitel als Ueberschrift, "Serie · S01E02"
    /// darunter (Auftrag Engine 31, Punkt 3: auf dem iPhone wurde "Hafenamt Lindholm S01E02 (2022)" in der Leiste
    /// gekuerzt und der Folgentitel fehlte). Filme und Folgen ohne Folgentitel: `ueberschrift` ohne Unterzeile.
    struct Kopf: Equatable {
        var titel: String
        var unterzeile: String?
    }

    static func kopf(_ t: Titel) -> Kopf {
        kopf(serie: t.identitaet.serie, folgentitel: t.metadaten?.folgentitel, sonst: ueberschrift(t))
    }

    /// `folgentitel` aus den Metadaten (Sprache der App) geht vor dem der Zuordnung
    static func kopf(serie: SerienBezug?, folgentitel: String?, sonst: String) -> Kopf {
        let f = (folgentitel ?? serie?.folgentitel)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let serie, !f.isEmpty else { return Kopf(titel: sonst, unterzeile: nil) }
        return Kopf(titel: f, unterzeile: "\(serie.titel) · \(Serie.kurz(serie))")
    }

    private func spiele(_ s: TitelStand, _ f: Datei, ab: Double?) {
        Task { await spieleJetzt(s, f, ab: ab) }
    }

    private func spieleJetzt(_ s: TitelStand, _ f: Datei, ab: Double?) async {
        await Self.spiele(s, f, ab: ab, server: server, sitzung: sitzung, engine: engine, einstellungen: einstellungen,
                          oberflaeche: oberflaeche)
    }

    /// Abspielen einer Fassung (Detailseite, Knopf "Abspielen" im Kopf der Startseite)
    static func spiele(_ s: TitelStand, _ f: Datei, ab: Double?, server: ServerVerbindung, sitzung: Sitzung, engine: PlaybackEngine,
                       einstellungen: AppEinstellungen, oberflaeche: Oberflaeche) async {
        // Vor der ersten Wiedergabe dieses Starts: Einrichtungshinweis, solange offen (wartet auf "Spaeter" bzw. "Erledigt")
        // Nicht verfuegbar: erst frisch nachsehen (Datei wieder da?), sonst die klare Meldung, ohne Aushandeln und Stream
        if s.nichtVerfuegbar != nil {
            await s.neuLaden(server)
            if let g = s.nichtVerfuegbar {
                s.meldungBeimSpielen = Verfuegbarkeit.text(g.isEmpty ? nil : g)
                return
            }
        }
        await oberflaeche.einrichtung.vorWiedergabe()
        do {
            try await MediathekAbspielen.spiele(titel: s.id, datei: f.id, ab: ab, server: server, sitzung: sitzung, engine: engine,
                                          einstellungen: einstellungen)
            s.meldungBeimSpielen = nil
        } catch let f as SteuerFehler where f.code == "umwandlung_noetig" {
            // Die Karte steht schon auf der Seite (oder kommt mit dem neu geladenen Titel); danach von selbst spielen
            oberflaeche.auftraege.spielenNachUmwandeln.insert(s.id)
            await s.neuLaden(server)
            s.meldungBeimSpielen = s.umwandeln == nil ? Fehlertext.anzeige(f) : nil
        } catch {
            s.meldungBeimSpielen = Fehlertext.anzeige(error)
        }
    }
}

private struct FassungTeil: View {
    @Environment(Sitzung.self) private var sitzung
    let datei: Datei
    var titel: String?
    let weiterAb: Double?
    let hatStand: Bool
    var kapitel: [FilmhortProtokoll.Kapitel] = []
    var kapitelOffen: Binding<Bool>
    let fokus: FocusState<String?>.Binding
    let spielen: (Double?) -> Void

    var body: some View {
        let s = Spielbarkeit(datei.technik)
        Section {
            if !kapitel.isEmpty {
                KapitelTeil(datei: datei.id, kapitel: kapitel, spielbar: s.fassung, offen: kapitelOffen, fokus: fokus) { spielen($0) }
            }
            // Technik als beschriftete Zeilen; Kennungen wie in ansicht_lesen: technik:<datei>:<feld>
            #if os(tvOS)
            // Eine fokussierbare Zeile statt vieler stummer: ueber einen hohen Block ohne Fokus fand die Taste "hoch" von
            // den Spuren nichts und rollte nicht (Lauf AQ, offen.md 2a (4); FokusTests.testDetailseiteRunterUndHoch)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Technikzeilen.zeilen(datei.technik)) { z in
                    LabeledContent(z.name, value: z.wert)
                        .kennung("technik:\(datei.id):\(z.id)")
                }
            }
            .focusable()
            #else
            ForEach(Technikzeilen.zeilen(datei.technik)) { z in
                LabeledContent(z.name, value: z.wert)
                    .kennung("technik:\(datei.id):\(z.id)")
            }
            #endif
            // Kennungen wie in ansicht_lesen: spur:<datei>:<spur>
            ForEach([s.video].compactMap { $0 } + s.audio + s.untertitel) { sp in
                SpurZeile(spur: sp).steuerbar("spur:\(datei.id):\(sp.id)", fokus: fokus)
            }
            // Bildspuren einer Datei als Text erkennen lassen (Recht pflegen, Texterkennung.swift)
            ErkennenTeil(datei: datei, titel: titel, fokus: fokus)
        } header: {
            Text(Self.kopf(datei)).foregroundStyle(.nebentext)
        } footer: {
            // Alle Speicherorte (Hardlinks, Kopien in mehreren Quellen), der aktive markiert
            VStack(alignment: .leading, spacing: 2) {
                ForEach(datei.speicherorte, id: \.id) { o in
                    Text(Speicherorte.name(o) + (datei.speicherorte.count > 1 || !o.erreichbar
                         ? " · " + Speicherorte.zustand(o, datei: datei, sitzung: sitzung) : ""))
                        .foregroundStyle(o.erreichbar ? Color.nebentext : Color.warnung)
                }
                if sitzung.dateiID == datei.id, let w = sitzung.ortWechsel { Text("Ortswechsel: \(w)").foregroundStyle(Color.warnung) }
            }
        }
    }

    /// Container, Rolle, Dauer, Groesse, Bitrate, Kapitel; auch fuer `ansicht_lesen`.
    static func kopf(_ datei: Datei) -> String {
        let t = datei.technik
        var teile = [datei.bezeichnung ?? t.container.rawValue.uppercased()]
        if datei.rolle != .original { teile.append(datei.rolle.rawValue) }
        if let d = t.dauer { teile.append(Zeit.dauer(d)) }
        if let g = datei.groesse { teile.append(g.formatted(.byteCount(style: .file))) }
        if let b = t.bitrate { teile.append("\((Double(b) / 1e6).formatted(.number.precision(.fractionLength(1)))) Mbit/s") }
        if let k = t.kapitelAnzahl { teile.append(String(localized: "\(k) Kapitel")) }
        return teile.joined(separator: " · ")
    }
}

extension Datei {
    var kopfText: String { FassungTeil.kopf(self) }
}

private struct SpurZeile: View {
    let spur: Spielbarkeit.Spur

    var body: some View {
        HStack {
            Image(systemName: symbol).foregroundStyle(.nebentext).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text([spur.sprache, spur.text].compactMap { $0 }.joined(separator: " · "))
                if let h = spur.hinweis {
                    Text(h).font(.caption).foregroundStyle(spur.spielbar ? Color.nebentext : Color.warnung)
                }
            }
            Spacer()
            Image(systemName: spur.spielbar ? "checkmark.circle" : "xmark.circle")
                .foregroundStyle(spur.spielbar ? Color.green : Color.warnung)
                .accessibilityLabel(spur.spielbar ? String(localized: "spielbar") : String(localized: "nicht spielbar"))
        }
        #if os(tvOS)
        // Fokussierbar, damit die Fernbedienung bis zur letzten Spur rollt
        .focusable()
        #endif
        // ein Element: sonst traegt das Symbolbild die Kennung ("checkmark.circle")
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch spur.art {
        case "video": "film"
        case "audio": "speaker.wave.2"
        default: "captions.bubble"
        }
    }
}

// MARK: - tvOS: Kacheln, PIN

/// Sechs Kaestchen fuer den Kopplungscode, darunter die Restzeit der Anfrage.
struct PinAnzeige: View {
    let code: String
    let gueltigBis: Date?
    /// Waechst mit der Textgroesse (Dynamic Type)
    @ScaledMetric(relativeTo: .title) private var groesse: CGFloat = Self.grundgroesse

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 14) {
                ForEach(0..<6, id: \.self) { i in
                    let ziffer = i < code.count ? String(code[code.index(code.startIndex, offsetBy: i)]) : ""
                    Text(ziffer)
                        .font(.system(size: groesse, weight: .semibold, design: .monospaced))
                        .frame(width: groesse * 1.2, height: groesse * 1.5)
                        .background(RoundedRectangle(cornerRadius: 10).stroke(i == code.count ? Color.accentColor : Color.nebentext,
                                                                              lineWidth: i == code.count ? 3 : 1))
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Code")
            .accessibilityValue(code.isEmpty ? String(localized: "leer") : code.map { String($0) }.joined(separator: " "))
            .kennung("pin")
            if let gueltigBis {
                TimelineView(.periodic(from: .now, by: 1)) { k in
                    let rest = Int(gueltigBis.timeIntervalSince(k.date).rounded())
                    Text(rest > 0 ? String(localized: "Code gilt noch \(Zeit.text(Double(rest)))") : String(localized: "Anfrage abgelaufen – neu anfragen"))
                        .font(.caption).foregroundStyle(rest > 0 ? Color.nebentext : Color.warnung)
                        .kennung("code_rest")
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    #if os(tvOS)
    static let grundgroesse: CGFloat = 56
    #else
    static let grundgroesse: CGFloat = 28
    #endif
}

/// Mediathek als Kacheln (alle Plattformen): Reihe "Weiterschauen", darunter Filme und Serien als Poster.
/// tvOS: Fokus mit der Siri Remote, Karten-Stil. iPad/iPhone: Touch. Mac: Zeiger, Pfeiltasten und Return
/// (Auswahl = `oberflaeche.auswahl`). IDs wie in `ansicht_lesen`: `weiterschauen:<titel>`, `titel:<id>`, `serie:<schluessel>`.
/// Mediathek als Kacheln: haelt den Fokus und gleicht ihn ab (Startfokus, Fokus-Wuensche der Steuerung, nach einer
/// Einrichtungskarte). Der Rumpf ist klein; das Raster (`KachelRaster`) haengt nicht am Fokus (docs/offen.md 0i).
struct MediathekKacheln: View {
    @Environment(Oberflaeche.self) private var oberflaeche
    @FocusState private var fokus: String?
    /// tvOS: vom Startfokus gesetzte Kachel (solange der Fokus dort steht, darf er nachruecken)
    @State private var startFokus: String?

    private var ersteKachel: String? { KachelRaster.ersteKachel(oberflaeche) }

    var body: some View {
        KachelRaster(fokus: $fokus)
            .equatable()
        #if os(tvOS)
        // Startfokus auf die erste Kachel (sonst steht er auf nichts, und "runter" trifft die Kachel unter der Suche)
        // Das Raster laedt vor Weiterschauen; steht der Fokus noch auf dem gesetzten Start, rueckt er auf die neue erste
        // Kachel nach (sonst blieb er im Raster und Weiterschauen samt Kopf war aus dem Bild gerollt).
        .task(id: ersteKachel) {
            // Leer nur beim ersten Fokus nach dem Start; spaeter steht er in der Reiterleiste und bleibt dort
            let leerErlaubt = !oberflaeche.anfangsFokusVergeben
            guard (fokus == nil && leerErlaubt) || (fokus != nil && fokus == startFokus), oberflaeche.fokusZiel == nil,
                  let k = ersteKachel else { return }
            try? await Task.sleep(for: .milliseconds(150))
            if (fokus == nil && leerErlaubt) || (fokus != nil && fokus == startFokus) {
                fokus = k; startFokus = k; oberflaeche.anfangsFokusVergeben = true
            }
        }
        // Nach einer Einrichtungskarte (Vollbild) setzt tvOS den Fokus irgendwohin (Suche, Raster). Unter der Karte konnte
        // niemand waehlen: also auf die erste Kachel, wenn die Mediathek oben liegt.
        .onChange(of: oberflaeche.einrichtung.karte == nil) { _, zu in
            guard zu, oberflaeche.pfad.last == .mediathek, !oberflaeche.einstellungen else { return }
            // tvOS stellt nach dem Schliessen selbst einen Fokus her, zu verschiedenen Zeiten; bis 1,2 s nachsetzen
            Task { @MainActor in
                for _ in 0..<3 {
                    try? await Task.sleep(for: .milliseconds(400))
                    guard let k = ersteKachel, fokus != k else { continue }
                    fokus = k
                    startFokus = k
                }
            }
        }
        #endif
        .fokusAbgleich($fokus)
    }
}

/// Raster der Mediathek: Kopf, Weiterschauen, Merkliste, Kacheln. Haelt den Fokus nicht selbst (der liegt in
/// `MediathekKacheln`) und ist `Equatable`: ein Fokuswechsel rechnet diesen Rumpf mit allen Kacheln nicht neu
/// (docs/offen.md 0i, Ruckler beim Rollen). Neu gerechnet wird er, wenn sich Liste, Groesse oder Umgebung aendern.
private struct KachelRaster: View, Equatable {
    @Environment(ServerVerbindung.self) private var server
    @Environment(Oberflaeche.self) private var oberflaeche
    let fokus: FocusState<String?>.Binding
    @State private var breite: CGFloat = 1200
    /// Seiten, die das Rollen nach dem Start fuer die gemerkte Kachel nachgeladen hat (hoechstens zehn)
    @State private var rollNachgeladen = 0

    /// Der Fokus ist eine Bindung an `MediathekKacheln`; sie zaehlt nicht (sonst rechnete jeder Druck den Rumpf neu)
    nonisolated static func == (a: Self, b: Self) -> Bool { true }
    #if os(tvOS)
    /// tvOS: so viele Kacheln zeigt das Raster; es waechst um `schritt`, wenn der Fokus sich dem Ende naehert.
    /// Die Fokus-Engine wertet bei jedem Druck die Fokusbereiche aller Kacheln des Rasters aus, auch der noch nicht
    /// erzeugten (`_UIFocusRegionEvaluator`, Verdeckungen rekursiv): bei 9055 Kacheln 5,5 s je Druck im Hauptfaden,
    /// bei 660 Kacheln fluessig (Katalog-Last, Auftrag Engine 25 Punkt 3).
    @State private var grenze = Self.schritt
    static let schritt = KachelRasterSchritt.schritt
    #endif

    #if os(tvOS)
    /// Entwurf: 9 Spalten in 1740 pt, 24 pt Abstand (Zeilen 30)
    static let grundBreite: CGFloat = 172
    static let abstand: CGFloat = 24
    #elseif os(macOS)
    static let grundBreite: CGFloat = 150
    static let abstand: CGFloat = 20
    #else
    static let grundBreite: CGFloat = 120
    static let abstand: CGFloat = 16
    #endif
    /// Kacheln werden mit der Textgroesse breiter (Dynamic Type), damit Name und Zeile darunter lesbar bleiben;
    /// hoechstens die halbe Breite (zwei Spalten)
    @ScaledMetric(relativeTo: .caption) private var gewuenschteBreite: CGFloat = Self.grundBreite
    private var kachelBreite: CGFloat { min(gewuenschteBreite, max(Self.grundBreite, (breite - Self.abstand) / 2)) }

    private var spalten: Int { max(2, Int((breite + Self.abstand) / (kachelBreite + Self.abstand))) }

    /// Rollen beendet: oberste sichtbare Kachel des Rasters merken (tvOS: die mit dem Fokus). Steht eine Kachel der
    /// ersten Zeile oben (oder keine), gilt "ganz oben": so bleiben Kopf und Weiterschauen nach dem Neustart sichtbar.
    private func merkeRollposition(_ alle: [MediathekEintrag]) {
        let wh = oberflaeche.wiederherstellung
        guard wh.rollZiel == nil else { return }  // vor dem Wiederherstellen nicht ueberschreiben
        #if os(tvOS)
        let f = oberflaeche.fokus
        let i = f.flatMap { id in alle.prefix(grenze).firstIndex { $0.id == id } }
        #else
        let menge = wh.sichtbareKacheln
        let i = menge.isEmpty ? nil : alle.firstIndex { menge.contains($0.id) }
        #endif
        let oben = i.flatMap { $0 < spalten ? nil : alle[$0].id }
        wh.sichtbarOben = oben
        wh.merkeMediathek(oberflaeche.titelListe, oben: .some(oben))
    }

    /// Nach dem Start: zur gemerkten Kachel rollen, sobald die Liste sie hat (mit Suche bis zu zehn Seiten nachladen);
    /// tvOS rollt erst hin (das LazyVGrid erzeugt die Kachel sonst nicht) und setzt dann den Fokus dorthin
    private func rolleZumZiel(_ alle: [MediathekEintrag], rollen: ScrollViewProxy) async {
        let wh = oberflaeche.wiederherstellung, l = oberflaeche.titelListe
        guard let ziel = wh.rollZiel, l.aktuell, !l.laedt else { return }
        if let i = alle.firstIndex(where: { $0.id == ziel }) {
            #if os(tvOS)
            if i >= grenze { grenze = (i / Self.schritt + 1) * Self.schritt }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            // Erst hinrollen: das LazyVGrid erzeugt die Kachel sonst nicht, und tvOS verwirft den Fokus darauf
            // (er landete dann oben auf der Serverwahl). Danach den Fokus setzen und nachsehen, ob er ankam.
            for versuch in 1...4 {
                rollen.scrollTo(ziel, anchor: .center)
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                if oberflaeche.fokusZiel == ziel {
                    // Gleicher Wert loest onChange nicht aus: erst leeren, einen Durchlauf abwarten
                    oberflaeche.fokusZiel = nil
                    try? await Task.sleep(for: .milliseconds(50))
                }
                oberflaeche.fokusZiel = ziel
                for _ in 0..<10 {
                    try? await Task.sleep(for: .milliseconds(100))
                    if oberflaeche.fokus == ziel {
                        wh.rollenErledigt("fokus \(ziel) (Kachel \(i + 1) von \(alle.count), Versuch \(versuch))")
                        return
                    }
                }
                guard !Task.isCancelled else { return }
            }
            wh.rollenErledigt("fokus verfehlt \(ziel) (steht auf \(oberflaeche.fokus ?? "nichts"))")
            #else
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            rollen.scrollTo(ziel, anchor: .top)
            wh.sichtbarOben = ziel
            wh.rollenErledigt("gerollt \(ziel) (Kachel \(i + 1) von \(alle.count))")
            #endif
            return
        }
        if !l.suche.isEmpty, l.weiter != nil, rollNachgeladen < 10 {
            rollNachgeladen += 1
            await l.sucheLaden(server, neu: false)
            return
        }
        wh.rollenErledigt("nicht gefunden: \(ziel) (\(alle.count) Kacheln)")
    }

    /// Erste Kachel ohne die ganze Reihenfolge (die baut je Aufruf ein Feld mit allen Kacheln)
    static func ersteKachel(_ oberflaeche: Oberflaeche) -> String? {
        let l = oberflaeche.titelListe
        if l.zeigtWeiterschauen {
            if let e = oberflaeche.weiterschauen.sichtbar.first { return "weiterschauen:\(e.titelID)" }
            if let m = oberflaeche.merkliste.sichtbar.first { return "merkliste:\(m)" }
        }
        return l.sichtbar.first?.id
    }

    /// Alle Kacheln in Lese-Reihenfolge (fuer Startfokus und Pfeiltasten)
    private var reihenfolge: [String] {
        let l = oberflaeche.titelListe, w = oberflaeche.weiterschauen
        let oben = l.zeigtWeiterschauen ? w.sichtbar.map { "weiterschauen:\($0.titelID)" } : []
        let merk = l.zeigtWeiterschauen ? oberflaeche.merkliste.sichtbar.map { "merkliste:\($0)" } : []
        return oben + merk + l.sichtbar.map(\.id)
    }

    var body: some View {
        let l = oberflaeche.titelListe, w = oberflaeche.weiterschauen
        @Bindable var liste = l
        // Lage der Ruckler (Befund 12): jedes Neurechnen dieses Rumpfs zaehlt (diagnose_lesen oberflaeche.raster_rumpf)
        let _ = Fluessigkeit.geteilt.rasterNeu()
        // Einmal je Rumpf (10.000 Titel: Filter der Altersfreigabe ueber alle Eintraege)
        let alle = l.sichtbar
        let letzte = alle.last?.id
        #if os(tvOS)
        let sichtbar = alle.count > grenze ? Array(alle.prefix(grenze)) : alle
        // Nachladen, sobald eine Kachel 100 vor dem Ende erscheint (gut 16 Zeilen bei 6 Spalten)
        let nachladenBei = sichtbar.count < alle.count ? sichtbar[sichtbar.count - 100].id : nil
        #else
        let sichtbar = alle
        #endif
        let wh = oberflaeche.wiederherstellung
        // Nach dem Start zur gemerkten Kachel (Zustand wiederherstellen); neu versucht, wenn die Liste waechst
        let rollAufgabe = wh.rollZiel.map { "\($0)|\(alle.count)|\(l.laedt)|\(l.aktuell)" }
        ScrollViewReader { rollen in
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                kopfzeile(liste: liste)
                if let m = l.meldung ?? w.meldung { Text(m).foregroundStyle(Color.warnung) }
                if l.zeigtWeiterschauen, !w.sichtbar.isEmpty {
                    Text("Weiterschauen").font(.title3).foregroundStyle(.nebentext)
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: Self.abstand) {
                            ForEach(w.sichtbar) { e in
                                Kachel(titelID: e.titelID, name: e.name, jahr: e.jahr, unterzeile: e.unterzeile, anteil: e.anteil,
                                       breite: kachelBreite * 0.9, kennung: "weiterschauen:\(e.titelID)", ersatz: e.serie, fokus: fokus) {
                                    oeffne("weiterschauen:\(e.titelID)")
                                }
                                .equatable()
                            }
                        }
                        .padding(.vertical, Self.abstand / 2)
                    }
                    .scrollClipDisabled()
                    .fokusBereich()
                }
                if l.zeigtWeiterschauen, oberflaeche.merkliste.verfuegbar, !oberflaeche.merkliste.sichtbar.isEmpty {
                    let m = oberflaeche.merkliste
                    Text("Merkliste").font(.title3).foregroundStyle(.nebentext)
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: Self.abstand) {
                            ForEach(m.sichtbar, id: \.self) { id in
                                Kachel(titelID: id, name: m.name(id), jahr: m.jahr(id), unterzeile: "", anteil: nil,
                                       breite: kachelBreite * 0.9, kennung: "merkliste:\(id)", ersatz: m.serie(id), fokus: fokus) {
                                    oeffne("merkliste:\(id)")
                                }
                                .equatable()
                            }
                        }
                        .padding(.vertical, Self.abstand / 2)
                    }
                    .scrollClipDisabled()
                    .fokusBereich()
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Self.abstand, alignment: .top), count: spalten),
                          alignment: .leading, spacing: Self.abstand * 1.2) {
                    ForEach(sichtbar) { e in
                        Group {
                            switch e {
                            case .titel(let t):
                                Kachel(titelID: PosterLager.kennung(t), name: t.titel, jahr: t.jahr, unterzeile: Self.unterzeile(t), anteil: nil, breite: nil,
                                       kennung: e.id, gedimmt: !t.verfuegbar, hinweis: t.verfuegbar ? nil : t.verfuegbarGrund ?? "",
                                       ersatz: t.serie.map(Serie.schluessel), treffer: Trefferhinweis.text(t),
                                       trefferGrund: Trefferhinweis.kennung(t), format: oberflaeche.format(t), fokus: fokus) { oeffne(e.id) }
                                    .equatable()
                            case .serie(let s):
                                Kachel(titelID: s.posterTitel, name: s.titel, jahr: nil, unterzeile: s.unterzeile, anteil: nil,
                                       breite: nil, kennung: e.id, stapel: true, treffer: Trefferhinweis.text(s),
                                       trefferGrund: Trefferhinweis.kennung(s.besterTreffer), fokus: fokus) { oeffne(e.id) }
                                    .equatable()
                            }
                        }
                        .onAppear {
                            if !l.suche.isEmpty, e.id == letzte { Task { await l.sucheLaden(server, neu: false) } }
                            #if os(tvOS)
                            if e.id == nachladenBei { grenze += Self.schritt; Fluessigkeit.geteilt.ereignis("raster_waechst", "\(grenze)") }
                            #endif
                        }
                    }
                }
                #if !os(tvOS)
                .scrollTargetLayout()
                #endif
                .fokusBereich()
                if l.laedt { ProgressView().frame(maxWidth: .infinity) }
                if alle.isEmpty, !l.laedt, l.geladenFuer != nil {
                    if l.suche.isEmpty {
                        Text("Keine Titel.").foregroundStyle(.nebentext)
                    } else {
                        // Leere Trefferliste mit Hinweis, was die Suche durchsucht (Server ab Sitzung 30: tolerant)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Nichts gefunden für „\(l.suche)“.").foregroundStyle(.nebentext)
                            Text("Gesucht wird in Titel, Originaltitel, Serien und Folgen, Besetzung, Regie und Inhalt; ein kleiner Tippfehler wird verziehen. Weniger oder kürzere Wörter finden mehr.")
                                .font(.callout).foregroundStyle(.nebentext)
                        }
                        .accessibilityElement(children: .combine)
                        .kennung("suche_leer")
                    }
                }
            }
            .padding(.horizontal, Self.rand)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { breite = $0 - 2 * Self.rand }
        }
        .oberflaechenGrund(Palette.grundBibliothek)
        // Rollposition fuer den Neustart: sichtbare Kacheln des Rasters (ohne Beobachtung, rechnet nichts neu)
        #if !os(tvOS)
        .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.5) { ids in wh.sichtbareKacheln = Set(ids) }
        #endif
        // Ruckler beim Rollen messen (diagnose_lesen "oberflaeche", HUD); auf tvOS rollt auch der Fokus
        .onScrollPhaseChange { alt, phase in
            Fluessigkeit.geteilt.rollen(phase.isScrolling)
            let merken = wh.rollphase(phase.isScrolling, vorher: alt.isScrolling)
            if phase == .idle, merken { merkeRollposition(alle) }
        }
        .task(id: rollAufgabe) { await rolleZumZiel(alle, rollen: rollen) }
        #if os(tvOS)
        // Fokuswunsch der Steuerung (Befund 11 und 12): in einer eigenen kleinen Ansicht, damit dieser Rumpf nicht an
        // `fokusZiel` haengt (sonst rechnete jeder Schritt der Steuerung das ganze Raster neu, mitten im Rollen)
        .background { FokusZielRoller(rollen: rollen, spalten: spalten, grenze: $grenze) }
        #endif
        }
        #if !os(tvOS)
        // Messung grosser Kataloge (Steuerung `rollen`): rollt die Rollansicht von AppKit/UIKit direkt wie eine Hand,
        // ohne Zustand der Ansicht (eine ScrollPosition rechnete je Takt den Rumpf mit allen Kacheln neu)
        .task(id: oberflaeche.rollauftrag) {
            guard let a = oberflaeche.rollauftrag else { return }
            await KatalogLast.rollen(a)
            // Direkt gerollt meldet SwiftUI keine Rollphase: die Stelle hier merken (Liste neu, sie kann gewachsen sein).
            // Vor dem Leeren des Auftrags: das aendert die ID dieser Aufgabe und bricht sie ab.
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { merkeRollposition(oberflaeche.titelListe.sichtbar) }
            if oberflaeche.rollauftrag?.nr == a.nr { oberflaeche.rollauftrag = nil }
        }
        #endif
        #if os(macOS)
        // Tastatur: Pfeile bewegen die Auswahl, Return oeffnet, Escape hebt sie auf
        .focusable()
        .focusEffectDisabled()
        .onMoveCommand { richtung in bewege(richtung) }
        .onKeyPress(.return) {
            guard let a = oberflaeche.auswahl else { return .ignored }
            oeffne(a)
            return .handled
        }
        .onExitCommand { oberflaeche.auswahl = nil }
        #endif
        .task(id: l.abfrageSchluessel) {
            guard !l.aktuell else { return }
            if l.geladenFuer != nil { try? await Task.sleep(for: .milliseconds(250)) }
            guard !Task.isCancelled else { return }
            await l.ladeWennNoetig(server)
            // Beim Start laedt `erststart` Weiterschauen schon (geteilt bzw. frisch, keine zweite Abfrage)
            await w.ladeWennAlt(server, liste: l)
            // Die Merkliste ist nachrangig (Startfolge): beim Start nach Katalog und Weiterschauen
            await Startfolge.nachrangig("merkliste")
            await oberflaeche.merkliste.ladeWennAlt(server, liste: l)
        }
        // Wieder erschienen (zurueck aus Titel, Serie, Wiedergabe): nur neu laden, was aelter als 30 s ist oder sich
        // durch eine Wiedergabe geaendert hat (abgleich.md 16: sonst je Rueckweg Fortschritt, Merkliste und Folgen)
        .task {
            if l.geladenFuer != nil {
                await w.ladeWennAlt(server, liste: l)
                await oberflaeche.merkliste.ladeWennAlt(server, liste: l)
            }
        }
        #if os(tvOS)
        // Neue Abfrage (Suche, Filter, Sortierung): wieder mit dem ersten Schritt
        .onChange(of: l.abfrageSchluessel) { grenze = Self.schritt }
        #endif
    }

    #if os(tvOS)
    static let rand: CGFloat = 8
    #else
    static let rand: CGFloat = 20
    #endif

    /// Jahr unter dem Plakat (Entwurf), nicht erreichbar mit Grund (Verfuegbarkeit)
    static func unterzeile(_ t: TitelKurz) -> String? {
        let teile = [t.jahr.map(String.init), t.verfuegbar ? nil : Verfuegbarkeit.kurz(t.verfuegbarGrund)].compactMap { $0 }
        return teile.isEmpty ? nil : teile.joined(separator: " · ")
    }

    /// Kopf der Bibliothek (Entwurf): Bereich und Anzahl links, rechts Format-Chips und Sortierung; darunter auf tvOS
    /// im Bereich Suche das Suchfeld, dann Serverwahl, Jahre und Genres
    @ViewBuilder
    private func kopfzeile(liste: TitelListe) -> some View {
        @Bindable var liste = liste
        let b = oberflaeche.bereich
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 18) {
                kopfTitel(liste, b)
                Spacer(minLength: 20)
                formatChips(liste)
                sortierKnopf(liste)
            }
            VStack(alignment: .leading, spacing: 12) {
                kopfTitel(liste, b)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) { formatChips(liste); sortierKnopf(liste) }.padding(.vertical, 4)
                }
                .scrollClipDisabled()
            }
        }
        .padding(.top, Self.kopfOben)
        .fokusBereich()
        #if os(tvOS)
        if b == .suche {
            HStack(spacing: 16) {
                // Suchfeld statt .searchable: dessen Tastatur stuende oben und naehme den Startfokus
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.neben)
                TextField("Titel suchen", text: $liste.suche)
                    .autocorrectionDisabled()
                    .focused(fokus, equals: "suche")
                    .kennung("suche")
                    .frame(maxWidth: 760)
                Spacer()
            }
        }
        #endif
        if liste.genresDa == true || server.gekoppelt { filterleiste(liste) }
    }

    @ViewBuilder private func kopfTitel(_ liste: TitelListe, _ b: Oberflaeche.Bereich) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 18) {
            Text(b == .suche && !liste.suche.isEmpty ? String(localized: "Treffer") : b == .start ? String(localized: "Bibliothek") : b.name)
                .font(Schrift.bibliothekKopf).foregroundStyle(Palette.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .kennung("bibliothek_kopf")
            Text(ueberschrift(liste)).font(Schrift.anzahl).foregroundStyle(Palette.neben2)
                .fixedSize(horizontal: false, vertical: true)
                .kennung("bibliothek_anzahl")
        }
    }

    /// Format-Chips Alle / 4K UHD / Blu-ray / DVD: nur Formate, die die App fuer jeden Titel der Liste kennt (DVD aus
    /// `umwandlung`, sonst aus geladenen Titeln); die Liste des Servers nennt die Technik nicht (offen.md 2b)
    @ViewBuilder private func formatChips(_ liste: TitelListe) -> some View {
        let formate = oberflaeche.bekannteFormate()
        if !formate.isEmpty, oberflaeche.bereich != .serien {
            HStack(spacing: 12) {
                chip(String(localized: "Alle"), gewaehlt: liste.formatFilter == nil, kennung: "format:alle") { liste.formatFilter = nil }
                ForEach(formate.sorted().reversed(), id: \.self) { f in
                    chip(f.name, gewaehlt: liste.formatFilter == f, kennung: "format:\(f.kennung)") {
                        liste.formatFilter = liste.formatFilter == f ? nil : f
                    }
                }
            }
        }
    }

    private func chip(_ name: String, gewaehlt: Bool, kennung: String, aktion: @escaping () -> Void) -> some View {
        Button {
            aktion()
            Task { @MainActor in fokus.wrappedValue = kennung }
        } label: { Text(name) }
        .buttonStyle(ChipStil(gewaehlt: gewaehlt))
        .focused(fokus, equals: kennung)
        .kennung(kennung)
        .accessibilityAddTraits(gewaehlt ? .isSelected : [])
    }

    /// "Sortiert: Zuletzt hinzugefuegt" (Menue; nur mit Metadaten am Server, aeltere uebergehen die Sortierung)
    @ViewBuilder private func sortierKnopf(_ liste: TitelListe) -> some View {
        @Bindable var liste = liste
        if liste.genresDa == true {
            Menu {
                Picker("Sortierung", selection: $liste.kriterien.sortierung) {
                    ForEach([nil] + TitelListe.Kriterien.sortierungen.filter { $0 != "name" }, id: \.self) { o in
                        Text(TitelListe.Kriterien.sortierungName(o)).tag(o)
                    }
                }
            } label: {
                Label(String(localized: "Sortiert: \(TitelListe.Kriterien.sortierungName(liste.kriterien.sortierung))"),
                      systemImage: "arrow.up.arrow.down")
                    .menuKennung("sortierung")
            }
            .accessibilityLabel("Sortierung")
            .accessibilityValue(TitelListe.Kriterien.sortierungName(liste.kriterien.sortierung))
            .kennung("sortierung")
            .menuLeistenKnopf()
            .focused(fokus, equals: "sortierung")
        }
    }

    #if os(tvOS)
    static let kopfOben: CGFloat = 0
    #else
    static let kopfOben: CGFloat = 8
    #endif

    /// Sortierung, Jahrzehnt und Genres (mit Zahl der Titel). Nur bei Servern mit Metadaten (`GET /genres`); aeltere
    /// uebergehen die Parameter, die Auswahl wuerde dort nichts bewirken. Kennungen `sortierung`, `jahre`, `genre:<id>`.
    @ViewBuilder
    private func filterleiste(_ liste: TitelListe) -> some View {
        @Bindable var liste = liste
        ScrollView(.horizontal) {
            HStack(spacing: 14) {
                #if os(tvOS)
                // Serverwahl (Stufe A): auf tvOS in der Mediathek, mit Name des gezeigten Servers, vorn in der Leiste
                if server.gekoppelt {
                    Button {
                        oberflaeche.serverWahl.offen = true
                        oberflaeche.einstellungen = true
                    } label: {
                        Label(server.eingetragen?.name ?? String(localized: "Server"), systemImage: "server.rack")
                    }
                    .leistenKnopf()
                    .focused(fokus, equals: "server_wahl_oeffnen")
                    .kennung("server_wahl_oeffnen")
                }
                #endif
                if liste.genresDa == true {
                Menu {
                    Button("Alle Jahre") { liste.kriterien.jahrVon = nil; liste.kriterien.jahrBis = nil }
                    ForEach(TitelListe.Kriterien.jahrzehnte, id: \.self) { j in
                        Button(String(localized: "\(String(j))er")) { liste.kriterien.jahrVon = j; liste.kriterien.jahrBis = j + 9 }
                    }
                    Button(String(localized: "bis \(String(TitelListe.Kriterien.jahrzehnte.last! - 1))")) {
                        liste.kriterien.jahrVon = nil; liste.kriterien.jahrBis = TitelListe.Kriterien.jahrzehnte.last! - 1
                    }
                } label: {
                    Label(liste.kriterien.jahreName, systemImage: "calendar")
                        .menuKennung("jahre")
                }
                .accessibilityLabel("Jahre")
                .accessibilityValue(liste.kriterien.jahreName)
                .kennung("jahre")
                .menuLeistenKnopf()
                .focused(fokus, equals: "jahre")
                GenreKnopf(name: String(localized: "Alle Genres"), anzahl: nil, gewaehlt: liste.kriterien.genre == nil,
                           kennung: "genre:alle", fokus: fokus) { liste.kriterien.genre = nil }
                ForEach(liste.genreKnoepfe) { g in
                    switch g.art {
                    case .klappe:
                        // Sonstiges filtert nicht selbst, es klappt seine Einzelgenres auf
                        let offen = liste.sonstigesOffen || liste.genreKnoepfe.contains { $0.art == .unter }
                        GenreKnopf(name: g.name, anzahl: nil, gewaehlt: false, kennung: "genre:\(g.id)", fokus: fokus,
                                   klappe: offen) {
                            withAnimation { liste.sonstigesOffen = !offen }
                        }
                    case .genre, .unter:
                        GenreKnopf(name: g.name, anzahl: g.anzahl, gewaehlt: liste.kriterien.genre == g.id, kennung: "genre:\(g.id)",
                                   fokus: fokus) { liste.kriterien.genre = liste.kriterien.genre == g.id ? nil : g.id }
                    }
                }
                }
            }
            .padding(.vertical, 6)
        }
        .scrollClipDisabled()
    }

    private func ueberschrift(_ l: TitelListe) -> String {
        if !l.suche.isEmpty { return l.gesamt.map { String(localized: "\(l.sichtbar.count) von \($0)") } ?? String(localized: "\(l.sichtbar.count) Titel") }
        if l.kriterien.aktiv {
            let genre = l.kriterien.genre.map { id in l.genreName(id) ?? id }
            let teile = [genre, l.kriterien.jahrVon == nil && l.kriterien.jahrBis == nil ? nil : l.kriterien.jahreName].compactMap { $0 }
            let n = l.gesamt.map { String(localized: "\($0) Titel") }
            return ([teile.isEmpty ? String(localized: "Alle Titel") : teile.joined(separator: " · ")] + [n].compactMap { $0 }).joined(separator: " – ")
        }
        // Entwurf: "26 Titel" neben der Ueberschrift (Eintraege: Serien zaehlen einmal)
        return String(localized: "\(l.sichtbar.count) Titel")
    }

    private func oeffne(_ kennung: String) {
        oberflaeche.auswahl = kennung
        let teile = kennung.split(separator: ":", maxSplits: 1).map(String.init)
        guard teile.count == 2 else { return }
        switch teile[0] {
        case "serie": oberflaeche.pfad.append(.serie(teile[1]))
        default: oberflaeche.pfad.append(.titel(teile[1]))
        }
    }

    #if os(macOS)
    private func bewege(_ r: MoveCommandDirection) {
        let alle = reihenfolge
        guard !alle.isEmpty else { return }
        guard let a = oberflaeche.auswahl, let i = alle.firstIndex(of: a) else { oberflaeche.auswahl = alle.first; return }
        let oben = alle.prefix { $0.hasPrefix("weiterschauen:") }.count
        var j = i
        switch r {
        case .left: j = i - 1
        case .right: j = i + 1
        case .down: j = i < oben ? oben + min(i, spalten - 1) : i + spalten
        case .up: j = i < oben ? i : (i - oben < spalten ? (oben > 0 ? min(i - oben, oben - 1) : i) : i - spalten)
        @unknown default: break
        }
        oberflaeche.auswahl = alle[max(0, min(alle.count - 1, j))]
    }
    #endif
}

extension View {
    /// Knopf der Kopf- und Filterleiste: auf iOS und macOS `.bordered` (gewaehlt `.borderedProminent`), auf tvOS
    /// `LeistenKnopfStil` mit eigenen Farben (Befund 17, siehe dort).
    @ViewBuilder func leistenKnopf(gewaehlt: Bool = false) -> some View {
        #if os(tvOS)
        buttonStyle(LeistenKnopfStil(gewaehlt: gewaehlt))
        #else
        // Chips des Entwurfs (Engine 51): gewaehlt weiss mit dunkler Schrift, sonst weiss 12 %, ohne Akzentfarbe
        buttonStyle(ChipStil(gewaehlt: gewaehlt))
        #endif
    }
}

#if os(tvOS)
/// Knopfstil der Kopf- und Filterleiste auf tvOS (Serverwahl, Sortierung, Jahre, Genres) mit eigenen Farben statt des
/// Systemstils `.bordered`. Befund 17 (Apple TV ohne eingeschalteten Fernseher): auf dem Bildschirmfoto waren die Knoepfe
/// weisse Pillen ohne Text; Grund und Schrift des Systemstils (Material, lebendige Schrift) zeichnet der Render-Server,
/// und ohne Display kamen sie weiss bzw. gar nicht mit. Im Simulator (Debug, Release-Test) und am Fernseher (Befund 16)
/// war der Text da. Mit festen Farben haengt die Leiste davon nicht mehr ab: ohne Fokus weisse Schrift auf dunklem Grau
/// (gewaehlt heller und fett), mit Fokus schwarz auf Weiss und vergroessert wie die Systemknoepfe.
struct LeistenKnopfStil: ButtonStyle {
    var gewaehlt = false

    func makeBody(configuration: Configuration) -> some View { Inhalt(configuration: configuration, gewaehlt: gewaehlt) }

    private struct Inhalt: View {
        let configuration: ButtonStyleConfiguration
        let gewaehlt: Bool
        @Environment(\.isFocused) private var fokus

        var body: some View {
            configuration.label
                .fontWeight(gewaehlt ? .bold : .medium)
                .foregroundStyle(fokus ? Color.black : Color.white)
                // Zahlen und Nebentext im Etikett (`.nebentext`) bleiben auf Weiss lesbar: mit Fokus die helle Fassung
                .environment(\.colorScheme, fokus ? .light : .dark)
                .padding(.horizontal, 28)
                .padding(.vertical, 14)
                .background(Capsule().fill(fokus ? Color.white : Color.white.opacity(gewaehlt ? 0.34 : 0.16)))
                .scaleEffect(configuration.isPressed ? 0.97 : fokus ? 1.08 : 1)
                .shadow(color: .black.opacity(fokus ? 0.35 : 0), radius: fokus ? 12 : 0, y: fokus ? 6 : 0)
                .animation(.easeOut(duration: 0.15), value: fokus)
        }
    }
}
#endif

/// Ein Genre der Filterleiste: Name und Zahl der Titel; gewaehlt hervorgehoben (zweites Antippen hebt die Wahl auf).
private struct GenreKnopf: View {
    let name: String
    let anzahl: Int?
    let gewaehlt: Bool
    let kennung: String
    let fokus: FocusState<String?>.Binding
    /// nil: gewoehnliches Genre; sonst aufklappbar (true = offen)
    var klappe: Bool? = nil
    let aktion: () -> Void

    var body: some View {
        // Der Stilwechsel (gewaehlt/nicht) gibt dem Knopf eine neue Identitaet; ohne Rueckgabe sprang der Fokus auf tvOS
        // an den Anfang der Leiste (FilterTests).
        let knopf = Button {
            aktion()
            Task { @MainActor in fokus.wrappedValue = kennung }
        } label: {
            HStack(spacing: 6) {
                Text(name)
                if let anzahl {
                    #if os(tvOS)
                    Text(verbatim: "\(anzahl)").monospacedDigit().foregroundStyle(gewaehlt ? Color.primary : Color.nebentext)
                    #else
                    Text(verbatim: "\(anzahl)").monospacedDigit().opacity(0.62)
                    #endif
                }
                if let klappe { Image(systemName: klappe ? "chevron.left" : "chevron.right").accessibilityHidden(true) }
            }
        }
        knopf.leistenKnopf(gewaehlt: gewaehlt)
        .focused(fokus, equals: kennung)
        .kennung(kennung)
        .accessibilityLabel(anzahl.map { String(localized: "\(name), \($0) Titel") } ?? name)
        .accessibilityAddTraits(gewaehlt ? .isSelected : [])
        .accessibilityValue(klappe.map { $0 ? String(localized: "aufgeklappt") : String(localized: "zugeklappt") } ?? "")
    }
}

#if os(tvOS)
/// Fokuswunsch der Steuerung auf eine Kachel des Rasters (tvOS). Das LazyVGrid erzeugt nur Kacheln in der Naehe des
/// Sichtbaren; einen Fokus auf eine nicht erzeugte Kachel verwirft tvOS still. Deshalb:
/// - mehr als eine Zeile weg (aus Kopf, Filtern, Weiterschauen, oder viele Zeilen weiter): sofort hinrollen;
/// - eine Zeile weiter: wie mit der Fernbedienung der Fokus-Engine ueberlassen (sie rollt selbst); ist der Fokus nach
///   200 ms nicht angekommen, war die Kachel nicht erzeugt (Befund 12: am Ende der Liste, zwei Schritte nacheinander
///   verfehlt), dann knapp hinrollen. `FokusAbgleich` setzt den Fokus bei 330 und 830 ms noch einmal.
/// Eigene Ansicht, damit nur sie an `fokusZiel` haengt, nicht der Rumpf des Rasters.
private struct FokusZielRoller: View {
    @Environment(Oberflaeche.self) private var oberflaeche
    let rollen: ScrollViewProxy
    let spalten: Int
    @Binding var grenze: Int

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: oberflaeche.fokusZiel) { _, ziel in
                guard let ziel else { return }
                let alle = oberflaeche.titelListe.sichtbar
                guard let i = alle.firstIndex(where: { $0.id == ziel }) else { return }
                let jetzt = oberflaeche.fokus.flatMap { f in alle.firstIndex { $0.id == f } }
                if i >= grenze { grenze = (i / KachelRasterSchritt.schritt + 1) * KachelRasterSchritt.schritt }
                if let jetzt, abs(jetzt - i) <= spalten {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(200))
                        guard oberflaeche.fokusZiel == ziel, oberflaeche.fokus != ziel else { return }
                        Fluessigkeit.geteilt.ereignis("fokus_hingerollt", ziel)
                        rollen.scrollTo(ziel)
                    }
                    return
                }
                rollen.scrollTo(ziel, anchor: .center)
            }
    }
}

/// Knopfstil der Kachel: Anheben mit Schatten ohne Parallaxe (Entwurf, Engine 51; die Parallaxe ruckelte am Apple TV,
/// Befund 16); mit `-kachel-stil karte` (Debug, Release-Test) der Karten-Effekt des Systems zum Vergleich
private struct KachelKnopfStil: ViewModifier {
    func body(content: Content) -> some View {
        if Startargumente.kachelEinfach { content.buttonStyle(EinfacheKachel()) } else { content.buttonStyle(.card) }
    }
}

/// Standard seit Engine 51: angehoben mit Schatten (`PlakatKnopfStil`, Entwurf); vorher Vergroesserung mit weissem Rand
private typealias EinfacheKachel = PlakatKnopfStil

/// Schrittweite des tvOS-Rasters (auch fuer `FokusZielRoller`)
enum KachelRasterSchritt {
    static let schritt = 600
}
#endif

/// Poster-Kachel: das Poster ist der Knopf, Name und Zeile darunter. Serien zeigen einen Stapel.
struct Kachel: View, Equatable {
    @Environment(Oberflaeche.self) private var oberflaeche
    /// Eigener Fokus fuer die Hervorhebung: liest die Kachel den Fokus des Rasters (`fokus.wrappedValue`), haengt jede
    /// erzeugte Kachel an ihm und rechnet bei jedem Druck neu (docs/offen.md 0i); so nur die alte und die neue
    @FocusState private var hatFokus: Bool
    let titelID: String
    let name: String
    let jahr: Int?
    let unterzeile: String?
    let anteil: Double?
    let breite: CGFloat?
    let kennung: String
    var gedimmt = false
    /// Nicht verfuegbar: Grund (`verfuegbar_grund`, "" = ohne) als Plakette auf dem Poster
    var hinweis: String? = nil
    var stapel = false
    /// Poster, wenn der Titel keins hat (Folge: das ihrer Serie)
    var ersatz: String? = nil
    /// Suchtreffer: worueber gefunden (Trefferhinweis, dezent unter dem Namen) und der Grund als Kennung
    var treffer: String? = nil
    var trefferGrund: String? = nil
    /// Formatklasse oben rechts ("4K", "BD", "DVD"), nur wenn die App die Technik kennt
    var format: TechnikAbzeichen.Format? = nil
    /// Nur das Plakat (Reihe "Zuletzt hinzugefuegt" im Entwurf); VoiceOver liest den Namen weiter
    var ohneText = false
    let fokus: FocusState<String?>.Binding
    let aktion: () -> Void

    private var hervorgehoben: Bool { hatFokus || oberflaeche.auswahl == kennung }

    /// Gleich, wenn alles Gezeigte gleich ist; Fokus-Bindung und Aktion (oeffnet `kennung`) zaehlen nicht
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.titelID == b.titelID && a.name == b.name && a.jahr == b.jahr && a.unterzeile == b.unterzeile && a.anteil == b.anteil
            && a.breite == b.breite && a.kennung == b.kennung && a.gedimmt == b.gedimmt && a.hinweis == b.hinweis
            && a.stapel == b.stapel && a.ersatz == b.ersatz && a.treffer == b.treffer && a.trefferGrund == b.trefferGrund
            && a.format == b.format && a.ohneText == b.ohneText
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Self.textAbstand) {
            Button(action: aktion) {
                PosterBild(titelID: titelID, name: name, jahr: jahr, ersatz: ersatz)
                    .background(Palette.flaeche2)
                    .overlay(alignment: .bottom) {
                        if let anteil {
                            GeometryReader { g in
                                ZStack(alignment: .leading) {
                                    Rectangle().fill(.black.opacity(0.55))
                                    Rectangle().fill(Palette.text).frame(width: g.size.width * anteil)
                                }
                            }
                            .frame(height: 6)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if stapel {
                            Image(systemName: "square.stack.fill").foregroundStyle(Palette.text).padding(6)
                                .background(.black.opacity(0.6), in: Circle()).padding(6)
                        } else if let format {
                            FormatAbzeichen(format: format)
                        }
                    }
                    .opacity(gedimmt ? 0.5 : 1)
                    .overlay(alignment: .topLeading) {
                        if let hinweis {
                            // Teil des Knopfs: VoiceOver liest Name und Unterzeile (accessibilityValue), die den Grund nennt
                            Label(Verfuegbarkeit.kurz(hinweis.isEmpty ? nil : hinweis), systemImage: Verfuegbarkeit.symbol(hinweis))
                                .font(.caption2.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(.black.opacity(0.75), in: Capsule())
                                .padding(6).accessibilityHidden(true)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: Self.ecke, style: .continuous))
                    #if !os(tvOS)
                    .overlay(RoundedRectangle(cornerRadius: Self.ecke).stroke(Palette.text, lineWidth: oberflaeche.auswahl == kennung ? 3 : 0))
                    .contentShape(Rectangle())
                    #endif
            }
            #if os(tvOS)
            .modifier(KachelKnopfStil())
            #else
            .buttonStyle(.plain)
            #endif
            #if os(iOS)
            // iPad mit Zeiger (Maus, Trackpad): Kachel hebt sich unter dem Zeiger wie auf tvOS unter dem Fokus
            .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: Self.ecke))
            .hoverEffect(.lift)
            #endif
            .focused(fokus, equals: kennung)
            .focused($hatFokus)
            .kennung(kennung)
            .accessibilityLabel(name)
            .accessibilityValue([format?.name, treffer, unterzeile].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))
            // Tastaturauswahl (Mac) fuer VoiceOver und UI-Tests sichtbar
            .accessibilityAddTraits(oberflaeche.auswahl == kennung ? .isSelected : [])
            // Zwei Zeilen: bei grosser Schrift (Dynamic Type) sonst abgeschnitten
            // Nicht vor VoiceOver verbergen: sichtbarer, aber verborgener Text ist selbst ein Audit-Befund
            if !ohneText {
            Text(name).font(Schrift.plakatTitel).lineLimit(2).foregroundStyle(hervorgehoben ? Palette.text : Palette.neben)
                .fixedSize(horizontal: false, vertical: true)
            }
            if let treffer {
                // Dezent: kleine Schrift mit Lupe, eine Zeile. Kennung `treffer_grund:<grund>:<kachel>` (sprachunabhaengig
                // fuer UI-Tests); nicht vor VoiceOver verbergen (sichtbarer, verborgener Text ist ein Audit-Befund)
                Label(treffer, systemImage: "magnifyingglass")
                    .font(Schrift.plakatJahr).foregroundStyle(Palette.neben2).lineLimit(1)
                    .kennung("treffer_grund:\(trefferGrund ?? "inhalt"):\(kennung)")
            }
            if !ohneText, let unterzeile, !unterzeile.isEmpty {
                Text(unterzeile).font(Schrift.plakatJahr).foregroundStyle(Palette.neben2).lineLimit(2)
            }
        }
        .frame(width: breite)
        .onAppear { KatalogLast.kachelErschienen(liste: oberflaeche.titelListe) }
    }

    #if os(tvOS)
    static let ecke: CGFloat = 10
    static let textAbstand: CGFloat = 10
    #else
    static let ecke: CGFloat = 8
    static let textAbstand: CGFloat = 5
    #endif
}

/// Kopf der Detailseite: Poster links; rechts Jahr, Laufzeit und FSK-Plakette, Genres, Folge, Originaltitel, Texte,
/// Regie und Besetzung aus den Metadaten. Kennungen `meta:kopf` und `meta:<feld>` wie in ansicht_lesen.
struct TitelKopf: View {
    let id: String
    let titel: Titel

    #if os(tvOS)
    static let posterBreite: CGFloat = 240
    #elseif os(macOS)
    static let posterBreite: CGFloat = 160
    #else
    static let posterBreite: CGFloat = 120
    #endif
    #if os(iOS)
    static let abstand: CGFloat = 16
    #else
    static let abstand: CGFloat = 40
    #endif

    var body: some View {
        let m = titel.metadaten
        let felder = Dictionary(MetadatenZeilen.zeilen(titel).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: Self.abstand) {
                PosterBild(titelID: titel.bilder?.poster.flatMap(PosterLager.serie(aus:)) ?? id, name: titel.identitaet.titel,
                           jahr: titel.identitaet.jahr, ersatz: titel.identitaet.serie.map(Serie.schluessel), ort: "detail")
                    .frame(width: Self.posterBreite)
                    // Schmuck: der Titel steht in der Ueberschrift
                    .accessibilityHidden(true)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 12) {
                    let zeile = [MetadatenZeilen.jahr(titel).map(String.init), MetadatenZeilen.laufzeit(titel).map { Zeit.dauer($0) }].compactMap { $0 }
                    if !zeile.isEmpty || m?.fsk != nil {
                        HStack(spacing: 12) {
                            if !zeile.isEmpty {
                                Text(zeile.joined(separator: " · ")).foregroundStyle(.nebentext).fixedSize(horizontal: false, vertical: true)
                                    .kennung("meta:kopf")
                            }
                            if let fsk = m?.fsk { FSKPlakette(stufe: fsk) }
                        }
                    }
                    if let g = felder["genres"] { Text(g.wert).foregroundStyle(.nebentext).kennung("meta:genres") }
                    if let f = felder["folge"] { Text(f.wert).font(.headline).kennung("meta:folge") }
                    if let o = felder["originaltitel"] {
                        Text("Originaltitel: \(o.wert)").font(.callout).foregroundStyle(.nebentext).kennung("meta:originaltitel")
                    }
                    #if !os(iOS)
                    texte(felder)
                    #endif
                }
            }
            #if os(iOS)
            // iPhone: neben dem Poster bleiben ~190 pt; die langen Texte in voller Breite darunter
            texte(felder).frame(maxWidth: .infinity, alignment: .leading)
            #endif
            // Bildnachweis zum Poster (Urheber, Lizenz, Seite des Bildes), wenn der Server einen nennt
            if titel.bilder?.poster != nil, let n = titel.bilder?.posterNachweis { BildnachweisZeile(nachweis: n) }
            // ... und zum Hintergrundbild (`hintergrund_nachweis`, Server-Sitzung 66; nur neben `hintergrund`)
            if titel.bilder?.hintergrund != nil, let n = titel.bilder?.hintergrundNachweis {
                BildnachweisZeile(nachweis: n, kennung: "bildnachweis_hintergrund", hintergrund: true)
            }
        }
        .padding(.vertical, 12)
    }

    /// Handlung, Beschreibung, Regie, Besetzung
    @ViewBuilder private func texte(_ felder: [String: MetadatenZeilen.Zeile]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(["folgenbeschreibung", "inhalt", "beschreibung"], id: \.self) { k in
                if let t = felder[k] {
                    // Volle Hoehe statt von der Listenzeile gestaucht (Audit: Text abgeschnitten)
                    Text(t.wert).font(.callout).lineLimit(k == "beschreibung" ? 3 : 8).fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(k == "beschreibung" && felder["inhalt"] != nil ? Color.nebentext : Color.primary)
                        .kennung("meta:\(k)")
                }
            }
            if let r = felder["regie"] {
                Text("Regie: \(r.wert)").font(.callout).foregroundStyle(.nebentext).fixedSize(horizontal: false, vertical: true)
                    .kennung("meta:regie")
            }
            if let b = felder["besetzung"] {
                Text("Besetzung: \(b.wert)").font(.callout).foregroundStyle(.nebentext).lineLimit(4).fixedSize(horizontal: false, vertical: true)
                    .kennung("meta:besetzung")
            }
        }
    }
}

private extension View {
    /// tvOS: Raster und Reihen als Fokusbereich ueber die ganze Breite. Sonst fuehrt "runter" von einem Knopf rechts in der
    /// Filterleiste ins Leere, wenn das gefilterte Raster nur Kacheln links hat (FilterTests).
    @ViewBuilder func fokusBereich() -> some View {
        #if os(tvOS)
        focusSection()
        #else
        self
        #endif
    }

    /// tvOS legt die Kennung eines `Menu` nicht auf den fokussierbaren Knopf, sondern nur auf das Bild darin (Kennung
    /// = Symbolname). Die UI-Tests lesen den Fokus ueber Kennungen; deshalb dort auch am Etikett.
    /// Menue der Filterleiste (Sortierung, Jahre): auf tvOS als Knopf im `LeistenKnopfStil`, sonst unveraendert
    @ViewBuilder func menuLeistenKnopf() -> some View {
        #if os(tvOS)
        menuStyle(.button).buttonStyle(LeistenKnopfStil())
        #else
        self
        #endif
    }

    @ViewBuilder func menuKennung(_ k: String) -> some View {
        #if os(tvOS)
        accessibilityIdentifier(k)
        #else
        self
        #endif
    }
}

extension TitelAnsicht.Kopf {
    /// Eine Zeile, wo nur eine Platz hat (tvOS-Leiste): "Hafenamt Lindholm · S01E02 · Ebbe"
    var eineZeile: String { unterzeile.map { "\($0) · \(titel)" } ?? titel }
}

extension View {
    /// Kopf der Detailseite in der Navigationsleiste. iPhone und iPad ab iOS 26 und Mac: Folgentitel als Titel, "Serie ·
    /// S01E02" als Untertitel der Leiste; iOS 18 bis 25 beides zweizeilig in der Mitte der (dann kompakten) Leiste.
    /// tvOS: eine Zeile, die Leiste ist breit genug.
    @ViewBuilder func titelKopf(_ k: TitelAnsicht.Kopf) -> some View {
        #if os(iOS)
        if let u = k.unterzeile {
            if #available(iOS 26, *) {
                navigationTitle(k.titel).navigationSubtitle(u)
            } else {
                navigationTitle(k.titel)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .principal) {
                            VStack(spacing: 0) {
                                Text(k.titel).font(.headline).lineLimit(1)
                                Text(u).font(.caption).foregroundStyle(.nebentext).lineLimit(1)
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(.isHeader)
                        }
                    }
            }
        } else {
            navigationTitle(k.titel)
        }
        #elseif os(macOS)
        if let u = k.unterzeile { navigationTitle(k.titel).navigationSubtitle(u) } else { navigationTitle(k.titel) }
        #else
        navigationTitle(k.eineZeile)
        #endif
    }
}

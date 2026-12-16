import FilmhortProtokoll
import FilmhortSteuerung
import Foundation
import SwiftUI

// Zuordnung eines Titels in der Detailseite: Status, Belege, Kandidaten aus GET /pruefen, letzte Pruefung.
// Bestaetigen (PUT /titel/{id}/identitaet {status: bestaetigt}) und Kandidat waehlen ({tmdb_id} bzw. {wikidata_id},
// der Server holt die Daten und macht daraus einen Vorschlag mit neuen Belegen) brauchen das Recht `pflegen`.
// Kapitel einer Fassung: GET /dateien/{id}/kapitel.

extension ServerVerbindung {
    /// Pflege-Knoepfe: nil, solange `GET /ich` aussteht (Knoepfe noch nicht zeigen); sonst laut Rechten. Im Rueckfall
    /// ohne jede Angabe (alter Server, aeltere Kopplung, kein `-server-rechte`) zeigen, der Server antwortet dann mit 403.
    var darfPflegen: Bool? {
        if rechteQuelle == .unbekannt { return nil }
        return eingetragen?.rechte.map { $0.contains("pflegen") } ?? true
    }

    /// Antwort von GET /dateien/{id}/kapitel
    struct KapitelListe: Decodable { var eintraege: [FilmhortProtokoll.Kapitel] }

    /// nil: Server kennt den Endpunkt nicht oder hat keine Kapitel
    func kapitel(_ datei: String) async -> [FilmhortProtokoll.Kapitel]? {
        guard gekoppelt, let c = client else { return nil }
        // 503 datei_in_bewegung: nach der Zeit des Servers erneut (Bewegung.swift)
        let pfad = "/dateien/\(Self.pfadteil(datei))/kapitel"
        return try? await Self.mitBewegung(weg: "kapitel", datei: datei) {
            try await c.json(KapitelListe.self, "GET", pfad).eintraege
        }
    }

    /// GET /pruefen; mit `titel` nur fuer diese Titel (Server ab 870f295; aeltere ignorieren den Filter)
    func pruefliste(nach: Cursor?, titel: [String] = []) async throws -> Pruefliste {
        guard gekoppelt, let c = client else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.") }
        var abfrage = [URLQueryItem(name: "limit", value: "500")]
        if let nach { abfrage.append(URLQueryItem(name: "nach", value: nach)) }
        abfrage += titel.map { URLQueryItem(name: "titel", value: $0) }
        return try await c.json(Pruefliste.self, "GET", "/pruefen", abfrage: abfrage)
    }

    /// POST /pruefen/gleiche-filme (Server ab 61e8c76): zusammenlegen oder getrennt halten, Recht `pflegen`
    func gleicheFilmeEntscheiden(_ titel: [String], _ wahl: GleicheFilmeEntscheidung.Wahl) async throws -> GleicheFilmeErgebnis {
        guard gekoppelt, let c = client else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.") }
        let koerper = try JSONEncoder().encode(GleicheFilmeEntscheidung(titel: titel, entscheidung: wahl))
        do {
            let a = try await c.sende("POST", "/pruefen/gleiche-filme", koerper: koerper)
            return try JSONDecoder().decode(GleicheFilmeErgebnis.self, from: a.daten)
        } catch let f as SteuerFehler where f.status == 403 {
            merkeRechte(ohne: "pflegen")
            throw SteuerFehler("kein_zugriff", "Dem Zugang fehlt das Recht pflegen (\(f.meldung)).", status: 403)
        }
    }

    /// PUT /titel/{id}/identitaet mit einem Teil der Felder (nur was gesendet wird, aendert sich; `null` loescht)
    func identitaetSetzen(_ titel: String, _ aenderung: IdentitaetAenderung) async throws -> Identitaet {
        guard gekoppelt, let c = client else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.") }
        let koerper = try JSONEncoder().encode(aenderung)
        do {
            let a = try await c.sende("PUT", "/titel/\(Self.pfadteil(titel))/identitaet", koerper: koerper)
            return try JSONDecoder().decode(Identitaet.self, from: a.daten)
        } catch let f as SteuerFehler where f.status == 403 {
            merkeRechte(ohne: "pflegen")
            throw SteuerFehler("kein_zugriff", "Dem Zugang fehlt das Recht pflegen (\(f.meldung)).", status: 403)
        }
    }
}

/// Eintraege der Pruefliste je Titel (Grund, Kandidaten). Die Detailseite fragt `GET /pruefen?titel=<id>` fuer ihren
/// Titel; ein Server ohne den Filter liefert die ganze Liste, dann laedt das Lager einmal alle Seiten (wie frueher).
@Observable @MainActor
final class PrueflisteLager {
    private(set) var eintraege: [String: PruefEintrag] = [:]
    /// Gleiche Filme je Titel (`Pruefliste.gleiche_filme`, Server ab 61e8c76): Gruppen, in denen der Titel steht
    private(set) var gleiche: [String: [GleicheFilme]] = [:]
    /// Titel, fuer die eine Antwort da ist (auch: nichts zu pruefen)
    private(set) var geladenFuer: Set<String> = []
    /// Ganze Liste geladen (Rueckfall fuer Server ohne `titel=`)
    private(set) var ganzGeladen = false
    /// Server filtert nicht nach Titel (erkannt an fremden Eintraegen in der Antwort)
    private(set) var ohneFilter = false
    private(set) var meldung: String?
    /// Anfragen an den Server (fuer Steuerung und Messung)
    private(set) var anfragen = 0
    @ObservationIgnored private var laeuft: [String: Task<Void, Never>] = [:]

    func leeren() {
        laeuft.values.forEach { $0.cancel() }
        laeuft = [:]
        eintraege = [:]
        gleiche = [:]
        geladenFuer = []
        ganzGeladen = false
        ohneFilter = false
        meldung = nil
    }

    func eintrag(_ titel: String) -> PruefEintrag? { eintraege[titel] }

    func gleicheFilme(_ titel: String) -> [GleicheFilme] { gleiche[titel] ?? [] }

    func geladen(_ titel: String) -> Bool { ganzGeladen || geladenFuer.contains(titel) }

    func ladeWennNoetig(_ server: ServerVerbindung, titel: String) async {
        if geladen(titel) { return }
        let schluessel = ohneFilter ? "*" : titel
        if laeuft[schluessel] == nil {
            laeuft[schluessel] = Task {
                defer { laeuft[schluessel] = nil }
                do {
                    if !ohneFilter {
                        anfragen += 1
                        let p = try await server.pruefliste(nach: nil, titel: [titel])
                        if p.eintraege.allSatisfy({ $0.titel.id == titel }) {
                            // Nur zuweisen, was sich geaendert hat: eine gleiche Antwort (Nachzug nach dem Ereignis
                            // der eigenen Aenderung) zeichnet die Kandidaten sonst neu, gerade wenn man weiterdrueckt
                            for e in p.eintraege where eintraege[e.titel.id] != e { eintraege[e.titel.id] = e }
                            if p.eintraege.isEmpty, eintraege[titel] != nil { eintraege[titel] = nil }
                            let g = (p.gleicheFilme ?? []).filter { $0.titel.contains { $0.id == titel } }
                            if gleiche[titel] ?? [] != g { gleiche[titel] = g }
                            geladenFuer.insert(titel)
                            meldung = nil
                            return
                        }
                        ohneFilter = true
                    }
                    try await ladeGanz(server)
                } catch {
                    meldung = Fehlertext.anzeige(error)
                    geladenFuer.insert(titel)
                }
            }
        }
        await laeuft[schluessel]?.value
    }

    private func ladeGanz(_ server: ServerVerbindung) async throws {
        var alle: [String: PruefEintrag] = [:], gruppen: [String: [GleicheFilme]] = [:]
        var nach: Cursor?
        var seiten = 0
        repeat {
            anfragen += 1
            let p = try await server.pruefliste(nach: nach)
            for e in p.eintraege { alle[e.titel.id] = e }
            if seiten == 0 {
                for g in p.gleicheFilme ?? [] { for t in g.titel { gruppen[t.id, default: []].append(g) } }
            }
            nach = p.weiter
            seiten += 1
        } while nach != nil && seiten < 20
        eintraege = alle
        gleiche = gruppen
        ganzGeladen = true
        meldung = nil
    }

    /// Nach einer Aenderung: Eintrag weg; beim naechsten Oeffnen fragt die Detailseite neu (neue Kandidaten)
    func vergiss(_ titel: String) {
        eintraege[titel] = nil
        gleiche[titel] = nil
        geladenFuer.remove(titel)
    }

    /// Fuer eine offene Seite neu fragen, den alten Eintrag aber stehen lassen, bis die Antwort da ist: verschwinden die
    /// Kandidatenzeilen kurz ("werden geladen"), setzt tvOS den Fokus woanders hin und ein Druck auf die Fernbedienung
    /// in diesem Moment geht verloren (Engine 34: "Rueckgaengig" knapp nach dem Waehlen, beim Nachzug des Ereignisses
    /// 0,8 s nach der eigenen Aenderung). Fuer `ZuordnungsNachzug`; die eigene Aenderung selbst nimmt `vergiss`.
    func auffrischen(_ server: ServerVerbindung, titel: String) async {
        // Server ohne `titel=` (ganze Liste geladen): wie bisher nur vergessen, nicht die ganze Liste je Ereignis neu
        if ganzGeladen { return vergiss(titel) }
        geladenFuer.remove(titel)
        await ladeWennNoetig(server, titel: titel)
    }
}

/// Eine eigene Aenderung der Zuordnung: Stand vorher und nachher. "Rückgängig" schickt nur, was sich unterscheidet
/// (Kennungen, Titel, Jahr, Art, Serie, Status); die Belege rechnet der Server neu. Aendert jemand anderes den Titel
/// danach (`zuordnung.geaendert` mit anderem Stand), verfaellt der Schritt: Rueckgaengig wuerde dessen Aenderung mit
/// zuruecknehmen.
struct ZuordnungsSchritt {
    let vorher: Identitaet
    let vorherArt: TitelArt
    let nachher: Identitaet
    let nachherArt: TitelArt
    /// Was geaendert wurde (fuer die Meldung nach dem Zuruecknehmen)
    let text: String

    /// Aenderung, die `nachher` wieder zu `vorher` macht
    var rueckweg: IdentitaetAenderung {
        var a = IdentitaetAenderung()
        if vorher.tmdbId != nachher.tmdbId { a.tmdbId = vorher.tmdbId.map { .setzen($0) } ?? .loeschen }
        if vorher.wikidataId != nachher.wikidataId { a.wikidataId = vorher.wikidataId.map { .setzen($0) } ?? .loeschen }
        if vorher.titel != nachher.titel { a.titel = vorher.titel }
        if vorher.originaltitel != nachher.originaltitel { a.originaltitel = vorher.originaltitel.map { .setzen($0) } ?? .loeschen }
        if vorher.jahr != nachher.jahr { a.jahr = vorher.jahr.map { .setzen($0) } ?? .loeschen }
        if vorherArt != nachherArt { a.art = vorherArt }
        if vorher.serie != nachher.serie { a.serie = vorher.serie.map { .setzen($0) } ?? .loeschen }
        if vorher.status != nachher.status || vorher.gesperrt != nachher.gesperrt { a.status = vorher.status }
        // Ein gesperrter Titel aendert sich nur mit gesperrt: false; war er vorher bestaetigt, sperrt status bestaetigt neu
        if nachher.gesperrt, !(vorher.gesperrt && vorher.status == .bestaetigt) { a.gesperrt = false }
        return a
    }
}

/// Eingabe im Formular "Zuordnung ändern": Suchbegriff (Titel), Jahr, Film oder Folge mit Serie, Staffel, Folge.
/// Alles als Text wie in den Feldern; `aenderung` prueft und baut daraus den PUT.
struct ZuordnungsEingabe: Equatable {
    var titel = ""
    var jahr = ""
    var folge = false
    var serie = ""
    var staffel = ""
    var nummer = ""

    init() {}

    init(_ i: Identitaet, art: TitelArt) {
        titel = i.serie?.folgentitel ?? i.titel
        jahr = i.jahr.map(String.init) ?? ""
        folge = art == .folge || i.serie != nil
        serie = i.serie?.titel ?? ""
        staffel = i.serie.map { String($0.staffel) } ?? ""
        nummer = i.serie.map { String($0.folge) } ?? ""
    }

    /// Der PUT oder ein Fehlertext fuer das Formular. Alte Kennungen (TMDB, Wikidata) fallen weg: der Server gleicht
    /// ueber eine bekannte Kennung ab, nicht ueber den Suchtext, und eine falsche Kennung ist meist der Grund fuer das
    /// Aendern. Status Vorschlag (eine Angabe des Nutzers, noch nicht bestaetigt), entsperrt.
    func aenderung(vorher: Identitaet, art: TitelArt) -> Result<IdentitaetAenderung, ZuordnungsEingabe.Fehler> {
        let t = titel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return .failure(.init(String(localized: "Bitte einen Titel eingeben."))) }
        var a = IdentitaetAenderung(titel: t, status: .vorschlag)
        let j = jahr.trimmingCharacters(in: .whitespaces)
        if j.isEmpty {
            if vorher.jahr != nil { a.jahr = .loeschen }
        } else {
            guard let n = Int(j), (1870...2100).contains(n) else {
                return .failure(.init(String(localized: "Das Jahr muss zwischen 1870 und 2100 liegen.")))
            }
            a.jahr = .setzen(n)
        }
        if vorher.tmdbId != nil { a.tmdbId = .loeschen }
        if vorher.wikidataId != nil { a.wikidataId = .loeschen }
        if folge {
            let s = serie.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !s.isEmpty else { return .failure(.init(String(localized: "Bitte den Namen der Serie eingeben."))) }
            guard let st = Int(staffel.trimmingCharacters(in: .whitespaces)), st >= 0,
                  let f = Int(nummer.trimmingCharacters(in: .whitespaces)), f >= 1 else {
                return .failure(.init(String(localized: "Staffel und Folge als Zahl eingeben (Folge ab 1).")))
            }
            // Folgen tragen ihren Folgentitel in der Serie; der Titel der Folge ist der Suchbegriff
            a.serie = .setzen(SerienBezug(titel: s, staffel: st, folge: f, folgentitel: t == s ? nil : t))
            a.art = .folge
        } else {
            if vorher.serie != nil { a.serie = .loeschen }
            if art != .film { a.art = .film }
        }
        if vorher.gesperrt { a.gesperrt = false }
        return .success(a)
    }

    struct Fehler: Error, Equatable {
        let text: String
        init(_ text: String) { self.text = text }
    }
}

extension TitelStand {
    /// Zuordnung bestaetigen; danach Titel neu laden
    @discardableResult
    func bestaetigen(_ server: ServerVerbindung, oberflaeche: Oberflaeche) async -> Bool {
        await aendere(server, oberflaeche: oberflaeche, IdentitaetAenderung(status: .bestaetigt), text: String(localized: "Zuordnung bestätigt"))
    }

    /// Kandidat uebernehmen: der Server holt die Daten und setzt einen Vorschlag mit neuen Belegen
    @discardableResult
    func waehle(_ k: PruefEintrag.Kandidat, _ server: ServerVerbindung, oberflaeche: Oberflaeche) async -> Bool {
        var a = IdentitaetAenderung()
        if let t = k.tmdbId { a.tmdbId = .setzen(t) } else if let w = k.wikidataId { a.wikidataId = .setzen(w) } else { return false }
        if titel?.identitaet.gesperrt == true { a.gesperrt = false }
        return await aendere(server, oberflaeche: oberflaeche, a, text: String(localized: "Kandidat \(k.titel) übernommen (Vorschlag)"))
    }

    /// Formular "Zuordnung ändern" oeffnen, mit dem Stand des Titels vorbelegt
    func aendernOeffnen() {
        guard let t = titel else { return }
        zuordnungEingabe = ZuordnungsEingabe(t.identitaet, art: t.art)
        zuordnungEingabeFehler = nil
        zuordnungAendernOffen = true
    }

    /// Formular "Zuordnung ändern" absenden (`zuordnungEingabe`). Fehler stehen in `zuordnungEingabeFehler`, das Formular
    /// bleibt dann offen; nil heisst gesendet.
    @discardableResult
    func aendern(_ server: ServerVerbindung, oberflaeche: Oberflaeche) async -> String? {
        let e = zuordnungEingabe
        guard let t = titel else { return String(localized: "Der Titel ist noch nicht geladen.") }
        switch e.aenderung(vorher: t.identitaet, art: t.art) {
        case .failure(let f):
            zuordnungEingabeFehler = f.text
            return f.text
        case .success(let a):
            zuordnungEingabeFehler = nil
            let text = e.folge
                ? String(localized: "Als Folge von \(e.serie.trimmingCharacters(in: .whitespaces)) gesetzt (Vorschlag)")
                : String(localized: "Suchbegriff \(e.titel.trimmingCharacters(in: .whitespaces)) gesetzt (Vorschlag)")
            let ok = await aendere(server, oberflaeche: oberflaeche, a, text: text)
            guard ok else { zuordnungEingabeFehler = zuordnungMeldung; return zuordnungMeldung }
            zuordnungAendernOffen = false
            zuordnungWartetAufAbgleich = true
            return nil
        }
    }

    /// Letzte eigene Aenderung zuruecknehmen
    func rueckgaengig(_ server: ServerVerbindung, oberflaeche: Oberflaeche) async {
        guard let r = zuordnungRueckgaengig else { return }
        let ok = await aendere(server, oberflaeche: oberflaeche, r.rueckweg, text: String(localized: "Zurückgenommen: \(r.text)"),
                               merken: false)
        if ok {
            zuordnungRueckgaengig = nil
            zuordnungWartetAufAbgleich = false
        }
    }

    @discardableResult
    private func aendere(_ server: ServerVerbindung, oberflaeche: Oberflaeche, _ a: IdentitaetAenderung, text: String,
                         merken: Bool = true) async -> Bool {
        let vorher = titel.map { ($0.identitaet, $0.art) }
        zuordnungArbeitet = true
        zuordnungMeldung = nil
        defer { zuordnungArbeitet = false }
        do {
            let i = try await server.identitaetSetzen(id, a)
            zuordnungMeldung = "\(text): \(ZuordnungTeil.status(i))"
            // Titel und Pruefliste frisch holen, die Kandidatenzeilen bleiben dabei stehen (`auffrischen`), und erst dann
            // "Rückgängig" zeigen und entsperren, alles in einem Schritt: danach aendert sich die Seite durch die eigene
            // Aenderung nicht mehr. Frueher verschwanden die Zeilen (`vergiss`) und kamen nach "Rückgängig" wieder; tvOS
            // schob den Fokus dabei weit weg (eine Tonspur), und unter Last kam er in zwei Sekunden nicht zurueck, oder
            // die Liste rollte noch, waehrend man "Rückgängig" drueckte, und der Druck ging verloren (offen.md 1p (6), 1q).
            let geladen = await neuLaden(server)
            await oberflaeche.pruefliste.auffrischen(server, titel: id)
            await oberflaeche.pruefliste.ladeWennNoetig(server, titel: id)
            if merken, let (vi, va) = vorher {
                // Liess sich der Titel nicht neu laden, ist `titel` der Stand von vorher: dann gilt die Antwort des Servers
                zuordnungRueckgaengig = ZuordnungsSchritt(vorher: vi, vorherArt: va, nachher: geladen ? titel?.identitaet ?? i : i,
                                                          nachherArt: titel?.art ?? va, text: text)
            }
            zuordnungArbeitet = false
            eigeneAenderungAm = Date()
            // Mediathek, Suche und Bilder wie nach dem Ereignis (das vom Server folgt und hier zusammenfaellt)
            oberflaeche.zuordnungGeaendert([id], server: server, von: "selbst")
            Startargumente.log("ZUORDNUNG \(id): \(text) -> \(i.status.rawValue)")
            return true
        } catch {
            zuordnungMeldung = Fehlertext.anzeige(error)
            Startargumente.log("ZUORDNUNG \(id) fehlgeschlagen: \(zuordnungMeldung ?? "")")
            return false
        }
    }

    /// Nach `zuordnung.geaendert`: eine eigene Aenderung laesst sich nur zuruecknehmen, solange niemand sonst den Titel
    /// geaendert hat
    func fremdGeaendert() {
        guard let r = zuordnungRueckgaengig, let i = titel?.identitaet else { return }
        if i.status != r.nachher.status || i.tmdbId != r.nachher.tmdbId || i.wikidataId != r.nachher.wikidataId
            || i.titel != r.nachher.titel || i.jahr != r.nachher.jahr || i.serie != r.nachher.serie {
            zuordnungRueckgaengig = nil
        }
    }
}

/// Aenderungen der Zuordnung (eigene und `zuordnung.geaendert` vom Server) gesammelt anwenden. Nach einem Einlesen
/// schickt der Abgleich viele Ereignisse hintereinander: Titel, Pruefliste und Bilder nach `abstand` gesammelt, die
/// Mediathek (ganzer Katalog oder die laufende Suche) dann hoechstens einmal je `listeAbstand`; nach einer eigenen
/// Aenderung sofort.
@MainActor
final class ZuordnungsNachzug {
    static var abstand: Duration = .milliseconds(800)
    static var listeAbstand: TimeInterval = 10
    private var ausstehend = Set<String>()
    private var selbst = false
    private var sammler: Task<Void, Never>?
    private var listeGeplant: Task<Void, Never>?
    private var letzteListe: Date?
    /// Zahlen fuer die Steuerung (`diagnose_lesen` zuordnung): Ereignisse, Laeufe, Mediathek neu, zuletzt
    private(set) var ereignisse = 0
    private(set) var laeufe = 0
    private(set) var listen = 0
    private(set) var zuletzt: [String] = []

    func melde(_ ids: [String], von: String, details: @escaping @MainActor (Set<String>) async -> Void,
               liste: @escaping @MainActor () async -> Void) {
        if von == "ereignis" { ereignisse += 1 } else { selbst = true }
        ausstehend.formUnion(ids)
        guard sammler == nil else { return }
        sammler = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.abstand)
            guard let self else { return }
            let ids = self.ausstehend, sofort = self.selbst
            self.ausstehend = []
            self.selbst = false
            self.sammler = nil
            self.laeufe += 1
            self.zuletzt = ids.sorted()
            await details(ids)
            let seit = self.letzteListe.map { Date().timeIntervalSince($0) } ?? .infinity
            if sofort || seit >= Self.listeAbstand {
                self.listeGeplant?.cancel()
                self.listeGeplant = nil
                self.letzteListe = Date()
                self.listen += 1
                await liste()
            } else if self.listeGeplant == nil {
                self.listeGeplant = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(Self.listeAbstand - seit))
                    guard let self, !Task.isCancelled else { return }
                    self.listeGeplant = nil
                    self.letzteListe = Date()
                    self.listen += 1
                    await liste()
                }
            }
        }
    }

    var stand: JSONWert {
        .objekt(["ereignisse": .ganz(ereignisse), "laeufe": .ganz(laeufe), "mediathek_neu": .ganz(listen),
                 "zuletzt": .liste(zuletzt.map { .text($0) })])
    }
}

extension Oberflaeche {
    /// Eine Zuordnung hat sich geaendert (eigene Aenderung oder `zuordnung.geaendert` vom Server, etwa von einem
    /// anderen Geraet oder dem Abgleich): geoeffnete Titel, ihre Pruefliste, Poster und Hintergrund, dann Mediathek und
    /// Suche frisch, ohne Neustart.
    /// So lange nach einer eigenen Aenderung laesst der Nachzug Titel und Pruefliste dieses Titels aus
    static let eigeneFrische: TimeInterval = 3

    func zuordnungGeaendert(_ ids: [String], server: ServerVerbindung, von: String) {
        if von == "ereignis" { Startargumente.log("ZUORDNUNG Ereignis \(ids.joined(separator: ","))") }
        zuordnungsNachzug.melde(ids, von: von, details: { [weak self] ids in
            guard let self else { return }
            for id in ids {
                self.poster.zuordnungGeaendert(id, server)
                self.hintergrund.zuordnungGeaendert(id, server)
                guard let st = self.titelStaendeOffen[id] else { self.pruefliste.vergiss(id); continue }
                // Eben selbst geaendert: Titel und Pruefliste hat `aendere` schon frisch geholt. Ein zweites Laden 0,8 s
                // spaeter (eigene Meldung und Ereignis des Servers) zeichnete die Seite neu, genau wenn man als Naechstes
                // "Rückgängig" drueckt: am Apple TV ging der Druck verloren oder der Fokus sprang zurueck (Engine 34)
                if let t = st.eigeneAenderungAm, Date().timeIntervalSince(t) < Self.eigeneFrische { continue }
                if st.titel != nil {
                    await st.neuLaden(server)
                    st.fremdGeaendert()
                }
                // Offene Seite: in place auffrischen (Kandidatenzeilen bleiben stehen, der Fokus auch), sonst vergessen
                if case .titel(let offen)? = self.pfad.last, offen == id {
                    await self.pruefliste.auffrischen(server, titel: id)
                } else {
                    self.pruefliste.vergiss(id)
                }
            }
        }, liste: { [weak self] in
            guard let self else { return }
            self.titelListe.katalogVeraltet()
            await self.titelListe.lade(server, neu: true)
        })
    }

    /// Gleiche Filme zusammenlegen oder getrennt halten; danach Pruefliste, Titel und Katalog neu
    func gleicheEntscheiden(_ g: GleicheFilme, _ wahl: GleicheFilmeEntscheidung.Wahl, server: ServerVerbindung, stand: TitelStand) async {
        stand.zuordnungArbeitet = true
        defer { stand.zuordnungArbeitet = false }
        let ids = g.titel.map(\.id)
        do {
            let e = try await server.gleicheFilmeEntscheiden(ids, wahl)
            ids.forEach { pruefliste.vergiss($0) }
            if wahl == .zusammenlegen {
                let bleibt = e.bleibt ?? ids[0], weg = e.entfernt ?? ids.filter { $0 != bleibt }
                print("GLEICHE zusammengelegt: \(ids.joined(separator: "+")) -> \(bleibt), entfernt \(weg.joined(separator: ","))")
                titelZusammengelegt(bleibt: bleibt, entfernt: weg)
                let b = titelStand(bleibt)
                b.zuordnungMeldung = String(localized: "Zusammengelegt: \(ids.count) Titel, \(bleibt) bleibt mit allen Fassungen")
                await b.neuLaden(server)
                await b.ladeKapitel(server)
                await pruefliste.ladeWennNoetig(server, titel: bleibt)
                titelListe.katalogVeraltet()
                await titelListe.lade(server, neu: true)
            } else {
                print("GLEICHE getrennt: \(ids.joined(separator: "+"))")
                stand.zuordnungMeldung = String(localized: "Getrennt gehalten: wird nicht mehr als gleicher Film vorgeschlagen")
                await stand.neuLaden(server)
                await pruefliste.ladeWennNoetig(server, titel: stand.id)
            }
        } catch {
            stand.zuordnungMeldung = Fehlertext.anzeige(error)
        }
    }
}

extension GleicheFilme {
    /// Kennung fuer die Steuerung: die Titel-IDs mit "+"
    var schluessel: String { titel.map(\.id).joined(separator: "+") }
}

/// Status mit Herkunft, Grund, Belege, Kandidaten (beste zuerst), gleiche Filme, Bestaetigen, Aendern (Suchbegriff, Jahr,
/// Film oder Folge), Rueckgaengig, letzte Pruefung. Knoepfe nur mit dem Recht pflegen (oder wenn es unbekannt ist).
/// IDs: `zuordnung_status:<status>`, `zuordnung_herkunft`, `kandidat:<n>`, `kandidaten_keine`, `zuordnung_bestaetigen`,
/// `zuordnung_aendern`, `zuordnung_rueckgaengig`, `zuordnung_arbeitet`, `zuordnung_abgleich`; gleiche Filme
/// `gleiche:<a+b>` (Gruppe), `gleiche_zusammenlegen:<a+b>`, `gleiche_getrennt:<a+b>`. Nach einer Aenderung geht der
/// Fokus auf "Rückgängig" (tvOS, Mac-Tastatur): der gedrueckte Knopf verschwindet oft (bestaetigt, gewaehlt).
struct ZuordnungTeil: View {
    @Environment(ServerVerbindung.self) private var server
    @Environment(Oberflaeche.self) private var oberflaeche
    let stand: TitelStand
    let titel: Titel
    let fokus: FocusState<String?>.Binding
    /// Liste der Detailseite: vor dem Fokus nach einer eigenen Aenderung zur Zielzeile rollen (tvOS, siehe `fokussiere`)
    var rollen: ScrollViewProxy?

    /// Waehrend eine eigene Aenderung an den Server geht, sind die Knoepfe gesperrt. Auf tvOS nicht: ein gesperrter
    /// Knopf verliert den Fokus, und mit dem ganzen Abschnitt gesperrt landet er weit weg (Belege, Tonspuren); von dort
    /// findet er unter Last nicht zurueck. Dort bleiben die Knoepfe fokussierbar und sind so lange ohne Wirkung
    /// (`laeuft`), die Zeile "Wird an den Server gesendet …" zeigt es.
    #if os(tvOS)
    static let sperrtAktuellen = false
    #else
    static let sperrtAktuellen = true
    #endif

    private var sperrt: Bool {
        #if os(tvOS)
        false
        #else
        stand.zuordnungArbeitet
        #endif
    }

    var body: some View {
        let i = titel.identitaet
        let pl = oberflaeche.pruefliste
        let p = pl.eintrag(titel.id)
        let darf = server.darfPflegen == true
        let wartet = server.darfPflegen == nil
        Section {
            LabeledContent("Status") { Text(Self.status(i)).kennung("zuordnung_status:\(i.status.rawValue)") }
            if let h = i.herkunft {
                LabeledContent("Herkunft") { Text(Self.herkunft(h)) }.kennung("zuordnung_herkunft")
            }
            if let p { Text(p.grundAnzeige).font(.caption).foregroundStyle(.nebentext) }
            ForEach(Array(i.belege.enumerated()), id: \.offset) { n, b in BelegZeile(beleg: b).steuerbar("beleg:\(n)", fokus: fokus).id("beleg:\(n)") }
            if let k = p?.kandidaten, !k.isEmpty {
                Text("Kandidaten (beste zuerst)").font(.callout.weight(.semibold)).accessibilityAddTraits(.isHeader)
                ForEach(Array(k.enumerated()), id: \.offset) { n, kand in
                    let aktuell = Self.aktuell(kand, i)
                    Button {
                        guard !stand.zuordnungArbeitet, !aktuell else { return }
                        Task {
                            await stand.waehle(kand, server, oberflaeche: oberflaeche)
                            if stand.zuordnungRueckgaengig != nil { await fokussiere("zuordnung_rueckgaengig") }
                        }
                    } label: {
                        KandidatZeile(kandidat: kand, aktuell: aktuell)
                    }
                    // tvOS: der eben gewaehlte Kandidat (jetzt der aktuelle, mit Haken) bleibt fokussierbar und ist ohne
                    // Wirkung. Gesperrt hielte er den Fokus fest: der Sprung auf "Rückgängig" wurde dann nicht angenommen.
                    .disabled(!darf || Self.sperrtAktuellen && aktuell || sperrt)
                    .accessibilityLabel(Self.kandidatText(kand, aktuell: aktuell))
                    .accessibilityHint(aktuell ? "" : String(localized: "Übernimmt diesen Kandidaten als Vorschlag."))
                    .steuerbar("kandidat:\(n)", fokus: fokus)
                    .id("kandidat:\(n)")   // Ziel fuer "Zuordnung prüfen" oben (scrollTo braucht .id, die Kennung reicht nicht)
                }
                // Das Poster ist das Bild des Kandidaten (kein Plakat): hier steht, woher es kommt
                if titel.bilder?.posterHerkunft == "kandidat", let n = titel.bilder?.posterNachweis {
                    BildnachweisZeile(nachweis: n, kennung: "bildnachweis_zuordnung")
                }
            } else if pl.geladen(titel.id), i.status != .bestaetigt {
                Text("Keine Kandidaten. Mit „Ändern …“ einen anderen Suchbegriff, das Jahr oder Serie und Folge angeben.")
                    .font(.caption).foregroundStyle(.nebentext).kennung("kandidaten_keine")
            } else if !pl.geladen(titel.id) {
                HStack { ProgressView(); Text("Kandidaten werden geladen …").font(.caption).foregroundStyle(.nebentext) }
            }
            ForEach(pl.gleicheFilme(titel.id), id: \.schluessel) { g in
                GleicheFilmeZeile(gruppe: g, eigener: titel.id).steuerbar("gleiche:\(g.schluessel)", fokus: fokus)
                if darf {
                    Button("Zusammenlegen") {
                        guard !stand.zuordnungArbeitet else { return }
                        Task { await oberflaeche.gleicheEntscheiden(g, .zusammenlegen, server: server, stand: stand) }
                    }
                    .disabled(sperrt)
                    .steuerbar("gleiche_zusammenlegen:\(g.schluessel)", fokus: fokus)
                    Button("Getrennt halten") {
                        guard !stand.zuordnungArbeitet else { return }
                        Task { await oberflaeche.gleicheEntscheiden(g, .getrennt, server: server, stand: stand) }
                    }
                    .disabled(sperrt)
                    .steuerbar("gleiche_getrennt:\(g.schluessel)", fokus: fokus)
                }
            }
            if i.status != .bestaetigt, !wartet {
                Button("Zuordnung bestätigen") {
                    guard !stand.zuordnungArbeitet else { return }
                    Task {
                        await stand.bestaetigen(server, oberflaeche: oberflaeche)
                        if stand.zuordnungRueckgaengig != nil { await fokussiere("zuordnung_rueckgaengig") }
                    }
                }
                .disabled(!darf || sperrt)
                .steuerbar("zuordnung_bestaetigen", fokus: fokus)
                .id("zuordnung_bestaetigen")
            }
            if darf {
                Button("Ändern …") { stand.aendernOeffnen() }
                    .disabled(stand.zuordnungArbeitet)
                    .accessibilityHint(String(localized: "Suchbegriff, Jahr oder Serie und Folge angeben."))
                    .steuerbar("zuordnung_aendern", fokus: fokus)
                    .id("zuordnung_aendern")
                if let r = stand.zuordnungRueckgaengig {
                    Button("Rückgängig") {
                        guard !stand.zuordnungArbeitet else { return }
                        Task {
                            await stand.rueckgaengig(server, oberflaeche: oberflaeche)
                            if stand.zuordnungRueckgaengig == nil { await fokussiere("zuordnung_aendern") }
                        }
                    }
                    .disabled(sperrt)
                    .accessibilityHint(String(localized: "Nimmt zurück: \(r.text)"))
                    .steuerbar("zuordnung_rueckgaengig", fokus: fokus)
                    .id("zuordnung_rueckgaengig")
                }
            }
            if stand.zuordnungArbeitet {
                HStack { ProgressView(); Text("Wird an den Server gesendet …").font(.caption).foregroundStyle(.nebentext) }
                    .accessibilityElement(children: .combine).kennung("zuordnung_arbeitet")
            }
            if wartet {
                Text("Rechte werden geprüft …").font(.caption).foregroundStyle(.nebentext).kennung("rechte_pruefen")
            } else if !darf {
                Text("Ändern braucht das Recht pflegen.").font(.caption).foregroundStyle(.nebentext)
            }
            if let m = stand.zuordnungMeldung { Text(m).font(.caption).foregroundStyle(Color.warnung) }
            if stand.zuordnungWartetAufAbgleich {
                Text("Neue Kandidaten zum geänderten Suchbegriff sucht der Server beim nächsten Abgleich.")
                    .font(.caption).foregroundStyle(.nebentext).kennung("zuordnung_abgleich")
            }
            if let lp = titel.letztePruefung {
                LabeledContent("Letzte Prüfung", value: "\(lp.ergebnis.rawValue) · \(lp.modell) · \(Self.datum(lp.geprueftAm))")
            }
        } header: {
            Text("Zuordnung").id(ZuordnungTeil.anker)
        }
        .task(id: titel.id) {
            // Nach geaendertem Suchbegriff frisch fragen (neue Kandidaten melden sich nicht immer mit einem Ereignis)
            if stand.zuordnungWartetAufAbgleich { pl.vergiss(titel.id) }
            await pl.ladeWennNoetig(server, titel: titel.id)
        }
    }

    /// Ziel fuer "Zuordnung prüfen" oben auf der Seite (ScrollViewReader)
    static let anker = "zuordnung_abschnitt"

    static func aktuell(_ k: PruefEintrag.Kandidat, _ i: Identitaet) -> Bool {
        k.tmdbId != nil && k.tmdbId == i.tmdbId || k.wikidataId != nil && k.wikidataId == i.wikidataId
    }

    /// Fuer VoiceOver: Titel, Jahr, Originaltitel, Uebereinstimmung, Quelle, Gruende, aktuell
    static func kandidatText(_ k: PruefEintrag.Kandidat, aktuell: Bool) -> String {
        var t = k.titel
        if let j = k.jahr { t += ", " + String(j) }
        if let o = originaltitel(k) { t += ", " + String(localized: "Originaltitel \(o)") }
        if let p = k.punkte { t += ", " + String(localized: "\(p.formatted(.percent.precision(.fractionLength(0)))) Übereinstimmung") }
        if let q = k.quelle { t += ", " + String(localized: "aus \(herkunft(q))", comment: "Quelle eines Kandidaten, etwa: aus TMDB") }
        let g = gruende(k)
        if !g.isEmpty { t += ", " + g.joined(separator: ", ") }
        if aktuell { t += ", " + String(localized: "aktuelle Zuordnung") }
        return t
    }

    /// Originaltitel, wenn er sich vom Titel unterscheidet (sonst stuende derselbe Name zweimal da)
    static func originaltitel(_ k: PruefEintrag.Kandidat) -> String? {
        guard let o = k.originaltitel?.trimmingCharacters(in: .whitespaces), !o.isEmpty,
              o.compare(k.titel, options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame else { return nil }
        return o
    }

    /// Gruende der Punkte in der Sprache der App (Meldungen `kandidat_*`), in der Reihenfolge des Servers
    static func gruende(_ k: PruefEintrag.Kandidat) -> [String] {
        (k.gruende ?? []).map { ServerMeldung.text($0.textCode, $0.textWerte, sonst: $0.text) }
    }

    /// Codes, die gegen einen Kandidaten sprechen: sie erklaeren einen Zweifel besser als ein passender Titel
    static let gegenGruende: Set<String> = ["kandidat_jahr_anders", "kandidat_jahr_nah", "kandidat_laufzeit_anders",
                                            "kandidat_ist_serie", "kandidat_ist_film"]

    /// Der beste Grund fuer den Hinweis oben: am besten Kandidaten (der Server sortiert, beste zuerst) der erste, der
    /// gegen ihn spricht (warum pruefen), sonst sein erster (der Server ordnet nach der Wertung: Titel, Suchtext, Jahr …)
    static func besterGrund(_ k: PruefEintrag.Kandidat) -> String? {
        guard let g = k.gruende, !g.isEmpty else { return nil }
        let b = g.first { gegenGruende.contains($0.textCode ?? "") } ?? g[0]
        return ServerMeldung.text(b.textCode, b.textWerte, sonst: b.text)
    }

    /// Zweifel an der Zuordnung, die oben auf der Seite einen Hinweis wert sind: offen oder ein Beleg passt nicht. Ein
    /// blosser Vorschlag nicht (am Pi sind fast alle Titel Vorschlaege, der Hinweis waere ueberall).
    static func zweifel(_ i: Identitaet) -> String? {
        let n = i.belege.filter { $0.passt == false }.count
        if n > 0 { return String(localized: "Zuordnung prüfen: \(n) Belege passen nicht") }
        if i.status == .offen { return String(localized: "Zuordnung prüfen: noch offen") }
        return nil
    }

    /// Zweite Zeile des Hinweises oben: der beste Kandidat mit Jahr und seinem besten Grund, sobald die Pruefliste da ist
    static func zweifelKandidat(_ p: PruefEintrag?) -> String? {
        guard let k = p?.kandidaten?.first else { return nil }
        let name = k.titel + (k.jahr.map { " (\($0))" } ?? "")
        guard let g = besterGrund(k) else { return String(localized: "Bester Kandidat: \(name)") }
        return String(localized: "Bester Kandidat: \(name) · \(g)")
    }

    static func herkunft(_ h: FilmhortProtokoll.Herkunft) -> String {
        switch h {
        case .dateiname: String(localized: "Dateiname", comment: "Herkunft einer Zuordnung")
        case .bestand: String(localized: "Bestandsliste", comment: "Herkunft einer Zuordnung")
        case .disc: String(localized: "Angaben der Disc", comment: "Herkunft einer Zuordnung")
        case .sidecar: String(localized: "Begleitdatei", comment: "Herkunft einer Zuordnung")
        case .nfo: String(localized: "NFO-Datei", comment: "Herkunft einer Zuordnung")
        case .tmdb: String(localized: "TMDB", comment: "Herkunft einer Zuordnung")
        case .wikidata: String(localized: "Wikidata", comment: "Herkunft einer Zuordnung")
        case .nutzer: String(localized: "von Hand", comment: "Herkunft einer Zuordnung")
        default: h.rawValue
        }
    }

    /// Fokus nach einer eigenen Aenderung auf `id` ("Rückgängig" bzw. "Ändern …"). Auf tvOS liegt die Zielzeile oft
    /// unter dem Bildrand; eine Listenzeile ausserhalb des Bildes ist nicht erzeugt, und ein Fokus auf sie wird
    /// verworfen (gemessen: Rahmen 0…0, Fokus blieb auf dem Kandidaten). Darum erst hinrollen, dann setzen, und beides
    /// wiederholen, bis der Fokus dort steht: beim ersten Mal kennt die Liste die neue Zeile womoeglich noch nicht (sie
    /// entsteht im selben Schritt wie der neue Stand), und eine rollende Liste verwirft den Fokus ebenfalls. Sobald er
    /// angenommen ist, hoert die Schleife auf; sie zieht ihn also nicht zurueck, wenn man schon weitergeht.
    func fokussiere(_ id: String) async {
        #if os(tvOS)
        // Nur tvOS: auf iOS und am Mac fuehrt kein Fokus, ein Rollen nach dem Tippen wuerde die Seite verschieben
        for (n, ms) in [30, 150, 300, 600, 1000, 1500].enumerated() {
            try? await Task.sleep(for: .milliseconds(ms))
            if fokus.wrappedValue == id { return }
            rollen?.scrollTo(id, anchor: .center)
            try? await Task.sleep(for: .milliseconds(80))
            fokus.wrappedValue = id
            try? await Task.sleep(for: .milliseconds(80))
            if fokus.wrappedValue == id {
                if n > 0 { Startargumente.log("ZUORDNUNG Fokus auf \(id) im \(n + 1). Versuch") }
                return
            }
        }
        Startargumente.log("ZUORDNUNG Fokus auf \(id) nicht angenommen, steht auf \(fokus.wrappedValue ?? "-")")
        #else
        await Self.fokus(id, fokus)
        #endif
    }

    /// Fokus nach einer Aktion: die Zielzeile entsteht erst mit dem neuen Stand, und der gewaehlte Kandidat wird
    /// gesperrt (tvOS schiebt den Fokus dann irgendwohin). Darum mehrmals setzen, bis er dort steht. Nicht laenger:
    /// eine Schleife, die weiter setzt, zieht den Fokus zurueck, wenn man schon weitergeht (Suite: "hoch" von
    /// "Ändern …" kam nicht an).
    @MainActor
    static func fokus(_ id: String, _ fokus: FocusState<String?>.Binding) async {
        for ms in [0, 120, 300, 600, 1000] {
            if ms > 0 { try? await Task.sleep(for: .milliseconds(ms)) }
            if fokus.wrappedValue == id { return }
            fokus.wrappedValue = id
        }
        if fokus.wrappedValue != id { Startargumente.log("ZUORDNUNG Fokus auf \(id) nicht angenommen, steht auf \(fokus.wrappedValue ?? "-")") }
    }

    static func status(_ i: Identitaet) -> String {
        var t = name(i.status)
        if i.gesperrt { t += ", " + (i.gesperrtVon.map { String(localized: "gesperrt von \($0)") } ?? String(localized: "gesperrt")) }
        let ids = [i.tmdbId.map { "TMDB \($0)" }, i.wikidataId.map { "Wikidata \($0)" }].compactMap { $0 }
        if !ids.isEmpty { t += " · " + ids.joined(separator: ", ") }
        return t
    }

    static func name(_ s: Zuordnungsstatus) -> String {
        switch s {
        case .bestaetigt: String(localized: "bestätigt", comment: "Zuordnung eines Titels")
        case .vorschlag: String(localized: "Vorschlag", comment: "Zuordnung eines Titels")
        case .offen: String(localized: "offen", comment: "Zuordnung eines Titels")
        default: s.rawValue
        }
    }

    static func datum(_ z: Zeitpunkt) -> String {
        guard let d = ServerVerbindung.zeitpunkt(z) else { return z }
        return d.formatted(date: .abbreviated, time: .shortened)
    }
}

/// Eine Zeile der Kandidatenliste: Bild (ueber den Server, Platzhalter ohne), Titel mit Jahr, Originaltitel, Quelle und
/// Uebereinstimmung, die Gruende der Punkte. VoiceOver liest `ZuordnungTeil.kandidatText` (am Knopf).
struct KandidatZeile: View {
    let kandidat: PruefEintrag.Kandidat
    let aktuell: Bool

    var body: some View {
        let k = kandidat
        HStack(alignment: .top, spacing: 12) {
            KandidatBild(bild: k.bild)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "\(k.titel)\(k.jahr.map { " (\($0))" } ?? "")").font(.body.weight(.semibold))
                if let o = ZuordnungTeil.originaltitel(k) {
                    Text("Originaltitel: \(o)").font(.caption)
                }
                let info = [k.quelle.map { ZuordnungTeil.herkunft($0) },
                            k.punkte.map { String(localized: "\($0.formatted(.percent.precision(.fractionLength(0)))) Übereinstimmung") }]
                    .compactMap { $0 }
                if !info.isEmpty { Text(verbatim: info.joined(separator: " · ")).font(.caption).foregroundStyle(.nebentext) }
                let g = ZuordnungTeil.gruende(k)
                if !g.isEmpty {
                    Text(verbatim: g.joined(separator: " · ")).font(.caption).foregroundStyle(.nebentext)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if aktuell { Image(systemName: "checkmark").foregroundStyle(.green).accessibilityHidden(true) }
        }
    }
}

/// Bild eines Kandidaten im Seitenverhaeltnis 2:3 ueber den Server (`kandidaten[].bild`), gecacht wie die Poster
/// (`Oberflaeche.kandidatBilder`); ohne Bild oder solange es laedt ein Platzhalter. Schmuck fuer VoiceOver (der Knopf
/// liest Titel, Jahr und Gruende).
struct KandidatBild: View {
    @Environment(ServerVerbindung.self) private var server
    @Environment(Oberflaeche.self) private var oberflaeche
    let bild: String?

    #if os(tvOS)
    static let breite: CGFloat = 80
    #elseif os(macOS)
    static let breite: CGFloat = 44
    #else
    static let breite: CGFloat = 48
    #endif

    var body: some View {
        let lager = oberflaeche.kandidatBilder
        let stand: PosterLager.Stand? = bild.map { lager.stand($0) } ?? .keins
        Color.clear
            .frame(width: Self.breite, height: Self.breite * 3 / 2)
            .overlay {
                if case .bild(let b)? = stand {
                    Image(decorative: b, scale: 1).resizable().aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        LinearGradient(colors: [Color(white: 0.28), Color(white: 0.14)], startPoint: .top, endPoint: .bottom)
                        Image(systemName: "film").font(.system(size: Self.breite * 0.35)).foregroundStyle(.white.opacity(0.7))
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .accessibilityHidden(true)
            .onAppear {
                guard let bild else { return }
                lager.erschienen(bild)
                lager.anfordern(bild, server)
            }
            .onDisappear { if let bild { lager.verschwunden(bild) } }
    }
}

/// Formular "Zuordnung ändern": Suchbegriff und Jahr, Film oder Folge einer Serie (Serie, Staffel, Folge). Die Eingabe
/// liegt im `TitelStand` (die Steuerung fuellt dieselbe, `zuordnung_aendern`). IDs `zuordnung_feld_titel`,
/// `zuordnung_feld_jahr`, `zuordnung_feld_art`, `zuordnung_feld_serie`, `zuordnung_feld_staffel`, `zuordnung_feld_folge`,
/// `zuordnung_fehler`, `zuordnung_senden`, `zuordnung_abbrechen`.
struct ZuordnungAendernAnsicht: View {
    @Environment(ServerVerbindung.self) private var server
    @Environment(Oberflaeche.self) private var oberflaeche
    @Bindable var stand: TitelStand

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Titel", text: $stand.zuordnungEingabe.titel)
                        .kennung("zuordnung_feld_titel")
                    TextField("Jahr (leer lassen, wenn unbekannt)", text: $stand.zuordnungEingabe.jahr)
                        .zahlenTastatur()
                        .kennung("zuordnung_feld_jahr")
                } header: {
                    Text("Suchbegriff")
                } footer: {
                    Text("Der Server sucht mit Titel und Jahr nach Kandidaten. Die bisherige Kennung (TMDB, Wikidata) fällt weg.")
                }
                Section {
                    Picker("Art", selection: $stand.zuordnungEingabe.folge) {
                        Text("Film").tag(false)
                        Text("Folge einer Serie").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .kennung("zuordnung_feld_art")
                    if stand.zuordnungEingabe.folge {
                        TextField("Serie", text: $stand.zuordnungEingabe.serie).kennung("zuordnung_feld_serie")
                        TextField("Staffel", text: $stand.zuordnungEingabe.staffel).zahlenTastatur().kennung("zuordnung_feld_staffel")
                        TextField("Folge", text: $stand.zuordnungEingabe.nummer).zahlenTastatur().kennung("zuordnung_feld_folge")
                    }
                }
                if let f = stand.zuordnungEingabeFehler {
                    Text(f).foregroundStyle(Color.fehler).kennung("zuordnung_fehler")
                }
                Section {
                    Button("Übernehmen") { Task { await stand.aendern(server, oberflaeche: oberflaeche) } }
                        #if !os(tvOS)
                        .keyboardShortcut(.defaultAction)
                        #endif
                        .disabled(stand.zuordnungArbeitet)
                        .kennung("zuordnung_senden")
                    if stand.zuordnungArbeitet {
                        HStack { ProgressView(); Text("Wird an den Server gesendet …").foregroundStyle(.nebentext) }
                    }
                    #if os(tvOS)
                    Button("Abbrechen", role: .cancel) { stand.zuordnungAendernOffen = false }
                        .kennung("zuordnung_abbrechen")
                    #endif
                }
            }
            .navigationTitle("Zuordnung ändern")
            #if !os(tvOS)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { stand.zuordnungAendernOffen = false }.kennung("zuordnung_abbrechen")
                }
            }
            #endif
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 360)
        #endif
    }
}

private extension View {
    /// Ziffern-Tastatur fuer Jahr, Staffel, Folge (iOS, tvOS)
    @ViewBuilder func zahlenTastatur() -> some View {
        #if os(iOS) || os(tvOS)
        self.keyboardType(.numberPad)
        #else
        self
        #endif
    }
}

/// Ein Paar (oder mehr) moeglicherweise gleicher Filme: die Titel mit Jahr und Fassungszahl, der Grund des Servers
private struct GleicheFilmeZeile: View {
    let gruppe: GleicheFilme
    let eigener: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Gleicher Film?").font(.callout.weight(.semibold))
            ForEach(Array(gruppe.titel.enumerated()), id: \.element.id) { n, t in
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: t.id == eigener ? "film.fill" : "film").foregroundStyle(.nebentext)
                    Text(verbatim: "\(t.titel)\(t.jahr.map { " (\($0))" } ?? "")")
                    Spacer()
                    Text(n == 0 ? String(localized: "\(t.id) · bleibt") : t.id).font(.caption).foregroundStyle(.nebentext)
                }
            }
            Text(gruppe.grundAnzeige).font(.caption).foregroundStyle(.nebentext)
        }
        #if os(tvOS)
        .focusable()
        #endif
        .accessibilityElement(children: .combine)
    }
}

struct BelegZeile: View {
    let beleg: Beleg

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: beleg.passt == true ? "checkmark.circle" : beleg.passt == false ? "xmark.circle" : "circle.dashed")
                .foregroundStyle(beleg.passt == true ? .green : beleg.passt == false ? Color.warnung : Color.nebentext)
                .accessibilityLabel(beleg.passt == true ? String(localized: "passt") : beleg.passt == false ? String(localized: "passt nicht")
                                    : String(localized: "ohne Vergleich"))
            VStack(alignment: .leading, spacing: 2) {
                // Ist der Wert ein Text des Servers (Notiz), traegt er einen Meldungscode
                Text("\(beleg.feld.rawValue): \(ServerMeldung.text(beleg.wertCode, beleg.wertWerte, sonst: Self.wert(beleg.wert, beleg.feld)))").font(.callout)
                Text(beleg.quelle.rawValue + (beleg.vergleichQuelle.map { " " + String(localized: "gegen \($0.rawValue): \(beleg.vergleichWert.map { Self.wert($0, beleg.feld) } ?? "-")") } ?? ""))
                    .font(.caption).foregroundStyle(.nebentext)
                // Verglichen, aber ohne Urteil (Server-Sitzung 59): etwa "andere Fassung moeglich" bei der Laufzeit
                if let hinweis = beleg.hinweisAnzeige {
                    Text(hinweis).font(.caption).foregroundStyle(.nebentext)
                }
            }
        }
        #if os(tvOS)
        .focusable()
        #endif
        // ein Element (sonst traegt das Symbolbild die Kennung "checkmark.circle" und alle Belege sehen gleich aus)
        .accessibilityElement(children: .combine)
    }

    /// Laufzeit in Minuten statt Sekunden (der Server nennt Sekunden; neben `laufzeit_teile` "45 min gegen 90 min",
    /// damit die Summe der Teile im Hinweis sich lesen laesst), andere Felder wie geliefert
    static func wert(_ w: JSONWert, _ feld: BelegFeld) -> String {
        guard feld == .laufzeit else { return Self.text(w) }
        let s: Double? = switch w {
        case .ganz(let n): Double(n)
        case .zahl(let z): z
        case .text(let t): Double(t)
        default: nil
        }
        guard let s, s >= 0 else { return Self.text(w) }
        return String(localized: "\(Int((s / 60).rounded())) min")
    }

    static func text(_ w: JSONWert) -> String {
        switch w {
        case .text(let s): s
        case .ganz(let n): String(n)
        case .zahl(let z): z == z.rounded() ? String(Int(z)) : z.formatted(.number.precision(.fractionLength(1)))
        case .bool(let b): b ? String(localized: "ja") : String(localized: "nein")
        case .null: "-"
        default: "\(w)"
        }
    }
}

/// Kapitel einer Fassung zum Aufklappen; ein Kapitel spielt ab seinem Anfang. IDs `kapitelliste:<datei>`,
/// `kapitelstart:<datei>:<n>`.
struct KapitelTeil: View {
    let datei: String
    let kapitel: [FilmhortProtokoll.Kapitel]
    let spielbar: Bool
    /// Aufgeklappt (Knopf "Kapitel" im Kopf der Detailseite klappt es von aussen auf)
    @Binding var offen: Bool
    let fokus: FocusState<String?>.Binding
    let spielen: (Double) -> Void

    var body: some View {
        Button {
            offen.toggle()
        } label: {
            // HStack statt Label: Label in Listenzeilen meldet das Audit als abgeschnitten
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: offen ? "chevron.down" : "chevron.right").accessibilityHidden(true)
                Text("Kapitel (\(kapitel.count))")
            }
        }
        .steuerbar("kapitelliste:\(datei)", fokus: fokus)
        if offen {
            ForEach(kapitel, id: \.nummer) { k in
                Button {
                    spielen(k.start)
                } label: {
                    HStack {
                        Text(k.nummer, format: .number).monospacedDigit().foregroundStyle(.nebentext).frame(minWidth: 28, alignment: .trailing)
                        Text(k.titel ?? String(localized: "Kapitel \(k.nummer)"))
                        Spacer()
                        Text(Zeit.text(k.start)).monospacedDigit().foregroundStyle(.nebentext)
                    }
                }
                .disabled(!spielbar)
                .steuerbar("kapitelstart:\(datei):\(k.nummer)", fokus: fokus)
            }
        }
    }
}

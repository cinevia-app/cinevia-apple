import FilmhortProtokoll
import FilmhortSteuerung
import Foundation

// Weiterschauen: GET /fortschritt (alle Staende, zuletzt geaendert zuerst). Filme mit offenem Stand erscheinen
// selbst; Folgen werden zur Serie zusammengefasst, die Reihe nennt die naechste ungesehene Folge. Name und Serie kommen
// aus der geladenen Titelliste oder aus GET /titel/{id}.

extension ServerVerbindung {
    /// Antwort von GET /fortschritt (im Protokoll-Paket gibt es dafuer keinen eigenen Typ)
    struct FortschrittSeite: Decodable {
        var eintraege: [Fortschritt]
        var weiter: Cursor?
    }

    /// Alle Staende (gesehen und offen); nil: Server kennt den Endpunkt nicht
    func alleStaende() async throws -> [Fortschritt]? {
        guard gekoppelt, let c = client else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.") }
        do {
            var alle: [Fortschritt] = []
            var nach: Cursor?
            repeat {
                var abfrage = [URLQueryItem(name: "limit", value: "500")]
                if let nach { abfrage.append(URLQueryItem(name: "nach", value: nach)) }
                let s = try await c.json(FortschrittSeite.self, "GET", "/fortschritt", abfrage: abfrage)
                alle += s.eintraege
                // Nie in eine Abfrageschleife: leere Seite oder derselbe Cursor noch einmal beendet das Blaettern
                nach = s.eintraege.isEmpty || s.weiter == nach ? nil : s.weiter
            } while nach != nil && alle.count < 5000
            return alle
        } catch let f as SteuerFehler where f.status == 404 && Self.unbekannterPfad(f) {
            return nil
        }
    }
}

/// Reihe "Weiterschauen" der Mediathek und Stand je Titel (fuer die Folgen einer Serie).
@Observable @MainActor
final class WeiterschauenListe {
    struct Eintrag: Identifiable, Equatable {
        /// Titel, der geoeffnet wird (bei Serien die naechste Folge)
        var titelID: String
        var name: String
        var jahr: Int?
        /// Schluessel der Serie, wenn es eine Folge ist
        var serie: String?
        /// "S01E04", bei Serien
        var folge: String?
        var stand: Fortschritt?
        var id: String { serie.map { "serie-\($0)" } ?? titelID }
        /// Anteil 0…1 fuer den Balken, wenn die Dauer bekannt ist
        var anteil: Double? {
            guard let s = stand, !s.gesehen, let d = s.dauer, d > 0 else { return nil }
            return min(1, max(0, s.position / d))
        }
        var unterzeile: String {
            if let folge {
                if let s = stand, !s.gesehen, s.position > 5 { return String(localized: "\(folge) · bei \(Zeit.text(s.position))") }
                return String(localized: "weiter mit \(folge)")
            }
            guard let s = stand else { return "" }
            return String(localized: "noch \(Zeit.dauer(max(0, (s.dauer ?? 0) - s.position)))")
        }
    }

    private(set) var eintraege: [Eintrag] = []
    /// Altersfreigabe (gesetzt von `Oberflaeche`)
    @ObservationIgnored var freigabe: Altersfreigabe?
    /// Eintraege ohne die, die die Altersfreigabe ausblendet (Mediathek, Steuerung, Top Shelf)
    var sichtbar: [Eintrag] { freigabe.map { f in eintraege.filter { f.sichtbar($0.titelID) } } ?? eintraege }
    /// Stand je Titel-ID (alle, auch gesehene)
    private(set) var staende: [String: Fortschritt] = [:]
    private(set) var geladen = false
    /// Server ohne /fortschritt: Reihe bleibt weg
    private(set) var nichtUnterstuetzt = false
    private(set) var meldung: String?
    @ObservationIgnored private var abfrage = 0
    @ObservationIgnored private var nachgeschlagen: [String: TitelKurz] = [:]

    /// Wann zuletzt geladen, die laufende Abfrage, und ob eine Wiedergabe seitdem einen Stand gemeldet hat
    @ObservationIgnored private var geladenUm: Date?
    @ObservationIgnored private var laufend: Task<Void, Never>?
    @ObservationIgnored private var veraltetUm: Date?

    /// Eine Wiedergabe hat einen Stand gemeldet: beim naechsten `ladeWennAlt` neu laden
    func veraltet() {
        veraltetUm = Date()
        geladenUm = nil
    }

    /// Laden, wenn noch nie, vor mehr als `alter` Sekunden oder vor einer Wiedergabe geladen; eine laufende Abfrage wird
    /// abgewartet statt eine zweite zu schicken (Rueckweg in die Mediathek, Serienseite, Steuerung; abgleich.md 16)
    func ladeWennAlt(_ server: ServerVerbindung, liste: TitelListe, alter: TimeInterval = 30) async {
        if let t = laufend { await t.value; return }
        if geladen, let g = geladenUm, Date().timeIntervalSince(g) < alter { return }
        await lade(server, liste: liste)
    }

    func leeren() {
        abfrage += 1
        geladenUm = nil
        eintraege = []
        staende = [:]
        nachgeschlagen = [:]
        geladen = false
        nichtUnterstuetzt = false
        meldung = nil
    }

    /// Neu laden (beim Erscheinen der Mediathek und nach der Wiedergabe)
    func lade(_ server: ServerVerbindung, liste titelListe: TitelListe) async {
        let t = Task { @MainActor in await self.ladeJetzt(server, liste: titelListe) }
        laufend = t
        await t.value
        if laufend == t { laufend = nil }
    }

    private func ladeJetzt(_ server: ServerVerbindung, liste titelListe: TitelListe) async {
        let beginn = Date()
        var bekannte = titelListe.eintraege
        abfrage += 1
        let nr = abfrage
        do {
            guard let liste = try await server.alleStaende() else {
                nichtUnterstuetzt = true
                geladen = true
                return
            }
            var katalog: [String: TitelKurz] = nachgeschlagen
            for t in bekannte { katalog[t.id] = t }
            // Unbekannte Titel nachschlagen (Liste noch nicht geladen); hoechstens 30, gemeinsamer Zwischenspeicher
            var gesehen = Set<String>()
            let fehlend = Array(liste.map(\.titelId).filter { katalog[$0] == nil && gesehen.insert($0).inserted }.prefix(30))
            for (id, k) in await titelListe.nachschlagen(fehlend, server) {
                katalog[id] = k
                nachgeschlagen[id] = k
            }
            guard nr == abfrage else { return }
            // Folgen der Serien mit Stand nachladen (Server-Serien kommen ohne Folgen), damit die naechste Folge stimmt
            var serien = Set<String>()
            for f in liste { if let b = katalog[f.titelId]?.serie { serien.insert(Serie.schluessel(b)) } }
            for k in serien { await titelListe.folgen(k, server) }
            guard nr == abfrage else { return }
            if !serien.isEmpty { bekannte = titelListe.eintraege }
            var st: [String: Fortschritt] = [:]
            for f in liste where st[f.titelId] == nil { st[f.titelId] = f }
            staende = st
            eintraege = Self.reihe(liste, katalog: katalog, staende: st, bekannte: bekannte)
            geladen = true
            // Kam waehrend des Ladens eine Meldung, gilt der Stand schon als veraltet
            if (veraltetUm ?? .distantPast) <= beginn { geladenUm = beginn }
            meldung = nil
            // Fuer einen Start ohne Server: die Liste und die Titel dazu (Folgen stehen nicht im Katalog auf der Platte)
            if let platte = AntwortPlatte.fuer(server, profil: titelListe.profil) {
                platte.schreiben(liste, "weiterschauen")
                var titel: [String: TitelKurz] = [:]
                for k in Set(liste.map(\.titelId)) { if let t = katalog[k] { titel[k] = t } }
                for e in eintraege { if let t = bekannte.first(where: { $0.id == e.titelID }) { titel[e.titelID] = t } }
                platte.schreiben(titel, "weiterschauen-titel")
            }
        } catch let f as SteuerFehler where f.istVerbindungsfehler {
            guard nr == abfrage else { return }
            // Server weg: die Reihe bleibt, wie sie ist; ist sie leer (Start ohne Server), kommt sie von der Platte
            if eintraege.isEmpty, let platte = AntwortPlatte.fuer(server, profil: titelListe.profil),
               let liste = platte.lesen([Fortschritt].self, "weiterschauen") {
                var katalog = platte.lesen([String: TitelKurz].self, "weiterschauen-titel") ?? [:]
                for t in bekannte { katalog[t.id] = t }
                var st: [String: Fortschritt] = [:]
                for x in liste where st[x.titelId] == nil { st[x.titelId] = x }
                staende = st
                eintraege = Self.reihe(liste, katalog: katalog, staende: st, bekannte: bekannte + Array(katalog.values))
            }
            meldung = eintraege.isEmpty ? Fehlertext.anzeige(f) : nil
            geladen = true
        } catch {
            guard nr == abfrage else { return }
            meldung = Fehlertext.anzeige(error)
            geladen = true
            // An der Anfragegrenze gescheitert (beim Start): einmal nachladen, statt die Reihe leer zu lassen
            Startfolge.nochmal("weiterschauen", nach: error) { [weak self] in await self?.lade(server, liste: titelListe) }
        }
    }

    /// Reihenfolge wie der Server (zuletzt geaendert zuerst); je Serie ein Eintrag mit der naechsten Folge.
    static func reihe(_ liste: [Fortschritt], katalog: [String: TitelKurz], staende: [String: Fortschritt],
                      bekannte: [TitelKurz]) -> [Eintrag] {
        // Folgen je Serie: aus der Titelliste (vollstaendig), sonst aus dem Nachgeschlagenen
        let alle = bekannte.isEmpty ? Array(katalog.values) : bekannte
        var serien: [String: Serie] = [:]
        for case .serie(let s) in MediathekEintrag.gruppiere(alle) { serien[s.id] = s }
        var r: [Eintrag] = []
        var gesehenSerien = Set<String>()
        for f in liste {
            let t = katalog[f.titelId]
            if let bezug = t?.serie {
                let k = Serie.schluessel(bezug)
                guard gesehenSerien.insert(k).inserted, let s = serien[k], let n = s.naechste(staende) else { continue }
                r.append(Eintrag(titelID: n.folge.id, name: s.titel, serie: k, folge: Serie.kurz(n.folge.serie), stand: n.stand))
            } else {
                guard !f.gesehen, f.position > 5 else { continue }
                r.append(Eintrag(titelID: f.titelId, name: t?.titel ?? f.titelId, jahr: t?.jahr, stand: f))
            }
        }
        return Array(r.prefix(20))
    }
}

import FilmhortProtokoll
import FilmhortSteuerung
import Foundation
import SwiftUI

// Merkliste je Geraete-Konto am Server (Server-Sitzung 7, wie der Fortschritt): GET /listen/merkliste,
// PUT/DELETE /listen/merkliste/{titel_id}. Die App haelt die IDs (juengste zuerst) und schlaegt Namen in der
// Titelliste oder per GET /titel/{id} nach. Server ohne die Route (404 "Unbekannter Pfad"): Merkliste nicht da,
// Herz und Reihe bleiben weg. Das Ereignis `liste.geaendert` wertet die App nicht aus; sie laedt beim Erscheinen der
// Mediathek neu (wie Weiterschauen) und nach jeder eigenen Aenderung.

extension ServerVerbindung {
    struct MerklisteSeite: Decodable {
        struct Eintrag: Decodable {
            var titelId: String
            /// Kurzform des Titels (Server c6e8e76); dann braucht die Reihe kein GET /titel je Eintrag
            var titel: TitelKurz?
            enum CodingKeys: String, CodingKey { case titelId = "titel_id", titel }
        }
        var eintraege: [Eintrag]
        var weiter: Cursor?
    }

    /// Alle gemerkten Titel (ID und, wenn der Server sie mitschickt, Kurzform), juengste zuerst; nil: Server ohne Merkliste
    func merkliste() async throws -> [(id: String, titel: TitelKurz?)]? {
        guard gekoppelt, let c = client else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.") }
        do {
            var ids: [(id: String, titel: TitelKurz?)] = []
            var nach: Cursor?
            repeat {
                var abfrage = [URLQueryItem(name: "limit", value: "500")]
                if let nach { abfrage.append(URLQueryItem(name: "nach", value: nach)) }
                let s = try await c.json(MerklisteSeite.self, "GET", "/listen/merkliste", abfrage: abfrage)
                ids += s.eintraege.map { ($0.titelId, $0.titel) }
                // Nie in eine Abfrageschleife: leere Seite oder derselbe Cursor noch einmal beendet das Blaettern
                nach = s.eintraege.isEmpty || s.weiter == nach ? nil : s.weiter
            } while nach != nil && ids.count < 5000
            return ids
        } catch let f as SteuerFehler where f.status == 404 && Self.unbekannterPfad(f) {
            return nil
        }
    }

    /// PUT bzw. DELETE /listen/merkliste/{titel_id}; false: Server ohne Merkliste
    func merke(_ titel: String, _ an: Bool) async throws -> Bool {
        guard gekoppelt, let c = client else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.") }
        do {
            _ = try await c.sende(an ? "PUT" : "DELETE", "/listen/merkliste/\(Self.pfadteil(titel))", koerper: an ? Data("{}".utf8) : nil)
            return true
        } catch let f as SteuerFehler where f.status == 404 && Self.unbekannterPfad(f) {
            return false
        } catch let f as SteuerFehler where f.status == 404 && !an {
            return true // war nicht gemerkt
        }
    }
}

/// Merkliste auf der Platte (AntwortPlatte)
struct MerklistePlatte: Codable {
    var ids: [String]
    var kurz: [String: TitelKurz]
}

@Observable @MainActor
final class Merkliste {
    enum Stand: String { case unbekannt, da, nichtDa = "nicht_da" }

    private(set) var stand: Stand = .unbekannt
    /// Gemerkte Titel-IDs, juengste zuerst
    private(set) var ids: [String] = []
    private(set) var meldung: String?
    /// Name, Jahr, Serie je gemerktem Titel (aus der Titelliste oder nachgeschlagen)
    private(set) var kurz: [String: TitelKurz] = [:]
    @ObservationIgnored var freigabe: Altersfreigabe?
    @ObservationIgnored private var abfrage = 0

    var verfuegbar: Bool { stand == .da }
    func enthaelt(_ id: String) -> Bool { ids.contains(id) }
    /// Ohne die Titel, die die Altersfreigabe ausblendet
    var sichtbar: [String] { freigabe.map { f in ids.filter { f.sichtbar($0) } } ?? ids }

    func leeren() {
        abfrage += 1
        geladenUm = nil
        stand = .unbekannt
        ids = []
        kurz = [:]
        meldung = nil
    }

    /// Wann zuletzt vollstaendig geladen, und die laufende Abfrage (`ladeWennAlt` teilt sie)
    @ObservationIgnored private var geladenUm: Date?
    @ObservationIgnored private var laufend: Task<Void, Never>?

    /// Laden, wenn noch nie oder vor mehr als `alter` Sekunden geladen; eine laufende Abfrage wird abgewartet statt
    /// eine zweite zu schicken (Rueckweg in die Mediathek, Titelseite, Steuerung)
    func ladeWennAlt(_ server: ServerVerbindung, liste: TitelListe, alter: TimeInterval = 30) async {
        if let t = laufend { await t.value; return }
        if stand != .unbekannt, let g = geladenUm, Date().timeIntervalSince(g) < alter { return }
        await lade(server, liste: liste)
    }

    func lade(_ server: ServerVerbindung, liste: TitelListe) async {
        let t = Task { @MainActor in await self.ladeJetzt(server, liste: liste) }
        laufend = t
        await t.value
        if laufend == t { laufend = nil }
    }

    private func ladeJetzt(_ server: ServerVerbindung, liste: TitelListe) async {
        abfrage += 1
        let nr = abfrage
        do {
            guard let neu = try await server.merkliste() else {
                guard nr == abfrage else { return }
                stand = .nichtDa
                ids = []
                geladenUm = Date()
                return
            }
            guard nr == abfrage else { return }
            ids = neu.map(\.id)
            for e in neu { if let t = e.titel { kurz[e.id] = t } }
            stand = .da
            meldung = nil
            geladenUm = Date()
            await ergaenze(server, liste: liste)
            // Fuer einen Start ohne Server (Verbindung.swift)
            if let platte = AntwortPlatte.fuer(server, profil: liste.profil) {
                platte.schreiben(MerklistePlatte(ids: ids, kurz: kurz.filter { ids.contains($0.key) }), "merkliste")
            }
        } catch let f as SteuerFehler where f.istVerbindungsfehler {
            guard nr == abfrage else { return }
            // Server weg: die Reihe bleibt; leer (Start ohne Server), dann von der Platte
            if stand == .unbekannt, let platte = AntwortPlatte.fuer(server, profil: liste.profil),
               let m = platte.lesen(MerklistePlatte.self, "merkliste") {
                ids = m.ids
                kurz = m.kurz
                stand = .da
            }
            meldung = stand == .unbekannt ? Fehlertext.anzeige(f) : nil
        } catch {
            guard nr == abfrage else { return }
            meldung = Fehlertext.anzeige(error)
            Startfolge.nochmal("merkliste", nach: error) { [weak self] in await self?.lade(server, liste: liste) }
        }
    }

    /// Namen fuer die Reihe: aus der Titelliste, sonst nachschlagen (hoechstens 30, gemeinsamer Zwischenspeicher)
    private func ergaenze(_ server: ServerVerbindung, liste: TitelListe) async {
        for t in liste.eintraege where ids.contains(t.id) { kurz[t.id] = t }
        let fehlend = Array(ids.filter { kurz[$0] == nil }.prefix(30))
        for (id, k) in await liste.nachschlagen(fehlend, server) { kurz[id] = k }
    }

    /// Merken bzw. vergessen; sofort in der Oberflaeche, bei einem Fehler zurueck
    func setze(_ id: String, _ an: Bool, server: ServerVerbindung, liste: TitelListe) async throws {
        guard stand != .nichtDa else { throw SteuerFehler("keine_merkliste", "Der Server hat keine Merkliste.", status: 409) }
        let vorher = ids
        if an { if !ids.contains(id) { ids.insert(id, at: 0) } } else { ids.removeAll { $0 == id } }
        do {
            guard try await server.merke(id, an) else {
                stand = .nichtDa
                ids = []
                throw SteuerFehler("keine_merkliste", "Der Server hat keine Merkliste.", status: 409)
            }
            stand = .da
            if an { await ergaenze(server, liste: liste) }
        } catch {
            ids = vorher
            meldung = Fehlertext.anzeige(error)
            throw error
        }
    }

    func name(_ id: String) -> String { kurz[id]?.titel ?? id }
    func jahr(_ id: String) -> Int? { kurz[id]?.jahr }
    func serie(_ id: String) -> String? { kurz[id]?.serie.map(Serie.schluessel) }

    func json() -> JSONWert {
        ["verfuegbar": .bool(verfuegbar), "stand": .text(stand.rawValue),
         "eintraege": .liste(sichtbar.map { id in
             var o: [String: JSONWert] = ["titel_id": .text(id), "titel": .text(name(id))]
             if let j = kurz[id]?.jahr { o["jahr"] = .ganz(j) }
             return .objekt(o)
         }),
         "ausgeblendet": .ganz(ids.count - sichtbar.count),
         "meldung": meldung.map { .text($0) } ?? .null]
    }
}

/// Herz: merken bzw. von der Merkliste nehmen. Nur wenn der Server eine Merkliste hat. Kennung `merken`.
struct MerkenKnopf: View {
    @Environment(Oberflaeche.self) private var oberflaeche
    @Environment(ServerVerbindung.self) private var server
    let titelID: String

    var body: some View {
        let m = oberflaeche.merkliste
        if m.verfuegbar {
            let an = m.enthaelt(titelID)
            Button {
                Task { try? await m.setze(titelID, !an, server: server, liste: oberflaeche.titelListe) }
            } label: {
                Label(an ? String(localized: "Auf der Merkliste") : String(localized: "Merken"), systemImage: an ? "heart.fill" : "heart")
            }
            .accessibilityLabel(an ? String(localized: "Von der Merkliste nehmen") : String(localized: "Auf die Merkliste"))
            .accessibilityValue(an ? String(localized: "gemerkt") : String(localized: "nicht gemerkt"))
            .kennung("merken")
        }
    }
}

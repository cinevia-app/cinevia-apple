import FilmhortProtokoll
import FilmhortSteuerung
import Foundation
#if os(tvOS)
import TVServices
#endif

/// Schreibt die Reihe "Weiterschauen" fuer die Top Shelf (nur tvOS): nach jedem Laden der Reihe, mit den Postern aus dem
/// Zwischenspeicher der Mediathek (PosterPlatte). Links: Abspielen ohne Position (die App nimmt dann den Stand des
/// Servers, also immer den neuesten), Anzeigen zur Detailseite bzw. Serie.
@MainActor
enum TopShelfSchreiber {
    private static var laeuft: Task<Void, Never>?
    static let hoechstens = 10
    /// Letzter Lauf, fuer top_shelf_lesen
    private(set) static var letzterFehler: String?
    /// Name des aktiven Profils (nur mit mehreren Profilen): steht in der Ueberschrift "Weiterschauen · Kinder"
    static var profilName: String?

    /// Ein Eintrag fuer die Top Shelf, gleich ob aus Weiterschauen oder der Merkliste
    struct Kachel {
        var titelID: String
        var name: String
        var serie: String?
        var folge: String?
        var stand: Fortschritt?
    }

    static func aktualisiere(_ eintraege: [WeiterschauenListe.Eintrag], merkliste: [Kachel] = [], poster: PosterLager,
                             server: ServerVerbindung) {
        #if os(tvOS)
        laeuft?.cancel()
        laeuft = Task {
            guard let e = server.eingetragen, server.gekoppelt else { return }
            let weiter = Array(eintraege.prefix(hoechstens)).map {
                Kachel(titelID: $0.titelID, name: $0.name, serie: $0.serie, folge: $0.folge, stand: $0.stand)
            }
            let merk = Array(merkliste.prefix(hoechstens))
            let auswahl = weiter + merk
            // Poster anfordern (auch ohne sichtbare Kachel) und bis 8 s warten, bis keins mehr laedt
            for x in auswahl {
                poster.anfordern(x.titelID, server)
                if let s = x.serie { poster.anfordern(s, server) }
            }
            for _ in 0..<32 {
                let offen = auswahl.contains { x in poster.stand(x.titelID) == .laedt || x.serie.map { poster.stand($0) == .laedt } == true }
                if !offen || Task.isCancelled { break }
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard !Task.isCancelled, let ordner = TopShelfSchnappschuss.ordner else {
                letzterFehler = TopShelfSchnappschuss.ordner == nil ? "App-Gruppe nicht verfuegbar" : nil
                return
            }
            try? FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
            func reihe(_ l: [Kachel]) async -> [TopShelfSchnappschuss.Eintrag] {
                var liste: [TopShelfSchnappschuss.Eintrag] = []
                for x in l {
                    var bild: String?
                    for k in [x.titelID] + (x.serie.map { [$0] } ?? []) {
                        guard let inhalt = await PosterPlatte(server: e.schluessel, titel: k).lesen(), !inhalt.daten.isEmpty else { continue }
                        let name = k.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" } + ".jpg"
                        if (try? inhalt.daten.write(to: ordner.appending(path: String(name)), options: .atomic)) != nil { bild = String(name) }
                        break
                    }
                    let schema = Produkt.urlSchema
                    // Links mit server=<server_id>: nach einem Wechsel fuehren sie auf den Server, von dem die Kachel stammt
                    let s = e.serverID
                    liste.append(.init(titelID: x.titelID, titel: x.name, folge: x.folge, position: x.stand?.position, dauer: x.stand?.dauer,
                                       bild: bild,
                                       abspielen: AnsichtLink.abspielen(titel: x.titelID, datei: nil, position: nil).text(schema: schema, server: s),
                                       anzeigen: (x.serie.map(AnsichtLink.serie) ?? .titel(x.titelID)).text(schema: schema, server: s),
                                       serverID: s))
                }
                return liste
            }
            let liste = await reihe(weiter)
            let merkReihe = await reihe(merk)
            let titel = profilName.map { String(localized: "Weiterschauen · \($0)") } ?? String(localized: "Weiterschauen")
            let s = TopShelfSchnappschuss(ueberschrift: titel, server: e.name, serverID: e.serverID, erstellt: Date(), eintraege: liste,
                                          merklisteUeberschrift: merkReihe.isEmpty ? nil : String(localized: "Merkliste"),
                                          merkliste: merkReihe.isEmpty ? nil : merkReihe)
            do {
                try s.schreibe()
                letzterFehler = nil
                TVTopShelfContentProvider.topShelfContentDidChange()
                Startargumente.log("TOPSHELF \(liste.count) Eintraege, \(liste.filter { $0.bild != nil }.count) mit Poster, Merkliste \(merkReihe.count)")
            } catch {
                letzterFehler = "\(error)"
            }
        }
        #endif
    }

    /// Fuer top_shelf_lesen: der geschriebene Schnappschuss
    static func stand() throws -> JSONWert {
        #if os(tvOS)
        guard TopShelfSchnappschuss.ordner != nil else {
            throw SteuerFehler("nicht_verfuegbar", "App-Gruppe \(TopShelfSchnappschuss.gruppe ?? "?") nicht verfuegbar (Signatur, Entitlement).", status: 409)
        }
        guard let s = TopShelfSchnappschuss.lies() else {
            return ["eintraege": [], "hinweis": .text(letzterFehler ?? "Noch kein Schnappschuss (Mediathek mit Weiterschauen einmal laden).")]
        }
        let ordner = TopShelfSchnappschuss.ordner!
        let l: [JSONWert] = s.eintraege.map { e in
            var o: [String: JSONWert] = ["titel_id": .text(e.titelID), "titel": .text(e.titel), "abspielen": .text(e.abspielen),
                                         "anzeigen": .text(e.anzeigen)]
            if let s = e.serverID { o["server_id"] = .text(s) }
            if let f = e.folge { o["folge"] = .text(f) }
            if let p = e.position { o["position"] = .zahl(p) }
            if let d = e.dauer { o["dauer"] = .zahl(d) }
            if let b = e.bild {
                let groesse = (try? FileManager.default.attributesOfItem(atPath: ordner.appending(path: b).path)[.size] as? Int) ?? 0
                o["bild"] = .text(b)
                o["bild_bytes"] = .ganz(groesse)
            }
            return .objekt(o)
        }
        return ["ueberschrift": .text(s.ueberschrift), "server": .text(s.server), "server_id": s.serverID.map { .text($0) } ?? .null,
                "erstellt": .text(s.erstellt.formatted(.iso8601)),
                "eintraege": .liste(l),
                "merkliste": .liste((s.merkliste ?? []).map { ["titel_id": .text($0.titelID), "titel": .text($0.titel),
                                                               "bild": $0.bild.map { .text($0) } ?? .null] })]
        #else
        throw SteuerFehler("nicht_unterstuetzt", "Top Shelf gibt es nur auf tvOS.", status: 422)
        #endif
    }
}

import FilmhortSteuerung
import Foundation

// Deep Links der App (Schema Produkt.urlSchema, Aufbau in FilmhortSteuerung/AnsichtLink.swift). Dieselbe Stelle fuer
// das System (onOpenURL: Top Shelf, simctl openurl, andere Apps) und die Steuerung (link_oeffnen, Link in ansicht_bild).

extension AppFassade {
    /// Link zur gerade gezeigten Ansicht. In der Wiedergabe vom Server der Titel ab der aktuellen Stelle.
    func ansichtLink() -> String {
        let l: AnsichtLink
        if oberflaeche.einstellungen {
            l = .einstellungen
        } else if sitzung.spielt {
            if let t = sitzung.titelID {
                l = .abspielen(titel: t, datei: sitzung.dateiID, position: engine.currentTime > 0 ? engine.currentTime.rounded() : nil)
            } else {
                l = .wiedergabe
            }
        } else {
            switch oberflaeche.pfad.last {
            case .server?: l = .server
            case .mediathek?: l = .mediathek(suche: oberflaeche.titelListe.suche.isEmpty ? nil : oberflaeche.titelListe.suche)
            case .serie(let k)?: l = .serie(k)
            case .titel(let t)?: l = .titel(t)
            case nil: l = .auswahl
            }
        }
        return l.text(schema: Produkt.urlSchema, server: server.eingetragen?.serverID)
    }

    /// Oeffnet einen Deep Link. Titel und Abspielen setzen den Weg Mediathek > Titel, damit Zurueck dorthin fuehrt.
    /// Traegt der Link `server=<server_id>` eines anderen gekoppelten Servers, schaltet die App vorher um; laeuft gerade
    /// eine Wiedergabe, fragt sie erst (`bestaetigt` nach "Wechseln").
    func oeffneLink(_ link: String) async throws -> Ansicht { try await oeffneLink(link, bestaetigt: false) }

    func oeffneLink(_ link: String, bestaetigt: Bool) async throws -> Ansicht {
        guard let l = AnsichtLink(link, schema: Produkt.urlSchema) else {
            throw SteuerFehler("ungueltige_anfrage", "Link \(link) passt nicht (\(Produkt.urlSchema)://mediathek, ://titel/<id>, ://abspielen/<id> …).", status: 400)
        }
        Startargumente.log("LINK \(link)")
        oberflaeche.linkRueckfrage = nil
        if l.traegtServer, let ziel = AnsichtLink.server(link), let wechsel = try linkServer(ziel) {
            if sitzung.spielt, !bestaetigt {
                oberflaeche.einstellungen = false
                oberflaeche.linkRueckfrage = LinkRueckfrage(link: link, server: wechsel.name, serverID: ziel)
                Startargumente.log("LINK Rueckfrage: Wiedergabe laeuft, Link gehoert zu \(wechsel.name)")
                return ansicht()
            }
            guard await oberflaeche.serverUmschalten(ziel, server: server, sitzung: sitzung, engine: engine) != nil else {
                throw SteuerFehler("server_nicht_erreichbar", oberflaeche.serverWahl.meldung ?? "Wechsel zu \(wechsel.name) fehlgeschlagen.", status: 409)
            }
            Startargumente.log("LINK wechselt zu \(wechsel.name) (\(ziel))")
        }
        switch l {
        case .auswahl: return try await navigiere(Navigation(bildschirm: "auswahl"))
        case .server: return try await navigiere(Navigation(bildschirm: "server"))
        case .einstellungen: return try await navigiere(Navigation(bildschirm: "einstellungen"))
        case .wiedergabe: return try await navigiere(Navigation(bildschirm: "wiedergabe"))
        case .mediathek(let s): return try await navigiere(Navigation(bildschirm: "mediathek", suche: s ?? ""))
        case .titel(let t): return try await navigiere(Navigation(titelId: t))
        case .serie(let k):
            guard server.gekoppelt else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
            oberflaeche.einstellungen = false
            if sitzung.spielt { sitzung.schliessen(engine: engine) }
            oberflaeche.pfad = [.mediathek, .serie(k)]
            await oberflaeche.titelListe.ladeWennNoetig(server)
            await oberflaeche.titelListe.folgen(k, server)
            return ansicht()
        case .abspielen(let t, let d, let p):
            guard server.gekoppelt else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
            var ab = p
            if ab == nil, case .stand(let s)? = try? await server.fortschritt(t), !s.gesehen, s.position > 5 { ab = s.position }
            oberflaeche.einstellungen = false
            oberflaeche.pfad = [.mediathek, .titel(t)]
            _ = try await starte(Wiedergabeauftrag(quelle: .titel(id: t, datei: d), position: ab, autoplay: true))
            return ansicht()
        }
    }

    /// Der gekoppelte Server zu `server=<id>`, wenn es nicht der eingetragene ist; nil fuer den eingetragenen. Unbekannt:
    /// 404 (der Link gehoert zu einem Server, der hier nicht gekoppelt ist, etwa nach dem Entfernen)
    private func linkServer(_ id: String) throws -> ServerVerbindung.Eingetragen? {
        if let e = server.eingetragen, e.serverID == id || e.schluessel == id { return nil }
        guard let w = server.gekoppelter(id) else {
            throw SteuerFehler("nicht_gefunden", "Der Link gehoert zum Server \(id), der hier nicht gekoppelt ist.", status: 404)
        }
        return w
    }

    /// Rueckfrage beantworten: "Wechseln" beendet die Wiedergabe und oeffnet den Link auf dem anderen Server
    func linkRueckfrageBeantworten(wechseln: Bool, _ gezeigt: LinkRueckfrage? = nil) async throws {
        guard let r = gezeigt ?? oberflaeche.linkRueckfrage else { return }
        oberflaeche.linkRueckfrage = nil
        if wechseln { _ = try await oeffneLink(r.link, bestaetigt: true) }
    }
}

/// Deep Link auf einen anderen Server bei laufender Wiedergabe: "Zu <Server> wechseln? Die Wiedergabe endet."
struct LinkRueckfrage: Equatable {
    var link: String
    var server: String
    var serverID: String
}

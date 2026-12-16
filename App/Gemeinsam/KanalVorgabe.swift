import FilmhortProtokoll
import FilmhortSteuerung
import Foundation

/// Aktualisierungskanal des Servers aus Sicht der App. Der Kanal ist eine Einstellung des Servers
/// (`aktualisierungKanal`); die App setzt ihn nicht und hat keinen eigenen (Updates der App kommen ueber den App Store).
///
/// Seit Cinevia 1.0 ist nichts fest eingebaut (kein Rechner, kein Projekt, kein Fingerabdruck): wer dem Kanal seines
/// Servers ueber die App vertrauen will, setzt den Fingerabdruck dessen Zertifikats (SPKI SHA-256, Base64) je Geraet
/// (`aktualisierung_kanal_setzen`, gespeichert; `zuruecksetzen` entfernt ihn). `server_bestaetigen` legt genau diesen
/// Wert beim Server ab (`PUT /aktualisierung/kanal/vertrauen`); der Server prueft selbst, dass sein Kanal ihn vorzeigt.
enum KanalVorgabe {
    /// Kein fest eingebauter Fingerabdruck (frueher der des internen GitLab)
    static let fest: String? = nil
    static let schluessel = "app.kanal_fingerabdruck"

    enum Quelle: String { case fest, gesetzt, fehlt }

    /// Je Geraet gesetzt geht vor fest
    static func fingerabdruck(_ d: UserDefaults = .standard) -> (wert: String?, quelle: Quelle) {
        if let g = d.string(forKey: schluessel), gueltig(g) { return (g, .gesetzt) }
        if let f = fest { return (f, .fest) }
        return (nil, .fehlt)
    }

    /// SHA-256 als Base64: 44 Zeichen, 32 Bytes
    static func gueltig(_ f: String) -> Bool {
        Data(base64Encoded: f.trimmingCharacters(in: .whitespaces))?.count == 32
    }

    /// Ein Kanal kommt in Frage, wenn er per https erreichbar ist (Vertrauen haengt am gesetzten Fingerabdruck)
    static func istVorgabe(_ kanal: String?) -> Bool {
        guard let k = kanal, let u = URLComponents(string: k) else { return false }
        return u.scheme == "https" && u.host != nil
    }

    /// Projekt im Kanal des Servers (GitLab-Pfad vor "/-/"), etwa "gruppe/cinevia" aus
    /// .../<gruppe>/<projekt>/-/releases/…/freigaben.json; nil ohne GitLab-Pfad
    static func projekt(ausKanal kanal: String?) -> String? {
        guard let k = kanal, let u = URLComponents(string: k), let r = u.path.range(of: "/-/") else { return nil }
        let p = u.path[..<r.lowerBound].trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return p.isEmpty ? nil : p
    }

    static func vorgabeJSON(_ d: UserDefaults = .standard) -> [String: JSONWert] {
        let f = fingerabdruck(d)
        return ["vorgabe": .null,
                "fingerabdruck": f.wert.map(JSONWert.text) ?? .null, "fingerabdruck_quelle": .text(f.quelle.rawValue),
                "fingerabdruck_fest": fest.map(JSONWert.text) ?? .null]
    }
}

extension AppFassade {
    /// `aktualisierung_kanal_lesen`: Vorgabe und Fingerabdruck der App; mit gekoppeltem Server und Recht verwalten auch
    /// dessen Kanal, Vertrauen und das Zertifikat, das der Kanal gerade vorzeigt (`GET /aktualisierung/kanal/zertifikat`)
    func aktualisierungKanal() async -> JSONWert {
        var o = KanalVorgabe.vorgabeJSON()
        guard server.gekoppelt, let c = server.client else {
            o["stand"] = .text("kein_server")
            return .objekt(o)
        }
        let l = oberflaeche.serverSeite
        await l.ladeAktualisierung(server)
        guard let a = l.aktualisierung else {
            o["stand"] = .text(l.aktualisierungStand.rawValue)
            return .objekt(o)
        }
        o["stand"] = .text("da")
        o["server_kanal"] = a.kanal.map(JSONWert.text) ?? .null
        o["kanal_ist_vorgabe"] = .bool(KanalVorgabe.istVorgabe(a.kanal))
        // Nur ein Hinweis: der Server bezieht seine Freigaben aus seinem Projekt, die Vorgabe der App bleibt
        o["server_kanal_projekt"] = KanalVorgabe.projekt(ausKanal: a.kanal).map(JSONWert.text) ?? .null
        if let v = a.kanalVertrauen {
            o["kanal_vertrauen"] = .objekt(["art": .text(v.art.rawValue), "quelle": .text(v.quelle.rawValue),
                                            "fingerabdruck": v.fingerabdruck.map(JSONWert.text) ?? .null])
        } else {
            o["kanal_vertrauen"] = .null
        }
        guard a.kanal != nil else { return .objekt(o) }
        do {
            let z = try await c.json(KanalZertifikat.self, "GET", "/aktualisierung/kanal/zertifikat")
            o["zertifikat"] = .objekt(["rechner": .text(z.rechner), "port": .ganz(z.port), "fingerabdruck": .text(z.fingerabdruck),
                                       "selbst_signiert": .bool(z.selbstSigniert), "system_vertraut": .bool(z.systemVertraut),
                                       "vertraut": .bool(z.vertraut), "gueltig_bis": z.gueltigBis.map(JSONWert.text) ?? .null])
            let f = KanalVorgabe.fingerabdruck().wert
            o["passt"] = f.map { .bool($0 == z.fingerabdruck) } ?? .null
        } catch let f as SteuerFehler {
            o["zertifikat_fehler"] = .text("\(f.code): \(f.meldung)")
        } catch {
            o["zertifikat_fehler"] = .text(Fehlertext.anzeige(error))
        }
        return .objekt(o)
    }

    /// `aktualisierung_kanal_setzen`: Fingerabdruck dieses Geraets setzen oder entfernen (dann gilt wieder der feste);
    /// `server_bestaetigen` legt ihn beim Server als Vertrauen fuer dessen Kanal ab (`PUT /aktualisierung/kanal/vertrauen`),
    /// nur wenn der Kanal die Vorgabe ist und sein Zertifikat genau diesen Schluessel vorzeigt
    func setzeAktualisierungKanal(fingerabdruck: String?, zuruecksetzen: Bool, serverBestaetigen: Bool) async throws -> JSONWert {
        let d = UserDefaults.standard
        if zuruecksetzen { d.removeObject(forKey: KanalVorgabe.schluessel) }
        if let f = fingerabdruck?.trimmingCharacters(in: .whitespaces) {
            guard KanalVorgabe.gueltig(f) else {
                throw SteuerFehler("ungueltige_anfrage", "fingerabdruck: SPKI SHA-256 als Base64 (44 Zeichen).", status: 400)
            }
            d.set(f, forKey: KanalVorgabe.schluessel)
            Startargumente.log("KANAL Fingerabdruck gesetzt")
        }
        if serverBestaetigen {
            guard let f = KanalVorgabe.fingerabdruck(d).wert else {
                throw SteuerFehler("fingerabdruck_fehlt", "Kein Fingerabdruck in der App gesetzt (aktualisierung_kanal_setzen mit fingerabdruck).", status: 409)
            }
            guard server.gekoppelt, let c = server.client else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
            guard server.darfVerwalten != false else {
                throw SteuerFehler("kein_recht", "Kanalvertrauen braucht das Recht verwalten des Zugangs der App.", status: 403)
            }
            let l = oberflaeche.serverSeite
            await l.ladeAktualisierung(server)
            guard let a = l.aktualisierung, a.kanal != nil else {
                throw SteuerFehler("keine_aktualisierung", "Der Server hat keinen Aktualisierungskanal.", status: 409)
            }
            guard KanalVorgabe.istVorgabe(a.kanal) else {
                throw SteuerFehler("kanal_nicht_vorgabe", "Der Kanal des Servers ist keine https-Adresse.", status: 409)
            }
            // Der Server prueft selbst, dass der Kanal genau diesen Schluessel vorzeigt (409 kanal_fingerabdruck_passt_nicht)
            let neu = try await c.json(Aktualisierung.self, "PUT", "/aktualisierung/kanal/vertrauen", koerper: KanalVertrauenSetzen(fingerabdruck: f))
            l.aktualisierung = neu
            Startargumente.log("KANAL Vertrauen beim Server bestaetigt")
        }
        return await aktualisierungKanal()
    }
}
